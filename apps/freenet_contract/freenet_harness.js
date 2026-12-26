#!/usr/bin/env node
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// apps/freenet_contract/freenet_harness.js: Read-only Freenet 1.0 host oracle.
// Replicates freenet-core crates/core/src/wasm_runtime/guest_mem.rs
// (`check_buffer_builder`, `contract_result_payload`) and freenet-stdlib
// bincode 1.3 fixint protocol + deterministic BLAKE3/SHA-256 CodeHash check.
// Node is strictly a read-only WebAssembly verifier/oracle, never a generator.
'use strict';

const fs = require('fs');
const crypto = require('crypto');

// ---- Standard BLAKE3-256 (for Freenet CodeHash determinism) -----------------
const B3_IV = new Uint32Array([
  0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
  0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
]);
const B3_MSG_PERM = [2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8];
const B3_CHUNK_START = 1, B3_CHUNK_END = 2, B3_PARENT = 4, B3_ROOT = 8;

function rotr32(x, n) { return (x >>> n) | (x << (32 - n)); }

function b3G(s, a, b, c, d, mx, my) {
  s[a] = (s[a] + s[b] + mx) >>> 0;
  s[d] = rotr32(s[d] ^ s[a], 16) >>> 0;
  s[c] = (s[c] + s[d]) >>> 0;
  s[b] = rotr32(s[b] ^ s[c], 12) >>> 0;
  s[a] = (s[a] + s[b] + my) >>> 0;
  s[d] = rotr32(s[d] ^ s[a], 8) >>> 0;
  s[c] = (s[c] + s[d]) >>> 0;
  s[b] = rotr32(s[b] ^ s[c], 7) >>> 0;
}

function b3Compress(cv, blockWords, counter, blockLen, flags) {
  const s = new Uint32Array([
    cv[0], cv[1], cv[2], cv[3], cv[4], cv[5], cv[6], cv[7],
    B3_IV[0], B3_IV[1], B3_IV[2], B3_IV[3],
    counter & 0xffffffff, Math.floor(counter / 4294967296) >>> 0,
    blockLen >>> 0, flags >>> 0,
  ]);
  let m = blockWords.slice();
  for (let r = 0; r < 7; r++) {
    b3G(s, 0, 4, 8, 12, m[0], m[1]);
    b3G(s, 1, 5, 9, 13, m[2], m[3]);
    b3G(s, 2, 6, 10, 14, m[4], m[5]);
    b3G(s, 3, 7, 11, 15, m[6], m[7]);
    b3G(s, 0, 5, 10, 15, m[8], m[9]);
    b3G(s, 1, 6, 11, 12, m[10], m[11]);
    b3G(s, 2, 7, 8, 13, m[12], m[13]);
    b3G(s, 3, 4, 9, 14, m[14], m[15]);
    if (r < 6) {
      const next = new Uint32Array(16);
      for (let i = 0; i < 16; i++) next[i] = m[B3_MSG_PERM[i]];
      m = next;
    }
  }
  for (let i = 0; i < 8; i++) {
    s[i] = (s[i] ^ s[i + 8]) >>> 0;
    s[i + 8] = (s[i + 8] ^ cv[i]) >>> 0;
  }
  return s;
}

function blake3Hex(buf) {
  const stack = [];
  let pos = 0, chunkIdx = 0;
  function wordsFromSlice(b, off, len) {
    const tmp = Buffer.alloc(64);
    b.copy(tmp, 0, off, off + len);
    const w = new Uint32Array(16);
    for (let i = 0; i < 16; i++) w[i] = tmp.readUInt32LE(i * 4);
    return w;
  }
  function parentOutput(left, right) {
    const w = new Uint32Array(16);
    for (let i = 0; i < 8; i++) { w[i] = left[i]; w[i + 8] = right[i]; }
    return { cv: B3_IV, w, counter: 0, len: 64, flags: B3_PARENT };
  }
  let rootOut = null;
  if (buf.length === 0) {
    rootOut = { cv: B3_IV, w: new Uint32Array(16), counter: 0, len: 0, flags: B3_CHUNK_START | B3_CHUNK_END };
  } else {
    while (pos < buf.length) {
      const chunkLen = Math.min(1024, buf.length - pos);
      const isLastChunk = (pos + chunkLen === buf.length);
      let cv = B3_IV.slice();
      let off = 0;
      let out = null;
      while (off < chunkLen) {
        const blen = Math.min(64, chunkLen - off);
        let fl = 0;
        if (off === 0) fl |= B3_CHUNK_START;
        if (off + blen === chunkLen) fl |= B3_CHUNK_END;
        const w = wordsFromSlice(buf, pos + off, blen);
        if (off + blen === chunkLen) {
          out = { cv, w, counter: chunkIdx, len: blen, flags: fl };
        } else {
          cv = b3Compress(cv, w, chunkIdx, blen, fl).slice(0, 8);
        }
        off += blen;
      }
      pos += chunkLen;
      chunkIdx++;
      if (isLastChunk && stack.length === 0) {
        rootOut = out;
      } else {
        let newCv = b3Compress(out.cv, out.w, out.counter, out.len, out.flags).slice(0, 8);
        if (!isLastChunk) {
          let total = chunkIdx;
          while ((total & 1) === 0) {
            const p = parentOutput(stack.pop(), newCv);
            newCv = b3Compress(p.cv, p.w, p.counter, p.len, p.flags).slice(0, 8);
            total >>>= 1;
          }
          stack.push(newCv);
        } else {
          let cur = newCv;
          while (stack.length > 1) {
            const p = parentOutput(stack.pop(), cur);
            cur = b3Compress(p.cv, p.w, p.counter, p.len, p.flags).slice(0, 8);
          }
          rootOut = parentOutput(stack.pop(), cur);
        }
      }
    }
  }
  const finalWords = b3Compress(rootOut.cv, rootOut.w, rootOut.counter, rootOut.len, rootOut.flags | B3_ROOT);
  const out = Buffer.alloc(32);
  for (let i = 0; i < 8; i++) out.writeUInt32LE(finalWords[i], i * 4);
  return out.toString('hex');
}

// Self-check BLAKE3 against official test vector for empty input
if (blake3Hex(Buffer.alloc(0)) !== 'af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262') {
  throw new Error('BLAKE3 self-check failed');
}

// ---- Exact Freenet 1.0 guest_mem.rs validation ------------------------------
const BUILDER_SIZE = 32n;
const BUILDER_ALIGN = 8n;
const COUNTER_SIZE = 4n;
const COUNTER_ALIGN = 4n;
const RESULT_DESC_SIZE = 16n;

const KIND = {
  ValidateState: 0,
  UpdateState: 2,
  SummarizeState: 3,
  StateDelta: 4,
};

function checkRange(memBytes, what, offset, len, align) {
  const memSize = BigInt(memBytes.length);
  if (offset < 0n) throw new Error(`GuestMemoryError::OutOfBounds(${what} offset=${offset})`);
  const end = offset + len;
  if (end > memSize) throw new Error(`GuestMemoryError::OutOfBounds(${what} end=${end} > ${memSize})`);
  if (offset % align !== 0n) throw new Error(`GuestMemoryError::Misaligned(${what} offset=${offset} align=${align})`);
  return Number(offset);
}

function overlaps(a, b) {
  return a[0] < a[1] && b[0] < b[1] && a[0] < b[1] && b[0] < a[1];
}

function checkBufferBuilder(memBytes, builderOffset) {
  const dv = new DataView(memBytes.buffer, memBytes.byteOffset, memBytes.byteLength);
  const b = checkRange(memBytes, 'buffer builder', builderOffset, BUILDER_SIZE, BUILDER_ALIGN);
  const startField = dv.getBigInt64(b + 0, true);
  const capacity = dv.getUint32(b + 8, true);
  const readField = dv.getBigInt64(b + 16, true);
  const writeField = dv.getBigInt64(b + 24, true);

  const start = checkRange(memBytes, 'buffer data', startField, BigInt(capacity), 1n);
  const lastRead = checkRange(memBytes, 'buffer read position', readField, COUNTER_SIZE, COUNTER_ALIGN);
  const lastWrite = checkRange(memBytes, 'buffer write position', writeField, COUNTER_SIZE, COUNTER_ALIGN);

  const regions = [
    ['builder', [b, b + Number(BUILDER_SIZE)]],
    ['read position', [lastRead, lastRead + Number(COUNTER_SIZE)]],
    ['write position', [lastWrite, lastWrite + Number(COUNTER_SIZE)]],
    ['data', [start, start + capacity]],
  ];
  for (let i = 0; i < regions.length; i++) {
    for (let j = i + 1; j < regions.length; j++) {
      if (overlaps(regions[i][1], regions[j][1])) {
        throw new Error(`GuestMemoryError::Overlap(${regions[i][0]}, ${regions[j][0]})`);
      }
    }
  }
  const readVal = dv.getUint32(lastRead, true);
  const writeVal = dv.getUint32(lastWrite, true);
  if (readVal > capacity) throw new Error(`GuestMemoryError::PositionPastCapacity(read ${readVal} > ${capacity})`);
  if (writeVal > capacity) throw new Error(`GuestMemoryError::PositionPastCapacity(write ${writeVal} > ${capacity})`);
  return { builder: b, start, capacity, lastRead, lastWrite };
}

function contractResultPayload(memBytes, descOffset, expectedKind) {
  const dv = new DataView(memBytes.buffer, memBytes.byteOffset, memBytes.byteLength);
  const at = checkRange(memBytes, 'result descriptor', descOffset, RESULT_DESC_SIZE, 1n);
  const ptr = dv.getBigInt64(at + 0, true);
  const kind = dv.getInt32(at + 8, true);
  const size = dv.getUint32(at + 12, true);
  if (kind !== expectedKind) {
    throw new Error(`GuestMemoryError::WrongResultKind(expected=${expectedKind}, found=${kind})`);
  }
  const start = checkRange(memBytes, 'result payload', ptr, BigInt(size), 1n);
  return Buffer.from(memBytes.subarray(start, start + size));
}

// ---- Bincode 1.3 fixint helpers ---------------------------------------------
function u32le(v) { const b = Buffer.alloc(4); b.writeUInt32LE(v >>> 0, 0); return b; }
function u64le(v) { const b = Buffer.alloc(8); b.writeBigUInt64LE(BigInt(v), 0); return b; }
function bcBytes(buf) { return Buffer.concat([u64le(buf.length), buf]); }
function bcRelatedEmpty() { return u64le(0); }
function bcUpdateVec(items) {
  const parts = [u64le(items.length)];
  for (const it of items) {
    if (it.kind === 'State') parts.push(u32le(0), bcBytes(it.data));
    else if (it.kind === 'Delta') parts.push(u32le(1), bcBytes(it.data));
    else if (it.kind === 'StateAndDelta') parts.push(u32le(2), bcBytes(it.state), bcBytes(it.delta));
    else throw new Error('unknown UpdateData kind ' + it.kind);
  }
  return Buffer.concat(parts);
}

function decodeResultErr(buf) {
  const code = buf.readUInt32LE(4);
  const names = { 0: 'Deser', 1: 'InvalidUpdate', 2: 'InvalidUpdateWithInfo', 3: 'InvalidState', 4: 'InvalidDelta', 5: 'Other' };
  return { ok: false, err: names[code] || `Unknown(${code})`, code };
}

function decodeValidateResult(buf) {
  const tag = buf.readUInt32LE(0);
  if (tag === 1) return decodeResultErr(buf);
  if (tag !== 0 || buf.length !== 8) throw new Error('bad ValidateResult bincode');
  const v = buf.readUInt32LE(4);
  return { ok: true, value: v === 0 ? 'Valid' : v === 1 ? 'Invalid' : `Unknown(${v})` };
}

function decodeUpdateModification(buf) {
  const tag = buf.readUInt32LE(0);
  if (tag === 1) return decodeResultErr(buf);
  if (tag !== 0) throw new Error('bad UpdateModification tag');
  const some = buf.readUInt8(4);
  if (some !== 1) throw new Error('expected Some(new_state)');
  const slen = Number(buf.readBigUInt64LE(5));
  const state = buf.subarray(13, 13 + slen);
  const relCount = Number(buf.readBigUInt64LE(13 + slen));
  if (13 + slen + 8 !== buf.length || relCount !== 0) throw new Error('unexpected UpdateModification trailing/related');
  return { ok: true, state: Buffer.from(state) };
}

function decodeBytesResult(buf) {
  const tag = buf.readUInt32LE(0);
  if (tag === 1) return decodeResultErr(buf);
  if (tag !== 0) throw new Error('bad BytesResult tag');
  const len = Number(buf.readBigUInt64LE(4));
  if (12 + len !== buf.length) throw new Error('bad BytesResult length');
  return { ok: true, bytes: Buffer.from(buf.subarray(12, 12 + len)) };
}

// ---- KV-LWW ("KVL1" / "KVS1") wire helpers ----------------------------------
function encodeState(entries) {
  const b = Buffer.alloc(8 + entries.length * 32);
  b.write('KVL1', 0, 'ascii');
  b.writeUInt32LE(entries.length, 4);
  entries.forEach((e, i) => {
    const o = 8 + i * 32;
    b.writeBigUInt64LE(BigInt(e.key), o);
    b.writeBigUInt64LE(BigInt(e.ts), o + 8);
    b.writeBigUInt64LE(BigInt(e.val0), o + 16);
    b.writeBigUInt64LE(BigInt(e.val1), o + 24);
  });
  return b;
}

function decodeState(b) {
  if (b.length < 8 || b.subarray(0, 4).toString('ascii') !== 'KVL1') throw new Error('bad KVL1 magic');
  const cnt = b.readUInt32LE(4);
  if (b.length !== 8 + cnt * 32) throw new Error('bad KVL1 len');
  const out = [];
  for (let i = 0; i < cnt; i++) {
    const o = 8 + i * 32;
    out.push({
      key: b.readBigUInt64LE(o),
      ts: b.readBigUInt64LE(o + 8),
      val0: b.readBigUInt64LE(o + 16),
      val1: b.readBigUInt64LE(o + 24),
    });
  }
  return out;
}

// ---- Host call wrapper (exact Freenet 1.0 one-shot BufferBuilder flow) ------
function instantiate(wasmBytes) {
  const mod = new WebAssembly.Module(wasmBytes);
  const inst = new WebAssembly.Instance(mod, {});
  const ex = inst.exports;
  function mem() { return new Uint8Array(ex.memory.buffer); }
  function writeBuf(data) {
    const bptr = ex.__frnt__initiate_buffer(data.length);
    const m = mem();
    const cb = checkBufferBuilder(m, bptr);
    m.set(data, cb.start);
    new DataView(m.buffer, m.byteOffset, m.byteLength).setUint32(cb.lastWrite, data.length, true);
    checkBufferBuilder(m, bptr);
    return bptr;
  }
  return {
    ex,
    mem,
    writeBuf,
    validateState(params, state, related = bcRelatedEmpty()) {
      const p = writeBuf(params), s = writeBuf(state), r = writeBuf(related);
      const desc = ex.validate_state(p, s, r);
      return decodeValidateResult(contractResultPayload(mem(), desc, KIND.ValidateState));
    },
    updateState(params, state, updates) {
      const p = writeBuf(params), s = writeBuf(state), u = writeBuf(updates);
      const desc = ex.update_state(p, s, u);
      return decodeUpdateModification(contractResultPayload(mem(), desc, KIND.UpdateState));
    },
    summarizeState(params, state) {
      const p = writeBuf(params), s = writeBuf(state);
      const desc = ex.summarize_state(p, s);
      return decodeBytesResult(contractResultPayload(mem(), desc, KIND.SummarizeState));
    },
    getStateDelta(params, state, summary) {
      const p = writeBuf(params), s = writeBuf(state), sm = writeBuf(summary);
      const desc = ex.get_state_delta(p, s, sm);
      return decodeBytesResult(contractResultPayload(mem(), desc, KIND.StateDelta));
    },
  };
}

function assert(cond, msg) { if (!cond) throw new Error('ASSERT FAIL: ' + msg); }

function runSuite(wasmPath, gcounterPath) {
  const wasmBytes = fs.readFileSync(wasmPath);
  assert(WebAssembly.validate(wasmBytes), 'WebAssembly.validate failed');
  const mod = new WebAssembly.Module(wasmBytes);
  const imports = WebAssembly.Module.imports(mod);
  assert(imports.length === 0, `expected 0 imports, got ${imports.length}`);

  const exportsMap = new Map(WebAssembly.Module.exports(mod).map(e => [e.name, e.kind]));
  for (const [name, kind] of [
    ['__frnt__initiate_buffer', 'function'],
    ['__frnt__update_validates', 'function'],
    ['validate_state', 'function'],
    ['update_state', 'function'],
    ['summarize_state', 'function'],
    ['get_state_delta', 'function'],
    ['memory', 'memory'],
  ]) {
    assert(exportsMap.get(name) === kind, `missing or wrong export ${name}:${kind}`);
  }

  const sha256 = crypto.createHash('sha256').update(wasmBytes).digest('hex');
  const blake3 = blake3Hex(wasmBytes);

  const emptyParams = Buffer.alloc(0);
  const h = instantiate(wasmBytes);
  assert(h.ex.__frnt__update_validates() === 1, '__frnt__update_validates must return 1');
  assert(h.mem().length === 262144, `expected 262144B linear memory, got ${h.mem().length}`);

  // 1. BufferBuilder & negative allocator controls
  const zeroPtr = h.ex.__frnt__initiate_buffer(0);
  checkBufferBuilder(h.mem(), zeroPtr);
  for (const badSz of [-1, 100000]) {
    let trapped = false;
    try { h.ex.__frnt__initiate_buffer(badSz); } catch (e) { trapped = e instanceof WebAssembly.RuntimeError; }
    assert(trapped, `__frnt__initiate_buffer(${badSz}) must trap`);
  }

  // 2. validate_state positive & negative controls
  const sEmpty = encodeState([]);
  const sA = encodeState([
    { key: 0x0001000000000001n, ts: 10n, val0: 100n, val1: 1n },
    { key: 0x0001000000000002n, ts: 20n, val0: 200n, val1: 2n },
    { key: 0x0002000000000001n, ts: 15n, val0: 300n, val1: 3n },
  ]);
  const sB = encodeState([
    { key: 0x0001000000000002n, ts: 20n, val0: 250n, val1: 9n }, // EQUAL TS tie-break: 250 > 200
    { key: 0x0002000000000001n, ts: 12n, val0: 999n, val1: 9n }, // OLDER TS: loses to 15
    { key: 0x0003000000000001n, ts: 30n, val0: 400n, val1: 4n }, // NetPI 5 node entry
  ]);
  const sC = encodeState([
    { key: 0x0001000000000001n, ts: 25n, val0: 150n, val1: 5n },
    { key: 0x0003000000000001n, ts: 30n, val0: 400n, val1: 7n }, // EQUAL TS + EQUAL val0 tie-break: val1 7 > 4
    { key: 0x0004000000000001n, ts: 5n,  val0: 500n, val1: 8n },
  ]);

  assert(h.validateState(emptyParams, sEmpty).value === 'Valid', 'empty KVL1 valid');
  assert(h.validateState(emptyParams, sA).value === 'Valid', 'sA valid');

  // Malformed states -> Invalid
  const sBadMagic = Buffer.from(sA); sBadMagic[0] = 0x58;
  assert(h.validateState(emptyParams, sBadMagic).value === 'Invalid', 'bad magic must be Invalid');
  assert(h.validateState(emptyParams, sA.subarray(0, sA.length - 1)).value === 'Invalid', 'truncated must be Invalid');
  assert(h.validateState(emptyParams, Buffer.concat([sA, Buffer.from([0])])).value === 'Invalid', 'trailing byte must be Invalid');
  const sUnsorted = encodeState([
    { key: 20n, ts: 1n, val0: 1n, val1: 0n },
    { key: 10n, ts: 1n, val0: 1n, val1: 0n },
  ]);
  assert(h.validateState(emptyParams, sUnsorted).value === 'Invalid', 'unsorted keys must be Invalid');
  const sDup = encodeState([
    { key: 10n, ts: 1n, val0: 1n, val1: 0n },
    { key: 10n, ts: 2n, val0: 2n, val1: 0n },
  ]);
  assert(h.validateState(emptyParams, sDup).value === 'Invalid', 'duplicate keys must be Invalid');
  const sTooMany = Buffer.alloc(8 + 65 * 32); sTooMany.write('KVL1', 0, 'ascii'); sTooMany.writeUInt32LE(65, 4);
  assert(h.validateState(emptyParams, sTooMany).value === 'Invalid', 'count > 64 must be Invalid');
  assert(h.validateState(emptyParams, sA, Buffer.from([1, 2, 3])).err === 'InvalidState', 'corrupt related bincode');
  // Misaligned/OOB builder pointer -> Err(InvalidState)
  const badDesc = h.ex.validate_state(0n, 0n, 0n);
  assert(decodeValidateResult(contractResultPayload(h.mem(), badDesc, KIND.ValidateState)).err === 'InvalidState', 'null builder rejected');

  // 3. Commutative-Monoid Algebraic Laws via fresh instances
  function merge(x, y, kind = 'State') {
    const inst = instantiate(wasmBytes);
    const res = inst.updateState(emptyParams, x, bcUpdateVec([{ kind, data: y }]));
    assert(res.ok, `merge failed: ${JSON.stringify(res)}`);
    return res.state;
  }

  // Idempotence: A U A == A
  assert(merge(sA, sA).equals(sA), 'Idempotence failed: merge(A, A) != A');
  assert(merge(sB, sB).equals(sB), 'Idempotence failed: merge(B, B) != B');
  assert(merge(sEmpty, sEmpty).equals(sEmpty), 'Idempotence failed on empty');

  // Commutativity: A U B == B U A (exercises equal-TS tie-breaking!)
  const ab = merge(sA, sB);
  const ba = merge(sB, sA);
  assert(ab.equals(ba), 'Commutativity failed: merge(A, B) != merge(B, A)');
  const abDec = decodeState(ab);
  assert(abDec.length === 4, 'expected 4 keys in A U B');
  assert(abDec[1].val0 === 250n, 'tie-break winner on key 2 must be val0=250');
  assert(abDec[2].ts === 15n && abDec[2].val0 === 300n, 'higher ts=15 must beat ts=12');

  // Associativity: (A U B) U C == A U (B U C) (exercises equal-TS + equal-val0 tie-break on val1!)
  const ab_c = merge(ab, sC);
  const bc = merge(sB, sC);
  const a_bc = merge(sA, bc);
  assert(ab_c.equals(a_bc), 'Associativity failed: (A U B) U C != A U (B U C)');

  // 4. Minimal Delta Convergence (3-node Kestrel fleet mesh: Spark=sA, MacBook=sB, NetPI5=sC)
  const instD = instantiate(wasmBytes);
  const sumA = instD.summarizeState(emptyParams, sA);
  assert(sumA.ok && sumA.bytes.subarray(0, 4).toString('ascii') === 'KVS1', 'summarize sA');
  assert(sumA.bytes.length < sA.length, 'summary must be smaller than state');

  // Identical state -> 0-entry minimal delta (8 bytes)
  const dZero = instD.getStateDelta(emptyParams, sA, sumA.bytes);
  assert(dZero.ok && dZero.bytes.length === 8 && decodeState(dZero.bytes).length === 0, 'identical state must yield 0-entry delta');

  // Delta from B to A: should contain ONLY key 0x1..2 (equal ts, diff fp!) and key 0x3..1 (new), NOT key 0x2..1 (older ts 12 < 15)
  const dBforA = instD.getStateDelta(emptyParams, sB, sumA.bytes);
  assert(dBforA.ok, 'getStateDelta B->A');
  const dBforADec = decodeState(dBforA.bytes);
  assert(dBforADec.length === 2, `minimal delta B->A should have 2 entries (skipped stale key), got ${dBforADec.length}`);
  const aAfterDelta = merge(sA, dBforA.bytes, 'Delta');
  assert(aAfterDelta.equals(ab), 'applying minimal delta B->A must equal full merge(A, B)');

  // Full 3-node convergence via summary/delta exchange
  const sumAB = instD.summarizeState(emptyParams, aAfterDelta).bytes;
  const sumC = instD.summarizeState(emptyParams, sC).bytes;
  const dCforAB = instD.getStateDelta(emptyParams, sC, sumAB).bytes;
  const dABforC = instD.getStateDelta(emptyParams, aAfterDelta, sumC).bytes;
  const nodeAB_final = merge(aAfterDelta, dCforAB, 'Delta');
  const nodeC_final = merge(sC, dABforC, 'Delta');
  assert(nodeAB_final.equals(ab_c), 'nodeAB converged to global join');
  assert(nodeC_final.equals(ab_c), 'nodeC converged to global join');

  // 5. UpdateData::StateAndDelta + malformed update rejections
  const instU = instantiate(wasmBytes);
  const sad = instU.updateState(emptyParams, sA, bcUpdateVec([{ kind: 'StateAndDelta', state: sB, delta: sC }]));
  assert(sad.ok && sad.state.equals(ab_c), 'StateAndDelta matches A U B U C');
  assert(instU.updateState(emptyParams, sA, bcUpdateVec([{ kind: 'Delta', data: sUnsorted }])).err === 'InvalidDelta', 'malformed delta rejected');
  assert(instU.updateState(emptyParams, sA, bcUpdateVec([{ kind: 'State', data: sBadMagic }])).err === 'InvalidState', 'malformed state update rejected');
  assert(instU.updateState(emptyParams, sA, Buffer.concat([bcUpdateVec([]), Buffer.from([99])])).err === 'InvalidUpdate', 'trailing garbage rejected');

  // Capacity overflow (> 64 distinct keys across two valid 40-key states) -> Err(InvalidUpdate)
  const s40a = encodeState(Array.from({ length: 40 }, (_, i) => ({ key: BigInt(i + 1), ts: 1n, val0: 1n, val1: 0n })));
  const s40b = encodeState(Array.from({ length: 40 }, (_, i) => ({ key: BigInt(i + 100), ts: 1n, val0: 1n, val1: 0n })));
  const ovf = instantiate(wasmBytes).updateState(emptyParams, s40a, bcUpdateVec([{ kind: 'State', data: s40b }]));
  assert(!ovf.ok && ovf.err === 'InvalidUpdate', 'merging >64 distinct keys must return Err(InvalidUpdate)');

  // 6. Optional G-Counter 3-language parity contract verification
  let gcInfo = '';
  if (gcounterPath) {
    const gcBytes = fs.readFileSync(gcounterPath);
    assert(WebAssembly.validate(gcBytes), 'gcounter WebAssembly.validate');
    const gcMod = new WebAssembly.Module(gcBytes);
    assert(WebAssembly.Module.imports(gcMod).length === 0, 'gcounter zero imports');
    const gcInst = new WebAssembly.Instance(gcMod, {}).exports;
    assert(gcInst.gcounter_merge_slot(0n, 5n) === 5n, 'gc slot 0 -> 5');
    assert(gcInst.gcounter_merge_slot(0n, 3n) === 5n, 'gc idempotent/monotonic max');
    assert(gcInst.gcounter_merge_slot(7n, 11n) === 11n, 'gc slot 7 -> 11');
    assert(gcInst.gcounter_total_count() === 16n, 'gc total 16');
    assert(gcInst.gcounter_delta_needed(0n, 5n) === 0n, 'gc delta 0 when caught up');
    assert(gcInst.gcounter_delta_needed(7n, 4n) === 11n, 'gc delta 11 when behind');
    let gcTrapped = false;
    try { gcInst.gcounter_merge_slot(8n, 1n); } catch (e) { gcTrapped = e instanceof WebAssembly.RuntimeError; }
    assert(gcTrapped, 'gc OOB slot 8 must trap');
    const gcSha = crypto.createHash('sha256').update(gcBytes).digest('hex');
    gcInfo = ` gcounter_bytes=${gcBytes.length} gcounter_sha256=${gcSha}`;
  }

  console.log(`FREENET_HARNESS PASS wasm_bytes=${wasmBytes.length} imports=0 pages=4 sha256=${sha256} blake3_codehash=${blake3}${gcInfo}`);
}

const args = process.argv.slice(2);
if (args.length < 1) {
  console.error('usage: freenet_harness.js CONTRACT.wasm [GCOUNTER.wasm]');
  process.exit(2);
}
try {
  runSuite(args[0], args[1]);
} catch (e) {
  console.error('FREENET_HARNESS FAIL:', e.message);
  process.exit(1);
}

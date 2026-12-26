// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
//
// Read-only Freenet 1.0 WASM Contract host oracle.
// NEVER generates IR, WASM, or native code. Instantiates a compiled .wasm contract
// and enforces the exact Freenet 1.0 runtime invariants from freenet/freenet-core:
//   - crates/core/src/wasm_runtime/guest_mem.rs  (check_buffer_builder, contract_result_payload)
//   - crates/core/src/wasm_runtime/contract.rs   (decode_*_payload, bincode 1.3 fixint)
//   - crates/core/src/wasm_runtime/runtime.rs    (non-streaming buffer protocol)
//   - freenet-stdlib 0.12.4                      (ValidateResult, ContractError, UpdateData,
//                                                 UpdateModification, StateSummary, StateDelta, CodeHash)
//
// Usage: node examples/freenet/freenet_oracle.js <contract.wasm>
'use strict';

const fs = require('node:fs');
const crypto = require('node:crypto');
const assert = require('node:assert/strict');

const KIND_VALIDATE = 0;
const KIND_UPDATE = 2;
const KIND_SUMMARIZE = 3;
const KIND_DELTA = 4;

const BUILDER_SIZE = 32n;
const BUILDER_ALIGN = 8n;
const COUNTER_SIZE = 4n;
const COUNTER_ALIGN = 4n;
const RESULT_DESCRIPTOR_SIZE = 16n;

// ---- Self-tested BLAKE3 (32-byte Freenet CodeHash) + Bitcoin Base58 ----

const B3_IV = new Uint32Array([
  0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
  0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
]);
const B3_MSG_PERM = [2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8];
const B3_CHUNK_START = 1;
const B3_CHUNK_END = 2;
const B3_PARENT = 4;
const B3_ROOT = 8;

function rotr32(x, n) {
  return ((x >>> n) | (x << (32 - n))) >>> 0;
}

function b3G(s, a, b, c, d, mx, my) {
  s[a] = (s[a] + s[b] + mx) >>> 0;
  s[d] = rotr32(s[d] ^ s[a], 16);
  s[c] = (s[c] + s[d]) >>> 0;
  s[b] = rotr32(s[b] ^ s[c], 12);
  s[a] = (s[a] + s[b] + my) >>> 0;
  s[d] = rotr32(s[d] ^ s[a], 8);
  s[c] = (s[c] + s[d]) >>> 0;
  s[b] = rotr32(s[b] ^ s[c], 7);
}

function b3Compress(cv, blockWords, counter, blockLen, flags) {
  const s = new Uint32Array(16);
  for (let i = 0; i < 8; i++) s[i] = cv[i];
  for (let i = 0; i < 4; i++) s[8 + i] = B3_IV[i];
  s[12] = Number(counter & 0xffffffffn) >>> 0;
  s[13] = Number((counter >> 32n) & 0xffffffffn) >>> 0;
  s[14] = blockLen >>> 0;
  s[15] = flags >>> 0;

  let m = new Uint32Array(blockWords);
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

function b3WordsFromBytes(bytes, offset, len) {
  const w = new Uint32Array(16);
  for (let i = 0; i < len; i++) {
    w[i >> 2] = (w[i >> 2] | (bytes[offset + i] << ((i & 3) * 8))) >>> 0;
  }
  return w;
}

function blake3(input) {
  const bytes = input instanceof Uint8Array ? input : Uint8Array.from(input);
  const cvStack = [];
  let chunkCounter = 0n;
  let pos = 0;

  const pushChunkOutput = (out, isLast) => {
    if (isLast && cvStack.length === 0) {
      return out;
    }
    let cv = out.cv();
    if (!isLast) {
      let totalChunks = chunkCounter + 1n;
      while ((totalChunks & 1n) === 0n) {
        const left = cvStack.pop();
        const pw = new Uint32Array(16);
        pw.set(left, 0);
        pw.set(cv, 8);
        cv = b3Compress(B3_IV, pw, 0n, 64, B3_PARENT).subarray(0, 8);
        totalChunks >>= 1n;
      }
      cvStack.push(cv);
      return null;
    }
    while (cvStack.length > 1) {
      const left = cvStack.pop();
      const pw = new Uint32Array(16);
      pw.set(left, 0);
      pw.set(cv, 8);
      cv = b3Compress(B3_IV, pw, 0n, 64, B3_PARENT).subarray(0, 8);
    }
    const left = cvStack.pop();
    const pw = new Uint32Array(16);
    pw.set(left, 0);
    pw.set(cv, 8);
    return {
      rootBytes() {
        const words = b3Compress(B3_IV, pw, 0n, 64, B3_PARENT | B3_ROOT);
        const res = Buffer.alloc(32);
        for (let i = 0; i < 8; i++) res.writeUInt32LE(words[i], i * 4);
        return res;
      },
    };
  };

  while (true) {
    const chunkLen = Math.min(1024, bytes.length - pos);
    const isLast = pos + chunkLen === bytes.length;
    let cv = new Uint32Array(B3_IV);
    let cpos = 0;
    let blocks = 0;
    let lastWords = new Uint32Array(16);
    let lastLen = 0;
    let lastFlags = 0;

    if (chunkLen === 0) {
      lastFlags = B3_CHUNK_START | B3_CHUNK_END;
    } else {
      while (cpos < chunkLen) {
        const blen = Math.min(64, chunkLen - cpos);
        const words = b3WordsFromBytes(bytes, pos + cpos, blen);
        const startFlag = blocks === 0 ? B3_CHUNK_START : 0;
        const endFlag = cpos + blen === chunkLen ? B3_CHUNK_END : 0;
        if (endFlag) {
          lastWords = words;
          lastLen = blen;
          lastFlags = startFlag | endFlag;
        } else {
          cv = b3Compress(cv, words, chunkCounter, blen, startFlag).subarray(0, 8);
        }
        cpos += blen;
        blocks++;
      }
    }

    const out = {
      cv: () => b3Compress(cv, lastWords, chunkCounter, lastLen, lastFlags).subarray(0, 8),
      rootBytes: () => {
        const words = b3Compress(cv, lastWords, chunkCounter, lastLen, lastFlags | B3_ROOT);
        const res = Buffer.alloc(32);
        for (let i = 0; i < 8; i++) res.writeUInt32LE(words[i], i * 4);
        return res;
      },
    };

    const fin = pushChunkOutput(out, isLast);
    if (isLast) return fin.rootBytes();
    pos += chunkLen;
    chunkCounter += 1n;
  }
}

function selfTestBlake3() {
  const vec = (n) => {
    const b = Buffer.alloc(n);
    for (let i = 0; i < n; i++) b[i] = i % 251;
    return b;
  };
  assert.equal(blake3(vec(0)).toString('hex'), 'af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262');
  assert.equal(blake3(vec(3)).toString('hex'), 'e1be4d7a8ab5560aa4199eea339849ba8e293d55ca0a81006726d184519e647f');
  assert.equal(blake3(vec(1025)).toString('hex'), 'd00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444');
  assert.equal(blake3(vec(3073)).toString('hex'), '7124b49501012f81cc7f11ca069ec9226cecb8a2c850cfe644e327d22d3e1cd3');
}

function base58Encode(buf) {
  const ALPH = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
  let x = 0n;
  for (const byte of buf) x = (x << 8n) | BigInt(byte);
  let out = '';
  while (x > 0n) {
    out = ALPH[Number(x % 58n)] + out;
    x /= 58n;
  }
  for (const byte of buf) {
    if (byte === 0) out = '1' + out;
    else break;
  }
  return out;
}

// ---- Exact port of freenet-core guest_mem.rs ----

function checkRange(memSize, what, offset, len, align) {
  if (offset < 0n) {
    throw new Error(`GuestMemoryError::OutOfBounds(${what} offset=${offset} < 0)`);
  }
  const end = offset + len;
  if (end > memSize) {
    throw new Error(`GuestMemoryError::OutOfBounds(${what} [${offset}, ${end}) > mem=${memSize})`);
  }
  if (offset % align !== 0n) {
    throw new Error(`GuestMemoryError::Misaligned(${what} offset=${offset} align=${align})`);
  }
  return offset;
}

function overlaps(a, b) {
  return a[0] < a[1] && b[0] < b[1] && a[0] < b[1] && b[0] < a[1];
}

function checkBufferBuilder(memBuf, builderOffset) {
  const memSize = BigInt(memBuf.byteLength);
  const b = checkRange(memSize, 'buffer builder', builderOffset, BUILDER_SIZE, BUILDER_ALIGN);
  const dv = new DataView(memBuf);
  const bi = Number(b);
  const startField = dv.getBigInt64(bi + 0, true);
  const capacity = dv.getUint32(bi + 8, true);
  const readField = dv.getBigInt64(bi + 16, true);
  const writeField = dv.getBigInt64(bi + 24, true);

  const start = checkRange(memSize, 'buffer data', startField, BigInt(capacity), 1n);
  const lastRead = checkRange(memSize, 'buffer read position', readField, COUNTER_SIZE, COUNTER_ALIGN);
  const lastWrite = checkRange(memSize, 'buffer write position', writeField, COUNTER_SIZE, COUNTER_ALIGN);

  const regions = [
    ['builder', [b, b + BUILDER_SIZE]],
    ['read position', [lastRead, lastRead + COUNTER_SIZE]],
    ['write position', [lastWrite, lastWrite + COUNTER_SIZE]],
    ['data', [start, start + BigInt(capacity)]],
  ];
  for (let i = 0; i < regions.length; i++) {
    for (let j = i + 1; j < regions.length; j++) {
      if (overlaps(regions[i][1], regions[j][1])) {
        throw new Error(`GuestMemoryError::Overlap(${regions[i][0]} overlaps ${regions[j][0]})`);
      }
    }
  }

  const readVal = dv.getUint32(Number(lastRead), true);
  const writeVal = dv.getUint32(Number(lastWrite), true);
  if (readVal > capacity) {
    throw new Error(`GuestMemoryError::PositionPastCapacity(read=${readVal} > cap=${capacity})`);
  }
  if (writeVal > capacity) {
    throw new Error(`GuestMemoryError::PositionPastCapacity(write=${writeVal} > cap=${capacity})`);
  }

  return { builder: b, start, capacity, lastRead, lastWrite, readVal, writeVal };
}

function contractResultPayload(memBuf, descOffset, expectedKind) {
  const memSize = BigInt(memBuf.byteLength);
  const at = checkRange(memSize, 'result descriptor', descOffset, RESULT_DESCRIPTOR_SIZE, 8n);
  const dv = new DataView(memBuf);
  const ai = Number(at);
  const ptr = dv.getBigInt64(ai + 0, true);
  const kind = dv.getInt32(ai + 8, true);
  const size = dv.getUint32(ai + 12, true);
  if (kind !== expectedKind) {
    throw new Error(`GuestMemoryError::WrongResultKind(expected=${expectedKind}, found=${kind})`);
  }
  const start = checkRange(memSize, 'result payload', ptr, BigInt(size), 1n);
  if (overlaps([at, at + RESULT_DESCRIPTOR_SIZE], [start, start + BigInt(size)])) {
    throw new Error('GuestMemoryError::Overlap(result descriptor overlaps result payload)');
  }
  return Buffer.from(new Uint8Array(memBuf, Number(start), size));
}

// ---- Exact Bincode 1.3 Fixint Codec (freenet-stdlib 0.12.4) ----

function u32le(v) {
  const b = Buffer.alloc(4);
  b.writeUInt32LE(v >>> 0, 0);
  return b;
}

function u64le(v) {
  const b = Buffer.alloc(8);
  b.writeBigUInt64LE(BigInt(v), 0);
  return b;
}

function encodeBincodeBytes(buf) {
  return Buffer.concat([u64le(buf.length), buf]);
}

function encodeRelatedContractsEmpty() {
  // HashMap<ContractInstanceId, Option<State>> with 0 entries = u64(0) LE
  return u64le(0n);
}

function encodeUpdateDataVec(items) {
  const parts = [u64le(items.length)];
  for (const item of items) {
    if (item.kind === 'State') {
      parts.push(u32le(0), encodeBincodeBytes(item.bytes));
    } else if (item.kind === 'Delta') {
      parts.push(u32le(1), encodeBincodeBytes(item.bytes));
    } else if (item.kind === 'StateAndDelta') {
      parts.push(u32le(2), encodeBincodeBytes(item.state), encodeBincodeBytes(item.delta));
    } else if (item.kind === 'Raw') {
      parts.push(item.bytes);
    } else {
      throw new Error(`unknown UpdateData test item kind: ${item.kind}`);
    }
  }
  return Buffer.concat(parts);
}

class BincodeReader {
  constructor(buf) {
    this.buf = buf;
    this.pos = 0;
  }
  need(n) {
    if (this.pos + n > this.buf.length) {
      throw new Error(`bincode EOF: need ${n} at ${this.pos}/${this.buf.length}`);
    }
  }
  u8() {
    this.need(1);
    return this.buf[this.pos++];
  }
  u32() {
    this.need(4);
    const v = this.buf.readUInt32LE(this.pos);
    this.pos += 4;
    return v;
  }
  u64() {
    this.need(8);
    const v = this.buf.readBigUInt64LE(this.pos);
    this.pos += 8;
    return v;
  }
  bytes() {
    const len = this.u64();
    assert(len <= BigInt(this.buf.length - this.pos), `bincode bytes length ${len} exceeds buffer`);
    const n = Number(len);
    const out = Buffer.from(this.buf.subarray(this.pos, this.pos + n));
    this.pos += n;
    return out;
  }
  string() {
    return this.bytes().toString('utf8');
  }
  assertEof() {
    assert.equal(this.pos, this.buf.length, `bincode trailing bytes: pos=${this.pos} len=${this.buf.length}`);
  }
}

function decodeContractError(r) {
  const tag = r.u32();
  switch (tag) {
    case 0: return { variant: 'Deser', msg: r.string() };
    case 1: return { variant: 'InvalidUpdate' };
    case 2: return { variant: 'InvalidUpdateWithInfo', reason: r.string() };
    case 3: return { variant: 'InvalidState' };
    case 4: return { variant: 'InvalidDelta' };
    case 5: return { variant: 'Other', msg: r.string() };
    default: throw new Error(`unknown ContractError discriminant ${tag}`);
  }
}

function decodeResult(buf, okDecoder) {
  const r = new BincodeReader(buf);
  const resTag = r.u32();
  if (resTag === 0) {
    const val = okDecoder(r);
    r.assertEof();
    return { ok: true, value: val };
  }
  if (resTag === 1) {
    const err = decodeContractError(r);
    r.assertEof();
    return { ok: false, error: err };
  }
  throw new Error(`unknown Result discriminant ${resTag}`);
}

function decodeValidateResult(buf) {
  return decodeResult(buf, (r) => {
    const tag = r.u32();
    if (tag === 0) return { variant: 'Valid' };
    if (tag === 1) return { variant: 'Invalid' };
    if (tag === 2) {
      const n = Number(r.u64());
      const ids = [];
      for (let i = 0; i < n; i++) {
        r.need(32);
        ids.push(Buffer.from(r.buf.subarray(r.pos, r.pos + 32)));
        r.pos += 32;
      }
      return { variant: 'RequestRelated', ids };
    }
    throw new Error(`unknown ValidateResult discriminant ${tag}`);
  });
}

function decodeUpdateModification(buf) {
  return decodeResult(buf, (r) => {
    const opt = r.u8();
    let newState = null;
    if (opt === 1) {
      newState = r.bytes();
    } else if (opt !== 0) {
      throw new Error(`invalid Option discriminant ${opt}`);
    }
    const relLen = Number(r.u64());
    const related = [];
    for (let i = 0; i < relLen; i++) {
      r.need(32);
      const id = Buffer.from(r.buf.subarray(r.pos, r.pos + 32));
      r.pos += 32;
      const mode = r.u32();
      related.push({ id, mode });
    }
    return { newState, related };
  });
}

function decodeByteWrapper(buf) {
  return decodeResult(buf, (r) => r.bytes());
}

// ---- CRDT Blob Helpers (OMFC / OMFS / OMFD) ----

function encodeKvBlob(magic, entries) {
  const buf = Buffer.alloc(6 + entries.length * 16);
  buf.write(magic, 0, 4, 'ascii');
  buf.writeUInt16LE(entries.length, 4);
  for (let i = 0; i < entries.length; i++) {
    buf.writeBigUInt64LE(BigInt(entries[i][0]), 6 + i * 16);
    buf.writeBigUInt64LE(BigInt(entries[i][1]), 6 + i * 16 + 8);
  }
  return buf;
}

function decodeKvBlob(buf, expectedMagic) {
  assert(buf.length >= 6, `blob too short: ${buf.length}`);
  assert.equal(buf.subarray(0, 4).toString('ascii'), expectedMagic, 'blob magic mismatch');
  const cnt = buf.readUInt16LE(4);
  assert.equal(buf.length, 6 + cnt * 16, 'blob length mismatch');
  const out = [];
  for (let i = 0; i < cnt; i++) {
    const k = buf.readBigUInt64LE(6 + i * 16);
    const v = buf.readBigUInt64LE(6 + i * 16 + 8);
    if (i > 0) assert(k > out[i - 1][0], 'blob keys not strictly increasing');
    out.push([k, v]);
  }
  return out;
}

// ---- Freenet Host Runtime Simulation (fresh instance per call, matching runtime.rs) ----

class FreenetHost {
  constructor(wasmModule) {
    this.mod = wasmModule;
  }

  newInstance() {
    return new WebAssembly.Instance(this.mod, {});
  }

  writeBuf(inst, data) {
    const ex = inst.exports;
    const cap = data.length >>> 0;
    const bptr = ex.__frnt__initiate_buffer(cap);
    assert.equal(typeof bptr, 'bigint', '__frnt__initiate_buffer must return i64 (BigInt)');
    const checked = checkBufferBuilder(ex.memory.buffer, bptr);
    assert.equal(checked.capacity, cap, 'allocated buffer capacity mismatch');
    assert.equal(checked.readVal, 0, 'fresh buffer last_read must be 0');
    assert.equal(checked.writeVal, 0, 'fresh buffer last_write must be 0');
    const mem = new Uint8Array(ex.memory.buffer);
    mem.set(data, Number(checked.start));
    const dv = new DataView(ex.memory.buffer);
    dv.setUint32(Number(checked.lastWrite), data.length >>> 0, true);
    return bptr;
  }

  validateState(params, state, related = encodeRelatedContractsEmpty()) {
    const inst = this.newInstance();
    const pPtr = this.writeBuf(inst, params);
    const sPtr = this.writeBuf(inst, state);
    const rPtr = this.writeBuf(inst, related);
    const resPtr = inst.exports.validate_state(pPtr, sPtr, rPtr);
    const payload = contractResultPayload(inst.exports.memory.buffer, resPtr, KIND_VALIDATE);
    return decodeValidateResult(payload);
  }

  updateState(params, state, updateDataBytes) {
    const inst = this.newInstance();
    const pPtr = this.writeBuf(inst, params);
    const sPtr = this.writeBuf(inst, state);
    const uPtr = this.writeBuf(inst, updateDataBytes);
    const resPtr = inst.exports.update_state(pPtr, sPtr, uPtr);
    const payload = contractResultPayload(inst.exports.memory.buffer, resPtr, KIND_UPDATE);
    return decodeUpdateModification(payload);
  }

  summarizeState(params, state) {
    const inst = this.newInstance();
    const pPtr = this.writeBuf(inst, params);
    const sPtr = this.writeBuf(inst, state);
    const resPtr = inst.exports.summarize_state(pPtr, sPtr);
    const payload = contractResultPayload(inst.exports.memory.buffer, resPtr, KIND_SUMMARIZE);
    return decodeByteWrapper(payload);
  }

  getStateDelta(params, state, summary) {
    const inst = this.newInstance();
    const pPtr = this.writeBuf(inst, params);
    const sPtr = this.writeBuf(inst, state);
    const sumPtr = this.writeBuf(inst, summary);
    const resPtr = inst.exports.get_state_delta(pPtr, sPtr, sumPtr);
    const payload = contractResultPayload(inst.exports.memory.buffer, resPtr, KIND_DELTA);
    return decodeByteWrapper(payload);
  }
}

// ---- Main Verification Suite ----

function main() {
  const wasmPath = process.argv[2];
  if (!wasmPath) {
    console.error('usage: node freenet_oracle.js <contract.wasm>');
    process.exit(2);
  }

  selfTestBlake3();
  const wasmBytes = fs.readFileSync(wasmPath);
  const sha256 = crypto.createHash('sha256').update(wasmBytes).digest('hex');
  const b3Bytes = blake3(wasmBytes);
  const blake3Hex = b3Bytes.toString('hex');
  const codeHashB58 = base58Encode(b3Bytes);

  // 1. Validate WASM binary, zero imports, and exact Freenet 1.0 exports.
  assert(WebAssembly.validate(wasmBytes), 'WebAssembly.validate failed');
  const mod = new WebAssembly.Module(wasmBytes);
  const imports = WebAssembly.Module.imports(mod);
  assert.deepEqual(imports, [], `expected 0 imports (non-streaming Freenet ABI), got ${imports.length}`);

  const exportMap = new Map(WebAssembly.Module.exports(mod).map((e) => [e.name, e.kind]));
  const requiredExports = [
    ['memory', 'memory'],
    ['__frnt__initiate_buffer', 'function'],
    ['validate_state', 'function'],
    ['update_state', 'function'],
    ['summarize_state', 'function'],
    ['get_state_delta', 'function'],
    ['__frnt__update_validates', 'function'],
  ];
  for (const [name, kind] of requiredExports) {
    assert.equal(exportMap.get(name), kind, `missing or wrong-kind Freenet export: ${name} (${kind})`);
  }

  const host = new FreenetHost(mod);
  const emptyParams = Buffer.alloc(0);

  // 2. Verify __frnt__update_validates() -> 1, BufferBuilder invariants, and guest defensive traps.
  {
    const inst = host.newInstance();
    assert.equal(inst.exports.__frnt__update_validates(), 1, '__frnt__update_validates must return 1');

    // Multiple sequential allocations on one instance must be pairwise disjoint and valid.
    const allocatedRanges = [];
    for (const cap of [0, 1, 7, 16, 64, 513]) {
      const bptr = inst.exports.__frnt__initiate_buffer(cap);
      const chk = checkBufferBuilder(inst.exports.memory.buffer, bptr);
      assert.equal(chk.capacity, cap);
      const myRanges = [
        [chk.builder, chk.builder + BUILDER_SIZE],
        [chk.lastRead, chk.lastRead + COUNTER_SIZE],
        [chk.lastWrite, chk.lastWrite + COUNTER_SIZE],
        [chk.start, chk.start + BigInt(cap)],
      ];
      for (const prev of allocatedRanges) {
        for (const cur of myRanges) {
          assert(!overlaps(prev, cur), `sequential buffers overlapped: ${prev} vs ${cur}`);
        }
      }
      allocatedRanges.push(...myRanges);
    }

    // Oversized allocation must trap cleanly (never wrap or hand out OOB pointer).
    for (const huge of [300000, 0xffffffff]) {
      assert.throws(
        () => inst.exports.__frnt__initiate_buffer(huge),
        WebAssembly.RuntimeError,
        `expected trap on oversized buffer cap=${huge}`
      );
    }

    // Guest defensive bounds checks on forged host BufferBuilder pointers must trap cleanly.
    const okP = host.writeBuf(inst, emptyParams);
    const okS = host.writeBuf(inst, encodeKvBlob('OMFC', []));
    const okR = host.writeBuf(inst, encodeRelatedContractsEmpty());
    for (const badPtr of [-8n, 0n, 4164n, 262144n]) {
      assert.throws(
        () => inst.exports.validate_state(okP, badPtr, okR),
        WebAssembly.RuntimeError,
        `expected trap on forged host BufferBuilder ptr=${badPtr}`
      );
    }
    // Forged *last_write > capacity must trap cleanly.
    const forgedInst = host.newInstance();
    const fp = host.writeBuf(forgedInst, emptyParams);
    const fsPtr = host.writeBuf(forgedInst, encodeKvBlob('OMFC', []));
    const fr = host.writeBuf(forgedInst, encodeRelatedContractsEmpty());
    const fchk = checkBufferBuilder(forgedInst.exports.memory.buffer, fsPtr);
    new DataView(forgedInst.exports.memory.buffer).setUint32(Number(fchk.lastWrite), fchk.capacity + 1, true);
    assert.throws(
      () => forgedInst.exports.validate_state(fp, fsPtr, fr),
      WebAssembly.RuntimeError,
      'expected trap on forged *last_write > capacity'
    );
  }

  // 3. validate_state: valid & invalid states (including 64-bit unsigned boundary keys).
  const emptyState = encodeKvBlob('OMFC', []);
  const stateSingle = encodeKvBlob('OMFC', [[0n, 0n]]);
  const stateHighBits = encodeKvBlob('OMFC', [
    [0n, 1n],
    [1n, 2n],
    [(1n << 63n) - 1n, 3n],
    [1n << 63n, 4n],
    [(1n << 64n) - 1n, (1n << 64n) - 1n],
  ]);
  const stateFull64 = encodeKvBlob('OMFC', Array.from({ length: 64 }, (_, i) => [BigInt(i * 10), BigInt(i + 1)]));

  for (const [label, st] of [
    ['empty', emptyState],
    ['single', stateSingle],
    ['highbits', stateHighBits],
    ['full64', stateFull64],
  ]) {
    const res = host.validateState(emptyParams, st);
    assert(res.ok && res.value.variant === 'Valid', `validate_state(${label}) expected Valid, got ${JSON.stringify(res)}`);
  }

  const badTrunc = Buffer.from('OMFC\x00', 'latin1');
  const badMagic = encodeKvBlob('OMFS', [[1n, 2n]]);
  const badTrailing = Buffer.concat([emptyState, Buffer.from([0])]);
  const badCount65 = encodeKvBlob('OMFC', Array.from({ length: 65 }, (_, i) => [BigInt(i), 1n]));
  const badDupKey = encodeKvBlob('OMFC', [[5n, 1n], [5n, 2n]]);
  const badUnsorted = encodeKvBlob('OMFC', [[10n, 1n], [9n, 2n]]);
  const badHighBitOrder = encodeKvBlob('OMFC', [[1n << 63n, 1n], [1n, 2n]]);
  const badShortBody = Buffer.from('OMFC\x01\x00\x00\x00\x00\x00', 'latin1');

  for (const [label, st] of [
    ['zero-bytes', Buffer.alloc(0)],
    ['truncated-header', badTrunc],
    ['wrong-magic', badMagic],
    ['trailing-byte', badTrailing],
    ['count-65', badCount65],
    ['duplicate-key', badDupKey],
    ['unsorted-keys', badUnsorted],
    ['highbit-unsorted', badHighBitOrder],
    ['short-body', badShortBody],
  ]) {
    const res = host.validateState(emptyParams, st);
    assert(res.ok && res.value.variant === 'Invalid', `validate_state(${label}) expected Invalid, got ${JSON.stringify(res)}`);
  }

  // 4. update_state: State, Delta, StateAndDelta, empty delta, exact capacity boundary, and rejections.
  const sA = encodeKvBlob('OMFC', [[1n, 10n], [2n, 20n], [5n, 50n]]);
  const sB = encodeKvBlob('OMFC', [[2n, 25n], [3n, 30n], [5n, 10n]]);
  const sC = encodeKvBlob('OMFC', [[1n, 5n], [3n, 99n], [7n, (1n << 63n) + 5n]]);
  const d1 = encodeKvBlob('OMFD', [[2n, 40n], [9n, 1n]]);

  // State update
  {
    const r = host.updateState(emptyParams, sA, encodeUpdateDataVec([{ kind: 'State', bytes: sB }]));
    assert(r.ok && r.value.newState && r.value.related.length === 0);
    assert.deepEqual(decodeKvBlob(r.value.newState, 'OMFC'), [
      [1n, 10n], [2n, 25n], [3n, 30n], [5n, 50n],
    ]);
  }
  // Delta update + empty 0-byte delta no-op
  {
    const r = host.updateState(
      emptyParams,
      sA,
      encodeUpdateDataVec([{ kind: 'Delta', bytes: Buffer.alloc(0) }, { kind: 'Delta', bytes: d1 }])
    );
    assert(r.ok && r.value.newState);
    assert.deepEqual(decodeKvBlob(r.value.newState, 'OMFC'), [
      [1n, 10n], [2n, 40n], [5n, 50n], [9n, 1n],
    ]);
  }
  // StateAndDelta update
  {
    const r = host.updateState(
      emptyParams,
      sA,
      encodeUpdateDataVec([{ kind: 'StateAndDelta', state: sB, delta: d1 }])
    );
    assert(r.ok && r.value.newState);
    assert.deepEqual(decodeKvBlob(r.value.newState, 'OMFC'), [
      [1n, 10n], [2n, 40n], [3n, 30n], [5n, 50n], [9n, 1n],
    ]);
  }
  // Empty update list preserves state
  {
    const r = host.updateState(emptyParams, sA, encodeUpdateDataVec([]));
    assert(r.ok && r.value.newState.equals(sA));
  }
  // Exact 64-key capacity boundary: 32 + 32 = 64 MUST succeed; 32 + 33 = 65 MUST fail.
  {
    const cap32a = encodeKvBlob('OMFC', Array.from({ length: 32 }, (_, i) => [BigInt(i * 2), 1n]));
    const cap32b = encodeKvBlob('OMFC', Array.from({ length: 32 }, (_, i) => [BigInt(i * 2 + 1), 2n]));
    const cap33b = encodeKvBlob('OMFC', Array.from({ length: 33 }, (_, i) => [BigInt(i * 2 + 1), 2n]));
    const ok64 = host.updateState(emptyParams, cap32a, encodeUpdateDataVec([{ kind: 'State', bytes: cap32b }]));
    assert(ok64.ok && decodeKvBlob(ok64.value.newState, 'OMFC').length === 64, 'exact 64-entry merge must succeed');
    const ov65 = host.updateState(emptyParams, cap32a, encodeUpdateDataVec([{ kind: 'State', bytes: cap33b }]));
    assert(!ov65.ok && ov65.error.variant === 'InvalidUpdate', '65-entry merge must return Err(InvalidUpdate)');
  }
  // Unsigned 64-bit comparison (val with high bit set > small val)
  {
    const lo = encodeKvBlob('OMFC', [[7n, 42n]]);
    const hi = encodeKvBlob('OMFC', [[7n, (1n << 63n) + 5n]]);
    const r1 = host.updateState(emptyParams, lo, encodeUpdateDataVec([{ kind: 'State', bytes: hi }]));
    const r2 = host.updateState(emptyParams, hi, encodeUpdateDataVec([{ kind: 'State', bytes: lo }]));
    assert(r1.ok && r2.ok);
    assert(r1.value.newState.equals(hi), 'high-bit u64 must beat small u64');
    assert(r2.value.newState.equals(hi), 'high-bit u64 must be commutative');
  }

  // Malformed update rejections -> Err(ContractError::InvalidUpdate)
  const badUpdates = [
    ['short-vec-len', Buffer.from([1, 2, 3])],
    ['truncated-item', Buffer.concat([u64le(1n), u32le(0)])],
    ['trailing-garbage', Buffer.concat([encodeUpdateDataVec([]), Buffer.from([0xaa])])],
    ['unknown-tag-99', Buffer.concat([u64le(1n), u32le(99)])],
    ['state-wrong-magic', encodeUpdateDataVec([{ kind: 'State', bytes: d1 }])],
    ['delta-wrong-magic', encodeUpdateDataVec([{ kind: 'Delta', bytes: sB }])],
    ['unsorted-state', encodeUpdateDataVec([{ kind: 'State', bytes: badUnsorted }])],
    ['dup-key-delta', encodeUpdateDataVec([{ kind: 'Delta', bytes: encodeKvBlob('OMFD', [[3n, 1n], [3n, 2n]]) }])],
  ];
  for (const [label, upd] of badUpdates) {
    const r = host.updateState(emptyParams, sA, upd);
    assert(!r.ok && r.error.variant === 'InvalidUpdate',
      `update_state(${label}) expected Err(InvalidUpdate), got ${JSON.stringify(r)}`);
  }
  // Invalid base state -> Err(ContractError::InvalidState)
  {
    const r = host.updateState(emptyParams, badMagic, encodeUpdateDataVec([]));
    assert(!r.ok && r.error.variant === 'InvalidState', `expected InvalidState, got ${JSON.stringify(r)}`);
  }

  // 5. CRDT Algebraic Laws: Idempotence, Commutativity, Associativity.
  const merge = (x, y) => {
    const r = host.updateState(emptyParams, x, encodeUpdateDataVec([{ kind: 'State', bytes: y }]));
    assert(r.ok && r.value.newState, 'merge failed');
    return r.value.newState;
  };
  for (const x of [emptyState, sA, sB, sC, stateHighBits]) {
    assert(merge(x, x).equals(x), 'CRDT idempotence violated');
  }
  for (const [x, y] of [[sA, sB], [sA, sC], [sB, sC], [emptyState, sC], [sA, stateHighBits]]) {
    assert(merge(x, y).equals(merge(y, x)), 'CRDT commutativity violated');
  }
  const ab_c = merge(merge(sA, sB), sC);
  const a_bc = merge(sA, merge(sB, sC));
  assert(ab_c.equals(a_bc), 'CRDT associativity violated');
  assert.deepEqual(decodeKvBlob(ab_c, 'OMFC'), [
    [1n, 10n], [2n, 25n], [3n, 99n], [5n, 50n], [7n, (1n << 63n) + 5n],
  ]);

  // 6. summarize_state + get_state_delta two-peer convergence (all key positions + equal keys).
  const pA = encodeKvBlob('OMFC', [[1n, 10n], [2n, 20n], [4n, 40n], [5n, 50n], [9n, 90n]]);
  const pB = encodeKvBlob('OMFC', [[0n, 1n], [2n, 25n], [3n, 30n], [4n, 40n], [5n, 10n]]);
  const sumA = host.summarizeState(emptyParams, pA);
  const sumB = host.summarizeState(emptyParams, pB);
  assert(sumA.ok && sumB.ok);
  assert.deepEqual(decodeKvBlob(sumA.value, 'OMFS'), [[1n, 10n], [2n, 20n], [4n, 40n], [5n, 50n], [9n, 90n]]);
  assert.deepEqual(decodeKvBlob(sumB.value, 'OMFS'), [[0n, 1n], [2n, 25n], [3n, 30n], [4n, 40n], [5n, 10n]]);

  const deltaAtoB = host.getStateDelta(emptyParams, pA, sumB.value);
  const deltaBtoA = host.getStateDelta(emptyParams, pB, sumA.value);
  assert(deltaAtoB.ok && deltaBtoA.ok);
  // Key 4 has equal value 40 on both peers -> MUST NOT appear in either delta!
  assert.deepEqual(decodeKvBlob(deltaAtoB.value, 'OMFD'), [[1n, 10n], [5n, 50n], [9n, 90n]]);
  assert.deepEqual(decodeKvBlob(deltaBtoA.value, 'OMFD'), [[0n, 1n], [2n, 25n], [3n, 30n]]);

  const nextA = host.updateState(emptyParams, pA, encodeUpdateDataVec([{ kind: 'Delta', bytes: deltaBtoA.value }]));
  const nextB = host.updateState(emptyParams, pB, encodeUpdateDataVec([{ kind: 'Delta', bytes: deltaAtoB.value }]));
  assert(nextA.ok && nextB.ok);
  assert(nextA.value.newState.equals(nextB.value.newState), 'two-peer delta sync did not converge');
  assert.deepEqual(decodeKvBlob(nextA.value.newState, 'OMFC'), [
    [0n, 1n], [1n, 10n], [2n, 25n], [3n, 30n], [4n, 40n], [5n, 50n], [9n, 90n],
  ]);

  // Once converged, delta in BOTH directions MUST be literally 0 bytes (Freenet trait_def.rs).
  const sumNextA = host.summarizeState(emptyParams, nextA.value.newState);
  const sumNextB = host.summarizeState(emptyParams, nextB.value.newState);
  assert(sumNextA.ok && sumNextB.ok);
  const zeroAtoB = host.getStateDelta(emptyParams, nextA.value.newState, sumNextB.value);
  const zeroBtoA = host.getStateDelta(emptyParams, nextB.value.newState, sumNextA.value);
  assert(zeroAtoB.ok && zeroAtoB.value.length === 0, `converged delta A->B must be 0 bytes, got ${zeroAtoB.value.length}`);
  assert(zeroBtoA.ok && zeroBtoA.value.length === 0, `converged delta B->A must be 0 bytes, got ${zeroBtoA.value.length}`);

  // Cold peer (0-byte summary) receives full state as delta and converges from emptyState.
  const coldDelta = host.getStateDelta(emptyParams, sA, Buffer.alloc(0));
  assert(coldDelta.ok);
  assert.deepEqual(decodeKvBlob(coldDelta.value, 'OMFD'), [[1n, 10n], [2n, 20n], [5n, 50n]]);
  const coldSynced = host.updateState(emptyParams, emptyState, encodeUpdateDataVec([{ kind: 'Delta', bytes: coldDelta.value }]));
  assert(coldSynced.ok && coldSynced.value.newState.equals(sA), 'cold peer did not converge to sA');

  // Error handling in summarize_state and get_state_delta.
  {
    const r1 = host.summarizeState(emptyParams, badMagic);
    assert(!r1.ok && r1.error.variant === 'InvalidState');
    const r2 = host.getStateDelta(emptyParams, badMagic, sumA.value);
    assert(!r2.ok && r2.error.variant === 'InvalidState');
    const r3 = host.getStateDelta(emptyParams, sA, sB); // OMFC instead of OMFS
    assert(!r3.ok && r3.error.variant === 'InvalidDelta');
  }

  console.log(
    `PASS freenet_oracle wasm_bytes=${wasmBytes.length} blake3=${blake3Hex} code_hash_b58=${codeHashB58} sha256=${sha256} imports=0 exports=${requiredExports.length}/${exportMap.size}`
  );
}

main();

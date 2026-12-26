// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Read-only Node oracle. Inputs are the packaged WASM and optionally its OSC1IR.
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// The sibling CLI has no module exports. Reuse its guest_mem.rs checks, bincode
// codec and self-tested BLAKE3 without running the KV-specific CLI entry point.
// Only the fixed, repository-local JS file is loaded here.
function hostLibrary() {
  const filename = path.join(__dirname, 'freenet_oracle.js');
  const source = fs.readFileSync(filename, 'utf8').trimEnd();
  const entry = '\nmain();';
  assert(source.endsWith(entry), 'Freenet oracle entry point changed');
  const body = source.slice(0, -entry.length) + `
    return { FreenetHost, checkBufferBuilder, encodeUpdateDataVec, u32le, u64le,
             selfTestBlake3, blake3, base58Encode };`;
  return vm.compileFunction(body, ['require'], { filename })(require);
}
const { FreenetHost, checkBufferBuilder, encodeUpdateDataVec, u32le, u64le,
        selfTestBlake3, blake3, base58Encode } = hostLibrary();

// Read the staged compiler's v7 function records (omc.om ir_record/ir_wins).
// vregs and instruction tables reset at each function.
function checkIR(ir) {
  assert.equal(ir.subarray(0, 9).toString('hex'), '4f5343314952000700');
  let pos = 9;
  function take(n) {
    const at = pos;
    pos += n;
    assert(pos <= ir.length, 'truncated IR');
    return at;
  }
  const byte = () => ir.readUInt8(take(1));
  const word = () => ir.readUInt16LE(take(2));
  const dword = () => ir.readUInt32LE(take(4));
  assert.equal(word(), 1);
  const len = byte();
  const name = take(len);
  assert.equal(ir.toString('ascii', name, pos), 'heap');
  take(4); // type, class, owner
  assert.equal(dword(), 262144);
  assert.equal(dword(), 0);
  const count = word();
  assert(count > 0 && count <= 32);
  const widths = {1:10, 2:4, 3:7, 4:5, 5:7, 6:4, 12:1, 13:2, 14:6, 15:2, 30:6, 31:6, 32:4};
  let regs = 0, insns = 0;
  for (let f = 0; f < count; f++) {
    take(byte() + 2); // name, parameter count, return type
    const nr = word();
    regs = Math.max(regs, nr);
    take(nr);
    take(word() * 8);
    const ni = dword();
    insns = Math.max(insns, ni);
    for (let i = 0; i < ni; i++) {
      const op = byte();
      if (op === 11) {
        take(4);
        take(byte() * 2);
      } else {
        assert(Object.hasOwn(widths, op), 'unexpected IR opcode ' + op);
        take(widths[op]);
      }
    }
    assert.equal(dword(), 0);
  }
  assert.equal(pos, ir.length);
  assert(regs <= 480 && insns <= 4096);
  console.log(`PASS OSC1IR v7 functions=${count} max_vregs=${regs} max_insns=${insns}`);
}

function checkMemory(host) {
  const ex = host.newInstance().exports;
  assert.equal(ex.__frnt__update_validates(), 1);
  assert(ex.memory instanceof WebAssembly.Memory);
  const ranges = [[0n, 4160n]];
  function reserve(a, size) {
    if (!size) return;
    for (const [lo, hi] of ranges) {
      assert(a >= hi || a + size <= lo, 'Overlap across guest allocations');
    }
    ranges.push([a, a + size]);
  }
  for (const cap of [0, 0, 1, 7, 16, 64, 1024, 4096]) {
    const ptr = ex.__frnt__initiate_buffer(cap);
    const b = checkBufferBuilder(ex.memory.buffer, ptr);
    assert.equal(b.capacity, cap);
    assert.equal(b.readVal, 0);
    assert.equal(b.writeVal, 0);
    reserve(ptr, 32n);
    reserve(b.lastRead, 4n);
    reserve(b.lastWrite, 4n);
    reserve(b.start, BigInt(cap));
  }
  assert.throws(() => ex.__frnt__initiate_buffer(0xffffffff), WebAssembly.RuntimeError);
  assert.throws(() => ex.summarize_state(65n, 64n), WebAssembly.RuntimeError);
  const bad = ex.__frnt__initiate_buffer(1);
  const b = checkBufferBuilder(ex.memory.buffer, bad);
  new DataView(ex.memory.buffer).setUint32(Number(b.lastWrite), 2, true);
  assert.throws(() => ex.summarize_state(bad, bad), WebAssembly.RuntimeError);
}

const empty = Buffer.alloc(0);
const maxSeq = 0xffffffffffffffffn;
function atom(key, status = 1, seq = 0n, gain = 0) {
  const id = Buffer.alloc(32);
  id[31] = key;
  return { id, status, seq, gain };
}
function blob(magic, rows) {
  const head = Buffer.alloc(7);
  head.write(magic, 0, 'ascii');
  head[4] = 1;
  head.writeUInt16LE(rows.length, 5);
  const parts = [head];
  for (const { id, seq, status, gain } of rows) {
    const st = magic === 'OMZS' ? Buffer.from([status]) : u32le(status);
    parts.push(id, u64le(seq), st, u32le(gain));
  }
  return Buffer.concat(parts);
}
const state = rows => blob('OMZA', rows);
const summary = rows => blob('OMZS', rows);
const delta = rows => rows.length ? blob('OMZD', rows) : empty;
const asState = bytes => ({kind: 'State', bytes});
const asDelta = bytes => ({kind: 'Delta', bytes});
const both = (state, delta) => ({kind: 'StateAndDelta', state, delta});
function ok(r) {
  assert(r.ok, 'unexpected ' + r.error?.variant);
  return r.value;
}
function error(r, variant) {
  assert.deepEqual(r, {ok: false, error: {variant}}, 'expected ' + variant);
}
function suite(host) {
  const valid = (s, yes, label) => assert.deepEqual(host.validateState(empty, s),
    {ok: true, value: {variant: yes ? 'Valid' : 'Invalid'}}, label);
  const run = (s, raw) => host.updateState(empty, s, raw);
  const update = (s, ...items) => {
    const value = ok(run(s, encodeUpdateDataVec(items)));
    assert.deepEqual(value.related, []);
    assert(Buffer.isBuffer(value.newState));
    return value.newState;
  };
  const join = (x, y) => update(x, asState(y));
  const sum = s => ok(host.summarizeState(empty, s));
  const diff = (s, p) => ok(host.getStateDelta(empty, s, p));

  const a = atom(1), b = atom(2, 2), c = atom(3, 3, maxSeq, 0xffffffff);
  const high = atom(0);
  high.id[0] = 0x80;
  const good = state([a, b, c, high]);
  const none = state([]);
  const full = Array.from({length: 48}, (_, i) => atom(i, i % 3 + 1, BigInt(i), i));
  const tooMany = state([...full, atom(48)]);
  valid(none, true, 'empty state');
  valid(good, true, 'all statuses and unsigned maxima');
  valid(state(full), true, 'capacity inclusive');
  const wrongVersion = Buffer.from(good);
  wrongVersion[4] = 2;
  const wrongCount = Buffer.from(good);
  wrongCount.writeUInt16LE(260, 5);
  const bad = {
    'key-order': state([b, a]), duplicate: state([a, a]),
    'first-byte-order': state([high, c]), 'invalid-status': state([atom(1, 0)]),
    'large-status': state([atom(1, 4)]), 'status-high-bytes': state([atom(1, 257)]),
    wrongVersion, wrongCount, tooMany, empty, magic: blob('XMZA', [a]),
    truncated: good.subarray(0, -1), trailing: Buffer.concat([good, u32le(0)]),
    'wrong-kind': delta([a])
  };
  for (const [label, s] of Object.entries(bad)) {
    valid(s, false, label);
    error(run(s, u64le(0)), 'InvalidState');
    error(run(none, encodeUpdateDataVec([asState(s)])), 'InvalidUpdate');
    error(host.summarizeState(empty, s), 'InvalidState');
    error(host.getStateDelta(empty, s, empty), 'InvalidState');
  }
  for (const peer of [good, summary([b, a]), summary([a, a]), summary([atom(1, 4)]),
                      summary([a]).subarray(0, -1)]) {
    error(host.getStateDelta(empty, good, peer), 'InvalidDelta');
  }
  const vector = encodeUpdateDataVec([both(good, delta([c]))]);
  for (let n = 0; n < vector.length; n++) {
    error(run(none, vector.subarray(0, n)), 'InvalidUpdate');
  }
  for (const raw of [u64le(maxSeq), Buffer.concat([u64le(1), u32le(1), u64le(maxSeq)]),
                     Buffer.concat([vector, u32le(0)]), encodeUpdateDataVec([asDelta(good)]),
                     encodeUpdateDataVec([both(good, delta([b, a]))]),
                     encodeUpdateDataVec([asState(good), asDelta(delta([atom(1, 4)]))]),
                     Buffer.concat([u64le(1), u32le(3), u64le(0)])]) {
    error(run(none, raw), 'InvalidUpdate');
  }
  assert.deepEqual(update(good), good);
  assert.deepEqual(update(good, ...Array(300).fill(asDelta(empty))), good);
  console.log('PASS canonical states, bincode framing, refusals, guest_mem');

  // All permutations, with the largest sequence and gain on different rows.
  const claim = atom(7, 1, maxSeq, 1);
  const admit = atom(7, 2, 2n, 0xffffffff);
  const revoke = atom(7, 3, 1n, 2);
  const merged = state([atom(7, 3, maxSeq, 0xffffffff)]);
  const variants = [revoke, admit, claim];
  for (const x of variants) {
    for (const y of variants.filter(row => row !== x)) {
      const z = variants.find(row => row !== x && row !== y);
      const sx = state([x]), sy = state([y]), sz = state([z]);
      const actual = update(sx, asState(sy), asDelta(delta([z])));
      assert.equal(actual.readUInt32LE(47), 3, 'revocation-downgrade');
      assert.deepEqual(actual, merged, 'independent-coordinate-maxima');
      assert.deepEqual(update(sx, both(sy, delta([z]))), merged);
      assert.deepEqual(join(join(sx, sy), sz), merged);
      assert.deepEqual(join(sx, join(sy, sz)), merged);
      assert.deepEqual(join(merged, sx), merged, 'replayed older status');
    }
  }
  for (const x of [1, 2, 3]) {
    for (const y of [1, 2, 3]) {
      assert.deepEqual(join(state([atom(1, x)]), state([atom(1, y)])),
        state([atom(1, Math.max(x, y))]), 'status-max');
    }
  }
  const samples = [none, good, state([a, c]), state([b, claim]), state([admit, high]),
                   state([atom(1, 2, 1n << 63n), revoke]), merged];
  for (const x of samples) {
    assert.deepEqual(join(x, x), x, 'idempotence');
    for (const y of samples) {
      const xy = join(x, y);
      assert.deepEqual(xy, join(y, x), 'commutativity');
      for (const z of samples) {
        assert.deepEqual(join(xy, z), join(x, join(y, z)), 'associativity');
      }
    }
  }
  console.log('PASS revocation dominance, independent maxima, idempotence, commutativity, associativity');

  const all = state(full);
  assert.deepEqual(join(all, all), all);
  assert.deepEqual(join(state(full.filter((_, i) => i % 2)), state(full.filter((_, i) => !(i % 2)))), all);
  assert.deepEqual(update(none, ...full.slice().reverse().map(x => asState(state([x])))), all);
  const extra = atom(48);
  for (const item of [asState(state([extra])), asDelta(delta([extra])), both(all, delta([extra]))]) {
    error(run(all, encodeUpdateDataVec([item])), 'InvalidUpdate');
  }
  assert.deepEqual(sum(all), summary(full));
  assert.deepEqual(diff(all, empty), delta(full));
  assert.deepEqual(diff(all, sum(all)), empty, 'nonempty-converged-delta');
  assert.deepEqual(diff(none, empty), empty);
  const peer = state([atom(7, 2, 1n, 3)]);
  for (const row of [atom(7, 3, 1n, 3), atom(7, 2, maxSeq, 3), atom(7, 2, 1n, 4)]) {
    const newer = state([row]);
    assert.deepEqual(diff(newer, sum(peer)), delta([row]), 'coordinate-delta');
    assert.deepEqual(diff(peer, sum(newer)), empty, 'dominated row');
    assert.deepEqual(update(peer, asDelta(diff(newer, sum(peer)))), newer);
  }

  // Two peers exchange only rows that change the other side. Includes a
  // concurrent REVOKED vs higher-sequence CLAIM and a gain-only difference.
  const left = state([a, c, revoke, atom(8, 1, 0n, 42)]);
  const right = state([b, c, claim, atom(8), high]);
  const expected = state([a, b, c, atom(7, 3, maxSeq, 2), atom(8, 1, 0n, 42), high]);
  const lr = diff(left, sum(right)), rl = diff(right, sum(left));
  assert.deepEqual(lr, delta([a, revoke, atom(8, 1, 0n, 42)]), 'left minimal delta');
  assert.deepEqual(rl, delta([b, claim, high]), 'right minimal delta');
  const l2 = update(left, asDelta(rl)), r2 = update(right, asDelta(lr));
  assert.deepEqual(l2, expected);
  assert.deepEqual(r2, expected);
  assert.deepEqual(diff(l2, sum(r2)), empty);
  assert.deepEqual(diff(r2, sum(l2)), empty);
  assert.deepEqual(update(l2, asDelta(rl), asDelta(empty)), expected);
  console.log('PASS 48-atom boundary, overflow refusal, minimal deltas, two-peer convergence 0B both ways');
}

const [file, ir] = process.argv.slice(2);
if (ir) checkIR(fs.readFileSync(ir));
const wasm = fs.readFileSync(file);
assert(WebAssembly.validate(wasm));
const mod = new WebAssembly.Module(wasm);
assert.deepEqual(WebAssembly.Module.imports(mod), []);
const names = ['__frnt__initiate_buffer', '__frnt__update_validates', 'validate_state',
               'update_state', 'summarize_state', 'get_state_delta'];
assert.deepEqual(new Map(WebAssembly.Module.exports(mod).map(e => [e.name, e.kind])),
  new Map([['memory', 'memory'], ...names.map(name => [name, 'function'])]));
const host = new FreenetHost(mod);
checkMemory(host);
suite(host);
selfTestBlake3();
const hash = blake3(wasm);
console.log(`PASS imports=0 exports=7 blake3=${hash.toString('hex')} CodeHash=${base58Encode(hash)}`);

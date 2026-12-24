import test from 'node:test';
import assert from 'node:assert/strict';
import { Encoder, Decoder, HEADER } from '../js/fountain.js';

function bytes(n, s = 1) { const b = new Uint8Array(n); for (let i = 0; i < n; i++) { s = (Math.imul(s, 1103515245) + 12345) >>> 0; b[i] = s >>> 16; } return b; }
function rng(s) { return () => { s = (Math.imul(s, 1664525) + 1013904223) >>> 0; return s / 2 ** 32; }; }
function run(data, bs, { loss = 0, start = 0, limit = 1e6 } = {}) {
  const e = new Encoder(data, bs, 77), d = new Decoder(), r = rng(5);
  let got = 0;
  for (let q = start; q < limit; q++) {
    if (r() < loss) continue;
    got++;
    if (d.add(e.packet(q)).status === 'done') { assert.deepEqual(d.result(), data); return { got, k: e.k, last: q }; }
  }
  assert.fail('never completed');
}

test('lossless needs exactly k packets, including tiny and uneven sizes', () => {
  for (const n of [1, 63, 64, 65, 10001]) { const r = run(bytes(n), 64); assert.equal(r.got, r.k); }
});
test('40% loss completes with little overhead', () => {
  const r = run(bytes(200000), 840, { loss: 0.4 }); assert.ok(r.got <= r.k + 15, JSON.stringify(r));
});
test('joining after the first pass still completes', () => {
  const r = run(bytes(300000), 500, { start: 5000 }); assert.ok(r.got <= r.k + 15, JSON.stringify(r));
});
test('thousands of blocks keep full rank and finish promptly', () => {
  const t = Date.now(); const r = run(bytes(3_000_000), 840, { loss: 0.3 });
  assert.ok(r.got <= r.k + 15); assert.ok(Date.now() - t < 60000);
});
test('damaged, foreign and absurd packets are ignored', () => {
  const e = new Encoder(bytes(1000), 64, 1), d = new Decoder(), p = e.packet(0);
  for (const i of [0, 3, 7, 12, HEADER + 5]) { const x = p.slice(); x[i] ^= 1; assert.equal(d.add(x).status, 'ignored'); }
  assert.equal(d.add(new TextEncoder().encode('https://example.com')).status, 'ignored');
  assert.equal(d.add(new Uint8Array(0)).status, 'ignored');
  assert.throws(() => new Encoder(new Uint8Array(0), 64, 1));
});
test('every packet of a one-block message is enough on its own', () => {
  const e = new Encoder(bytes(60), 64, 3);
  for (let q = 0; q < 50; q++) assert.equal(new Decoder().add(e.packet(q)).status, 'done');
});
test('duplicates do not count as progress', () => {
  const e = new Encoder(bytes(1000), 64, 1), d = new Decoder();
  d.add(e.packet(0)); assert.equal(d.add(e.packet(0)).received, 1);
});
test('follows a new item, but not on one stray packet', () => {
  const a = new Encoder(bytes(5000), 64, 1), data = bytes(900, 9), b = new Encoder(data, 64, 2), d = new Decoder();
  for (let q = 0; q < 10; q++) d.add(a.packet(q));
  d.add(b.packet(0)); assert.equal(d.add(a.packet(10)).received, 11);
  let s; for (let q = 0; q < 60; q++) { s = d.add(b.packet(q)); if (s.status === 'done') break; }
  assert.equal(s.status, 'done'); assert.deepEqual(d.result(), data);
});

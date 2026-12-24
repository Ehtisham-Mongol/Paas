import test from 'node:test';
import assert from 'node:assert/strict';
import { pack, unpack, safeName, MAX_PACKED } from '../js/codec.js';
const enc = s => new TextEncoder().encode(s), dec = b => new TextDecoder().decode(b);
const text = { kind: 'text', name: '', type: 'text/plain', bytes: enc('سلام 👋 hello') };
const code = c => e => e.code === c;

test('text and file round trip', async () => {
  assert.equal(dec((await unpack(await pack(text))).bytes), 'سلام 👋 hello');
  const f = { kind: 'file', name: 'رپورٹ.pdf', type: 'application/pdf', bytes: crypto.getRandomValues(new Uint8Array(5000)) };
  const u = await unpack(await pack(f)); assert.deepEqual(u, f);
  assert.equal((await unpack(await pack({ ...f, bytes: new Uint8Array(0) }))).bytes.length, 0);
});
test('compresses only when it helps', async () => {
  assert.ok((await pack({ ...text, bytes: enc('a'.repeat(20000)) })).length < 500);
  assert.ok((await pack({ ...text, bytes: crypto.getRandomValues(new Uint8Array(20000)) })).length < 20200);
});
test('any damage is caught', async () => {
  const p = await pack(text);
  for (const i of [0, 32, 33, p.length - 1]) { const x = p.slice(); x[i] ^= 1; await assert.rejects(unpack(x), code('damaged')); }
  await assert.rejects(unpack(new Uint8Array(5)), code('damaged'));
});
test('passphrase: needed, wrong, right, and nothing leaks', async () => {
  const p = await pack({ ...text, name: 'secret-name.txt' }, 'open sesame');
  await assert.rejects(unpack(p), code('locked'));
  await assert.rejects(unpack(p, 'nope nope'), code('wrong-passphrase'));
  assert.equal(dec((await unpack(p, 'open sesame')).bytes), dec(text.bytes));
  assert.ok(!Buffer.from(p).includes('secret-name'));
});
test('compression bomb and oversize are refused', async () => {
  await assert.rejects(pack({ ...text, bytes: new Uint8Array(51 * 1024 * 1024) }), code('too-big'));
  const { deflateRawSync } = await import('node:zlib');
  const body = deflateRawSync(Buffer.alloc(80 * 1024 * 1024));
  const rest = Buffer.concat([Buffer.from([1]), body]);
  const sha = Buffer.from(await crypto.subtle.digest('SHA-256', rest));
  await assert.rejects(unpack(new Uint8Array(Buffer.concat([sha, rest]))), code('damaged'));
  assert.ok(MAX_PACKED >= 10 * 1024 * 1024);
});
test('file names are made safe', () => {
  assert.equal(safeName('../../etc/passwd'), 'passwd');
  assert.equal(safeName('C:\\x\\a.txt'), 'a.txt');
  assert.equal(safeName('photo\u202Egpj.exe'), 'photogpj.exe');
  assert.equal(safeName('..'), 'file'); assert.equal(safeName(''), 'file'); assert.equal(safeName(7), 'file');
});

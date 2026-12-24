import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import * as w from '../vendor/writer/index.js';
import * as r from '../vendor/reader/index.js';
import { MODES, qrMatrix, READ_OPTIONS } from '../js/qr.js';
w.prepareZXingModule({ overrides: { wasmBinary: (await readFile('vendor/writer/zxing_writer.wasm')).buffer } });
r.prepareZXingModule({ overrides: { wasmBinary: (await readFile('vendor/reader/zxing_reader.wasm')).buffer } });
for (const [name, m] of Object.entries(MODES)) test(`${name}: a full packet survives a real QR image`, async () => {
  const p = crypto.getRandomValues(new Uint8Array(m.block + 18));
  const q = await qrMatrix(w.writeBarcode, p);
  assert.equal(q.size, m.version * 4 + 17);
  const s = 5, W = (q.size + 8) * s, data = new Uint8ClampedArray(W * W * 4).fill(255);
  for (let y = 0; y < W; y++) for (let x = 0; x < W; x++) {
    const a = Math.floor(x / s) - 4, b = Math.floor(y / s) - 4;
    if (a >= 0 && b >= 0 && a < q.size && b < q.size && q.dark(a, b)) data.fill(0, (y * W + x) * 4, (y * W + x) * 4 + 3);
  }
  const t = performance.now();
  const out = await r.readBarcodes({ data, width: W, height: W, colorSpace: 'srgb' }, READ_OPTIONS);
  console.log(name, q.size, (performance.now() - t).toFixed(1) + 'ms');
  assert.equal(out.length, 1); assert.deepEqual(new Uint8Array(out[0].bytes), p);
});

// Finds QR codes in one camera frame.
import { prepareZXingModule, readBarcodes } from '../vendor/reader/index.js';
import { READ_OPTIONS } from './qr.js';
const wasm = new URL('../vendor/reader/zxing_reader.wasm', import.meta.url).href;
prepareZXingModule({ overrides: { locateFile: () => wasm } });

onmessage = async ({ data: { pixels, width, height } }) => {
  let packets = [], error;
  try {
    const found = await readBarcodes(new ImageData(new Uint8ClampedArray(pixels), width, height), READ_OPTIONS);
    packets = found.filter(f => f.isValid).map(f => new Uint8Array(f.bytes));
  } catch (e) { error = String(e); }
  postMessage({ packets, error });
};

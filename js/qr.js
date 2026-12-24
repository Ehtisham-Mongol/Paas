import { HEADER } from './fountain.js';

// version = QR size. block = bytes of data per code (QR capacity at level L, less the header and the
// 2 bytes the encoder spends marking the content as binary).
const mode = (version, capacity, codes, fps) =>
  ({ version, codes, fps, block: Math.floor((capacity - HEADER - 2) / 4) * 4 });
export const MODES = {
  steady: mode(14, 458, 1, 8),
  balanced: mode(20, 858, 1, 12),
  fast: mode(20, 858, 2, 15),
};
export const bytesPerSecond = m => m.block * m.codes * m.fps;

export const READ_OPTIONS = {
  formats: ['QRCode'], maxNumberOfSymbols: 2,
  tryHarder: true, tryRotate: false, tryInvert: false, tryDownscale: false,
};

export async function qrMatrix(writeBarcode, bytes) {
  const { symbol, error } = await writeBarcode(bytes, { format: 'QRCode', ecLevel: 'L', addQuietZones: false });
  if (error) throw new Error(error);
  return { size: symbol.width, dark: (x, y) => symbol.data[y * symbol.width + x] === 0 };
}

// Plays a payload as a moving stream of QR codes on a canvas.
import { prepareZXingModule, writeBarcode } from '../vendor/writer/index.js';
import { Encoder } from './fountain.js';
import { MODES, qrMatrix } from './qr.js';
const wasm = new URL('../vendor/writer/zxing_writer.wasm', import.meta.url).href;
prepareZXingModule({ overrides: { locateFile: () => wasm } });

const QUIET = 4; // blank modules a QR code needs around it

export class Sender {
  constructor(canvas, payload, modeName, onProgress, onError) {
    this.canvas = canvas;
    this.mode = MODES[modeName];
    // A short message gets a smaller code, which is easier to scan.
    const block = Math.min(this.mode.block, Math.max(64, Math.ceil(payload.length / 4) * 4));
    this.encoder = new Encoder(payload, block, crypto.getRandomValues(new Uint32Array(1))[0]);
    this.seq = 0;
    this.running = true;
    this.onProgress = onProgress;
    this.#play().catch(e => { if (this.running) { this.stop(); onError(e); } });
  }

  stop() { this.running = false; }

  async #next() {
    const frame = [];
    // A sequence number is 32 bits; at 30 codes a second that lasts years.
    for (let i = 0; i < this.mode.codes; i++) {
      const { size, dark } = await qrMatrix(writeBarcode, this.encoder.packet(this.seq++));
      const image = new ImageData(size, size), px = new Uint32Array(image.data.buffer);
      for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) px[y * size + x] = dark(x, y) ? 0xff000000 : 0xffffffff;
      frame.push(await createImageBitmap(image));
    }
    return frame;
  }

  async #play() {
    let next = await this.#next(), due = performance.now();
    while (this.running) {
      await new Promise(requestAnimationFrame);
      const now = performance.now();
      if (now < due - 4) continue;
      due = Math.max(due + 1000 / this.mode.fps, now);
      this.#draw(next);
      this.onProgress(this.seq, this.encoder.k);
      next = await this.#next();
    }
  }

  #draw(frame) {
    const { canvas } = this, dpr = devicePixelRatio || 1;
    const w = Math.round(canvas.clientWidth * dpr), h = Math.round(canvas.clientHeight * dpr);
    if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; }
    const g = canvas.getContext('2d', { alpha: false });
    g.fillStyle = '#fff'; g.fillRect(0, 0, w, h);
    g.imageSmoothingEnabled = false;
    const wide = w >= h, n = frame.length, size = frame[0].width;
    const cellW = wide ? w / n : w, cellH = wide ? h : h / n;
    // Whole device pixels per module keep every edge sharp.
    const scale = Math.max(1, Math.floor(Math.min(cellW, cellH) / (size + 2 * QUIET))), side = size * scale;
    frame.forEach((bmp, i) => {
      const x = (wide ? i * cellW : 0) + (cellW - side) / 2, y = (wide ? 0 : i * cellH) + (cellH - side) / 2;
      g.drawImage(bmp, Math.round(x), Math.round(y), side, side);
      bmp.close();
    });
  }
}

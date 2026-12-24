// Watches the camera and rebuilds whatever the other screen is playing.
const SCANNERS = 2;
const worker = name => new Worker(new URL(name, import.meta.url), { type: 'module' });

export class Receiver {
  constructor(video, { onProgress, onDone, onError }) {
    Object.assign(this, { video, onProgress, onDone, onError });
    this.running = true;
    this.canvas = document.createElement('canvas');
    this.context = this.canvas.getContext('2d', { willReadFrequently: true });
  }

  async start(deviceId) {
    if (!navigator.mediaDevices?.getUserMedia) throw new DOMException('', 'InsecureError');
    const stream = await navigator.mediaDevices.getUserMedia({
      audio: false,
      video: {
        ...(deviceId ? { deviceId: { exact: deviceId } } : { facingMode: { ideal: 'environment' } }),
        width: { ideal: 1920 }, height: { ideal: 1080 }, frameRate: { ideal: 30 },
      },
    });
    if (!this.running) { stream.getTracks().forEach(t => t.stop()); return; }
    this.stream = stream;
    stream.getVideoTracks()[0].onended = () => { if (this.running) this.#fail(new DOMException('', 'NotReadableError')); };
    this.video.srcObject = stream;
    await this.video.play();
    if (!this.running) return;

    this.assembler = worker('./assemble-worker.js');
    this.assembler.onmessage = ({ data }) => {
      if (!this.running) return;
      if (data.status === 'done') { this.stop(); this.onDone(data.payload); } else this.onProgress(data);
    };
    this.idle = [];
    this.workers = Array.from({ length: SCANNERS }, () => {
      const w = worker('./scan-worker.js');
      w.onmessage = ({ data }) => {
        this.idle.push(w);
        if (data.error) this.#fail(new Error(data.error));
        else if (this.running && data.packets.length) this.assembler.postMessage(data.packets);
      };
      this.idle.push(w);
      return w;
    });
    for (const w of [...this.workers, this.assembler]) w.onerror = () => this.#fail(new Error('worker'));
    this.#watch();
  }

  #fail(e) { if (this.running) { this.stop(); this.onError(e); } }

  #watch() {
    if (!this.running) return;
    const again = () => this.#watch();
    if (this.video.requestVideoFrameCallback) this.video.requestVideoFrameCallback(again); else requestAnimationFrame(again);
    const { videoWidth: width, videoHeight: height } = this.video;
    if (!width || !this.idle.length) return; // busy: skipping a frame costs nothing
    if (this.canvas.width !== width || this.canvas.height !== height) Object.assign(this.canvas, { width, height });
    this.context.drawImage(this.video, 0, 0);
    const pixels = this.context.getImageData(0, 0, width, height).data.buffer;
    this.idle.pop().postMessage({ pixels, width, height }, [pixels]);
  }

  stop() {
    this.running = false;
    this.stream?.getTracks().forEach(t => t.stop());
    this.workers?.forEach(w => w.terminate());
    this.assembler?.terminate();
    this.video.srcObject = null;
  }
}

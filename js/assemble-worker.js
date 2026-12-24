// Rebuilds the payload off the main thread; the last step on a big file is heavy.
import { Decoder } from './fountain.js';
const decoder = new Decoder();
let finished = false;
onmessage = ({ data: packets }) => {
  for (const p of packets) {
    if (finished) return;
    const state = decoder.add(p);
    if (state.status === 'done') {
      finished = true;
      const payload = decoder.result();
      postMessage({ ...state, payload }, [payload.buffer]);
    } else if (state.status === 'receiving') postMessage({ ...state, blockSize: decoder.blockSize });
  }
};

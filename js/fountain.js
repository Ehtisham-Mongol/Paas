// Rateless erasure code. The first k packets are the data itself; every later
// packet is the XOR of a pseudo-random half of all blocks. Any ~k packets that
// arrive, in any order, rebuild the payload, so the sender needs no replies.
//
// Packet: "B1" | session u32 | payload length u32 | seq u32 | crc32 u32 | block

export const HEADER = 18;
export const MAX_PAYLOAD = 10 * 1024 * 1024 + 4096;

const CRC = new Uint32Array(256).map((_, n) => {
  for (let i = 0; i < 8; i++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1;
  return n;
});
function crc32(packet) {
  let c = ~0;
  for (let i = 0; i < packet.length; i++) {
    if (i === 14) i = HEADER; // skip the checksum field itself
    if (i < packet.length) c = CRC[(c ^ packet[i]) & 255] ^ (c >>> 8);
  }
  return ~c >>> 0;
}

function xor(a, b) { for (let i = 0; i < a.length; i++) a[i] ^= b[i]; }

// Which blocks a packet combines, as a bitset. Uses multiplicative mixing on
// purpose: an xorshift generator is linear over GF(2) and would cap the rank.
function coefficients(seq, session, k) {
  const c = new Uint32Array(Math.ceil(k / 32));
  if (seq < k) { c[seq >>> 5] = 1 << (seq & 31); return c; }
  let s = (Math.imul(seq, 0x9e3779b1) ^ session) >>> 0;
  for (let i = 0; i < c.length; i++) {
    s = (s + 0x9e3779b9) >>> 0;
    let z = s;
    z = Math.imul(z ^ (z >>> 16), 0x85ebca6b);
    z = Math.imul(z ^ (z >>> 13), 0xc2b2ae35);
    c[i] = z ^ (z >>> 16);
  }
  if (k & 31) c[c.length - 1] &= (1 << (k & 31)) - 1;
  if (c.every(w => w === 0)) c[(seq % k) >>> 5] = 1 << (seq % k & 31); // likely when k is tiny
  return c;
}

export class Encoder {
  constructor(payload, blockSize, session) {
    if (!payload.length || payload.length > MAX_PAYLOAD) throw new RangeError('payload size');
    if (blockSize % 4) throw new RangeError('block size must be a multiple of 4');
    this.length = payload.length;
    this.blockSize = blockSize;
    this.session = session >>> 0;
    this.k = Math.ceil(payload.length / blockSize);
    this.words = new Uint32Array(this.k * blockSize / 4);
    new Uint8Array(this.words.buffer).set(payload);
  }

  packet(seq) {
    const n = this.blockSize / 4, block = new Uint32Array(n);
    const c = coefficients(seq, this.session, this.k);
    for (let b = 0; b < this.k; b++) {
      if (c[b >>> 5] >>> (b & 31) & 1) xor(block, this.words.subarray(b * n, b * n + n));
    }
    const p = new Uint8Array(HEADER + this.blockSize), v = new DataView(p.buffer);
    p[0] = 0x42; p[1] = 0x31;
    v.setUint32(2, this.session); v.setUint32(6, this.length); v.setUint32(10, seq);
    p.set(new Uint8Array(block.buffer), HEADER);
    v.setUint32(14, crc32(p));
    return p;
  }
}

export class Decoder {
  constructor() { this.id = null; this.rival = null; }

  #start(id, session, length, blockSize) {
    Object.assign(this, { id, session, length, blockSize, rival: null, rank: 0, done: false });
    this.k = Math.ceil(length / blockSize);
    this.rows = new Array(this.k); // rows[i]: { data, coef }, coef null when it is block i itself
    this.seen = new Set();
  }

  #state(status) { return { status, received: this.rank ?? 0, total: this.k ?? 0, session: this.session }; }

  add(p) {
    const blockSize = p.length - HEADER;
    if (blockSize < 64 || blockSize % 4 || p[0] !== 0x42 || p[1] !== 0x31) return this.#state('ignored');
    const v = new DataView(p.buffer, p.byteOffset, p.length);
    const session = v.getUint32(2), length = v.getUint32(6), seq = v.getUint32(10);
    if (!length || length > MAX_PAYLOAD || v.getUint32(14) !== crc32(p)) return this.#state('ignored');

    const id = `${session}/${length}/${blockSize}`;
    if (id !== this.id) {
      // Switch only once the new item is clearly what is on screen.
      if (this.id !== null) {
        this.rival = this.rival?.id === id ? { id, hits: this.rival.hits + 1 } : { id, hits: 1 };
        if (this.rival.hits < 3) return this.#state('ignored');
      }
      this.#start(id, session, length, blockSize);
    }
    this.rival = null;
    if (this.done) return this.#state('done');
    if (this.seen.has(seq)) return this.#state('receiving');
    this.seen.add(seq);

    const coef = coefficients(seq, session, this.k);
    const data = new Uint32Array(p.slice(HEADER).buffer);
    for (let w = 0; w < coef.length; w++) {
      while (coef[w]) {
        const bit = 31 - Math.clz32(coef[w] & -coef[w]), i = w * 32 + bit, row = this.rows[i];
        if (!row) {
          this.rows[i] = { data, coef: seq < this.k && i === seq ? null : coef };
          this.rank++;
          if (this.rank === this.k) { this.#solve(); this.done = true; return this.#state('done'); }
          return this.#state('receiving');
        }
        xor(data, row.data);
        if (row.coef) xor(coef, row.coef); else coef[w] ^= 1 << bit;
      }
    }
    return this.#state('receiving'); // told us nothing new
  }

  #solve() {
    for (let i = this.k - 1; i >= 0; i--) {
      const { coef, data } = this.rows[i];
      if (!coef) continue;
      for (let j = i + 1; j < this.k; j++) if (coef[j >>> 5] >>> (j & 31) & 1) xor(data, this.rows[j].data);
      this.rows[i].coef = null;
    }
  }

  result() {
    const out = new Uint8Array(this.k * this.blockSize);
    this.rows.forEach((r, i) => out.set(new Uint8Array(r.data.buffer), i * this.blockSize));
    return out.slice(0, this.length);
  }
}

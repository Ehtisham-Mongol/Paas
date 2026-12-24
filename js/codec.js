// Turns a message or file into one sealed byte string and back.
// sha256 of the rest (32) | flags | [salt 16 | iv 12] | body
// body: meta length u16 | meta JSON | content, optionally deflated, then optionally encrypted

export const MAX_ORIGINAL = 50 * 1024 * 1024;
export const MAX_PACKED = 10 * 1024 * 1024;
const DEFLATED = 1, LOCKED = 2;

export class TransferError extends Error {
  constructor(code) { super(code); this.code = code; }
}
const fail = code => { throw new TransferError(code); };

function join(...parts) {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) { out.set(p, at); at += p.length; }
  return out;
}

async function pipe(bytes, transform, limit) {
  const reader = new Blob([bytes]).stream().pipeThrough(transform).getReader();
  const chunks = [];
  for (let n = 0; ;) {
    const { done, value } = await reader.read();
    if (done) return join(...chunks);
    if ((n += value.length) > limit) { reader.cancel().catch(() => {}); fail('too-big'); }
    chunks.push(value);
  }
}

const sha = async b => new Uint8Array(await crypto.subtle.digest('SHA-256', b));

async function keyFrom(passphrase, salt) {
  const raw = await crypto.subtle.importKey('raw', new TextEncoder().encode(passphrase.normalize('NFKC')), 'PBKDF2', false, ['deriveKey']);
  return crypto.subtle.deriveKey({ name: 'PBKDF2', hash: 'SHA-256', salt, iterations: 600_000 }, raw, { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
}

export async function pack({ kind, name, type, bytes }, passphrase) {
  if (bytes.length > MAX_ORIGINAL) fail('too-big');
  const meta = new TextEncoder().encode(JSON.stringify({ kind, name, type }));
  let body = join(new Uint8Array([meta.length >> 8, meta.length & 255]), meta, bytes), flags = 0;
  const small = await pipe(body, new CompressionStream('deflate-raw'), Infinity);
  if (small.length < body.length) { body = small; flags |= DEFLATED; }
  if (passphrase) {
    const salt = crypto.getRandomValues(new Uint8Array(16)), iv = crypto.getRandomValues(new Uint8Array(12));
    const sealed = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, await keyFrom(passphrase, salt), body);
    body = join(salt, iv, new Uint8Array(sealed));
    flags |= LOCKED;
  }
  if (body.length > MAX_PACKED) fail('too-big');
  const rest = join(new Uint8Array([flags]), body);
  return join(await sha(rest), rest);
}

export async function unpack(sealed, passphrase) {
  if (sealed.length < 34) fail('damaged');
  const rest = sealed.slice(32), sum = await sha(rest);
  if (sum.some((b, i) => b !== sealed[i])) fail('damaged');
  const flags = rest[0];
  let body = rest.slice(1);
  if (flags & LOCKED) {
    if (!passphrase) fail('locked');
    const key = await keyFrom(passphrase, body.slice(0, 16));
    try {
      body = new Uint8Array(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: body.slice(16, 28) }, key, body.slice(28)));
    } catch { fail('wrong-passphrase'); }
  }
  try {
    if (flags & DEFLATED) body = await pipe(body, new DecompressionStream('deflate-raw'), MAX_ORIGINAL + 65538);
    const end = 2 + (body[0] << 8 | body[1]);
    const meta = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(body.slice(2, end)));
    const kind = meta.kind === 'text' ? 'text' : 'file';
    return { kind, name: kind === 'file' ? safeName(meta.name) : '', type: String(meta.type ?? ''), bytes: body.slice(end) };
  } catch { fail('damaged'); }
}

// The name comes from someone else's device: keep the last path part, drop
// characters that are illegal or that disguise the extension.
export function safeName(name) {
  if (typeof name !== 'string') return 'file';
  const base = name.split(/[\\/]/).pop()
    .replace(/[\p{Cc}\p{Cf}<>:"|?*]/gu, '').replace(/^[.\s]+|[.\s]+$/g, '');
  return base.slice(-120) || 'file';
}

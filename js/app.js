import { pack, unpack, MAX_ORIGINAL } from './codec.js';
import { MODES, bytesPerSecond } from './qr.js';
import { Sender } from './sender.js';
import { Receiver } from './receiver.js';

const $ = id => document.getElementById(id);
const size = n => n < 1000 ? `${n} bytes` : n < 1e6 ? `${(n / 1000).toFixed(n < 1e4 ? 1 : 0)} KB` : `${(n / 1e6).toFixed(1)} MB`;
const time = s => s < 1 ? 'a second' : s < 90 ? `${Math.ceil(s)} seconds` : `${Math.ceil(s / 60)} minutes`;

let sender, receiver, payload, chosen, shrunk, sealed, shownUrl, wakeLock, quietTimer;

/* Screens follow the address, so the phone's Back button works. */
const SCREENS = ['home', 'send', 'playing', 'receive', 'result'];
function go(name) { if (location.hash === `#${name}`) show(); else location.hash = name; }
function show() {
  let name = location.hash.slice(1);
  if (!SCREENS.includes(name) || (name === 'playing' && !payload) || (name === 'result' && !sealed)) name = 'home';
  sender?.stop(); receiver?.stop(); clearInterval(quietTimer);
  if (name === 'home' || name === 'receive') clearResult();
  for (const s of SCREENS) $(s).hidden = s !== name;
  document.body.dataset.screen = name;
  if (name === 'playing') play();
  if (name === 'receive') watch();
  keepAwake(name === 'playing' || name === 'receive');
  $(name).querySelector('h1, h2')?.focus({ preventScroll: true });
}
async function keepAwake(on) {
  try {
    if (!on) { await wakeLock?.release(); wakeLock = null; }
    else if (!wakeLock || wakeLock.released) wakeLock = await navigator.wakeLock?.request('screen');
  } catch { /* refused on low battery; the transfer still works */ }
}
document.addEventListener('visibilitychange', () => {
  if (!document.hidden && ['playing', 'receive'].includes(document.body.dataset.screen)) keepAwake(true);
});
addEventListener('hashchange', show);
for (const b of document.querySelectorAll('[data-go]')) b.onclick = () => go(b.dataset.go);

/* Send */
async function shrink(file) {
  if (!/^image\/(jpeg|png|webp|heic|heif|avif|bmp)$/.test(file.type)) return null;
  try {
    const bmp = await createImageBitmap(file), k = Math.min(1, 1280 / Math.max(bmp.width, bmp.height));
    const c = Object.assign(document.createElement('canvas'), { width: Math.max(1, Math.round(bmp.width * k)), height: Math.max(1, Math.round(bmp.height * k)) });
    const g = c.getContext('2d');
    g.fillStyle = '#fff'; g.fillRect(0, 0, c.width, c.height);
    g.imageSmoothingQuality = 'high';
    g.drawImage(bmp, 0, 0, c.width, c.height); bmp.close();
    const blob = await new Promise(r => c.toBlob(r, 'image/jpeg', 0.7));
    return blob && blob.size < file.size ? new File([blob], file.name.replace(/\.[^.]*$/, '') + '.jpg', { type: 'image/jpeg' }) : null;
  } catch { return null; } // this browser can't open the format: send it as it is
}
const outgoing = () => shrunk && !$('original').checked ? shrunk : chosen;

function describe() {
  const file = outgoing(), text = $('message').value;
  $('file-row').hidden = !chosen; $('message-row').hidden = !!chosen;
  $('quality-row').hidden = !shrunk;
  $('start').disabled = !chosen && !text.trim();
  if (chosen) {
    $('file-name').textContent = chosen.name;
    $('file-size').textContent = size(file.size) + (file === shrunk ? `, shrunk from ${size(chosen.size)}` : '');
  }
  const n = file ? file.size : new TextEncoder().encode(text).length;
  $('estimate').textContent = n ? `Takes about ${time(n / bytesPerSecond(MODES[$('speed').value]) * 1.25)} at this speed.` : '';
}
$('file').onchange = async () => {
  const file = $('file').files[0];
  $('file').value = '';
  if (!file) return;
  $('send-error').textContent = '';
  if (file.size > MAX_ORIGINAL) { $('send-error').textContent = `That file is ${size(file.size)}. The limit is 50 MB before compression and 10 MB after.`; return; }
  chosen = file; shrunk = null; $('original').checked = false; describe();
  const small = await shrink(file);
  if (chosen === file) { shrunk = small; describe(); }
};
$('remove').onclick = () => { chosen = shrunk = null; describe(); };
for (const id of ['message', 'speed', 'original']) $(id).oninput = describe;
$('use-lock').onchange = () => { $('lock-row').hidden = !$('use-lock').checked; if ($('use-lock').checked) $('lock').focus(); };

$('send-form').onsubmit = async e => {
  e.preventDefault();
  const error = $('send-error'), lock = $('use-lock').checked ? $('lock').value : '';
  error.textContent = '';
  if ($('use-lock').checked && lock.length < 8) { error.textContent = 'Use a passphrase of at least 8 characters.'; $('lock').focus(); return; }
  $('start').disabled = true; $('start').textContent = 'Preparing…';
  try {
    const file = outgoing();
    payload = file
      ? await pack({ kind: 'file', name: file.name, type: file.type, bytes: new Uint8Array(await file.arrayBuffer()) }, lock)
      : await pack({ kind: 'text', name: '', type: 'text/plain', bytes: new TextEncoder().encode($('message').value) }, lock);
    if (document.body.dataset.screen === 'send') { $('live-speed').value = $('speed').value; go('playing'); }
  } catch (err) {
    error.textContent = err.code === 'too-big' ? 'This is over 10 MB even after compression, which is too much to send by screen.' : 'The file could not be read. Pick it again.';
  } finally { $('start').textContent = 'Start sending'; describe(); }
};

function play() {
  sender?.stop();
  const mode = $('live-speed').value;
  sender = new Sender($('codes'), payload, mode, (sent, k) => {
    $('play-status').textContent = sent < k
      ? `First pass ${Math.floor(sent / k * 100)}%. ${size(payload.length)} in all.`
      : 'All sent once. Keep playing until the other device says it has everything.';
  }, () => { $('play-status').textContent = 'The codes could not be drawn. Go back and start again.'; });
}
$('live-speed').onchange = play;

/* Receive */
const CAMERA_ERRORS = {
  NotAllowedError: 'Camera access is off. Allow the camera for this site in your browser settings, then try again.',
  NotFoundError: 'No camera found on this device.',
  OverconstrainedError: 'That camera is no longer available. Try again.',
  NotReadableError: 'The camera is in use by another app or was disconnected. Close the other app, then try again.',
  InsecureError: 'The camera only works when this app is opened over HTTPS or on localhost.',
};
async function watch(deviceId) {
  receiver?.stop(); clearInterval(quietTimer);
  $('camera-error').hidden = true; $('finder').hidden = false;
  $('bar').value = 0; $('receive-status').textContent = 'Point the camera at the other screen.';
  $('receive-detail').textContent = '';
  let last = 0, began = 0, session = null, first = 0;
  const failed = e => {
    clearInterval(quietTimer);
    $('finder').hidden = true; $('camera-error').hidden = false;
    $('camera-message').textContent = CAMERA_ERRORS[e.name] ?? 'The scanner stopped. Try again.';
  };
  const mine = receiver = new Receiver($('video'), {
    onProgress({ received, total, blockSize, session: s }) {
      last = performance.now();
      if (session !== s) { session = s; began = last; first = received; }
      $('bar').value = received / total;
      $('receive-status').textContent = `Receiving, ${Math.floor(received / total * 100)}%`;
      const rate = (received - first) / ((last - began) / 1000);
      if (last - began > 1500 && rate > 0) $('receive-detail').textContent = `${size(Math.round(rate * blockSize))} per second, about ${time((total - received) / rate)} left`;
    },
    onDone(bytes) { clearInterval(quietTimer); sealed = bytes; navigator.vibrate?.(200); go('result'); open(); },
    onError: failed,
  });
  quietTimer = setInterval(() => {
    if (last && performance.now() - last > 2500) $('receive-detail').textContent = 'Lost sight of the codes. Fill the view with the other screen and hold steady.';
    else if (!last) $('receive-detail').textContent = 'Move closer until the codes fill the view. Turn the other screen’s brightness up.';
  }, 2500);
  try {
    await mine.start(deviceId);
    if (mine !== receiver || !mine.running) return;
    const cameras = (await navigator.mediaDevices.enumerateDevices()).filter(d => d.kind === 'videoinput');
    const current = mine.stream.getVideoTracks()[0].getSettings().deviceId;
    $('camera-row').hidden = cameras.length < 2;
    $('camera').replaceChildren(...cameras.map((c, i) => new Option(c.label || `Camera ${i + 1}`, c.deviceId, false, c.deviceId === current)));
  } catch (e) { if (mine === receiver) { mine.stop(); failed(e); } }
}
$('camera').onchange = () => watch($('camera').value);
$('retry').onclick = () => watch();

/* Result */
function clearResult() {
  sealed = null;
  if (shownUrl) URL.revokeObjectURL(shownUrl);
  shownUrl = null;
  $('got-image').removeAttribute('src'); $('got-text').textContent = ''; $('unlock').value = '';
}
async function open(passphrase) {
  for (const id of ['unlock-form', 'got-text', 'got-image', 'got-file', 'copy', 'save', 'share', 'result-error']) $(id).hidden = true;
  const title = $('result-title');
  title.textContent = 'Checking…';
  const source = sealed;
  let item;
  try { item = await unpack(source, passphrase); } catch (e) {
    if (source !== sealed) return;
    if (e.code === 'damaged') {
      title.textContent = 'This arrived damaged';
      $('result-error').textContent = 'Nothing was saved. Receive it again.'; $('result-error').hidden = false;
      return;
    }
    title.textContent = 'Locked with a passphrase';
    $('unlock-form').hidden = false;
    $('unlock-error').textContent = e.code === 'wrong-passphrase' ? 'That passphrase does not match. Check it and try again.' : '';
    $('unlock').focus();
    return;
  }
  if (source !== sealed) return;
  if (item.kind === 'text') {
    const text = new TextDecoder().decode(item.bytes);
    title.textContent = 'Message received';
    $('got-text').textContent = text; $('got-text').hidden = $('copy').hidden = false;
    $('copy').textContent = 'Copy message';
    $('copy').onclick = async () => {
      try { await navigator.clipboard.writeText(text); $('copy').textContent = 'Message copied'; }
      catch { getSelection().selectAllChildren($('got-text')); }
    };
    return;
  }
  const picture = /^image\/(jpeg|png|webp|gif|avif)$/.test(item.type);
  // Anything that isn't a plain picture is only ever offered as a download.
  const file = new File([item.bytes], item.name, { type: picture ? item.type : 'application/octet-stream' });
  if (shownUrl) URL.revokeObjectURL(shownUrl);
  shownUrl = URL.createObjectURL(file);
  title.textContent = picture ? 'Photo received' : 'File received';
  if (picture) { $('got-image').src = shownUrl; $('got-image').hidden = false; }
  $('got-file').textContent = `${item.name}, ${size(item.bytes.length)}`;
  $('save').href = shownUrl; $('save').download = item.name;
  $('got-file').hidden = $('save').hidden = false;
  if (navigator.canShare?.({ files: [file] })) {
    $('share').hidden = false;
    $('share').onclick = () => navigator.share({ files: [file] }).catch(() => {});
  }
}
$('unlock-form').onsubmit = e => { e.preventDefault(); open($('unlock').value || ' '); };

/* Offline */
async function offline() {
  if (!('serviceWorker' in navigator)) return;
  try {
    await navigator.serviceWorker.register('./sw.js');
    await navigator.serviceWorker.ready;
    $('offline').textContent = 'Saved on this device. Works in airplane mode.';
  } catch { $('offline').textContent = 'Could not save for offline use. Reload while online to try again.'; }
}

history.replaceState(null, '', '#home');
describe(); show(); offline();

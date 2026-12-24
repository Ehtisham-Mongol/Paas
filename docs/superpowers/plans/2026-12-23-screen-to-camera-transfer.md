# Screen-to-camera transfer ("Blink") Implementation Plan

**Goal:** an offline web app that sends text and files from a screen to a camera.
**Architecture:** pure transfer engine (`js/codec.js`, `js/fountain.js`) tested in Node; UI on top; zxing-wasm reads and writes QR codes, vendored.
**Tech stack:** plain ES modules, zxing-wasm, `node --test`.
**Spec:** `docs/superpowers/specs/2026-12-23-screen-to-camera-transfer-design.md`

## Global constraints
- No network requests at run time except the app's own files.
- Nothing shown or saved before its SHA-256 matches.
- Limits: 50 MB original, 10 MB packed.

## Review focus
- Receiver starts late, or misses many codes: still completes.
- Sender switches to a new item mid-receive: receiver follows the new one.
- Wrong passphrase: clear error, can retry without receiving again.
- Hostile data (compression bomb, bad header, path in filename): rejected or made safe.
- Camera refused or absent: plain explanation.

## Tasks
- [x] **1. Fountain code.** `js/fountain.js`: `Encoder(payload, blockSize, session).packet(seq)`, `Decoder.add(packet) -> {status, received, total}`, `Decoder.result()`.
  Systematic first pass, then dense random XOR packets with online Gaussian elimination. The generator must not be GF(2)-linear, or rank is capped. CRC32 on each packet.
  Tests: lossless, 40% loss, late join, large K, corrupt packet ignored, session switch.
- [x] **2. Container.** `js/codec.js`: `pack({kind,name,type,bytes}, passphrase?)`, `unpack(bytes, passphrase?)`.
  Tests: round trips, corruption, wrong/missing passphrase, name privacy, bomb, unsafe names.
- [x] **3. QR layer and UI.** `js/qr.js`, `js/scan-worker.js`, `js/app.js`, `index.html`, `style.css`. Test: real QR image round trip in Node.
- [x] **4. Offline.** `sw.js`, manifest, icons, `serve.mjs`.
- [x] **5. Verify in browser:** sender canvas fed to receiver as a fake camera, with blur and noise; measure speed; reload with server stopped.

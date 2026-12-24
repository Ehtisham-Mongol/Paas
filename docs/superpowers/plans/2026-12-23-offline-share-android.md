# Offline Share, marhala 1 (Android) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Do Android phones ke darmiyan offline chat aur tez, resumable file transfer; ek installable APK.

**Architecture:** Pure-Dart transfer engine (TLS over TCP) jo PC par test hota hai. Kotlin layer BLE discovery/pairing aur Wi-Fi host/join deti hai, MethodChannel/EventChannel se. Flutter UI dono ke upar.

**Tech Stack:** Flutter 3.50.4, Dart 3.14, Kotlin, JDK 17, Android SDK.

**Spec:** `docs/superpowers/specs/2026-12-23-offline-share-design.md`

## Global Constraints

- Internet, router ya account ki zaroorat nahi.
- File kabhi poori memory mein nahi; tukron mein disk se.
- Kaam `<id>.part` mein; SHA-256 milne par hi asli naam.
- TLS certificate fingerprint pairing se aata hai; mismatch par connection band.
- 6-digit code dono screens par confirm hone se pehle koi Wi-Fi password ya data nahi jata.
- iPhone code isi `Link` interface ke peeche baad mein lagega.

## Review Focus

1. Transfer ke beech connection toote: resume, shuru se nahi.
2. Naam mein `../` ya Windows/Android ke mana kiye huroof: sirf saaf basename save ho.
3. Do files ka ek naam: `photo (1).jpg`, overwrite nahi.
4. 0-byte file: kamyabi se pohnche.
5. Receiver par jagah kam: bhejne se pehle saaf error.

## Tasks

### Task 1: Wire protocol
**Files:** `lib/engine/frame.dart`, `test/frame_test.dart`
**Produces:** `Frame(type, header, body)`, `encodeFrame(Frame) -> Uint8List`, `FrameDecoder.add(List<int>) -> List<Frame>`
- [ ] Tests: round trip; ek ek byte kar ke; do frames ek chunk mein; 8 MB se bara frame `FormatException`.
- [ ] Implement, `flutter test test/frame_test.dart` pass, commit.

### Task 2: File storage
**Files:** `lib/engine/file_store.dart`, `test/file_store_test.dart`
**Produces:** `safeName(String) -> String`, `FileStore(dir)` with `partialLength(id)`, `append(id, offset, bytes)`, `finish(id, name, sha256) -> File`
- [ ] Tests: Review Focus 2, 3, 4; ghalat hash par `.part` delete aur error.
- [ ] Implement, pass, commit.

### Task 3: Peer session
**Files:** `lib/engine/session.dart`, `test/session_test.dart`
**Consumes:** Task 1, 2. **Produces:** `PeerSession` with `sendText`, `sendFile`, `pause`, `cancel`, `events`
- [ ] Tests, asli TLS loopback sockets par: text; 50 MB file ka hash; beech mein socket band kar ke resume (offset > 0); ghalat fingerprint rad; jagah kam; bari file ke dauran text pohnchna.
- [ ] Implement, pass, commit.

### Task 4: Android link
**Files:** `lib/link/link.dart`, `android/.../LinkPlugin.kt`, `BlePairing.kt`, `WifiLink.kt`, `TransferService.kt`, manifest
**Produces:** `Link` with `startDiscovery`, `connect(peer)`, `confirmCode`, `events`
- [ ] Permissions Android version ke mutabiq; foreground service.
- [ ] Compile: `flutter build apk --debug`. Asli radio test do phones par.

### Task 5: Storage aur UI
**Files:** `lib/data/history.dart`, `lib/ui/*.dart`, `test/ui_test.dart`
- [ ] Home, connect, chat, settings; progress/speed/baqi waqt; dark mode; share-in; voice.
- [ ] Widget tests: message dikhna, file card ka progress, code confirm.

### Task 6: APK
- [ ] `flutter analyze` saaf, tamam tests pass, `flutter build apk --release`.
- [ ] Emulator par app khulna; do phones ka test checklist user ko.

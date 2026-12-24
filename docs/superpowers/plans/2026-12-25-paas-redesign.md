# Paas Redesign Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn Offline Share 1.2.0 into Paas 2.0.0: notifications, faster transfers, a connection that survives closing the app, auto-connect, message actions, seen ticks, and a new name, logo and UI.

**Architecture:** The Dart engine stays. It moves from the activity into a holder that the Android foreground service keeps alive. The session gains overlapped sending, running hashes, and the ability to move from Bluetooth to Wi-Fi while in use.

**Tech Stack:** Flutter 3.50.4, Dart 3.14, Kotlin, Android minSdk 29. No new packages.

**Spec:** `docs/superpowers/specs/2026-12-25-paas-redesign-design.md`

## Global Constraints

- Keep `applicationId` `com.offlineshare.app`, the Dart package name, the Bluetooth service UUID, channel names `offline_share/*`, and `history.json`.
- Version 1.2.0 phones must still pair, chat and transfer. Unknown frames are ignored by them; new header fields are optional.
- Version `2.0.0+4`. App label `Paas`. New files go to `Download/Paas`.
- Work in the root project. `app/` is an older copy: do not touch it.
- UI code imports `package:material_ui/material_ui.dart`, not `package:flutter/material.dart`.
- Flutter: `C:/Users/mugha/dev-tools/flutter-sdk/flutter/bin/flutter` (called `flutter` below).
- Never claim a speed gain without the two-phone measurement in Task 10.

## Review Focus

1. Cancelling while a piece is being written: no error, no leftover `.part` (Task 1; fails intermittently today).
2. The same message arriving again after a reconnect: one bubble, one notification (Task 5).
3. Replying from a notification after the connection has ended: the message is kept and sent later (Task 5).
4. Forwarding a file that is no longer on the phone: a clear failed state, no crash (Task 7).
5. "Delete for both" while the other phone is away: applied when it returns (Task 7).

---

### Task 1: Safety net and the cancel bug

**Files:** Modify `.gitignore`, `lib/engine/file_store.dart`; Test `test/engine_test.dart`

- [ ] Add `*.apk` and `node_modules/` to `.gitignore`; check `git status` lists no keys or builds; `git init`, commit the untouched project as the baseline.
- [ ] Failing test `discard waits for a write in progress`: start `store.append(id1, 0, 8 MB)` without awaiting, then `await store.discard(id1)`; expect no throw from either and an empty folder. Repeat 20 times.
- [ ] In `FileStore`, run `append`, `release`, `discard` and `finish` for one id strictly in turn (same pattern as `FileSource._inTurn`). An append queued after a discard is dropped.
- [ ] `flutter test test/engine_test.dart` passes three times in a row. Commit.

### Task 2: Overlapped sending and running hashes

**Files:** Create `lib/engine/running_hash.dart`, `android/.../RunningHash.kt`; Modify `duplex.dart`, `session.dart`, `file_store.dart`, `lib/link/bridge.dart`, `Bridge.kt`, `tool/bench.dart`; Test `test/engine_test.dart`

**Produces:**
- `abstract class RunningHash { void available(int bytes); Future<String> finish(int size); void cancel(); }`, `typedef StartHash = RunningHash Function(String source)`, `DartRunningHash`, `Bridge.startHash`
- `PeerSession({..., int inFlight = 4})`, `ByteSource.startHash() -> RunningHash` (replaces `sha256()`)

The hash follows the file as it grows, reading from the start up to `available`. The sender makes the whole file available on `accept`; the receiver after each write. Resumed files need no special case.

- [ ] Record today's `dart run tool/bench.dart` numbers in the commit message.
- [ ] Failing tests:
  - `hash of a growing file equals the hash of the whole`
  - `pieces stay in order when encryption finishes out of order` (an `Aead` with random 0-5 ms delays, 20 MB file, hash matches)
  - `at most inFlight pieces are read ahead` (counting `ByteSource`, `inFlight: 4`)
  - `a cancelled file stops its hash`
  - existing 100 MB, resume, pause and corrupt-data tests stay green
- [ ] `SecureDuplex.send` takes its nonce at once, seals concurrently and writes in call order. `input` opens up to 4 frames concurrently and yields in order.
- [ ] `PeerSession` reads ahead up to `inFlight` pieces. Urgent frames still go before the next piece. Use `inFlight: 1` on Bluetooth.
- [ ] Kotlin `hashStart`, `hashAvailable`, `hashFinish`, `hashCancel`, one worker per hash, all cancelled in `dispose`.
- [ ] Tests pass; `bench.dart` is not slower. Commit.

### Task 3: Chat at once, Wi-Fi in the background

**Files:** Modify `connector.dart`, `session.dart`, `app_controller.dart`; Test `test/engine_test.dart`

**Produces:**
- `Future<bool> agreeLive(Paired p, {required bool initiator})`
- `PeerSession.moveTo(Duplex d, Stream<Frame> frames, {required int chunkSize, required int inFlight}) -> Future<void>`
- `PeerSession.control -> Stream<Frame>`, `PeerSession.sendControl(Frame)`

Protocol: the initiator's `caps` keeps `v: 2` and adds `live: 1`. A new host answers `live` and both open a session on Bluetooth; `wifi` and `wifi_result` then travel as control frames. An old host answers `wifi` and the present flow continues; an old initiator sends no `live`, likewise. To move, each side sends `moved` as its last frame on the old pipe and writes to the new one from then on. Each reader finishes the old pipe up to `moved`, then reads the new one (waiting at most 10 s). The old pipe closes once `moved` has gone both ways.

- [ ] Failing tests:
  - `a text arrives before Wi-Fi is up` (join takes 2 s, text within 500 ms)
  - `a file moves to Wi-Fi halfway with the right hash`
  - `100 texts sent across the move arrive once each, in order`
  - `a failed join leaves the Bluetooth chat running`
  - `new and 1.2.0 phones still reach Wi-Fi`, both ways round
- [ ] Implement; `AppController` attaches the session right after pairing and updates `slow` when the move ends.
- [ ] Tests pass. Commit.

### Task 4: Connection survives closing the app

**Files:** Create `EngineHost.kt`; Modify `MainActivity.kt`, `Bridge.kt`, `TransferService.kt`, `WifiDirectLink.kt` if it needs an activity, `AndroidManifest.xml`, `main.dart`, `app_controller.dart`; Test `test/controller_test.dart`

**Produces:**
- `object EngineHost { fun get(c: Context): FlutterEngine; fun activity(a: MainActivity?); fun releaseIfIdle() }`
- `Bridge(context: Context, messenger)` with `var activity: Activity?`; calls that need a screen answer `error("no_screen")` without one
- Dart: `Future<void> resumeLast()`, setting `livePeer`

- [ ] `MainActivity.provideFlutterEngine` returns `EngineHost.get`; the engine is destroyed only when there is no activity and no connection.
- [ ] `TransferService`: drop the `stopSelf` in `onTaskRemoved`; `START_STICKY`; a null-intent restart starts the engine and Dart calls `resumeLast()`. Add a Disconnect action. Hold the wake lock only while connected or transferring.
- [ ] Failing controller tests (fake bridge, fake clock): reconnect searches constantly for 3 min, then 10 s in every 60 s until 30 min, then stops and notifies; `livePeer` is set on connect and cleared on Disconnect, `bye` and giving up; `resumeLast` does nothing when it is empty.
- [ ] Implement, tests pass, `flutter build apk --release` succeeds.
- [ ] On an emulator: with the service on, swipe the app away; `adb shell pidof com.offlineshare.app` still answers and reopening shows the same state. Commit.

### Task 5: Notifications

**Files:** Create `Notifier.kt`, `ReplyReceiver.kt`; Modify `Bridge.kt`, manifest, `app_controller.dart`, `main.dart`; Test `test/controller_test.dart`

**Produces:**
- Bridge calls `notifyMessage {peer, name, id, text}`, `notifySent {peer, name, id, text}`, `clearNotifications {peer}`; events `reply {peer, text}`, `openChat {peer}`
- `AppController.chatOnScreen: String?`, `inFront: bool`

Channels: `messages` (high), `sent` (low), `connection` (low). Received uses `MessagingStyle`, one notification per phone.

- [ ] Failing tests: received text notifies when the app is behind or another chat is open, and not when its chat is in front; a file notifies on completion with its kind and name; delivery and file-sent notify under the same rule; a repeated id notifies once; opening a chat clears its notifications; `reply` while disconnected stores a waiting message and saves immediately.
- [ ] Implement. The reply receiver starts `EngineHost` if needed.
- [ ] On an emulator, check the look, Reply and tap-to-open. Commit.

### Task 6: Auto-connect

**Files:** Modify `app_controller.dart`, `main.dart`; Test `test/controller_test.dart`

**Produces:** `void autoConnect()`, called on start and on resume while idle

- [ ] Failing tests: connects to a known phone nearby; the most recent chat wins among those seen within 2 s; ignores unknown phones; the smaller id connects and the larger waits 8 s before trying itself; not after a manual Disconnect until the next app open; stops searching after 20 s.
- [ ] Implement, tests pass, commit.

### Task 7: Message actions and seen

**Files:** Modify `history.dart`, `session.dart`, `app_controller.dart`; Test `test/engine_test.dart`, `test/controller_test.dart`

**Produces:**
- `ChatItem` fields `replyTo: String?`, `quote: String?`, `read`, `readAcked`, `seen`, `deleted: bool`
- `sendText(peer, text, {ChatItem? replyTo})`, `forward(ChatItem, String peer)`, `deleteForMe(ChatItem)`, `deleteForBoth(ChatItem)`, `markRead(String peer)`, `unread(String peer) -> int`
- Frames `seen`/`seenGot {id}`, `delete`/`deleteGot {id}`; `text` and `offer` gain optional `replyTo` and `quote` (first 120 characters)

- [ ] Failing tests:
  - a 1.2.0 `history.json` loads, old received items count as read
  - seen is sent only when the chat is open and in front, survives a restart, and is sent on reconnect if the link was down
  - a quote arrives even if the original is gone on the other phone
  - forwarding to an absent phone waits; forwarding a missing file ends as failed with "This file is no longer on this phone"
  - delete for both hides at once, is kept until `deleteGot`, cancels an unfinished transfer, and cannot delete the other person's messages
- [ ] Implement, tests pass, commit.

### Task 8: Name and logo

**Files:** `AndroidManifest.xml`, `res/drawable/ic_launcher_foreground.xml`, `ic_launcher_monochrome.xml`, `ic_stat_paas.xml`, `res/mipmap-anydpi-v26/ic_launcher.xml`, `res/values/colors.xml`, launch backgrounds, `Files.kt`, `main.dart`, `pubspec.yaml`; remove the default `mipmap-*/ic_launcher.png` (minSdk 29 always uses the adaptive icon)

- [ ] Draw the approved logo as vectors inside the 66 dp safe zone; label, titles, notification icon, `Download/Paas`, version `2.0.0+4`.
- [ ] `grep -rn "Offline Share" lib android/app/src` finds nothing. Build, and check the launcher icon in round and themed form on an emulator. Commit.

### Task 9: New screens

**Files:** Rewrite `lib/ui/*`; create `lib/ui/logo.dart`, `message_actions.dart`, `setup_screen.dart`; Test `test/ui_test.dart`

**Consumes:** Tasks 5-7. The look follows the mockups the user approved; do not start before that approval.

- [ ] Failing widget tests: Home shows nearby phones, chats with unread count and live transfer progress; an empty Home explains the first step; sharing in from another app still asks for a phone; long press offers Reply, Forward, Copy (text only), Delete; delete for both appears only on own messages and says saved files stay; ticks for waiting, sent, delivered and seen have different semantic labels; the battery guide shows once and can be skipped; every screen fits 320x568 at 2x text; pairing code, slow-link bar, voice and progress tests are carried over.
- [ ] Implement in light and dark, honouring reduced motion.
- [ ] Tests pass, `flutter analyze` is clean, screenshots of every screen from an emulator are shown to the user. Commit.

### Task 10: Final check on two phones

- [ ] All tests, analyze, release build named `Paas-2.0.0.apk`.
- [ ] Install over 1.2.0 on an emulator: chats and settings remain.
- [ ] With the user, on two phones: 1 GB file with 1.2.0, then with 2.0.0, same places, three runs each, record MB/s; swipe away during a transfer; walk out of range and back; reply from a notification; auto-connect; one phone still on 1.2.0.
- [ ] Report what was measured, including anything that did not improve.

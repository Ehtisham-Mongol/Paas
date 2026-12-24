# Paas: messenger redesign

Status: scope approved in chat, 2026-12-25. Items marked "my call" were not discussed one by one.

## Intent

Turn the Android app "Offline Share" into a daily messenger that works without internet. That it is for daily use by the user and people nearby is my reading, not something the user said.

## Goals

The user's five changes:

1. Notifications for sent and received messages.
2. Faster sending and receiving.
3. The connection survives closing the app.
4. A meaningful name and logo.
5. A completely new UI/UX.

Chosen from the suggestions: auto-connect to known phones, message actions (reply, forward, delete), seen ticks.

## Non-goals

QR connect, Files tab, search, sending folders or installed apps, fingerprint lock, iPhone, group chat, being findable at all times while closed.

## Anti-goals

- Losing existing chats, known phones or unfinished transfers when updating.
- Claiming a speed gain that was not measured on two real phones.
- Draining the battery when nothing is connected.

## Approaches

**Staying alive after closing**
- *Chosen:* the app's engine belongs to the Android foreground service while connected. Reuses the existing Dart code; costs the memory of one engine.
- Rewrite the engine in Kotlin inside the service: leaner, but throws away tested code.
- Be findable all the time: handier, but uses more battery. Offered; the user did not take it up.

**Speed**
- *Chosen:* overlap reading, encryption and sending, and hash while data moves. Keeps the encryption and file format.
- Several parallel sockets: more complex, and one direct Wi-Fi link is rarely limited by a single socket.
- Move the whole file path to Kotlin: fastest ceiling, largest rewrite. Revisit only if measurements show the Dart/Android crossing is the limit.

## Behaviour

### Notifications
- Received: sender, text (or kind and name of file), with a Reply action. Grouped per phone. Tapping opens that chat.
- Sent: when a message is delivered or a file finishes.
- Neither appears while that chat is on screen. Opening the chat clears them.
- Separate Android channels for messages (sound), sent (silent) and connection (silent).

### Speed
- Read ahead, encrypt and send concurrently with a bounded number of pieces in memory. Order on the wire is unchanged.
- SHA-256 is computed as data is read and written. After a resume, the part already transferred is hashed once.
- Chat and files start over Bluetooth as soon as phones are paired. The Wi-Fi link is set up meanwhile, then the session moves over without losing or repeating anything.
- Record MB/s before and after, on two phones, with the same 1 GB file.

### Staying connected
- Swiping the app away keeps the connection and running transfers.
- If the phones separate, reconnecting continues while the service runs. My call: search constantly for 3 minutes, then in short periodic bursts for 30 minutes, then stop with a notification.
- The permanent notification shows the connection and has Disconnect.
- If Android kills the process, the service restarts and reconnects to the same phone.
- A one-time, skippable guide opens the battery settings. Force stop always ends the connection.

### Auto-connect
- On opening, connect to a known phone nearby; the most recent chat wins if several are near.
- Works when the other phone has the app open or is itself trying to reconnect. A closed, unconnected app cannot be found.
- Both phones may see each other at once: the one with the smaller id connects, the other waits.
- After a manual Disconnect, no auto-connect until the app is opened again.

### Message actions (long press)
- Reply: quotes the original; tapping the quote jumps to it.
- Forward: to any known phone; waits until that phone is connected.
- Delete for me, and, for own messages, delete for both. Files already saved to Downloads stay, and the dialog says so.
- Copy, for text.

### Ticks
Clock = waiting, one tick = sent, two = delivered, two coloured = seen. Seen is sent only when the chat is open with the app in front.

### Name and logo
- "Paas" (Urdu: near). Whether the name is taken has not been checked.
- Logo: two upright rounded shapes, side by side, with a bright overlap. Adaptive, themed and notification versions.
- The Android application id, Bluetooth ids and data file stay the same, so the update installs over the old app and keeps chats. New files go to Download/Paas; old ones stay where they are.

### Look
Chats come first, with nearby phones in a row above. No bottom bar, since the Files tab is out; settings is an icon. The user sees mockups before screens are built.

## Constraints

- Android 10 and later, as now.
- New message types must be ignored safely by version 1.2.0; full speed and new features need the new version on both phones.
- Radios cannot be tested on an emulator; final checks need two phones.

## Left to the builder

Buffer sizes, animation details, exact wording, and the internal protocol for moving from Bluetooth to Wi-Fi.

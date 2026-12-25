# Paas

**Messages, photos and files between nearby Android phones, without internet.**

"Paas" (پاس) means "near" in Urdu. Two phones find each other over Bluetooth, then use a direct Wi-Fi link for speed. There is no account, no server and no mobile data.

![Paas screens in light and dark](docs/paas-screens.png)

## What it does

- **Chat and files:** text, photos, voice messages and files of any type.
- **Notifications:** you are told when a message arrives or is delivered, and you can reply from the notification.
- **Stays connected when closed:** the chat and running transfers go on after you swipe the app away.
- **Connects by itself:** phones you have paired before link up when they are near each other.
- **Message actions:** press and hold a message to reply, forward or delete it, for yourself or for both.
- **Ticks:** see when a message was sent, delivered and seen.
- **Resumes:** an interrupted file continues where it stopped.
- **Private:** the first time, both phones show the same 6-digit code to compare. Everything after that is encrypted.

## Install

You need Android 10 or newer on both phones. Download a file from [Releases](../../releases/latest):

| File | For |
|---|---|
| `Paas-2.0.0-arm64.apk` (17 MB) | 64-bit phones, which is most phones |
| `Paas-2.0.0.apk` (49 MB) | All phones, including older 32-bit ones |

Open it on the phone and allow installing from that source if Android asks. If you have Offline Share 1.2.0, install over it to keep your chats and known phones.

Some phone brands stop apps in the background. If the connection drops when Paas is closed, set its battery use to "Unrestricted" in Android's settings.

## Use

1. Open Paas on both phones and allow Bluetooth, nearby devices and notifications.
2. Tap **New** and choose the other phone.
3. Check that both phones show the same 6-digit code, then confirm.
4. Write a message or attach a file.

## How it works

| Part | Used for |
|---|---|
| Bluetooth LE | Finding phones nearby |
| Bluetooth L2CAP | Pairing, and chat until Wi-Fi is ready |
| Wi-Fi Direct | Fast transfers |
| X25519 | Agreeing on a key during pairing |
| AES-GCM | Encrypting messages and files |
| SHA-256 | Checking that each file arrived intact |

The screens and the transfer engine are written in Dart with Flutter. Bluetooth, Wi-Fi, notifications and the background service are written in Kotlin.

## Build it yourself

You need Flutter 3.50 or newer, the Android SDK and JDK 17.

```sh
flutter pub get
flutter test
flutter build apk --release
```

The app file is written to `build/app/outputs/flutter-apk/app-release.apk`. Release builds are signed with your own debug key, so a build from another computer cannot be installed over this one.

## Folders

| Folder | Contents |
|---|---|
| `lib/engine` | Encryption, pairing, connections and file transfer |
| `lib/ui` | Screens |
| `lib/data` | Saved chats, known phones and settings |
| `android` | Kotlin code |
| `test` | Tests |
| `docs` | Designs and plans |
| `app` | The older 1.1.0 version, kept for reference |

The top folder also holds **Blink** (`index.html`, `js`, `sw.js`), a separate web experiment that sends data from a screen to a camera with QR codes. It does not run from this repository as it is: its QR code library (the `vendor` folder) is not included.

## Known limits

- Android only, and two phones at a time.
- The new transfer code was about twice as fast in a simulation. The gain has not been measured on real phones yet.
- Paas uses more battery while connected.
- With a phone still on 1.2.0, seen ticks and "delete for both" do not work.

## Font

[Familjen Grotesk](assets/fonts/OFL.txt), under the SIL Open Font License.

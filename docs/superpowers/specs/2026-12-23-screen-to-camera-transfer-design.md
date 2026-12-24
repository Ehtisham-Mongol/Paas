# Screen-to-camera transfer: design

**Intent:** two people exchange messages, photos and files with no internet, Wi-Fi or Bluetooth, as fast as that allows.

**Constraints:** all radios off during use. Phones and laptops, in the browser. Devices face each other.

## Approaches
- **Screen to camera (picked):** no radio or cable, about 10-20 KB/s estimated. Needs line of sight.
- **Sound:** no line of sight needed, but only tens of bytes/s. Too slow for files.
- **USB cable:** fastest radio-free link, but needs a cable and is awkward between phones.
- **Direct Wi-Fi:** much faster, ruled out by the user: the Wi-Fi radio must be off.

## Behaviour
- **Send:** type a message or pick a photo/file; the screen loops a stream of QR codes until stopped.
- **Receive:** camera view with progress; then show the message or offer the file to save.
- One-way link: no acknowledgements. A fountain code lets the receiver finish from any sufficient set of frames.
- Data is compressed when that helps. Photos are shrunk by default, with an "original quality" option.
- SHA-256 check before anything is shown or saved.
- Optional passphrase: AES-GCM with a PBKDF2 key. Name and type are encrypted too.
- Installable, works offline after one online visit (camera access needs HTTPS or localhost).

## Non-goals
Sound, group chat, long distance, accounts, any server receiving user data.

## Builder's calls
- Plain HTML/JS modules without a build step; libraries vendored so nothing loads from a network.
- Adjustable speed and code density, because cameras differ.

# Offline Share: design

Status: manzoori ka intezar (draft, 2026-12-23)

## Maqsad

Do phones ke darmiyan messages, images aur bari files bhejna, internet, router ya SIM data ke baghair, jitni tez ho sake. Android aur iPhone dono par asli app.

User ne kaha: local chale, Bluetooth se jure, bari files + images + messages, tez speed, kuch extra features, dono platforms par app.
Baqi tamam faislay is document mein "mera faisla" hain aur badle ja sakte hain.

## Raaste jo dekhe gaye

1. **iPhone browser se:** muft, Mac nahi chahiye, lekin iPhone par features kam.
2. **Dono par app (user ne chuna):** poore features, lekin iPhone build ke liye macOS aur Apple signing chahiye.

Sirf Bluetooth se transfer rad kiya gaya: bari files ke liye bohat slow.

## Kaise bane ga (mera faisla)

- **Flutter:** ek code se dono apps ki screens, chat aur transfer engine.
- **Native hissa:** Bluetooth aur Wi-Fi ka code Android par Kotlin, iPhone par Swift.
- **Android build:** isi Windows PC par.
- **iPhone build:** GitHub Actions ke cloud Mac par, kyun ke Xcode sirf macOS par chalta hai.

## Connection

| Jora | Dhoondna | Tez transfer |
|---|---|---|
| Android - Android | Bluetooth LE | Ek Android local Wi-Fi banata hai, doosra jurta hai |
| Android - iPhone | Bluetooth LE | Hamesha Android Wi-Fi banata hai, iPhone jurta hai |
| iPhone - iPhone | Bluetooth LE | Apple ka peer-to-peer Wi-Fi (aakhri marhala) |

iPhone par koi app khud hotspot nahi bana sakti, is liye Android hi host hota hai.

1. Dono app kholte hain; qareeb ke phones list mein aate hain.
2. Dono screens par same 6-digit code dikhta hai; dono confirm karte hain.
3. Android Wi-Fi ka naam, password aur security certificate ka fingerprint Bluetooth se bhejta hai.
4. Doosra phone Wi-Fi se jurta hai. iPhone "Join" ki ijazat mangega.
5. Agar automatic join na ho to QR code / Wi-Fi settings se haath se join.
6. Wi-Fi na bane ya toot jaye to messages aur files Bluetooth LE par chalti rehti hain (slow).

## Transfer

- TLS-encrypted TCP; certificate ka fingerprint pairing ke waqt check hota hai.
- File tukron mein disk se seedha bheji jati hai, poori file memory mein nahi aati. App ki taraf se size limit nahi.
- Har file ka id, size aur SHA-256. Kaam `.part` file mein hota hai; hash milne par hi asli naam milta hai.
- Connection tootne par receiver apna offset batata hai aur transfer wahin se resume hota hai.
- Bhejne se pehle doosre phone ki khali jagah check hoti hai.
- Messages files se alag channel par, taake bari file ke dauran chat na ruke.

## Screens

- **Home:** qareeb ke phones aur purani chats.
- **Chat:** messages, image previews, file cards (progress, speed, baqi waqt, pause/cancel).
- **Connect:** code confirm, aur zaroorat par QR.
- **Settings:** phone ka naam, theme, jure hue phones, save location.

## Extra features

- Kai files ek saath; pause, cancel, resume
- Doosri apps se "Share" (dono platforms)
- Voice messages
- Dark mode
- Chat history sirf phone mein save

## Hadein

- iPhone par app background mein jaye to transfer ruk sakta hai; app dobara kholne par resume hoga. Android par notification ke saath jari rehta hai.
- iPhone kabhi kabhi internet ke baghair wale Wi-Fi ko chor kar doosre Wi-Fi par chala jata hai. Is liye auto-reconnect aur resume zaroori hissa hain, aur yeh sab se pehle test hoga.
- Automatic Wi-Fi join ke liye Apple ki "Hotspot Configuration" ijazat chahiye. Muft Apple ID par yeh milti hai ya nahi, confirm nahi hua. Na mile to QR se join.
- Emulator par Bluetooth/Wi-Fi ka asli test nahi hota; do asli phones chahiye.

Shamil nahi: group chat, calls, cloud backup, App Store / Play Store par publish karna.

## iPhone par install

- **Muft Apple ID:** Windows se Sideloadly jaise tool se. App 7 din baad expire hoti hai aur dobara install karni parti hai. Testing ke liye.
- **Apple Developer ($99/saal):** signing ek saal chalti hai; App Store bhi mumkin.

Mera faisla: muft se shuru, app theek chale to paid account par ghaur. Apple ID ka password user khud dalega.

## Marhale

1. Android app: pairing, chat, tez transfer, resume.
2. iPhone app: cloud build, Android se connection.
3. Extra features dono par.
4. iPhone - iPhone.

## Test

- Transfer engine (resume, hash, kharab data, bari files) ke automatic tests PC par, do local clients ke darmiyan.
- Asli phones par: connection, 1 GB+ file ki speed, transfer ke beech Wi-Fi band karna, background.
- Kamyabi: 1 GB file sahi hash ke saath pohnche, beech mein connection tootne ke bawajood, dono taraf.

# PS5Controller

An all-in-one iPhone tool for a jailbroken PS5: send payloads, run them in order, browse files, control the fan, use your phone as a controller, and install handy packages.

Original iOS app by [@mrcreator1](https://x.com/mrcreator1). [Android version](#android) by [Chokalp](https://github.com/Chokalp).

<p align="center">
  <img src="docs/images/menu.jpg" width="260" alt="Main menu">
</p>

## Features

- **Rotary menu.** Put a finger on a tile, drag it round the dial into *Connect Here*, and let go to open it.
- **Scan Network.** Auto detect your PS5 or ping its IP, then confirm before anything connects. If the ELF loader isn't running, the app tells you to jailbreak first.
- **ELF Uploader.** Send any `.elf` to the loader on port 9021.
- **Autoloader.** Build a list of ELFs, drag them into order, and add **time delays** (set the seconds yourself) between steps or before the first one.
- **FTP.** Browse the PS5's files with a built-in FTP client. Touch and hold a file for View, Download, Rename, Duplicate, Copy, Move, Delete and more.
- **Remote.** Use the phone as a PS5 controller. The app asks before starting the remote service (`ps5-client.elf`).
- **Essential Packages.** Recommended payloads come bundled in the app, one tap to send.
- **Fan Control.** Live CPU/SoC temperature, fan speed and target, with Eco, Normal, Ultra Cool and custom targets. A backup of the fan file is saved before every change, with Undo and Restore Original.

## Screenshots

<p align="center">
  <img src="docs/images/autoloader.jpg" width="220" alt="Autoloader with time delays">
  <img src="docs/images/packages.jpg" width="220" alt="Essential packages">
  <img src="docs/images/packages-more.jpg" width="220" alt="More packages">
</p>
<p align="center">
  <img src="docs/images/ftp.jpg" width="220" alt="FTP browser">
  <img src="docs/images/ftp-options.jpg" width="220" alt="FTP file options">
  <img src="docs/images/remote.jpg" width="220" alt="Remote prompt">
</p>

The ELF loader on the PS5 receiving a payload from the app:

<p align="center">
  <img src="docs/images/ps5-loader.jpg" width="420" alt="PS5 showing the ELF loader bootstrapping">
</p>

## How to install on iPhone (easy guide)

This app isn't on the App Store, so you install it yourself. This is called **sideloading**. It takes about 10 minutes and it's free.

**You need:** an iPhone on iOS 26.5 or newer, a computer (Windows or Mac), a USB cable, and your own Apple ID (the account you use for the App Store). If you're young, ask a parent or guardian before you start.

### Step 1: Download the app
Go to the [Releases page](https://github.com/bartektenDev/PS5Controller/releases/latest) and download **PS5Controller-1.0.ipa** to your computer. Only download it from this page.

### Step 2: Turn on Developer Mode on your iPhone
1. Open **Settings → Privacy & Security**.
2. Scroll to the bottom and tap **Developer Mode**.
3. Switch it **on**, then tap **Restart**.
4. After it restarts, tap **Turn On** and enter your passcode.

(Apple's own page about it: [Enabling Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device).)

### Step 3: Put the app on your iPhone
Pick **one** of these free tools. They sign the app with your Apple ID so your iPhone will run it.

| Tool | Works on | Good to know |
|------|----------|--------------|
| [Sideloadly](https://sideloadly.io) | Windows and Mac | Easiest to start with. Plug in the iPhone, drag the `.ipa` in, type your Apple ID, press **Start**. |
| [AltStore](https://altstore.io) | Windows and Mac | Can refresh the app for you automatically every week. [Help and FAQ](https://faq.altstore.io). |
| [SideStore](https://sidestore.io) | Windows, Mac and Linux | Like AltStore, but it refreshes without needing your computer. [Docs](https://docs.sidestore.io). |

### Step 4: Trust the app and open it
1. Open **Settings → General → VPN & Device Management**.
2. Tap your Apple ID under **Developer App** and tap **Trust**.
3. Open **PS5 Controller** from your home screen.
4. When it asks to find devices on your local network, tap **Allow**. The app can't find your PS5 without this.

### Good to know
- With a free Apple ID, the app stops opening after **7 days**. Just run the tool again to refresh it (AltStore and SideStore can do this for you).
- Sideloading tools may change the app's name slightly behind the scenes. That's normal.
- This app only works with a PS5 that is **already jailbroken**.

### Video help
Videos change often, so here are YouTube searches that show the newest tutorials:
- [How to sideload an IPA with Sideloadly](https://www.youtube.com/results?search_query=how+to+sideload+an+ipa+with+sideloadly)
- [How to install AltStore](https://www.youtube.com/results?search_query=how+to+install+altstore)
- [How to install SideStore](https://www.youtube.com/results?search_query=how+to+install+sidestore)
- [How to turn on Developer Mode on iPhone](https://www.youtube.com/results?search_query=how+to+turn+on+developer+mode+iphone)

## Getting started

1. Jailbreak your PS5 and start the ELF loader (port 9021).
2. Open the app, tap **Scan** and drag it into *Connect Here*, then pick your PS5.
3. Open any tool the same way.

### The ELF loader must listen on the network (read this if the app says "ELF loader not running")

Every payload the app sends goes to **TCP port 9021 on the PS5**, so a loader must accept connections there *from other devices*, not only from the console itself.

- The standard **elfldr** (ps5-payload-dev) listens on 9021 for the whole network. This is what the app needs. It is also in the Payload Manager repository.
- **OnionHEN** and **Payload Manager** run their own loaders bound to `127.0.0.1` only. They work on the console but refuse the phone. OnionHEN itself requires an external elfldr on 9021.
- The **etaHEN experimental build for 11.60** has no 9021 loader and puts FTP on 1337. Not supported.

**You do not need etaHEN or OnionHEN for this app.** After the jailbreak, only **elfldr** must be running: load it from Payload Manager or send it with your usual loader. kstuff-ng is normally already loaded on your console; the bundled copy is only for a console that does not have it yet, so do not send it a second time on the same boot. For FTP and Fan Control also send ftpsrv (FTP on 2121) and ps5upload (fan API on 9180) from the Packages screen. If elfldr is missing but Payload Manager is running on 8084, the Android app shows **Start ELF loader** on the Scan screen and installs and starts elfldr for you. After a reboot of the console, the loaders must be started again.

**Fan Control** talks to PS5 Upload, so send *PS5 Upload* from Essential Packages first, then on the PS5 open PS5 Upload → Settings and turn on **Allow other devices on the network**. Backups are saved over FTP, so start the FTP server too.

## Bundled packages

Payload Manager, kstuff-ng 1.04, FTP Server, ShadowMount+, PS5 Upload, BFpilot, Remote Service, Ghosttooth, GTA 6 Mods Loader, AirPlay, LiveShell and the YouTube mod (ytps5). They live in `PS5Controller/extras/` and belong to their respective authors.

## Android

A port of the iPhone app, in `android/` (Kotlin, Jetpack Compose), for Android 10 or newer. All the features above are there: Scan, ELF Uploader, Autoloader, Remote, FTP, Essential Packages and Fan Control. It was tested on a OnePlus 12 (Android 13) with a PS5 on firmware 11.60. Other phones and firmware versions are untested.

### Differences from the iPhone app

- A green **Sent** button in Packages shows what the app has already sent to the selected PS5.
- The Autoloader can also add the payloads that come with the app.
- Replacing a file over FTP uploads to a temporary file first, so a failed upload keeps the old file. The PS5 needs room for both.
- Copy, Duplicate and Download are refused when the phone does not have enough free space.
- The fan's original setting is read back before it is kept, and only the newest 20 dated backups are kept.

### Install

Build the APK (below), copy `android/app/build/outputs/apk/debug/app-debug.apk` to your phone, open it, and allow installing from that source.

### Fan control setup

Fan control needs PS5 Upload running on the PS5.

1. After the jailbreak, start the ELF loader, then send **PS5 Upload** from Packages in the app.
2. On the PS5, open PS5 Upload → Settings → turn on **Allow other devices on the network**. Only do this on a network you trust.
3. Send **FTP Server** from Packages. The app needs it to back up your fan setting before any change.
4. In the app, open **Fan**.

The fan is real hardware: try a slightly cooler target first, and keep the console ventilated.

### Build the APK

You need JDK 17 and the Android SDK (platform 37.1). Set `ANDROID_HOME` (or `sdk.dir` in `android/local.properties`), then:

```
cd android
./gradlew :protocol:test assembleDebug
```

## Build (iOS)

Open `PS5Controller.xcodeproj` in Xcode (iOS 26.5 or newer), choose your own signing team and bundle identifier, and run it on your iPhone.

## Notes

Made for use on your own console. The app only talks to the address you choose, and nothing connects until you confirm.

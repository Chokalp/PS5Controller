# PS5Controller

An all-in-one iPhone tool for a jailbroken PS5: send payloads, run them in order, browse files, control the fan, use your phone as a controller, and install handy packages.

Developed by [@mrcreator1](https://x.com/mrcreator1)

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

## Getting started

1. Jailbreak your PS5 and start the ELF loader (port 9021).
2. Open the app, tap **Scan** and drag it into *Connect Here*, then pick your PS5.
3. Open any tool the same way.

**Fan Control** talks to PS5 Upload, so send *PS5 Upload* from Essential Packages first, then on the PS5 open PS5 Upload → Settings and turn on **Allow other devices on the network**. Backups are saved over FTP, so start the FTP server too.

## Bundled packages

Payload Manager, kstuff 1.15, FTP Server, ShadowMount+, PS5 Upload, BFpilot, Remote Service, Ghosttooth, GTA 6 Mods Loader, AirPlay, LiveShell and the YouTube mod (ytps5). They live in `PS5Controller/extras/` and belong to their respective authors.

## Build

Open `PS5Controller.xcodeproj` in Xcode (iOS 26.5 or newer), choose your own signing team and bundle identifier, and run it on your iPhone.

## Notes

Made for use on your own console. The app only talks to the address you choose, and nothing connects until you confirm.

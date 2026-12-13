# Android port of PS5Controller

## Decisions
- Personal use only, installed as an APK. The source is GPL v3; so is this port.
- Kotlin and Jetpack Compose. All logic without a screen (network, fan safety checks, backup order, queue) goes in a plain Kotlin module `protocol` (testable without a phone). Only screens go in `app`.
- Look as close to the iOS app as possible, including the rotary menu and animated background.
- Behaviour copies the iOS app. The Swift files in `../PS5Controller/` are the specification.
- The 12 payloads listed in `EssentialsScreen.swift` bundled in the APK, taken from `../PS5Controller/extras/` (not `ftpsrv-ps4.elf`).
- The controller disconnects when the app leaves the foreground.
- Phone: OnePlus 12, ColorOS 17 (Android 17). Request `ACCESS_LOCAL_NETWORK` when targeting SDK 37.
- PS5: firmware 11.60. 13.60 is a goal but stays "untested" until each payload is checked. The console must not be updated without the owner deciding to.
- Build without Android Studio or an emulator. JDK and SDK installed under the home folder; disk space is tight (about 5 GB free at the start).

## Roles
- Supervisor (main session, Fable): hands out one step at a time, reviews, commits.
- `ps5-coder` (Sonnet): writes the code.
- `ps5-tester` (Opus): tests and audits.

A step is done when the tester says PASS, the APK is built, and the owner confirms it works on the real PS5 (for step 0: the APK installs and opens on the phone). Then one commit on branch `android`. Never push.

## Steps
| # | Step | Swift reference |
|---|------|-----------------|
| 0 | Toolchain, project skeleton, empty APK that installs | |
| 1 | Main menu and Find PS5 | MainShell, MainMenuScreen, ScanScreen, PS5Detector, ConsoleLink |
| 2 | Send payloads and bundled packages | ELFSender, ConsoleLink, ELFUploaderScreen, EssentialsScreen |
| 3 | Controller | ConsoleLink, PS5ControllerApp, ControllerScreen, ControllerParts, PadSender, Ghostpad, RemoteGate |
| 4 | Queue | Autoloader, AutoloaderScreen |
| 5 | FTP | FTPClient, FTPBrowser, FTPScreen, FTPSheets |
| 6 | Fan control | FanController, FanWeb, FanStore, FanScreen |

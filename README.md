<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="MeiSound icon">
</p>

<h1 align="center">MeiSound</h1>

<div align="center">
  
![Version](https://img.shields.io/github/v/release/stickpin/MeiSound)
![Downloads](https://img.shields.io/github/downloads/stickpin/MeiSound/total)

</div>

<p align="center">A small macOS menu bar app for per-app volume and output routing, with a second output device. No audio driver.</p>

## Download

Download the latest `MeiSound-x.y.z.zip` from the [Releases](../../releases/latest) page, unzip it and move `MeiSound.app` to Applications. The app isn't signed with an Apple Developer ID, so see [Opening an unsigned build on another Mac](#opening-an-unsigned-build-on-another-mac) the first time you open it. Changes in each version are listed in the release notes.

## Features

- Per-app volume and mute, and per-app output: output 1, output 2 or both. Built on Core Audio process taps, so nothing needs to be installed besides the app.
- System section:
  - Output 1: the macOS default output, with volume and mute.
  - Output 2: any other device, playing only the apps you send to it. Volume, and a button to turn it off.
  - Microphone: the macOS default input, with volume and mute.
  - System sounds: follow output 1, follow output 2 or stay on a specific device, with the alert volume.
  - Swap button to swap output 1 and output 2.
- Favorites on top, reordered by dragging, plus an "Also playing" list for other apps that are playing sound.
- Output pickers that show the device icon; choosing a device sets it as the macOS default (output 1 and microphone).
- Bluetooth: paired devices that aren't connected show up in the output pickers, so you can connect them from MeiSound. Devices you don't use can be hidden from that list.
- Shortcuts for output 1, output 2, microphone and system sounds: the Mac volume keys or your own key combinations. Also shortcuts to swap the outputs and to open MeiSound.
- Volume popup in the style of the macOS one, under the menu bar icon. Optionally replaces the macOS volume popup for the volume keys.
- Volume step: 2%, 5%, 1/16 (like macOS) or 10%. Hold ⌥⇧ with the volume keys for quarter steps.
- Optional feedback click when the volume changes.
- Menu bar icon that follows output 1: mute, volume level, or the device's icon.
- Devices: short names, custom icons, and hiding devices from the pickers.
- Software volume for devices that have no volume control of their own.
- Optional, per USB speaker: "Wake speakers after a long mute". Some USB speakers stay silent after a long time muted; with this on, MeiSound sends them a short mute and unmute after you unmute them.
- Right-click the menu bar icon for Settings, About and Quit.
- Launch at login.
- Only one copy runs at a time; opening a second one says so.

## Requirements

- macOS 14.2 or later (Core Audio process taps).
- Xcode command line tools (Swift 5.9 or later) to build.
- Permissions macOS asks for:
  - **System Audio Recording**, the first time an app is routed or its volume is changed.
  - **Accessibility**, only to use the Mac volume keys for output 2 or to replace the macOS volume popup.
  - **Bluetooth**, to list and connect paired devices.

## Build from source

```bash
scripts/build-app.sh          # release build: build/MeiSound.app
scripts/build-app.sh debug    # debug build
open build/MeiSound.app
```

To keep it, drag `MeiSound.app` into `/Applications`.

The version is in the `VERSION` file. `scripts/build-app.sh` writes it into the app (CFBundleShortVersionString) and derives the build number from it (major×10000 + minor×100 + patch).

## Opening an unsigned build on another Mac

The app is not signed with a Developer ID, so macOS may refuse to open it after it is downloaded or copied over. Either:

- Run these in Terminal, then open the app:

  ```bash
  xattr -cr /Applications/MeiSound.app
  codesign --force --deep --sign - /Applications/MeiSound.app
  ```

- Or try to open it once, then go to System Settings › Privacy & Security and click **Open Anyway**.

## How it works

- An app left at 100% on output 1 is not touched at all.
- Changing an app's volume, muting it, or sending it to output 2 creates a muting process tap for it. The taps for each output are mixed in a private aggregate device for that output, with each app's volume.
- Settings are stored in `~/Library/Application Support/MeiSound/settings.json`.

## Layout

- `Sources/MeiSound/Audio` – Core Audio helpers, devices and volume, process list, tap engine
- `Sources/MeiSound/Model` – settings and app state (routing, shortcuts)
- `Sources/MeiSound/UI` – menu bar popup, Settings window, volume popup
- `Sources/MeiSound/System` – menu bar item, global shortcuts, volume keys, Bluetooth, alert volume
- `Resources/AppIcon.icon` – the app icon (Icon Composer document: light and dark fill, symbol layer drawn by `scripts/make-icon.swift`)
- `scripts` – app bundle build, install and icon layers

## Limitations

- Two outputs: output 1 (the macOS default) and output 2. No third output.
- App volume goes from 0 to 100%. No boost above 100% and no equalizer.
- The microphone is the system input only; there is no per-app microphone routing.
- Apps are grouped by the app you see: a browser's helper processes count as the browser, so all its tabs share one volume and output.
- Audio that macOS doesn't allow to be tapped can't be routed or changed.
- Routed audio passes through MeiSound's mixer, which adds a little latency compared with playing directly.
- Software volume (for devices without their own volume control) is applied in MeiSound's mixer, so it covers app audio but not system alert sounds.
- Builds are ad-hoc signed and not notarized. macOS may ask for the audio permission again after an update, and may refuse to open a copied build until it is allowed in System Settings › Privacy & Security.
- Builds are for the Mac's own architecture (Apple silicon on an Apple silicon Mac); there is no universal build yet.

---

Copyright © 2026 Jacob Berelman. Released under the [MIT License](LICENSE).

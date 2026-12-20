# epson-scanner

`Escan.app` is a small macOS app that scans from an **Epson Stylus Photo PX710W**
(sold as Artisan 710 in the US) over Wi-Fi, with no Epson driver installed.

The printer does not support AirScan/eSCL, so macOS cannot scan from it natively. It
does accept Epson's proprietary network scan protocol on TCP port 1865, and the app
speaks that protocol directly.

## Install

Requires macOS with the Swift toolchain (SwiftPM, no Xcode project).

```sh
make build      # builds the Swift package
make app        # assembles packages/escan-mac/build/Escan.app
make install    # copies Escan.app into /Applications
```

The app is signed ad hoc by default; set `SIGN_IDENTITY` to a real identity to keep the
local-network permission across rebuilds.

An ad hoc rebuild changes the app's signature, so macOS may ask for Local Network
permission again, or silently refuse the scanner. To allow the app again, open System
Settings › Privacy & Security › Local Network, switch Escan on (remove it and relaunch
the app if it is missing), then press Retry in the app.

## Usage

Open Escan.app, run a preview, pick the area, resolution, mode and output folder, then
scan. Output is PDF, JPEG or PNG. Settings are in the app's Settings window.

Whole-glass scans at 1200/2400 dpi are held in memory before saving (about 1.7 GB of
RGB data at 2400 dpi); prefer a smaller area at those resolutions.

## Development

```sh
make test
make lint
```

Unit tests use a scripted fake scanner, so no hardware is needed. See `CLAUDE.md` for
the protocol and architecture notes. The earlier Go CLI is recoverable from git history
at commit `04da4b3`.

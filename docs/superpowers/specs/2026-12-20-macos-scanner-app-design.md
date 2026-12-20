# Native macOS scanner app — design

## Intent

`escan` (Go CLI, `packages/escan`) scans from the Epson Stylus Photo PX710W over Wi-Fi and
works. The owner wants a native macOS app instead of a terminal command: every setting the
CLI has becomes a control in a window, and a quick **preview** of the glass comes before the
real scan, so the owner can check that the right document is on the glass and that it is
placed correctly. Once the app works, the Go code is removed.

The preview is for checking only. If it shows a problem, the owner fixes the document on
the glass and previews again; nothing is cropped or adjusted from the preview.

## Goals

- A SwiftUI macOS app that talks to the scanner directly (TCP 1865, the protocol documented
  in `CLAUDE.md`), with no Go, no helper binary and no Epson driver.
- Every CLI setting is available: resolution, mode, area (paper or custom width/height),
  output format, JPEG quality, gamma, host, network timeout. The file name argument is
  replaced by an output folder.
- Preview: a fast whole-glass scan shown in the window, with the area that Scan will capture
  outlined on top.
- Scan saves straight to a folder chosen once, as `scan-<yyyyMMdd>-<HHmmss>.<ext>`, with a
  "Show in Finder" link. No save dialog.
- Progress and Cancel for both preview and scan; a cancelled scan saves nothing and stops
  the scanner cleanly (CAN at the next block).
- The Go CLI is deleted at the end, and the docs describe the app.

## Non-goals

- Cropping, dragging a selection, rotating or adjusting the image from the preview. The
  protocol supports an X/Y offset, but the area stays anchored at the top-left corner, as in
  the CLI.
- Multi-page PDFs, batch scanning, OCR.
- Other scanner models, scanner discovery (Bonjour browsing), USB.
- Reading the CLI's `~/.config/escan/config.yaml` or `ESCAN_*` variables.
- App Store distribution, sandboxing, notarization. It is a personal tool built from source.
- Lifting the in-memory limit: the whole image is still buffered before encoding.

## Anti-goals

- A preview that is slow enough to discourage using it: it must stay at 75 dpi.
- A window that looks frozen during the lamp warm-up: there is always a visible state
  (warming up, progress percentage) and a Cancel button.
- Leaving the scanner mid-scan with its head away from home: cancel and app quit send CAN
  and unlock.

## Constraints

- Machine: macOS 27, Swift 6.4, Xcode installed but `xcode-select` points at the Command
  Line Tools. The build must work with `swift build` / `swift test` from the Command Line
  Tools, without needing an Xcode project.
- The protocol is exactly the one in `CLAUDE.md` and `packages/escan/internal`. The Go code
  is the reference for the port, including its edge cases (reply-length framing, partial
  replies, lamp warm-up retry, block error flags, CAN handling, bed clamping).
- macOS asks for Local Network permission the first time the app connects; the app bundle's
  `Info.plist` needs `NSLocalNetworkUsageDescription`.

## Approaches

- **A. Rewrite everything in Swift (chosen).** SwiftUI app plus a Swift port of the
  transport, the ESC/I sequence and the image/PDF writers, with the Go tests ported. One
  language and toolchain, and the only option that lets the Go code be deleted. Cost: about
  600 lines of protocol code to rewrite, low risk because tests and `CLAUDE.md` pin it down
  byte by byte.
- **B. SwiftUI on top of the Go packages built as a C library (cgo `c-archive`).** Reuses
  working code but keeps Go, plus a fragile Go/Swift build bridge. Rejected: it works
  against removing Go.
- **C. SwiftUI driving the bundled `escan` binary.** Quickest first window, but the CLI would
  need new machine-readable output for previews and progress, errors would arrive as log
  text, and cancelling means signalling a child process. Rejected: Go stays forever.

The owner chose A.

## Design

### Package layout

A Swift package at `packages/escan-mac` (builder's call on the exact name), with:

- `EscanKit` library target: the protocol and the writers, with no UI. Holds everything
  that is tested without hardware.
  - Transport: the "IS" framing over a TCP connection (Network framework or plain sockets,
    builder's call), greeting, lock/unlock, reply-length requests, joining partial
    replies, keeping over-delivered bytes, per-exchange timeout.
  - ESC/I: identify (`FS I`, `ESC f`), gamma upload, `FS W` parameter encoding, `FS G`
    with warm-up polling via `FS F`, block reading with error flags, CAN on cancel.
    Cancellation uses Swift structured concurrency (task cancellation checked at block
    boundaries) in place of Go's context.
  - Geometry: paper sizes in mm (A4 210×297, A5 148×210, A6 105×148, Letter 215.9×279.4,
    Whole glass = device bed), mm→pixels at a DPI, clamped to the bed, as `scanParams` does.
  - Output: raw rows → PNG, JPEG (quality 1–100), single-page PDF with the JPEG embedded
    (Core Graphics / ImageIO allowed; the hand-written PDF is not required), all carrying
    the scan DPI so the page size is right.
- `Escan` executable target: the SwiftUI app.
- `EscanKitTests`: ports of every Go test (fake scanner with warm-up and CAN, the exact
  VueScan `FS W` bytes for 300 dpi A4, gamma table endpoints, transport framing and split
  replies, output encoding), using Swift Testing.
- A root `Makefile` target assembles `Escan.app` from the built executable plus an
  `Info.plist` (bundle id, `NSLocalNetworkUsageDescription`, minimum macOS) and signs it
  ad hoc, so it can be dragged to `/Applications`. Targets: `app`, `test`, `lint`,
  `install` (copies to `/Applications`), `clean`.

### App behaviour

- **Connection.** The app identifies the scanner on launch, on Retry, and at the start of
  every preview or scan. Each operation opens its own connection, locks, works, unlocks and
  closes, as the CLI does. There is no background polling, so the scanner is never held
  while idle. The status bar shows the product name and state (ready, busy, scanning, not
  reachable) and the host.
- **Settings in the side panel** (dropdowns where the values are a fixed list):
  - Resolution: 75, 150, 300, 600, 1200, 2400 dpi (default 300).
  - Mode: Color, Gray (default Color).
  - Area: A4, A5, A6, Letter, Whole glass, Custom (default A4). Custom shows Width and
    Height fields in mm; both must be > 0.
  - Format: PDF, JPEG, PNG (default PDF).
  - JPEG quality: slider 1–100 (default 85), shown only for PDF and JPEG.
  - Advanced (collapsed): Gamma, number > 0 (default 2.2).
- **Settings window (⌘,):** scanner host or IP (default `EPSONPX710W.local`), network
  timeout menu (30 s, 1 min, 2 min, 5 min; default 2 min), save folder (default
  `~/Documents/Scans`, created if missing).
- All settings persist between launches (`UserDefaults`); first launch uses the defaults
  above, which are the CLI's.
- **Preview.** Whole glass at 75 dpi, color, with the current gamma. The image replaces
  the placeholder and stays until the next preview. The chosen area is drawn on top as a
  dashed box from the top-left corner, labelled with its size, and follows changes to Area,
  Width and Height at once, without a new preview.
- **Scan.** Uses the side-panel settings. When done, writes
  `scan-<yyyyMMdd>-<HHmmss>.<ext>` into the save folder (adding `-2`, `-3`… if the name
  exists), then shows a "Saved <name>" banner with "Show in Finder".
- **While busy** (preview or scan): settings and both buttons are disabled; an overlay on
  the preview area shows "Warming up the lamp…" while the scanner reports warm-up, then
  "Scanning at N dpi… P%", a progress bar and Cancel.
- **Cancel** sends CAN at the next block boundary; nothing is saved, and the previous
  preview stays. Quitting during a scan does the same before the app exits.
- **Errors.** Connection failure → "Scanner not reachable" state with Retry and Open
  Settings…; Preview and Scan stay disabled until Retry succeeds. A failure or cancel during
  preview or scan → a banner ("Scan failed: <reason>. Nothing was saved." / "Scan
  cancelled. Nothing was saved."), dismissable, previous preview kept. A save failure (folder
  not writable) → the same banner with the reason.

### Removing Go

Last step, after the owner has confirmed a real preview and scan on the device: delete
`packages/escan`, replace the Go targets in the root `Makefile`, drop the Go entries from
`.gitignore`, and rewrite `README.md` and `CLAUDE.md` for the app. The protocol notes in
`CLAUDE.md` (transport, ESC/I sequence, how the protocol was established) stay, pointing at
the Swift sources instead of the Go ones.

## Screens

A single main window: the preview on the left, settings and the Preview / Scan buttons on
the right, a scanner status bar on top and the save folder at the bottom, plus a small
Settings window. The approved wireframe shows each state.

**Kind:** desktop

**Mocks:** `docs/superpowers/specs/2026-12-20-macos-scanner-app-design-screens.html`

- **UI-1**: The layout follows the approved wireframe
- **UI-2**: Before any preview, the preview area shows a placeholder telling the owner to place the document in the top-left corner and click Preview
- **UI-3**: Resolution, Mode, Area and Format are dropdown menus listing exactly the values in this spec
- **UI-4**: Choosing Custom in Area shows Width and Height fields in mm, and other areas hide them
- **UI-5**: The JPEG quality slider shows only when Format is PDF or JPEG
- **UI-6**: Gamma sits under a collapsed Advanced disclosure in the side panel
- **UI-7**: During a preview the overlay reads "Warming up the lamp…" while the lamp warms up, then shows a percentage and progress bar
- **UI-8**: During a preview or scan, all settings and the Preview and Scan buttons are disabled and a Cancel button is shown
- **UI-9**: After a preview, the whole-glass image fills the preview area with a dashed box for the chosen area, labelled with its size in mm
- **UI-10**: Changing Area, Width or Height moves the dashed box at once without a new preview
- **UI-11**: After a scan, a banner names the saved file and offers Show in Finder, which reveals it in Finder
- **UI-12**: When the scanner cannot be reached, the status bar reads "Scanner not reachable" with Retry, the preview area explains the cause with Retry and Open Settings…, and Preview and Scan are disabled
- **UI-13**: A failed or cancelled preview or scan shows a dismissable banner saying nothing was saved, and the previous preview stays
- **UI-14**: The footer shows the save folder with a Change… link
- **UI-15**: The Settings window (⌘,) holds scanner host or IP, network timeout and save folder
- **UI-16**: The status bar shows the scanner's product name and state (ready, busy, scanning) and the host

## Calls made without the owner

- **Signing:** ad hoc by default, with an optional signing identity variable in the
  Makefile (e.g. `SIGN_IDENTITY`) for an Apple Development certificate. Local Network
  permission is tied to the signature, so an ad hoc rebuild may ask for it again; the README
  says so and how to re-allow the app in System Settings › Privacy & Security › Local
  Network.
- **High resolutions on large areas:** scan anyway, no warning UI, as the CLI does. The
  README keeps the memory note (a whole-glass scan at 2400 dpi is about 1.7 GB of RGB data,
  more while encoding; prefer a smaller area there).
- **Order of work:** removing Go is a separate, last task, done only after the owner
  confirms a real preview and scan on the device.

## Left to the builder

- Exact package and target names, the bundle id, minimum macOS version (anything that runs
  on macOS 27 and builds with the Command Line Tools).
- Network framework vs BSD sockets for the transport; how the app's state is modelled.
- How the hand-written PDF is replaced (Core Graphics PDF context or keeping a minimal
  hand-written PDF), as long as the PDF opens in Preview at the right physical size.
- The app icon (a plain one is fine) and the lint tool for Swift (`swift format` lint is
  enough).

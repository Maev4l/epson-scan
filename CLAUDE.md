# epson-scanner

macOS app (`packages/escan-mac`, Swift package, no Xcode project) that scans from an Epson
Stylus Photo PX710W (Artisan 710, USB PID 0852) over Wi-Fi. The device has no eSCL/AirScan; it
only exposes Epson's proprietary network scan protocol on TCP 1865. Bonjour advertises it as
`_printer._tcp` under `EPSONPX710W.local`.

## Layout

- `packages/escan-mac/Sources/EscanKit`: protocol and model library. `Transport` ("IS" packet
  framing on port 1865: greeting, lock/unlock, reply-length), `ESCI` (ESC/I "FS" extended command
  sequence: identify, gamma, FS W, FS G, blocks), `ScannerService`, `ScanSession`,
  `ScanSettings`, `Geometry`, `AreaEditing`, `Output` (raw rows -> PNG / JPEG / single-page PDF, JPEG embedded
  as DCTDecode).
- `packages/escan-mac/Sources/Escan`: SwiftUI app (main window, preview, settings).
- Root `Makefile`: `build`, `test`, `lint`, `app` (hand-assembled bundle), `install`, `clean`.

## How the protocol was established

Recovered from VueScan, which supports this scanner: its log (`~/Pictures/VueScan/vuescan.log`)
records every ESC/I command and reply byte-for-byte; the network framing was then confirmed by
probing the device. A full Ghidra decompile of VueScan timed out and was not needed. Byte values
in the FS W encoder match VueScan's 300 dpi A4 FS W block exactly (covered by a test).

### Transport (big-endian)

- Header, 12 bytes: `"IS"`, cmd u16, `00 0C`, payload size u32, `00 00`.
- Requests that need a reply (cmd `0x2000`) prefix the payload with u32 payload length and
  u32 **reply length**; the scanner sends back exactly that many bytes, never more. An empty
  `0x2000` request pulls further reply bytes (used for every scan block).
- On connect the scanner sends a greeting packet first. Lock = cmd `0x2100` payload `01`
  -> reply `06`. Unlock = `0x2101`.

### ESC/I sequence (little-endian fields)

1. `FS I` (0x50 bytes): optical dpi @4, min @8, max @12, bed pixels @20, bed lines @24 (2400 dpi base,
   20400 x 28080 = 215.9 x 297.2 mm). `ESC f` product string at reply offset 30..46.
2. Gamma: per channel `ESC z` -> `06`, then 257 bytes (`'R'|'G'|'B'`, or `'M'` for gray, + 256-entry
   table) -> `06`. Gamma is done on-device to keep ADC precision.
3. `FS W` -> `06`, then 64-byte params: xres, yres, x, y, width, height (u32, pixels at dpi),
   color (`0x13` RGB / `0x00` gray), depth 8, option 0, mode 1, lines/block 8, gamma `03`
   (user tables), brightness 0, color correction `0x80`.
4. `FS G` -> 14-byte header: STX, status, block size, full-block count, last block size.
   Status bit `0x80` on the first FS G = lamp warming up: poll `FS F` (16 bytes) until byte 0
   bit `0x02` clears, then retry FS G.
5. Read each block as size+1 bytes (last byte = error flags, `0x80` fatal, `0x10` cancel
   requested by the device). Send `06` to get the next block, or `18` (CAN) to cancel; no ACK
   after the final block.

## Decisions

- Single-model tool: resolutions are hard-coded (75–2400) instead of parsed from ESC i.
- Whole image is buffered in memory before encoding (fine up to 600 dpi A4; documented limit).
- A cancel sends CAN at the next block boundary and stops the scan without saving.
- `ScanSession` (`@MainActor @Observable`, no SwiftUI) is the model behind the window; it talks to
  the scanner only through the `ScannerService` protocol, so tests use a scripted fake and need no
  hardware. `NetworkScannerService` opens one connection per operation (the scanner is locked while
  connected), over `NWConnection` with a timeout on every connect/read/write.
- The Custom scan area has a position (`customXMM`/`customYMM`, mm from the glass's top-left) as well
  as a size. `ScanArea.rectMM` is the single source for the scanned region, the preview outline and
  validity (clipped to the bed, nil if invalid). The preview drags/resizes it through
  `ScanSession.moveArea`/`resizeArea` (pure math in `AreaEditing`, whole-mm snapping, 5 mm minimum
  side); only Custom is draggable and not while busy. Old saved settings without a position decode
  to 0,0. A successful preview that replaces an earlier image resets `settings.area` to the
  `ScanSettings()` default (saved) when the image arrives; the first preview, a cancelled or failed
  preview and a scan keep the area.
- `ScanSettings` is persisted as one JSON value; defaults: 300 dpi, color, A4, PDF, gamma 2.2, host
  `EPSONPX710W.local`.

# Native macOS Scanner App Implementation Plan

> Built with /butler:build.

**Goal:** A SwiftUI macOS app (`Escan.app`) that previews and scans from the Epson PX710W over
Wi-Fi, replacing the Go CLI, which is deleted at the end.

**Architecture:** A Swift package at `packages/escan-mac` with two targets: `EscanKit` (transport,
ESC/I, geometry, output writers and the observable `ScanSession` model, no SwiftUI, all tested
without hardware) and `Escan` (the SwiftUI app). The root `Makefile` drives both the Go and the
Swift code until the last task removes Go, and assembles and signs the `.app` bundle.

**Tech Stack:** Swift 6.4 (language mode 6), SwiftUI, Observation, Network framework, ImageIO /
Core Graphics, Swift Testing, `swift format`. No third-party dependencies.

**Spec:** docs/superpowers/specs/2026-12-20-macos-scanner-app-design.md

## Checks

- `make test`
- `make lint`
- `make build`
- `make app` (created by Task 7)

## Global Constraints

- Builds and tests with the Command Line Tools only (`swift build`, `swift test`); no Xcode project.
- `Package.swift`: `swift-tools-version: 6.0`, `platforms: [.macOS(.v15)]`, Swift 6 language mode.
- The Go code under `packages/escan/internal` is the reference for every protocol detail; byte
  values must match it (and `CLAUDE.md`).
- Defaults (= the CLI's): 300 dpi, Color, A4, PDF, JPEG quality 85, gamma 2.2, host
  `EPSONPX710W.local`, timeout 2 min, save folder `~/Documents/Scans`.
- Resolutions: 75, 150, 300, 600, 1200, 2400. Modes: Color, Gray. Areas: A4, A5, A6, Letter,
  Whole glass, Custom. Formats: PDF, JPEG, PNG. Timeouts: 30 s, 1 min, 2 min, 5 min.
- Paper sizes in mm: A4 210×297, A5 148×210, A6 105×148, Letter 215.9×279.4.
- File names: `scan-<yyyyMMdd>-<HHmmss>.<ext>` with ext `pdf`, `jpg`, `png`; `-2`, `-3`… when taken.
- Preview: whole glass, 75 dpi, color, current gamma.
- Code and comments in English; comments explain why, not how.
- Do not edit `README.md` or `CLAUDE.md` in any task: the final review updates them.

## Review Focus

- Scanner locked by another computer: the lock reply is not `06` → a readable "in use by another
  computer" message, not a hang (Task 1 `openReportsLockRefused`, Task 5 `connectFailureMarksUnreachable`).
- Wi-Fi drops mid-scan (read timeout): a "Scan failed" banner, no partial file in the folder, the
  previous preview kept (Task 5 `scanFailureKeepsPreviewAndSavesNothing`).
- Save folder missing or not writable: missing is created; not writable gives a failed banner with
  the reason (Task 3 `writeCreatesMissingFolder`, Task 5 `unwritableFolderShowsFailedBanner`).
- Two scans in the same second: the second gets `-2` instead of overwriting (Task 3
  `nextURLAddsSuffixWhenTaken`).
- Host changed in Settings: the status is checked again against the new host, and the next
  operation uses it (Task 5 `changingHostRechecksStatus`).

---

### Task 1: Swift package, transport and checks

**UI items:** none
**Depends on:** none

**Files:**
- Create: `packages/escan-mac/Package.swift`
- Create: `packages/escan-mac/Sources/EscanKit/Transport.swift`
- Create: `packages/escan-mac/Sources/EscanKit/TCPStream.swift`
- Create: `packages/escan-mac/Sources/Escan/EscanApp.swift` (placeholder `@main` SwiftUI app with an empty window, so the executable target builds; Task 6 replaces it)
- Create: `packages/escan-mac/Tests/EscanKitTests/ScriptedStream.swift`
- Create: `packages/escan-mac/Tests/EscanKitTests/TransportTests.swift`
- Modify: `Makefile` (targets `build`, `test`, `lint`)
- Modify: `.gitignore` (add `packages/escan-mac/.build/`, `packages/escan-mac/.swiftpm/`)

**Interfaces:**
- Produces:
  - `public protocol ByteStream: Sendable { func send(_ bytes: [UInt8]) async throws; func receive(exactly count: Int) async throws -> [UInt8]; func close() async }`
  - `public final class TCPStream: ByteStream` with `public static func connect(host: String, port: UInt16, timeout: Duration) async throws -> TCPStream`; every send/receive fails with `TransportError.timedOut` after `timeout`.
  - `public protocol Transactor: Sendable { func transact(_ payload: [UInt8], replyLength: Int) async throws -> [UInt8] }`
  - `public actor ScannerConnection: Transactor` with `public static let defaultPort: UInt16 = 1865`, `public static func open(host: String, timeout: Duration) async throws -> ScannerConnection` (TCP + handshake), `public static func open(stream: any ByteStream) async throws -> ScannerConnection` (greeting + lock on an existing stream), `public init(stream: any ByteStream)` (no handshake), `public func close() async` (best-effort unlock, then close).
  - `public enum TransportError: Error, Equatable, LocalizedError { case unreachable(host: String, reason: String), timedOut, lockRefused(reply: [UInt8]), badHeader([UInt8]), packetTooLarge(Int), invalidReplyLength, connectionClosed }`. `lockRefused`'s description contains "in use by another computer".

- [ ] **Step 1: Create the package skeleton and Makefile wiring**

`Package.swift` declares library `EscanKit`, executable `Escan` (depends on `EscanKit`), test target
`EscanKitTests`. Makefile, keeping the Go commands and adding (with `MAC := packages/escan-mac`):
`build` → also `swift build --package-path $(MAC)`; `test` → also `swift test --package-path $(MAC)`;
`lint` → also `swift format lint --strict --recursive $(MAC)/Sources $(MAC)/Tests`.
Run: `make build` — Expected: both builds succeed.

- [ ] **Step 2: Write the failing tests** (`ScriptedStream` is a fake `ByteStream` that records every
sent byte and returns queued reply packets; a reply packet is `"IS", 0xa0, 0x00, 0x30, 0x0c, u32 BE size, 0x00, 0x00, payload`)

```swift
@Test func transactEncodesReplyLengthAndJoinsSplitReplies() async throws {
  // stream queues two packets [1,2,3] and [4,5,6]
  let reply = try await ScannerConnection(stream: stream).transact([0x1b, 0x49], replyLength: 6)
  #expect(reply == [1, 2, 3, 4, 5, 6])
  #expect(stream.sent == [0x49, 0x53, 0x20, 0x00, 0x00, 0x0c, 0, 0, 0, 10, 0x00, 0x00,
                          0, 0, 0, 2, 0, 0, 0, 6, 0x1b, 0x49])
}
@Test func transactKeepsOverDeliveredBytes()   // one packet [1,2,3,4]; two transact([], 2) → [1,2] then [3,4]
@Test func transactRejectsZeroReplyLength()    // throws TransportError.invalidReplyLength
@Test func openDrainsGreetingAndLocks()        // queue greeting packet then [0x06]; sent == lock packet
                                               // [0x49,0x53,0x21,0x00,0x00,0x0c,0,0,0,1,0x00,0x00,0x01]
@Test func openReportsLockRefused()            // lock reply [0x15] → TransportError.lockRefused(reply: [0x15])
@Test func closeSendsUnlock()                  // sent ends with [0x49,0x53,0x21,0x01,0x00,0x0c,0,0,0,0,0x00,0x00]
@Test func rejectsBadMagic()                   // reply header "XS…" → TransportError.badHeader
@Test func rejectsPacketsOver64MiB()           // size 64 MiB + 1 → TransportError.packetTooLarge(67108865)
@Test func connectToClosedPortFailsAsUnreachable() // TCPStream.connect("127.0.0.1", port: 1, timeout: .seconds(2)) → .unreachable
```

- [ ] **Step 3: Run** `swift test --package-path packages/escan-mac` — Expected: FAIL (types missing).

- [ ] **Step 4: Implement `Transport.swift` and `TCPStream.swift`**

Port `packages/escan/internal/transport/transport.go`: big-endian header, `0x2000` data requests with
u32 payload length + u32 reply length, `0x2100` lock with payload `01`, `0x2101` unlock, reply read
until `replyLength` bytes, surplus kept in a pending buffer for the next `transact` (which still
sends its request first, as Go does), 64 MiB packet guard. `TCPStream` wraps `NWConnection`; the
per-exchange timeout races each send/receive against `Task.sleep(for: timeout)`.

- [ ] **Step 5: Run** `make test && make lint` — Expected: PASS, 0 lint findings.

- [ ] **Step 6: Commit message** (the build commits): `feat(escan-mac): add swift package and scanner transport`

---

### Task 2: ESC/I command sequence

**UI items:** none
**Depends on:** Task 1

**Files:**
- Create: `packages/escan-mac/Sources/EscanKit/ESCI.swift`
- Create: `packages/escan-mac/Tests/EscanKitTests/FakeScanner.swift`
- Create: `packages/escan-mac/Tests/EscanKitTests/ESCITests.swift`

**Interfaces:**
- Consumes: `Transactor` (Task 1).
- Produces:
  - `public struct Device: Sendable, Equatable { public var product, commandLevel: String; public var opticalDPI, minDPI, maxDPI, flatbedPixels, flatbedLines: Int; public var widthMM: Double; public var heightMM: Double; public var displayName: String }` — `displayName` is `"EPSON PX710W"` when `product` contains `"0852"`, else `product`, else `"Epson scanner"`.
  - `public struct ScanParameters: Sendable, Equatable { public var dpi: Int; public var color: Bool; public var x, y, width, height: Int; public var gamma: Double; public var bytesPerPixel: Int }` (3 color, 1 gray).
  - `public enum ScanEvent: Sendable, Equatable { case warmingUp, progress(done: Int, total: Int) }`
  - `public enum ScanError: Error, Equatable, LocalizedError { case cancelled, rejected(command: String, reply: UInt8), implausibleIdentify, deviceError(code: UInt8, block: Int), cannotStart(status: UInt8), warmUpTimedOut }`
  - `public enum ESCI { public static let resolutions = [75, 150, 300, 600, 1200, 2400]; public static func identify(_ t: any Transactor) async throws -> Device; public static func gammaTable(_ gamma: Double) -> [UInt8]; public static func encodeParameters(_ p: ScanParameters) -> [UInt8]; public static func scan(_ t: any Transactor, _ p: ScanParameters, warmUpPollInterval: Duration = .seconds(1), onEvent: @Sendable (ScanEvent) async -> Void) async throws -> [UInt8] }` — `scan` returns the whole image as packed rows.

- [ ] **Step 1: Write the failing tests** (`FakeScanner` ports `fakeScanner` from `esci_test.go`: FS G fatal once while warming up, FS F reports `0x03` then `0x01`, blocks served on empty/ACK payload with a trailing error byte, CAN recorded; plus an optional hook run when block N is served and a settable trailing error byte)

```swift
@Test func scanWarmsUpAndStreamsAllBlocks() async throws {
  // blocks [[1,2,3,4,5,6],[7,8,9,10,11,12],[13,14,15]], warmingUp = true
  let pixels = try await ESCI.scan(fake, ScanParameters(dpi: 75, color: true, x: 0, y: 0, width: 1, height: 5, gamma: 2.2),
                                   warmUpPollInterval: .zero, onEvent: { events.append($0) })
  #expect(pixels == Array(1...15))
  #expect(fake.sent[1].first == UInt8(ascii: "R") && fake.sent[3].first == UInt8(ascii: "G")
          && fake.sent[5].first == UInt8(ascii: "B") && fake.sent[1].count == 257)
  #expect(events == [.warmingUp, .progress(done: 1, total: 3), .progress(done: 2, total: 3), .progress(done: 3, total: 3)])
  #expect(fake.blockRequests == [[], [0x06], [0x06]])   // no ACK after the final block
}
@Test func scanSendsCANWhenTaskIsCancelled()      // hook cancels the current task on block 1 → throws .cancelled,
                                                  // fake.cancelSeen, fake.nextBlock == 1
@Test func scanStopsWhenDeviceRequestsCancel()    // trailing byte 0x10 on block 1 → .cancelled and CAN sent
@Test func scanReportsFatalBlockError()           // trailing byte 0x80 on block 2 → .deviceError(code: 0x80, block: 2)
@Test func grayScanUploadsOneMonochromeTable()    // color false → one ESC z + 257-byte table starting with "M"
@Test func encodeParametersMatchesVueScan() {
  let want: [UInt8] = [0x2c, 0x01, 0, 0, 0x2c, 0x01, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                       0xb0, 0x09, 0, 0, 0xb4, 0x0d, 0, 0, 0x13, 0x08, 0x00, 0x01, 0x08, 0x03, 0x00, 0x80]
  let got = ESCI.encodeParameters(ScanParameters(dpi: 300, color: true, x: 0, y: 0, width: 2480, height: 3508, gamma: 2.2))
  #expect(Array(got[..<32]) == want && Array(got[32...]) == [UInt8](repeating: 0, count: 32))
}
@Test func gammaTableEndpoints()                  // g[0] == 0, g[255] == 255, 180...190 ~= g[128]
@Test func identifyReadsBedAndProduct()           // FS I reply (0x50 bytes): "B8" at 0, LE u32 2400 @4, 50 @8, 4800 @12,
                                                  // 20400 @20, 28080 @24; ESC f reply (46 bytes) "PID 0852" at 30..<46
                                                  // padded with spaces → product "PID 0852", displayName "EPSON PX710W",
                                                  // widthMM ≈ 215.9, heightMM ≈ 297.18
@Test func identifyRejectsZeroOpticalDPI()        // → .implausibleIdentify
```

- [ ] **Step 2: Run** `swift test --package-path packages/escan-mac` — Expected: FAIL.

- [ ] **Step 3: Implement `ESCI.swift`** by porting `packages/escan/internal/esci/esci.go`
(command bytes, FS W layout, FS G header, block loop, warm-up: emit `.warmingUp` once, poll FS F
every `warmUpPollInterval` until bit `0x02` clears, 3-minute deadline, at most 3 FS G retries).
Cancellation is `Task.isCancelled`, checked after each block (send CAN, throw `.cancelled`) and
during warm-up polling (throw `.cancelled` without CAN, as Go does).

- [ ] **Step 4: Run** `make test && make lint` — Expected: PASS.

- [ ] **Step 5: Commit message** (the build commits): `feat(escan-mac): port esc/i scan sequence`

---

### Task 3: Image and file output

**UI items:** none
**Depends on:** Task 1

**Files:**
- Create: `packages/escan-mac/Sources/EscanKit/Output.swift`
- Create: `packages/escan-mac/Tests/EscanKitTests/OutputTests.swift`

**Interfaces:**
- Produces:
  - `public enum OutputFormat: String, CaseIterable, Codable, Sendable { case pdf, jpeg, png; public var label: String /* "PDF", "JPEG", "PNG" */; public var fileExtension: String /* "pdf", "jpg", "png" */; public var usesQuality: Bool /* pdf, jpeg */ }`
  - `public struct RawImage: Sendable { public let pixels: [UInt8]; public let width, height, bytesPerPixel: Int; public init(pixels: [UInt8], width: Int, bytesPerPixel: Int) throws; public func cgImage() -> CGImage }`
  - `public enum OutputWriter { public static func encode(_ image: RawImage, format: OutputFormat, dpi: Int, quality: Int) throws -> Data; public static func write(_ image: RawImage, format: OutputFormat, dpi: Int, quality: Int, to url: URL) throws }` — `write` creates the parent folder if missing and writes atomically, so a failure leaves no file.
  - `public enum OutputNaming { public static func nextURL(in folder: URL, format: OutputFormat, date: Date, exists: (URL) -> Bool) -> URL }` — uses the current time zone.
  - `public enum OutputError: Error, Equatable, LocalizedError { case partialRow(bytes: Int, width: Int), encodingFailed(String), notWritable(path: String, reason: String) }`

- [ ] **Step 1: Write the failing tests**

```swift
@Test func rawImageRejectsPartialRow()            // RawImage(pixels: [1, 2], width: 2, bytesPerPixel: 3) throws .partialRow
@Test func rgbImageKeepsPixelValues()             // [10,20,30,40,50,60], width 2, bpp 3 → pixel (1,0) == (40,50,60)
@Test func pdfXrefOffsetsPointAtObjects()         // 150×300 gray at 150 dpi: data contains "/MediaBox [0 0 72.00 144.00]"
                                                  // and "/DeviceGray"; 5 xref entries, entry i points at "\(i+1) 0 obj"
@Test func pngAndJpegCarryTheScanDPI()            // encode at 300 dpi, read back with CGImageSource: DPIWidth == 300
@Test func jpegQualityChangesSize()               // quality 20 encodes smaller than quality 95 for the same noisy image
@Test func nextURLUsesTimestampName()             // 2026-12-20 14:35:02 → "scan-20261220-143502.pdf"; jpeg → ".jpg"
@Test func nextURLAddsSuffixWhenTaken()           // base name taken → "scan-20261220-143502-2.pdf"; base and -2 taken → "-3"
@Test func writeCreatesMissingFolder()            // write to <tmp>/a/b/scan.png → file exists
@Test func writeToReadOnlyFolderThrowsNotWritable() // folder chmod 0o500 → OutputError.notWritable, no file left
```

- [ ] **Step 2: Run** `swift test --package-path packages/escan-mac` — Expected: FAIL.

- [ ] **Step 3: Implement `Output.swift`.** PNG and JPEG through ImageIO (`kCGImageDestinationLossyCompressionQuality = quality / 100`, DPI in `kCGImagePropertyDPIWidth/Height`). PDF is the hand-written one-page document from `packages/escan/internal/output/output.go` (`writePDF`): JPEG embedded as `/DCTDecode`, page size `pixels × 72 / dpi` formatted `%.2f`, `/DeviceRGB` or `/DeviceGray`, xref with exact byte offsets.

- [ ] **Step 4: Run** `make test && make lint` — Expected: PASS.

- [ ] **Step 5: Commit message** (the build commits): `feat(escan-mac): add png, jpeg and pdf output`

---

### Task 4: Scan geometry

**UI items:** none
**Depends on:** Task 2

**Files:**
- Create: `packages/escan-mac/Sources/EscanKit/Geometry.swift`
- Create: `packages/escan-mac/Tests/EscanKitTests/GeometryTests.swift`

**Interfaces:**
- Consumes: `Device`, `ScanParameters` (Task 2).
- Produces:
  - `public enum PaperSize: String, CaseIterable, Codable, Sendable { case a4, a5, a6, letter, wholeGlass, custom; public var label: String /* "A4", "A5", "A6", "Letter", "Whole glass", "Custom" */ }`
  - `public struct ScanArea: Codable, Equatable, Sendable { public var paper: PaperSize; public var customWidthMM: Double; public var customHeightMM: Double; public func sizeMM(bedWidthMM: Double, bedHeightMM: Double) -> (width: Double, height: Double)?; public func label(bedWidthMM: Double, bedHeightMM: Double) -> String }` — `sizeMM` is `nil` for a custom size ≤ 0; label is `"A4 · 210 × 297 mm"`, `"85 × 55 mm"` for custom, `"Whole glass · 215.9 × 297.2 mm"` (one decimal only when not whole).
  - `public enum Geometry { public static func parameters(dpi: Int, color: Bool, gamma: Double, area: ScanArea, device: Device) throws -> ScanParameters; public static func previewParameters(gamma: Double, device: Device) -> ScanParameters; public static func outline(area: ScanArea, device: Device) -> CGRect? }` — `parameters` throws `GeometryError.invalidArea` when `sizeMM` is nil; `outline` returns the area as fractions of the bed (origin top-left, clamped to 0…1).

- [ ] **Step 1: Write the failing tests** (device: optical 2400, bed 20400 × 28080)

```swift
@Test func a4At300MatchesVueScan()          // width 2480, height 3508, x 0, y 0
@Test func letterIsClampedToTheBed()        // 300 dpi → width 2550 (bed max 2550), height 3300
@Test func wholeGlassPreviewAt75()          // previewParameters → dpi 75, color true, width 637, height 877
@Test func customAreaInPixels()             // 85 × 55 mm at 600 dpi → 2008 × 1299
@Test func customAreaMustBePositive()       // width 0 → throws GeometryError.invalidArea; outline == nil
@Test func a4OutlineFractions()             // outline ≈ (0, 0, 210/215.9, 297/297.18) within 0.0001
@Test func areaLabels()                     // "A4 · 210 × 297 mm", "85 × 55 mm", "Whole glass · 215.9 × 297.2 mm"
```

- [ ] **Step 2: Run** `swift test --package-path packages/escan-mac` — Expected: FAIL.

- [ ] **Step 3: Implement `Geometry.swift`**, porting `scanParams` from `packages/escan/cmd/scan.go`:
`px = round(mm / 25.4 × dpi)`, clamped to `flatbedPixels × dpi / opticalDPI` and
`flatbedLines × dpi / opticalDPI` (integer division).

- [ ] **Step 4: Run** `make test && make lint` — Expected: PASS.

- [ ] **Step 5: Commit message** (the build commits): `feat(escan-mac): add scan geometry`

---

### Task 5: Settings and scan session model

**UI items:** none
**Depends on:** Task 2, Task 3, Task 4

**Files:**
- Create: `packages/escan-mac/Sources/EscanKit/ScanSettings.swift`
- Create: `packages/escan-mac/Sources/EscanKit/ScannerService.swift`
- Create: `packages/escan-mac/Sources/EscanKit/ScanSession.swift`
- Create: `packages/escan-mac/Tests/EscanKitTests/FakeScannerService.swift`
- Create: `packages/escan-mac/Tests/EscanKitTests/ScanSessionTests.swift`

**Interfaces:**
- Consumes: Tasks 1–4.
- Produces:
  - `public enum ColorMode: String, CaseIterable, Codable, Sendable { case color, gray; public var label: String /* "Color", "Gray" */ }`
  - `public struct ScanSettings: Codable, Equatable, Sendable { dpi: Int = 300; mode: ColorMode = .color; area: ScanArea = .init(paper: .a4, customWidthMM: 100, customHeightMM: 100); format: OutputFormat = .pdf; jpegQuality: Int = 85; gamma: Double = 2.2; host: String = "EPSONPX710W.local"; timeoutSeconds: Int = 120; saveFolder: URL = ~/Documents/Scans; public static let timeoutChoices = [30, 60, 120, 300] }` (all `public var`).
  - `public struct ScanResult: Sendable { public let device: Device; public let parameters: ScanParameters; public let pixels: [UInt8] }`
  - `public protocol ScannerService: Sendable { func identify(host: String, timeout: Duration) async throws -> Device; func scan(host: String, timeout: Duration, makeParameters: @Sendable (Device) throws -> ScanParameters, onEvent: @Sendable (ScanEvent) async -> Void) async throws -> ScanResult }`
  - `public struct NetworkScannerService: ScannerService` — one connection per call: open, identify, (scan), close (close also runs on error and cancel).
  - `@MainActor @Observable public final class ScanSession` with:
    - `public init(service: any ScannerService, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init)`
    - `public var settings: ScanSettings` (saved as JSON under key `"settings"` on every change; a change of `host` or `timeoutSeconds` starts `connect()`)
    - `public private(set) var status: ConnectionStatus` — `enum ConnectionStatus: Equatable { case checking, ready(Device), unreachable(String) }`
    - `public private(set) var activity: Activity` — `enum Activity: Equatable { case idle, previewing(Phase), scanning(Phase) }`, `enum Phase: Equatable { case starting, warmingUp, progress(Double) }`
    - `public private(set) var previewImage: CGImage?`, `public private(set) var banner: Banner?` — `enum Banner: Equatable { case saved(URL), failed(String), cancelled }`
    - `public var isBusy: Bool`, `public var canStart: Bool` (ready, not busy, gamma > 0, area valid)
    - `public var statusText: String`, `public var overlayText: String?`, `public var bannerText: String?`, `public var unreachableExplanation: String`, `public var outline: CGRect?`, `public var areaLabel: String?`
    - `public func connect() async`, `public func preview()`, `public func scan()`, `public func cancel()`, `public func dismissBanner()`, `public func shutdown() async` (cancels any operation and waits for CAN and unlock; used on quit).

- [ ] **Step 1: Write the failing tests** (`FakeScannerService` records hosts and parameters, can
throw a given error at identify or after N progress events, emits scripted events, and can
suspend until released so busy states can be observed; `UserDefaults(suiteName:)` per test; save
folder in a temp dir; `now` fixed at 2026-12-20 14:35:02)

```swift
@Test func connectSuccessMarksReady()                // status == .ready(device); statusText == "EPSON PX710W — ready"
@Test func connectFailureMarksUnreachable()          // identify throws .unreachable → statusText == "Scanner not reachable",
                                                     // unreachableExplanation == "Can't reach EPSONPX710W.local on port 1865. Check that the
                                                     // printer is on and on the same Wi-Fi, or set its IP address in Settings."; canStart false
@Test func previewUsesWholeGlassAt75DpiColor()       // settings gray 600 dpi → recorded parameters dpi 75, color true, 637 × 877
@Test func previewShowsWarmUpThenProgress()          // while suspended: overlayText "Warming up the lamp…", statusText "EPSON PX710W — busy",
                                                     // isBusy true; after .progress(1, 4): overlayText "Previewing… 25%"
@Test func scanOverlayNamesResolution()              // scanning at 300 dpi after .progress(2, 5): overlayText "Scanning at 300 dpi… 40%",
                                                     // statusText "EPSON PX710W — scanning"
@Test func scanSavesTimestampedFile()                // file "scan-20261220-143502.pdf" exists in the folder; banner == .saved(url);
                                                     // bannerText "Saved scan-20261220-143502.pdf"; recorded parameters 2480 × 3508 at 300
@Test func cancelKeepsPreviewAndSavesNothing()       // preview, then scan, cancel() while suspended → banner .cancelled,
                                                     // bannerText "Scan cancelled. Nothing was saved.", folder empty, previewImage unchanged
@Test func scanFailureKeepsPreviewAndSavesNothing()  // throws TransportError.timedOut after 1 progress event → bannerText starts
                                                     // "Scan failed: " and ends ". Nothing was saved.", folder empty, preview kept
@Test func unwritableFolderShowsFailedBanner()       // folder chmod 0o500 → banner .failed, text contains the folder path
@Test func invalidSettingsDisableStart()             // custom 0 × 55 → canStart false; gamma 0 → canStart false
@Test func settingsPersistAcrossSessions()           // change dpi to 600 and format to .png; new session on same defaults sees both
@Test func firstLaunchUsesCliDefaults()              // empty defaults → ScanSettings() values listed in Global Constraints
@Test func changingHostRechecksStatus()              // settings.host = "192.168.1.35" → fake records an identify for that host
@Test func outlineFollowsAreaWithoutNewPreview()     // after preview, area .a5 → outline width ≈ 148/215.9, no new scan call
@Test func shutdownCancelsRunningScan()              // scan suspended, await shutdown() → fake saw cancellation, activity .idle
```

- [ ] **Step 2: Run** `swift test --package-path packages/escan-mac` — Expected: FAIL.

- [ ] **Step 3: Implement the three files.** `preview()` and `scan()` start a stored `Task` that
`cancel()` and `shutdown()` cancel. An identify failure of type `TransportError.unreachable`,
`.timedOut` at connect, or `.lockRefused` sets `status = .unreachable(<description>)`; any other
failure after the connection is up sets `banner = .failed(<description>)`; `ScanError.cancelled`
sets `banner = .cancelled`. A new operation clears the banner. Banner texts are exactly the spec's.

- [ ] **Step 4: Run** `make test && make lint` — Expected: PASS.

- [ ] **Step 5: Commit message** (the build commits): `feat(escan-mac): add settings and scan session model`

---

### Task 6: Main window

**UI items:** UI-1, UI-2, UI-3, UI-4, UI-5, UI-6, UI-7, UI-8, UI-9, UI-10, UI-11, UI-12, UI-13, UI-14, UI-16
**Depends on:** Task 5

**Files:**
- Modify: `packages/escan-mac/Sources/Escan/EscanApp.swift` (replace the placeholder)
- Create: `packages/escan-mac/Sources/Escan/MainWindow.swift`
- Create: `packages/escan-mac/Sources/Escan/SidePanel.swift`
- Create: `packages/escan-mac/Sources/Escan/PreviewPane.swift`
- Create: `packages/escan-mac/Sources/Escan/StatusBar.swift`
- Create: `packages/escan-mac/Sources/Escan/BannerView.swift`

**Interfaces:**
- Consumes: `ScanSession` and its text properties (Task 5), `ESCI.resolutions`, `ColorMode`, `PaperSize`, `OutputFormat`.
- Produces: `EscanApp` (`@main`) owning one `ScanSession(service: NetworkScannerService())`, calling `connect()` on launch, with an `NSApplicationDelegateAdaptor` whose `applicationShouldTerminate` returns `.terminateLater` while `isBusy` and replies after `await session.shutdown()`.

Layout follows `docs/superpowers/specs/2026-12-20-macos-scanner-app-design-screens.html`, frames 1–8:
status bar on top (status text left; host right, or Retry when unreachable), preview pane left,
side panel right (Resolution, Mode, Area, Width/Height for Custom, Format, JPEG quality slider
when `usesQuality`, collapsed "Advanced" `DisclosureGroup` with Gamma, then Preview and Scan
buttons at the bottom; Scan is the default button), banner under the status bar, footer
"Save to: <folder>" with "Change…" (`NSOpenPanel`, folders only). Preview pane: placeholder text
"No preview yet. Place the document face down in the top-left corner, then click Preview.";
the preview image scaled to fit with the dashed outline and `areaLabel`; a translucent overlay
with `overlayText`, a `ProgressView` and Cancel while busy; the unreachable explanation with
Retry and "Open Settings…" (`SettingsLink`) when unreachable. "Show in Finder" calls
`NSWorkspace.shared.activateFileViewerSelecting([url])`. Settings controls and both buttons are
disabled while `isBusy`; the buttons also follow `canStart`.

- [ ] **Step 1: Build the views.** Run: `swift build --package-path packages/escan-mac` — Expected: success.

- [ ] **Step 2: Judging.** UI-3 to UI-16's texts and states come from `ScanSession` and are proven
by Task 5's tests (UI-7 `previewShowsWarmUpThenProgress`, UI-8 `previewShowsWarmUpThenProgress`
`isBusy`, UI-10 `outlineFollowsAreaWithoutNewPreview`, UI-11 `scanSavesTimestampedFile`, UI-12
`connectFailureMarksUnreachable`, UI-13 `cancelKeepsPreviewAndSavesNothing` and
`scanFailureKeepsPreviewAndSavesNothing`, UI-16 `connectSuccessMarksReady`). Their placement and
visibility (UI-1 to UI-16 except UI-15) are judged by Butler's reviewer against the wireframe.

- [ ] **Step 3: Run** `make test && make lint && make build` — Expected: PASS.

- [ ] **Step 4: Commit message** (the build commits): `feat(escan-mac): add main window`

---

### Task 7: Settings window and app bundle

**UI items:** UI-1, UI-15
**Depends on:** Task 1, Task 6

**Files:**
- Create: `packages/escan-mac/Sources/Escan/SettingsView.swift`
- Modify: `packages/escan-mac/Sources/Escan/EscanApp.swift` (add the `Settings` scene)
- Create: `packages/escan-mac/Resources/Info.plist`
- Modify: `Makefile` (targets `app`, `install`, `clean`)
- Modify: `.gitignore` (add `packages/escan-mac/build/`)

**Interfaces:**
- Consumes: `ScanSession.settings` (`host`, `timeoutSeconds`, `saveFolder`, `ScanSettings.timeoutChoices`).
- Produces: `make app` → `packages/escan-mac/build/Escan.app`; `make install` → also copies it to `/Applications`.

- [ ] **Step 1: Settings window** (⌘, through SwiftUI's `Settings` scene, frame 9 of the wireframe):
"Scanner host or IP" text field, "Network timeout" menu (30 seconds, 1 minute, 2 minutes, 5 minutes),
"Save scans to" with the folder path and "Choose…". Run `swift build --package-path packages/escan-mac` — Expected: success.

- [ ] **Step 2: Bundle.** `Info.plist`: `CFBundleIdentifier` `com.maev4l.escan`, `CFBundleName` and
`CFBundleExecutable` `Escan`, `CFBundlePackageType` `APPL`, `LSMinimumSystemVersion` `15.0`,
`NSLocalNetworkUsageDescription` "Escan connects to your Epson scanner on the local network.".
Makefile: `SIGN_IDENTITY ?= -`; `app` runs `swift build -c release --package-path $(MAC)`, copies
the `Escan` binary to `$(MAC)/build/Escan.app/Contents/MacOS/` and `Info.plist` to `Contents/`,
then `codesign --force --sign "$(SIGN_IDENTITY)" $(MAC)/build/Escan.app`; `install` keeps
`go install` and adds `app` + copy to `/Applications`; `clean` also removes `$(MAC)/build` and `$(MAC)/.build`.

- [ ] **Step 3: Verify the bundle.** Run: `make app && plutil -lint packages/escan-mac/Resources/Info.plist && codesign --verify packages/escan-mac/build/Escan.app`
Expected: "OK" from plutil, no output from codesign.

- [ ] **Step 4: Judging.** UI-15 and the Settings window's layout (UI-1) are judged by Butler's
reviewer against frame 9; the host recheck behind it is proven by Task 5's `changingHostRechecksStatus`.

- [ ] **Step 5: Run** `make test && make lint && make build` — Expected: PASS.

- [ ] **Step 6: Commit message** (the build commits): `feat(escan-mac): add settings window and app bundle`

---

### Task 8: Remove the Go CLI

**UI items:** none
**Depends on:** Task 7

**Files:**
- Delete: `packages/escan/` (whole folder)
- Modify: `Makefile` (drop every Go command and `ESCAN`; `build`, `test`, `lint`, `install`, `clean`, `app` keep working for the Swift package only)
- Modify: `.gitignore` (drop `packages/escan/bin/`)

- [ ] **Step 1: Owner gate.** The spec allows this only after the owner has confirmed a real
preview and scan on the device with the app built from Tasks 1–7. If the task prompt does not
carry that confirmation, stop and return the question: "Did a real preview and scan on the
PX710W work with Escan.app (make install)? Removing the Go CLI waits for your yes."

- [ ] **Step 2: Delete and rewire.** Remove `packages/escan`, update `Makefile` and `.gitignore`.
Run: `grep -rn "packages/escan/\|go test\|golangci" Makefile .gitignore` — Expected: no output.

- [ ] **Step 3: Run** `make test && make lint && make build && make app` — Expected: PASS.

- [ ] **Step 4: Commit message** (the build commits): `refactor!: remove the go cli in favour of escan.app`

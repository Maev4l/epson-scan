# Reset the Scan Area on a New Preview Implementation Plan

> Built with /butler:build.

**Goal:** A preview that finishes while an earlier preview image is shown puts the scan area
back to its default (A4, Custom rectangle 0, 0, 100 × 100 mm), and changes nothing else.

**Architecture:** One change in `ScanSession.run`: on a successful preview, if `previewImage`
is already set, assign `settings.area = ScanSettings().area` just before the new image is
assigned. Going through `settings` reuses its `didSet`, which persists. The SwiftUI views
already observe `settings`, so they need no change.

**Tech Stack:** Swift 6.4 (language mode 6), SwiftUI (macOS 15), Observation, Swift Testing.

**Spec:** docs/superpowers/specs/2026-12-21-reset-custom-area-on-repreview-design.md

## Checks

- `make build`
- `make test`
- `make lint`

## Global Constraints

- Paths below are relative to `packages/escan-mac` unless they start at the repo root.
- Platform floor `.macOS(.v15)`; no new dependencies.
- The default area comes from `ScanSettings().area`, never from copied literals (A4, 100, 100,
  0, 0 appear only in `ScanSettings` and in test assertions).
- Only `settings.area` changes; dpi, mode, format, jpegQuality, gamma, host, timeoutSeconds and
  saveFolder stay untouched.
- No change to the SwiftUI sources.

## Review Focus

- A cancel that lands while the scanner delivers the last block of the second preview: the
  existing `Task.isCancelled` check throws before the image is used, so the reset must sit after
  that check, next to the `previewImage` assignment, never earlier in `run`. Pinned by
  `cancelledSecondPreviewKeepsArea`.
- A second preview that fails because the scanner became unreachable (`markUnreachable` path,
  no banner) must keep the area like any other failure. Pinned by `failedSecondPreviewKeepsArea`
  (the timeout case) and, for this path, `unreachableSecondPreviewKeepsArea`.
- The reset must not trigger a scanner re-check: `didSet` only reconnects on host or timeout
  changes, and the area is neither. Pinned by the identify-count assertion in
  `secondPreviewResetsAreaToDefault`.
- The reset is saved: a session reopened on the same defaults sees A4. Pinned in
  `secondPreviewResetsAreaToDefault`.

---

### Task 1: Reset the area when a new preview replaces an earlier one

**UI items:** none
**Depends on:** none

**Files:**
- Modify: `Sources/EscanKit/ScanSession.swift` (`run(scan:settings:)`, the non-scan branch
  that assigns `previewImage`)
- Test: `Tests/EscanKitTests/ScanSessionTests.swift`

**Interfaces:**
- Consumes: existing `ScanSession.settings`, `previewImage`, `preview()`, `scan()`, `cancel()`;
  test helpers `Harness`, `settled(_:)`, `eventually(_:_:)`, `custom(_:_:_:_:)`, and
  `FakeScannerService.script(events:thenFail:suspendAfterEvents:)`, `isSuspended`,
  `identifyHosts`.
- Produces: no new public API.

- [ ] **Step 1: Write the failing tests**

Add to `ScanSessionTests` (next to the drag tests, which define `custom`):

```swift
  @Test func secondPreviewResetsAreaToDefault() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    h.session.settings.area = custom(40, 60, 80, 50)
    let identifies = h.fake.identifyHosts.count
    h.session.preview()
    await settled(h)
    let area = h.session.settings.area
    #expect(area == ScanSettings().area)
    #expect(area.paper == .a4)
    #expect(area.customXMM == 0 && area.customYMM == 0)
    #expect(area.customWidthMM == 100 && area.customHeightMM == 100)
    #expect(h.fake.identifyHosts.count == identifies)
    let reloaded = ScanSession(service: h.fake, defaults: h.defaults, now: fixedNow)
    #expect(reloaded.settings.area == ScanSettings().area)
  }

  @Test func secondPreviewResetsPaperSizeToA4() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    h.session.settings.area.paper = .letter
    h.session.preview()
    await settled(h)
    #expect(h.session.settings.area == ScanSettings().area)
  }

  @Test func firstPreviewKeepsArea() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    let area = custom(40, 60, 80, 50)
    h.session.settings.area = area
    h.session.preview()
    await settled(h)
    #expect(h.session.previewImage != nil)
    #expect(h.session.settings.area == area)
  }

  @Test func cancelledSecondPreviewKeepsArea() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let first = h.session.previewImage
    let area = custom(40, 60, 80, 50)
    h.session.settings.area = area
    h.fake.script(events: [], suspendAfterEvents: true)
    h.session.preview()
    await eventually("suspended", { h.fake.isSuspended })
    h.session.cancel()
    await settled(h)
    #expect(h.session.banner == .cancelled)
    #expect(h.session.previewImage === first)
    #expect(h.session.settings.area == area)
  }

  @Test func failedSecondPreviewKeepsArea() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let area = custom(40, 60, 80, 50)
    h.session.settings.area = area
    h.fake.script(events: [], thenFail: TransportError.timedOut)
    h.session.preview()
    await settled(h)
    guard case .failed = h.session.banner else {
      Issue.record("expected a failed banner, got \(String(describing: h.session.banner))")
      return
    }
    #expect(h.session.settings.area == area)
  }

  @Test func unreachableSecondPreviewKeepsArea() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let area = custom(40, 60, 80, 50)
    h.session.settings.area = area
    h.fake.script(
      events: [], thenFail: TransportError.unreachable(host: "EPSONPX710W.local", reason: "x"))
    h.session.preview()
    await settled(h)
    #expect(h.session.statusText == "Scanner not reachable")
    #expect(h.session.settings.area == area)
  }

  @Test func scanAfterPreviewKeepsArea() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let area = custom(40, 60, 80, 50)
    h.session.settings.area = area
    h.session.scan()
    await settled(h)
    #expect(h.session.settings.area == area)
  }

  @Test func secondPreviewKeepsOtherSettings() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    h.session.settings.dpi = 600
    h.session.settings.mode = .gray
    h.session.settings.format = .jpeg
    h.session.settings.jpegQuality = 50
    h.session.settings.gamma = 1.8
    h.session.settings.area = custom(40, 60, 80, 50)
    var expected = h.session.settings
    expected.area = ScanSettings().area
    h.session.preview()
    await settled(h)
    #expect(h.session.settings == expected)
  }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --package-path packages/escan-mac --filter ScanSessionTests` (from the repo root)
Expected: `secondPreviewResetsAreaToDefault`, `secondPreviewResetsPaperSizeToA4` and
`secondPreviewKeepsOtherSettings` FAIL (the area is not reset); the five "Keeps" tests already
pass.

- [ ] **Step 3: Implement the reset in `ScanSession.run(scan:settings:)`**

In the `else` branch that assigns `previewImage`, before that assignment: when `previewImage`
is not nil, set `settings.area = ScanSettings().area`. Keep it after the existing
`if Task.isCancelled { throw ScanError.cancelled }` line. Add a comment saying why: a new
preview over an earlier one means the next document is on the glass, so the area set up for the
previous one no longer applies; it happens only once the new image arrives, so the outline
always matches the image under it and a cancelled or failed preview keeps the area.

- [ ] **Step 4: Run the checks**

Run: `make test` then `make lint` then `make build` (repo root)
Expected: all tests PASS, lint reports nothing, build succeeds.

- [ ] **Step 5: Commit**

```bash
git add packages/escan-mac/Sources/EscanKit/ScanSession.swift packages/escan-mac/Tests/EscanKitTests/ScanSessionTests.swift
git commit -m "feat(escan-mac): reset the scan area when a new preview replaces an earlier one"
```

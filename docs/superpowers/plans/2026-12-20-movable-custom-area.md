# Movable Custom Area Implementation Plan

> Built with /butler:build.

**Goal:** Let the owner move and resize the Custom scan area on the preview, with X/Y fields in
the side panel, an X/Y offset sent in FS W, and a more visible area outline.

**Architecture:** The position lives in `ScanArea` (`customXMM`, `customYMM`). `ScanArea.rectMM`
is the single source of the area on the glass (clipped), used by FS W, the outline and the label.
Pure move/resize functions on `ScanArea` do the snapping and clamping; `ScanSession` exposes them
behind a "can drag" gate; the SwiftUI preview only converts points to millimetres.

**Tech Stack:** Swift 6.4 (language mode 6), SwiftUI (macOS 15), Observation, Swift Testing.

**Spec:** docs/superpowers/specs/2026-12-20-movable-custom-area-design.md

## Checks

- `make build`
- `make test`
- `make lint`

## Global Constraints

- Paths below are relative to `packages/escan-mac` unless they start at the repo root.
- Platform floor `.macOS(.v15)`; no new dependencies.
- The FS W bytes for a top-left area (X = Y = 0) do not change: `a4At300MatchesVueScan` and the
  ESCI FS W byte test keep passing untouched.
- Drag snapping: whole millimetres. Minimum side while resizing: **5 mm**.
- Typed field values are never rewritten by the model; only a drag writes the area.
- View state uses the bare `State(initialValue:)` type, as `SidePanel.advancedOpen` does: the
  Command Line Tools ship no SwiftUI macro plugin.
- Bed in tests: the existing `Device(flatbedPixels: 20400, flatbedLines: 28080, opticalDPI: 2400)`,
  i.e. 215.9 × 297.18 mm.

## Review Focus

- Settings saved by the current build (no `customXMM`/`customYMM`) must load with X = Y = 0 and keep
  the other area values — pinned in Task 1 (`oldSettingsWithoutPositionKeepTheirArea`).
- Non-finite or absurd typed X/Y (∞, NaN, 1e300, negative) must not trap and must make the area
  invalid (Scan disabled) — pinned in Task 1 (`invalidCustomPositions`) and Task 3 (`offGlassAreaDisablesStart`).
- An area pushed to the bottom-right corner at 2400 dpi must keep `x + width ≤ 20400` and
  `y + height ≤ 28080` despite rounding — pinned in Task 1 (`cornerAreaStaysWithinBedAt2400`).
- Switching Custom → A4 → Custom restores the last position and size — pinned in Task 1
  (`paperSwitchKeepsCustomPosition`).
- On a small area a press on a corner handle must resize, not move: handles take priority over the
  move gesture — judged by Butler's reviewer in Task 4.

---

### Task 1: Area position and clipped geometry

**UI items:** none
**Depends on:** none

**Files:**
- Modify: `Sources/EscanKit/Geometry.swift` (`ScanArea`, `Geometry.parameters`, `Geometry.outline`)
- Test: `Tests/EscanKitTests/GeometryTests.swift`, `Tests/EscanKitTests/ScanSessionTests.swift` (decoding test only)

**Interfaces:**
- Produces:
  - `ScanArea.customXMM: Double`, `ScanArea.customYMM: Double` (default 0).
  - `ScanArea.init(paper:customWidthMM:customHeightMM:customXMM: Double = 0, customYMM: Double = 0)`
    (existing call sites unchanged).
  - `ScanArea.init(from: any Decoder)` with `decodeIfPresent` for every field, defaults: paper
    `.a4`, width/height 100, X/Y 0.
  - `ScanArea.rectMM(bedWidthMM: Double, bedHeightMM: Double) -> CGRect?` — the area on the glass
    in mm, origin top-left, intersected with the bed. Paper sizes: origin (0, 0), their size
    (Whole glass: the bed). Custom: (X, Y, W, H); `nil` unless W > 0, H > 0, X ≥ 0, Y ≥ 0 and
    the intersection is non-empty (NaN fails these comparisons; compute `maxX = min(x + w, bedW)`
    by hand rather than `CGRect.intersection`, so infinities clamp).
  - `ScanArea.label` for Custom uses the **clipped** size from `rectMM`; paper sizes keep today's
    label (`"Letter · 215.9 × 279.4 mm"`).
  - `Geometry.parameters`: `x`, `y` = pixels of `rectMM` origin; `width = min(pixels(w), maxWidth - x)`,
    `height = min(pixels(h), maxHeight - y)`. Throws `invalidArea` when `rectMM` is nil.
  - `Geometry.outline` = `rectMM` divided by the bed size.

- [ ] **Step 1: Write the failing tests** in `GeometryTests`:
  - `customAreaOffsetInPixels`: Custom X 40, Y 60, W 120, H 90 at 600 dpi → `x == 945, y == 1417, width == 2835, height == 2126`.
  - `customAreaPartlyOffGlassIsClipped`: X 150, Y 250, W 100, H 100 → outline `minX ≈ 150/215.9`, `width ≈ 65.9/215.9`, `height ≈ 47.18/297.18`; label `"65.9 × 47.2 mm"`; at 300 dpi `x == 1772` and `x + width <= 2550`.
  - `invalidCustomPositions`: for X in `[-1, .nan, .infinity, 1e300, 215.9]` (Y 0, W H 100) and for Y in `[-1, .nan, 297.18]` → `rectMM == nil`, `outline == nil`, `parameters` throws `.invalidArea`.
  - `cornerAreaStaysWithinBedAt2400`: X 115.9, Y 197.18, W 100, H 100 at 2400 dpi → `x + width <= 20400 && y + height <= 28080`, `width > 0`.
  - `paperSwitchKeepsCustomPosition`: set X 40, Y 60 on Custom, switch `paper` to `.a4` → outline origin (0, 0); back to `.custom` → outline origin ≈ (40/215.9, 60/297.18).
  - Existing tests (`a4At300MatchesVueScan`, `letterIsClampedToTheBed`, `hugeOrInfiniteCustomSizeIsClampedNotTrapped`, `areaLabels`, …) stay unchanged and must still pass.
- [ ] **Step 2: Write the failing test** `oldSettingsWithoutPositionKeepTheirArea` in `ScanSessionTests`: decode
  `{"area":{"paper":"custom","customWidthMM":85,"customHeightMM":55},"dpi":600}` as `ScanSettings` →
  paper `.custom`, W 85, H 55, X 0, Y 0, dpi 600.
- [ ] **Step 3: Run** `swift test --package-path packages/escan-mac --filter "GeometryTests|oldSettings"` — Expected: the new tests FAIL (missing members / decode failure).
- [ ] **Step 4: Implement** the Interfaces above in `Geometry.swift`. `ScanSession.canStart` switches from `sizeMM(...) != nil` to `rectMM(...) != nil`.
- [ ] **Step 5: Run** `make test && make lint` — Expected: PASS.
- [ ] **Step 6: Commit message** (the build commits): `feat(escan-mac): add a position to the custom scan area`

---

### Task 2: Move and resize functions

**UI items:** UI-9
**Depends on:** Task 1

**Files:**
- Create: `Sources/EscanKit/AreaEditing.swift`
- Test: `Tests/EscanKitTests/AreaEditingTests.swift`

**Interfaces:**
- Consumes: `ScanArea.rectMM(bedWidthMM:bedHeightMM:)`, `customXMM`, `customYMM` (Task 1).
- Produces:
  - `public enum AreaCorner: CaseIterable, Sendable { case topLeading, topTrailing, bottomLeading, bottomTrailing }`
  - `extension ScanArea { public static let minimumSideMM: Double = 5 }`
  - `public func moved(by deltaMM: CGSize, bedWidthMM: Double, bedHeightMM: Double) -> ScanArea`
  - `public func resized(corner: AreaCorner, to pointMM: CGPoint, bedWidthMM: Double, bedHeightMM: Double) -> ScanArea`
  - Both return `self` unchanged when `paper != .custom` or `rectMM` is nil. Both start from the
    clipped `rectMM` and write all four custom fields from the result, so fields match what is scanned.
  - **move:** `x = min(max((r.minX + dx).rounded(), 0), bedW - r.width)`, same for y; size unchanged.
  - **resize:** the opposite corner of `r` is the anchor. A trailing corner sets
    `maxX = min(max(p.x.rounded(), anchorX + 5), bedW)`; a leading corner sets
    `minX = min(max(p.x.rounded(), 0), anchorX - 5)`; same pattern for y (bottom = trailing).

- [ ] **Step 1: Write the failing tests** (`AreaEditingTests`, bed 215.9 × 297.18, Custom X 50, Y 50, W 100, H 100 unless stated):
  - `moveSnapsToWholeMillimetres`: by (5.4, 7.6) from X 10, Y 20, W 100, H 50 → X 15, Y 28, W 100, H 50.
  - `moveStopsAtEachEdge`: by (-1000, -1000) → X 0, Y 0; by (1000, 1000) → X ≈ 115.9, Y ≈ 197.18; size unchanged.
  - `resizeKeepsOppositeCornerFixed`: bottomTrailing → (180.3, 170.6) gives X 50 Y 50 W 130 H 121; topLeading → (20.4, 30.6) gives X 20 Y 31 W 130 H 119; topTrailing → (170, 40) gives X 50 Y 40 W 120 H 110; bottomLeading → (40, 160) gives X 40 Y 50 W 110 H 110.
  - `resizeNeverBelowFiveMillimetresNorFlips`: bottomTrailing → (0, 0) gives X 50 Y 50 W 5 H 5; topLeading → (300, 300) gives X 145 Y 145 W 5 H 5.
  - `resizeStopsAtTheGlass`: bottomTrailing → (1000, 1000) gives W ≈ 165.9, H ≈ 247.18; topLeading → (-50, -50) gives X 0 Y 0 W 150 H 150.
  - `editingStartsFromTheClippedArea`: X 150, W 100 (clipped to 65.9) moved by (-10, 0) → X 140, W ≈ 65.9.
  - `paperSizesAreNotEdited`: `.a4` area moved or resized is returned unchanged; an invalid Custom area (W 0) too.
- [ ] **Step 2: Run** `swift test --package-path packages/escan-mac --filter AreaEditingTests` — Expected: FAIL (types missing).
- [ ] **Step 3: Implement** `AreaEditing.swift` per the Interfaces.
- [ ] **Step 4: Run** `make test && make lint` — Expected: PASS. These tests prove UI-9's limits.
- [ ] **Step 5: Commit message:** `feat(escan-mac): add move and resize of the custom area`

---

### Task 3: Session drag entry points and placeholder text

**UI items:** UI-2, UI-10, UI-12
**Depends on:** Task 1, Task 2

**Files:**
- Modify: `Sources/EscanKit/ScanSession.swift`
- Test: `Tests/EscanKitTests/ScanSessionTests.swift`

**Interfaces:**
- Consumes: `ScanArea.moved`, `ScanArea.resized`, `AreaCorner` (Task 2); `rectMM` (Task 1).
- Produces:
  - `public var bedSizeMM: CGSize?` — from the last identified device.
  - `public var canDragArea: Bool` — `settings.area.paper == .custom`, a device known, `!isBusy`.
  - `public func moveArea(from start: ScanArea, by deltaMM: CGSize)` — sets
    `settings.area = start.moved(...)`; `start` is the area when the drag began, because the
    gesture reports a cumulative translation. No-op unless `canDragArea`.
  - `public func resizeArea(corner: AreaCorner, to pointMM: CGPoint)` — sets
    `settings.area = settings.area.resized(...)`. No-op unless `canDragArea`.
  - `public var placeholderText: String` — Custom: `"No preview yet. Place the document face down on the glass, then click Preview."`;
    otherwise `"No preview yet. Place the document face down in the top-left corner, then click Preview."`

- [ ] **Step 1: Write the failing tests** in `ScanSessionTests`:
  - `dragMovesAreaAndPersists`: connect, Custom X 0 Y 0 W 100 H 100, `moveArea(from: area, by: (40, 60))` → X 40, Y 60; a new `ScanSession` on the same defaults reads X 40, Y 60. `resizeArea(corner: .bottomTrailing, to: (190, 190))` → W 150, H 130.
  - `dragIsRefusedForPaperSizes`: connect, paper `.a4`, `canDragArea == false`, `moveArea` leaves `settings.area` unchanged.
  - `dragIsRefusedWhileBusy` (UI-12): connect, Custom, `fake.script(events: [], suspendAfterEvents: true)`, `scan()`, wait for `isSuspended` → `canDragArea == false`, `moveArea` and `resizeArea` change nothing; then cancel and settle.
  - `outlineFollowsTypedPosition` (UI-10): after a preview, set `settings.area` Custom X 40 Y 60 W 120 H 90 → `outline.minX ≈ 40/215.9`, `minY ≈ 60/297.18`, `areaLabel == "120 × 90 mm"`, no new scan on the fake.
  - `offGlassAreaDisablesStart`: connect, Custom X 300 → `canStart == false`; X 40 → `true`.
  - `placeholderMentionsCornerOnlyForPaperSizes` (UI-2): the two exact strings above for `.custom` and `.a4`.
- [ ] **Step 2: Run** `swift test --package-path packages/escan-mac --filter ScanSessionTests` — Expected: new tests FAIL.
- [ ] **Step 3: Implement** the Interfaces in `ScanSession.swift`.
- [ ] **Step 4: Run** `make test && make lint` — Expected: PASS.
- [ ] **Step 5: Commit message:** `feat(escan-mac): let the session move and resize the custom area`

---

### Task 4: Preview outline, handles, gestures and X/Y fields

**UI items:** UI-1, UI-3, UI-4, UI-5, UI-6, UI-7, UI-8, UI-9, UI-11, UI-12, UI-13
**Depends on:** Task 3

**Files:**
- Modify: `Sources/Escan/PreviewPane.swift`
- Modify: `Sources/Escan/SidePanel.swift`

**Interfaces:**
- Consumes: `session.outline`, `session.areaLabel`, `session.bedSizeMM`, `session.canDragArea`,
  `session.moveArea(from:by:)`, `session.resizeArea(corner:to:)`, `session.placeholderText`
  (Task 3); `AreaCorner` (Task 2).

- [ ] **Step 1: Side panel** (UI-1). With Custom, rows in order: Area, X (mm), Y (mm), Width (mm),
  Height (mm), bound to `customXMM`, `customYMM`, `customWidthMM`, `customHeightMM` through the
  existing `millimetreField` (same focus and Return behaviour). Paper sizes hide all four.
- [ ] **Step 2: Placeholder.** Replace the hard-coded text with `session.placeholderText`.
- [ ] **Step 3: Outline for every area** (UI-3, UI-4, UI-5), drawn over the fitted image as today:
  the glass outside the area filled black at about 45 % opacity (even-odd cut-out of the area);
  the border a solid 2 pt line in `Color.accentColor` with a thin dark halo on both sides, so it
  reads on a white page and a dark photo. The size label stays bottom-right inside the area. No
  handles and no gestures for paper sizes.
- [ ] **Step 4: Handles and gestures, Custom only** (UI-6, UI-7, UI-8, UI-9, UI-12), only when
  `session.canDragArea`: four square corner handles (white fill, dark edge, about 8 pt drawn, about
  14 pt hit target). mm per point = `bedSizeMM.width / overlay width` (and height). Dragging a
  handle calls `resizeArea(corner:to:)` with the pointer location in mm; dragging elsewhere inside
  the area keeps the area at drag start in view state and calls `moveArea(from:by:)` with the
  translation in mm. Handles take priority over the move gesture; a drag that starts outside the
  area does nothing.
- [ ] **Step 5: Pointers** (UI-11): `.pointerStyle(.grabIdle)` over the area, `.grabActive` while
  moving, `.frameResize(position:)` with the matching corner over each handle.
- [ ] **Step 6: Run** `make build && make test && make lint` — Expected: PASS.
- [ ] **Step 7: Judging.** UI-1, UI-3, UI-4, UI-5, UI-6, UI-7, UI-8, UI-11 and the layout (UI-13,
  against `docs/superpowers/specs/2026-12-20-movable-custom-area-design-screens.html`; the spec's
  text wins on the accent-coloured line) are judged by Butler's reviewer and by the owner on the
  running app (`make install`). The limits behind UI-9 are proven by Task 2's tests, and the busy
  gate behind UI-12 by Task 3's `dragIsRefusedWhileBusy`.
- [ ] **Step 8: Commit message:** `feat(escan-mac): drag and resize the custom area on the preview`

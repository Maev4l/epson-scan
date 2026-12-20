# Movable and resizable Custom area — design

## Intent

The Custom scan area is anchored at the top-left corner of the glass, so a photo or card
placed anywhere else cannot be scanned on its own. The owner wants to place the Custom area on
the preview by dragging it, and resize it by its corners, with the side panel showing its exact
position and size. The area outline must also stand out: the current dashed box is hard to see
against the previewed image.

This reverses a non-goal of the original app spec
(`2026-12-20-macos-scanner-app-design.md`: "the area stays anchored at the top-left corner").
The scanner protocol already takes an X/Y offset in FS W.

## Goals

- With Area set to Custom, after a preview: drag inside the area to move it, drag one of its
  four corner handles to resize it. The outline, its label and the side panel fields follow at
  once while dragging.
- The side panel shows four fields when Area is Custom: X, Y, Width, Height, in mm. X and Y
  are new. Typing in them moves the outline at once, as Width and Height already do. This is
  also the only way to place the area before any preview.
- The scan uses the area's position: FS W gets the X/Y offset in pixels at the scan dpi.
- A more distinctive outline for every area (paper sizes and Custom): the glass outside the
  area is dimmed, and the line reads on both light and dark images.
- The position is saved with the other settings and restored at the next launch.

## Non-goals

- Paper sizes (A4, A5, A6, Letter, Whole glass) stay fixed at the top-left: no handles, no
  dragging, no X/Y fields.
- No drawing a new area by dragging on the glass outside the current one, no edge (side)
  handles, no rotation, no keyboard nudging on the preview (the fields cover precise moves).
- The preview itself is unchanged: always the whole glass at 75 dpi.

## Anti-goals

- A top-left area must scan exactly as today: the FS W bytes for X = Y = 0 do not change (the
  VueScan-matching test keeps passing).
- Settings saved by the current build must not reset when the new fields appear.

## Approaches

- **A. Drag logic in EscanKit, unit-tested (chosen).** `ScanArea` gains the position; pure
  Geometry functions move and resize an area in millimetres, snap and clamp it; the SwiftUI
  preview only converts pointer movement to millimetres and writes the result into the
  settings. Clamping, minimum size and the anchored corner are tested without hardware.
- B. Drag logic inside the SwiftUI view: fewer types, but the project has no UI tests, so
  that logic would go untested, unlike everything else in EscanKit. Rejected.
- C. Store the area as fractions of the glass: simpler drag code, but the fields, the saved
  settings and FS W all work in mm, so every consumer would convert. Rejected.

The owner handed over the how ("go"); A is the builder's call, recorded here.

## Design

### Model (`EscanKit`)

- `ScanArea` gains `customXMM` and `customYMM` (`Double`, default 0), next to
  `customWidthMM` / `customHeightMM`. They are kept when switching to a paper size and back,
  so returning to Custom restores the last position and size.
- `ScanArea` gets a hand-written `Decodable` init using `decodeIfPresent` for every field, as
  `ScanSettings` already does: today's saved JSON has no X/Y, and the synthesized decoder
  would fail on it, which would reset the whole area to the default.
- The area as a rectangle on the glass, in mm:
  - paper sizes: origin (0, 0), their fixed size (Whole glass: the bed);
  - Custom: (X, Y, Width, Height) **intersected with the glass**. It is invalid (Scan
    disabled, no outline) when Width or Height is not > 0, X or Y is negative, or the
    intersection is empty. Fields keep what was typed; the outline, the label and the scan all
    use the clipped rectangle, so the label always states what will be scanned. *(Builder's
    call: no silent rewriting of typed values.)*
- `Geometry.parameters` converts the rectangle to pixels at the scan dpi: `x`, `y` from the
  origin, `width`, `height` from the size, each clamped so `x + width` and `y + height` stay
  within the bed. For paper sizes `x = y = 0`, as today.
- `Geometry.outline` returns the same rectangle as fractions of the bed (origin no longer
  fixed at 0).
- Two pure functions on the Custom area, both taking and returning `ScanArea`, the bed size,
  and a delta or a point in mm:
  - **move** by (dx, dy): the size is unchanged; the origin is rounded to whole mm, then
    clamped so the whole area stays on the glass (it stops at an edge).
  - **resize** by dragging one corner (top-left, top-right, bottom-left, bottom-right) to a
    point: the opposite corner stays put; the dragged corner is rounded to whole mm and clamped
    to the glass; the area never gets smaller than **5 mm** on either side and never flips
    past the anchored corner. *(Builder's call: 5 mm minimum, whole-mm snapping.)*
  - Both start from the clipped rectangle, so after a drag the fields match what is scanned.
- `ScanSession` exposes what the view needs (outline rectangle, label, whether the area is
  draggable: Custom, a device known, not busy) and an entry point for a drag that updates
  `settings.area`. Every change is persisted as settings already are; whole-mm snapping keeps
  the writes few.

### Preview (`Escan`)

- The outline overlay stays on the fitted preview image (the image is the whole glass, so
  fractions map directly). Pointer movement in points is converted to mm with the overlay's
  size and the bed size in mm.
- **Outline, every area:** everything outside the area is dimmed (black, about 45 %
  opacity); the area's border is a solid 2 pt line in the system accent colour, edged by a
  thin dark halo so it reads on light and dark images. The size label stays at the bottom-right
  inside the area.
- **Custom only:** four square corner handles (white with a dark edge, about 8 pt, hit target
  about 14 pt). Dragging a handle resizes; dragging anywhere else inside the area moves it.
  Dragging outside the area does nothing. Pointer: open hand over the area, closed hand while
  moving, diagonal frame-resize over the handles (`pointerStyle`, macOS 15).
- While a preview or scan runs, nothing can be dragged (the busy overlay covers the preview and
  the fields are disabled, as today).
- Side panel: with Custom, the rows are Area, X (mm), Y (mm), Width (mm), Height (mm), in that
  order, with the same number fields and the same Return behaviour as Width and Height today.
- Placeholder before any preview: with Custom chosen, "No preview yet. Place the document face
  down on the glass, then click Preview."; with a paper size, today's text (top-left corner).

## Screens

The approved wireframe shows the four states: Custom before any preview (four fields, the
placeholder), a paper size after a preview (dimmed outside, no handles), Custom after a preview
with its corner handles, and Custom while being resized with the fields following. The
wireframe draws the line white in greys; the text wins: the line is the system accent colour
with a dark halo.

**Kind:** desktop

**Mocks:** `docs/superpowers/specs/2026-12-20-movable-custom-area-design-screens.html`

- **UI-1**: Choosing Custom in Area shows X, Y, Width and Height fields in mm, in that order, and choosing a paper size hides all four
- **UI-2**: Before any preview with Custom chosen, the placeholder asks to place the document face down on the glass, without mentioning the top-left corner
- **UI-3**: After a preview, the glass outside the chosen area is dimmed for every area, paper sizes included
- **UI-4**: After a preview, the area border is a solid accent-coloured line with a dark halo, visible on both a white page and a dark photo
- **UI-5**: After a preview, a paper size area sits at the top-left with no handles and cannot be dragged
- **UI-6**: After a preview, a Custom area shows four corner handles
- **UI-7**: Dragging inside a Custom area moves it, and the X and Y fields and the outline follow during the drag
- **UI-8**: Dragging a corner handle resizes the area with the opposite corner fixed, and the Width and Height fields and the size label follow during the drag
- **UI-9**: Dragging cannot push the area off the glass or make it smaller than 5 mm on either side
- **UI-10**: Typing in X, Y, Width or Height moves or resizes the outline at once without a new preview
- **UI-11**: The pointer shows an open hand over a Custom area, a closed hand while moving it, and a diagonal resize pointer over a corner handle
- **UI-12**: While a preview or scan runs, the area cannot be dragged
- **UI-13**: The layout follows the approved wireframe

## Tests

- Geometry: FS W x/y in pixels for an offset Custom area; X = Y = 0 still matches the VueScan
  A4 bytes; an area partly off the glass is clipped (outline, label, FS W); an area fully off
  the glass or with negative X/Y is invalid.
- Move and resize: snapping, clamping at each edge, the 5 mm minimum, no flip past the anchor,
  each of the four corners.
- Decoding settings JSON without `customXMM` / `customYMM` keeps the other area values and
  sets X = Y = 0.
- Session: a drag updates `settings.area` and is persisted; dragging is refused while busy or
  when Area is a paper size.

## Left to the builder

- Exact names and signatures of the move/resize functions and the session entry point.
- Label placement when the area is too small to hold it.
- The exact dim opacity and halo colour, within the rule above.
- README and CLAUDE.md updates (the area is no longer always anchored top-left).

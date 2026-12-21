# Reset the Custom area on a new preview — design

## Intent

With Area set to Custom, the owner places the rectangle over one document, scans it, then
puts the next document on the glass and clicks Preview again. Today the rectangle stays
where it was, sized for the previous document, which does not match the new one. The owner
wants a clean slate: a new preview over an existing one puts the Custom rectangle back to
its default, ready to be placed again.

## Goals

- When a preview finishes while an earlier preview image is shown, and Area is Custom, the
  Custom area goes back to its default: X 0, Y 0, Width 100, Height 100 mm. Area stays on
  Custom.
- The reset happens when the new image replaces the old one, so the outline always matches
  the image under it.
- The side-panel fields and the outline show the default values at once, and the reset
  area is saved like any other settings change. It is still there after a restart.

## Non-goals

- No other setting changes: resolution, mode, format, JPEG quality, gamma, host, timeout
  and save folder stay as they are.
- The first preview after launch, when no preview image is shown yet, keeps the area
  restored from the saved settings.
- Paper sizes (A4, A5, A6, Letter, Whole glass) are fixed and untouched. With one of them
  selected, the stored Custom values are not reset either.
- No undo, no setting to turn the behaviour off, no new control.

## Anti-goals

- A cancelled or failed preview must not reset the area: the old image and the rectangle
  the owner placed both stay.
- A scan (as opposed to a preview) never resets the area.

## Approaches

1. **Reset in `ScanSession` when the new preview image arrives** (chosen). The outline
   never sits over the wrong image, and a cancelled or failed preview costs nothing. The
   cost is that the rectangle only moves once the preview finishes, a few seconds after
   the click.
2. Reset in `ScanSession` at the click. Most literal reading of "on re-click", but the
   default rectangle sits over the old image for the length of the preview, and a cancel or
   failure loses the area. Rejected.
3. Reset in the SwiftUI view. Rejected: every other area rule lives in `ScanSession`, where
   the tests check it with the scripted fake scanner and no hardware.

## Design

- In `ScanSession.run`, on a successful preview, before assigning the new `previewImage`:
  if an earlier `previewImage` exists and `settings.area.paper == .custom`, set the Custom
  position and size to the values of a fresh `ScanSettings().area`. They are not copied as
  literals, so there is one source for the default.
- Going through `settings` reuses its `didSet`, which persists the change.
- No screens: no control or layout changes. The existing outline and X/Y/Width/Height fields
  show the new values.

## Tests

`ScanSessionTests`, with the fake scanner service:

- A second successful preview with a moved and resized Custom area resets it to 0, 0,
  100 × 100. Area stays Custom and the saved settings hold the reset values.
- The first preview (no earlier image) keeps the area.
- A cancelled and a failed second preview keep the area.
- With a paper size selected, a second preview changes no setting.
- A scan after a preview keeps the area.

## Left to the builder

- Whether the reset goes in a small helper on `ScanArea` (e.g. a "with default Custom
  geometry" copy) or inline in `ScanSession`.

# Reset the scan area on a new preview — design

## Intent

The owner sets up the area for one document (a paper size, or a Custom rectangle placed on
the preview), scans it, then puts the next document on the glass and clicks Preview again.
Today the area stays as it was, set up for the previous document. The owner wants a clean
slate: a new preview over an existing one puts the area back to its default, A4, ready to
be chosen again for the new document.

## Goals

- When a preview finishes while an earlier preview image is shown, the whole area goes back
  to the default of a fresh install: Area A4, and the stored Custom rectangle X 0, Y 0,
  Width 100, Height 100 mm. Resetting the Custom rectangle too means that picking Custom
  afterwards also starts from the default (owner asked for the area default; the Custom
  part is the designer's call).
- This applies whatever area was selected: Custom, A5, A6, Letter or Whole glass all go
  back to A4.
- The reset happens when the new image replaces the old one, so the outline always matches
  the image under it.
- The Area picker, the Custom fields (hidden again, since Area is no longer Custom) and the
  outline show the default at once, and the reset area is saved like any other settings
  change. It is still there after a restart.

## Non-goals

- No other setting changes: resolution, mode, format, JPEG quality, gamma, host, timeout
  and save folder stay as they are.
- The first preview after launch, when no preview image is shown yet, keeps the area
  restored from the saved settings.
- No undo, no setting to turn the behaviour off, no new control.

## Anti-goals

- A cancelled or failed preview must not reset the area: the old image and the area the
  owner set up both stay.
- A scan (as opposed to a preview) never resets the area.

## Approaches

1. **Reset in `ScanSession` when the new preview image arrives** (chosen). The outline
   never sits over the wrong image, and a cancelled or failed preview costs nothing. The
   cost is that the area only changes once the preview finishes, a few seconds after the
   click.
2. Reset in `ScanSession` at the click. Most literal reading of "on re-click", but the
   default area sits over the old image for the length of the preview, and a cancel or
   failure loses the area. Rejected.
3. Reset in the SwiftUI view. Rejected: every other area rule lives in `ScanSession`, where
   the tests check it with the scripted fake scanner and no hardware.

## Design

- In `ScanSession.run`, on a successful preview, before assigning the new `previewImage`:
  if an earlier `previewImage` exists, set `settings.area` to a fresh `ScanSettings().area`.
  The default is not copied as literals, so there is one source for it.
- Going through `settings` reuses its `didSet`, which persists the change.
- No screens: no control or layout changes. The existing Area picker, Custom fields and
  outline show the new values.

## Tests

`ScanSessionTests`, with the fake scanner service:

- A second successful preview with a moved and resized Custom area resets the area to A4
  with the Custom rectangle at 0, 0, 100 × 100, and the saved settings hold those values.
- A second successful preview with another paper size (e.g. Letter) resets it to A4.
- The first preview (no earlier image) keeps the area.
- A cancelled and a failed second preview keep the area.
- A scan after a preview keeps the area.
- A second preview changes no other setting.

import CoreGraphics
import Foundation

public enum AreaCorner: CaseIterable, Sendable {
  case topLeading, topTrailing, bottomLeading, bottomTrailing
}

extension ScanArea {
  /// Smallest side a dragged area can shrink to, so a handle can neither
  /// collapse the area to nothing nor flip it inside out.
  public static let minimumSideMM: Double = 5

  /// Moves a custom area, snapped to whole millimetres and kept on the glass.
  /// Starts from the clipped rect so the stored fields match what is scanned.
  /// Paper sizes and invalid custom areas are returned unchanged.
  public func moved(by deltaMM: CGSize, bedWidthMM: Double, bedHeightMM: Double) -> ScanArea {
    guard paper == .custom, let r = rectMM(bedWidthMM: bedWidthMM, bedHeightMM: bedHeightMM)
    else { return self }
    let x = min(max((r.minX + deltaMM.width).rounded(), 0), bedWidthMM - r.width)
    let y = min(max((r.minY + deltaMM.height).rounded(), 0), bedHeightMM - r.height)
    return writing(CGRect(x: x, y: y, width: r.width, height: r.height))
  }

  /// Drags one corner to a point on the glass while the opposite corner stays
  /// fixed. Snapped to whole millimetres, never smaller than `minimumSideMM`,
  /// never past the glass. An area already under that size keeps its trailing
  /// edge and is clamped at 0, so a leading handle cannot leave the glass. Paper sizes and invalid custom areas are unchanged.
  public func resized(
    corner: AreaCorner, to pointMM: CGPoint, bedWidthMM: Double, bedHeightMM: Double
  ) -> ScanArea {
    guard paper == .custom, let r = rectMM(bedWidthMM: bedWidthMM, bedHeightMM: bedHeightMM)
    else { return self }
    let side = ScanArea.minimumSideMM
    var minX = r.minX
    var maxX = r.maxX
    var minY = r.minY
    var maxY = r.maxY
    switch corner {
    case .topLeading, .bottomLeading:
      minX = min(max(pointMM.x.rounded(), 0), max(r.maxX - side, 0))
    case .topTrailing, .bottomTrailing:
      maxX = min(max(pointMM.x.rounded(), r.minX + side), bedWidthMM)
    }
    switch corner {
    case .topLeading, .topTrailing:
      minY = min(max(pointMM.y.rounded(), 0), max(r.maxY - side, 0))
    case .bottomLeading, .bottomTrailing:
      maxY = min(max(pointMM.y.rounded(), r.minY + side), bedHeightMM)
    }
    return writing(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
  }

  private func writing(_ rect: CGRect) -> ScanArea {
    var copy = self
    copy.customXMM = rect.minX
    copy.customYMM = rect.minY
    copy.customWidthMM = rect.width
    copy.customHeightMM = rect.height
    return copy
  }
}

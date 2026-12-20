import CoreGraphics
import Foundation

public enum PaperSize: String, CaseIterable, Codable, Sendable {
  case a4, a5, a6, letter, wholeGlass, custom

  public var label: String {
    switch self {
    case .a4: "A4"
    case .a5: "A5"
    case .a6: "A6"
    case .letter: "Letter"
    case .wholeGlass: "Whole glass"
    case .custom: "Custom"
    }
  }

  /// Fixed paper dimensions; nil when the size depends on the device or the user.
  fileprivate var fixedSizeMM: (width: Double, height: Double)? {
    switch self {
    case .a4: (210, 297)
    case .a5: (148, 210)
    case .a6: (105, 148)
    case .letter: (215.9, 279.4)
    case .wholeGlass, .custom: nil
    }
  }
}

public enum GeometryError: Error, Equatable, LocalizedError {
  case invalidArea

  public var errorDescription: String? {
    "The scan area must have a width and a height greater than zero."
  }
}

public struct ScanArea: Codable, Equatable, Sendable {
  public var paper: PaperSize
  public var customWidthMM: Double
  public var customHeightMM: Double
  /// Offset of the custom area from the glass's top-left corner. Kept when the
  /// paper size changes so switching back to Custom restores the position.
  public var customXMM: Double
  public var customYMM: Double

  public init(
    paper: PaperSize, customWidthMM: Double, customHeightMM: Double,
    customXMM: Double = 0, customYMM: Double = 0
  ) {
    self.paper = paper
    self.customWidthMM = customWidthMM
    self.customHeightMM = customHeightMM
    self.customXMM = customXMM
    self.customYMM = customYMM
  }

  private enum CodingKeys: String, CodingKey {
    case paper, customWidthMM, customHeightMM, customXMM, customYMM
  }

  // Every field is optional so settings saved before the position existed keep
  // their paper and size instead of failing to decode and resetting.
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    paper = try c.decodeIfPresent(PaperSize.self, forKey: .paper) ?? .a4
    customWidthMM = try c.decodeIfPresent(Double.self, forKey: .customWidthMM) ?? 100
    customHeightMM = try c.decodeIfPresent(Double.self, forKey: .customHeightMM) ?? 100
    customXMM = try c.decodeIfPresent(Double.self, forKey: .customXMM) ?? 0
    customYMM = try c.decodeIfPresent(Double.self, forKey: .customYMM) ?? 0
  }

  /// The area on the glass in millimetres, origin top-left, clipped to the bed;
  /// nil for a custom area that is empty, starts off the glass or is not a
  /// number (the scanner would reject it or return an empty image).
  public func rectMM(bedWidthMM: Double, bedHeightMM: Double) -> CGRect? {
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    switch paper {
    case .wholeGlass:
      (x, y, w, h) = (0, 0, bedWidthMM, bedHeightMM)
    case .custom:
      (x, y, w, h) = (customXMM, customYMM, customWidthMM, customHeightMM)
    default:
      guard let size = paper.fixedSizeMM else { return nil }
      (x, y, w, h) = (0, 0, size.width, size.height)
    }
    // Written as positive comparisons so NaN fails them. The right and bottom
    // edges are clamped by hand rather than with CGRect.intersection so that an
    // infinite size clamps to the bed instead of producing an infinite rect.
    guard w > 0, h > 0, x >= 0, y >= 0, x < bedWidthMM, y < bedHeightMM else { return nil }
    let maxX = min(x + w, bedWidthMM)
    let maxY = min(y + h, bedHeightMM)
    guard maxX > x, maxY > y else { return nil }
    return CGRect(x: x, y: y, width: maxX - x, height: maxY - y)
  }

  public func label(bedWidthMM: Double, bedHeightMM: Double) -> String {
    guard let r = rectMM(bedWidthMM: bedWidthMM, bedHeightMM: bedHeightMM) else {
      return paper.label
    }
    let dims = "\(Self.format(r.width)) × \(Self.format(r.height)) mm"
    return paper == .custom ? dims : "\(paper.label) · \(dims)"
  }

  /// One decimal only when the value is not whole, so "210" but "215.9".
  private static func format(_ mm: Double) -> String {
    abs(mm - mm.rounded()) < 0.05 ? String(format: "%.0f", mm) : String(format: "%.1f", mm)
  }
}

public enum Geometry {
  private static let previewDPI = 75

  /// Converts the area in millimetres into the pixel geometry FS W expects,
  /// clamped to the bed so a paper slightly larger than the glass (letter
  /// width, A4 rounding) still scans.
  public static func parameters(
    dpi: Int, color: Bool, gamma: Double, area: ScanArea, device: Device
  ) throws -> ScanParameters {
    guard let rect = area.rectMM(bedWidthMM: device.widthMM, bedHeightMM: device.heightMM) else {
      throw GeometryError.invalidArea
    }
    let maxWidth = device.flatbedPixels * dpi / device.opticalDPI
    let maxHeight = device.flatbedLines * dpi / device.opticalDPI
    // Clamp in the floating-point domain: Int(Double) traps on infinity or
    // out-of-range values, and custom values come straight from user input.
    func pixels(_ mm: Double, max limit: Int) -> Int {
      Int(min((mm / 25.4 * Double(dpi)).rounded(), Double(limit)))
    }
    let x = pixels(rect.minX, max: maxWidth)
    let y = pixels(rect.minY, max: maxHeight)
    // Rounding the origin and the size separately can overshoot the bed by one
    // pixel, so the size is limited to what remains after the origin.
    let width = min(pixels(rect.width, max: maxWidth), maxWidth - x)
    let height = min(pixels(rect.height, max: maxHeight), maxHeight - y)
    guard width > 0, height > 0 else { throw GeometryError.invalidArea }
    return ScanParameters(
      dpi: dpi, color: color, x: x, y: y, width: width, height: height, gamma: gamma)
  }

  /// The preview always covers the whole glass in colour, at a low resolution
  /// so it is quick, so the user can then pick any area on it.
  public static func previewParameters(gamma: Double, device: Device) -> ScanParameters {
    let whole = ScanArea(paper: .wholeGlass, customWidthMM: 0, customHeightMM: 0)
    // Whole glass is always a valid area, so this cannot throw.
    return try! parameters(
      dpi: previewDPI, color: true, gamma: gamma, area: whole, device: device)
  }

  /// The area as fractions of the bed, origin top-left, clamped to 0...1.
  public static func outline(area: ScanArea, device: Device) -> CGRect? {
    guard let r = area.rectMM(bedWidthMM: device.widthMM, bedHeightMM: device.heightMM) else {
      return nil
    }
    return CGRect(
      x: r.minX / device.widthMM, y: r.minY / device.heightMM,
      width: r.width / device.widthMM, height: r.height / device.heightMM)
  }
}

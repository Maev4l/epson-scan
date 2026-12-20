import CoreGraphics
import Foundation

public enum PaperSize: String, CaseIterable, Codable, Sendable {
  case a4, a5, a6, letter, wholeGlass, custom

  public var label: String {
    switch self {
    case .a4: return "A4"
    case .a5: return "A5"
    case .a6: return "A6"
    case .letter: return "Letter"
    case .wholeGlass: return "Whole glass"
    case .custom: return "Custom"
    }
  }

  /// Fixed paper dimensions; nil when the size depends on the device or the user.
  fileprivate var fixedSizeMM: (width: Double, height: Double)? {
    switch self {
    case .a4: return (210, 297)
    case .a5: return (148, 210)
    case .a6: return (105, 148)
    case .letter: return (215.9, 279.4)
    case .wholeGlass, .custom: return nil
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

  public init(paper: PaperSize, customWidthMM: Double, customHeightMM: Double) {
    self.paper = paper
    self.customWidthMM = customWidthMM
    self.customHeightMM = customHeightMM
  }

  /// Area in millimetres, or nil for a custom size that is not positive (which
  /// the scanner would reject or turn into an empty image).
  public func sizeMM(bedWidthMM: Double, bedHeightMM: Double) -> (width: Double, height: Double)? {
    switch paper {
    case .wholeGlass:
      return (bedWidthMM, bedHeightMM)
    case .custom:
      guard customWidthMM > 0, customHeightMM > 0 else { return nil }
      return (customWidthMM, customHeightMM)
    default:
      return paper.fixedSizeMM
    }
  }

  public func label(bedWidthMM: Double, bedHeightMM: Double) -> String {
    guard let s = sizeMM(bedWidthMM: bedWidthMM, bedHeightMM: bedHeightMM) else {
      return paper.label
    }
    let dims = "\(Self.format(s.width)) × \(Self.format(s.height)) mm"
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
    guard let size = area.sizeMM(bedWidthMM: device.widthMM, bedHeightMM: device.heightMM) else {
      throw GeometryError.invalidArea
    }
    let maxWidth = device.flatbedPixels * dpi / device.opticalDPI
    let maxHeight = device.flatbedLines * dpi / device.opticalDPI
    // Clamp in the floating-point domain: Int(Double) traps on infinity or
    // out-of-range values, and custom sizes come straight from user input.
    func pixels(_ mm: Double, max limit: Int) -> Int {
      Int(min((mm / 25.4 * Double(dpi)).rounded(), Double(limit)))
    }
    return ScanParameters(
      dpi: dpi, color: color, x: 0, y: 0,
      width: pixels(size.width, max: maxWidth), height: pixels(size.height, max: maxHeight),
      gamma: gamma)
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
    guard let size = area.sizeMM(bedWidthMM: device.widthMM, bedHeightMM: device.heightMM) else {
      return nil
    }
    return CGRect(
      x: 0, y: 0,
      width: min(size.width / device.widthMM, 1), height: min(size.height / device.heightMM, 1))
  }
}

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum OutputFormat: String, CaseIterable, Codable, Sendable {
  case pdf, jpeg, png

  public var label: String {
    switch self {
    case .pdf: "PDF"
    case .jpeg: "JPEG"
    case .png: "PNG"
    }
  }

  public var fileExtension: String {
    switch self {
    case .pdf: "pdf"
    case .jpeg: "jpg"
    case .png: "png"
    }
  }

  /// PNG is lossless, so the quality setting only matters for the two JPEG-based formats.
  public var usesQuality: Bool { self != .png }
}

public enum OutputError: Error, Equatable, LocalizedError {
  case partialRow(bytes: Int, width: Int)
  case encodingFailed(String)
  case notWritable(path: String, reason: String)

  public var errorDescription: String? {
    switch self {
    case .partialRow(let bytes, let width):
      "The scan data (\(bytes) bytes) is not a whole number of \(width)-pixel rows."
    case .encodingFailed(let reason):
      "The image could not be encoded: \(reason)"
    case .notWritable(let path, let reason):
      "Cannot save to \(path): \(reason)"
    }
  }
}

/// Packed 8-bit RGB (3 bytes per pixel) or gray (1 byte per pixel) rows as received from the scanner.
public struct RawImage: Sendable {
  public let pixels: [UInt8]
  public let width: Int
  public let height: Int
  public let bytesPerPixel: Int

  public init(pixels: [UInt8], width: Int, bytesPerPixel: Int) throws {
    // Only gray (1) and RGB (3) map to a CGImage; empty input would also make CGImage return nil
    // and crash cgImage(), so reject both here since the bytes come from the network.
    // A truncated last row would shear the picture, so refuse it instead of guessing.
    guard width > 0, bytesPerPixel == 1 || bytesPerPixel == 3, !pixels.isEmpty,
      pixels.count % (width * bytesPerPixel) == 0
    else {
      throw OutputError.partialRow(bytes: pixels.count, width: width)
    }
    self.pixels = pixels
    self.width = width
    self.bytesPerPixel = bytesPerPixel
    self.height = pixels.count / (width * bytesPerPixel)
  }

  public func cgImage() -> CGImage {
    let gray = bytesPerPixel == 1
    let space = gray ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: bytesPerPixel * 8,
      bytesPerRow: width * bytesPerPixel, space: space,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
      decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }
}

public enum OutputWriter {
  public static func encode(_ image: RawImage, format: OutputFormat, dpi: Int, quality: Int) throws
    -> Data
  {
    switch format {
    case .png:
      return try imageData(image, type: UTType.png, dpi: dpi, quality: nil)
    case .jpeg:
      return try imageData(image, type: UTType.jpeg, dpi: dpi, quality: quality)
    case .pdf:
      let jpeg = try imageData(image, type: UTType.jpeg, dpi: dpi, quality: quality)
      return pdf(image, jpeg: jpeg, dpi: dpi)
    }
  }

  /// Creates the folder when missing and writes atomically, so a failure leaves no partial file.
  public static func write(
    _ image: RawImage, format: OutputFormat, dpi: Int, quality: Int, to url: URL
  ) throws {
    let data = try encode(image, format: format, dpi: dpi, quality: quality)
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
    } catch {
      throw OutputError.notWritable(
        path: url.path(percentEncoded: false), reason: error.localizedDescription)
    }
  }

  private static func imageData(_ image: RawImage, type: UTType, dpi: Int, quality: Int?) throws
    -> Data
  {
    let out = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)
    else { throw OutputError.encodingFailed("no \(type.identifier) encoder") }
    var properties: [CFString: Any] = [
      kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi,
    ]
    if let quality {
      properties[kCGImageDestinationLossyCompressionQuality] = Double(quality) / 100
    }
    CGImageDestinationAddImage(destination, image.cgImage(), properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      throw OutputError.encodingFailed("\(type.identifier) finalize failed")
    }
    return out as Data
  }

  /// One-page PDF embedding the JPEG stream directly (DCTDecode): small output and no PDF
  /// dependency for a fixed, tiny document structure.
  private static func pdf(_ image: RawImage, jpeg: Data, dpi: Int) -> Data {
    let colorSpace = image.bytesPerPixel == 1 ? "/DeviceGray" : "/DeviceRGB"
    // PDF user space unit is 1/72 inch, so the page prints at the scanned physical size.
    func points(_ pixels: Int) -> String {
      String(format: "%.2f", Double(pixels) * 72 / Double(dpi))
    }
    let pageWidth = points(image.width)
    let pageHeight = points(image.height)
    let content = "q \(pageWidth) 0 0 \(pageHeight) 0 0 cm /Im0 Do Q"

    var objects: [Data] = [
      Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
      Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
      Data(
        ("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(pageWidth) \(pageHeight)] "
          + "/Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>").utf8),
    ]
    var imageObject = Data(
      "<< /Type /XObject /Subtype /Image /Width \(image.width) /Height \(image.height) /ColorSpace \(colorSpace) /BitsPerComponent 8 /Filter /DCTDecode /Length \(jpeg.count) >>\nstream\n"
        .utf8)
    imageObject.append(jpeg)
    imageObject.append(Data("\nendstream".utf8))
    objects.append(imageObject)
    objects.append(
      Data("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream".utf8))

    var out = Data("%PDF-1.4\n".utf8)
    // Comment line of high-bit bytes: tells file-transfer tools the PDF is binary, not text.
    out.append(contentsOf: [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
    var offsets: [Int] = []
    for (index, object) in objects.enumerated() {
      offsets.append(out.count)
      out.append(Data("\(index + 1) 0 obj\n".utf8))
      out.append(object)
      out.append(Data("\nendobj\n".utf8))
    }
    let xref = out.count
    var table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
    for offset in offsets { table += String(format: "%010d 00000 n \n", offset) }
    table +=
      "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
    out.append(Data(table.utf8))
    return out
  }
}

public enum OutputNaming {
  /// `scan-yyyyMMdd-HHmmss.<ext>` in the current time zone; a taken name gets `-2`, `-3`, ...
  /// so two scans within the same second never overwrite each other.
  public static func nextURL(
    in folder: URL, format: OutputFormat, date: Date, exists: (URL) -> Bool
  ) -> URL {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .current
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let base = "scan-\(formatter.string(from: date))"
    var candidate = folder.appending(component: "\(base).\(format.fileExtension)")
    var suffix = 2
    while exists(candidate) {
      candidate = folder.appending(component: "\(base)-\(suffix).\(format.fileExtension)")
      suffix += 1
    }
    return candidate
  }
}

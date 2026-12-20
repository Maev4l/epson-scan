import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import EscanKit

private func noisyImage(width: Int = 64, height: Int = 64, bpp: Int = 3) throws -> RawImage {
  var generator = SystemRandomNumberGenerator()
  let pixels = (0..<(width * height * bpp)).map { _ in UInt8.random(in: 0...255, using: &generator)
  }
  return try RawImage(pixels: pixels, width: width, bytesPerPixel: bpp)
}

private func temporaryFolder() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    "escan-output-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

@Suite struct OutputTests {
  @Test func rawImageRejectsPartialRow() {
    #expect(throws: OutputError.partialRow(bytes: 2, width: 2)) {
      try RawImage(pixels: [1, 2], width: 2, bytesPerPixel: 3)
    }
  }

  // A scan that returns no rows must surface as an error, not crash cgImage().
  @Test func rawImageRejectsEmptyPixels() {
    #expect(throws: OutputError.self) {
      try RawImage(pixels: [], width: 2, bytesPerPixel: 3)
    }
  }

  @Test(arguments: [2, 4]) func rawImageRejectsUnsupportedBytesPerPixel(bpp: Int) {
    #expect(throws: OutputError.self) {
      try RawImage(pixels: [UInt8](repeating: 0, count: 2 * bpp), width: 2, bytesPerPixel: bpp)
    }
  }

  @Test func rgbImageKeepsPixelValues() throws {
    let image = try RawImage(pixels: [10, 20, 30, 40, 50, 60], width: 2, bytesPerPixel: 3)
    #expect(image.height == 1)
    let cg = image.cgImage()
    let data = try #require(cg.dataProvider?.data)
    let bytes = [UInt8](data as Data)
    let bytesPerPixel = cg.bitsPerPixel / 8
    let rgb = Array(bytes[bytesPerPixel..<(bytesPerPixel + 3)])
    #expect(rgb == [40, 50, 60])
  }

  @Test func pdfXrefOffsetsPointAtObjects() throws {
    let image = try noisyImage(width: 150, height: 300, bpp: 1)
    let data = try OutputWriter.encode(image, format: .pdf, dpi: 150, quality: 85)
    // Latin-1 keeps a 1:1 mapping between characters and bytes, even for the JPEG stream.
    let latin = String(data: data, encoding: .isoLatin1) ?? ""
    #expect(latin.contains("/MediaBox [0 0 72.00 144.00]"))
    #expect(latin.contains("/DeviceGray"))
    let lines = latin.components(separatedBy: "\n")
    let xrefIndex = try #require(lines.firstIndex(of: "xref"))
    let entries = lines[(xrefIndex + 3)..<(xrefIndex + 8)]
    #expect(entries.count == 5)
    let bytes = [UInt8](data)
    for (i, entry) in entries.enumerated() {
      let offset = try #require(Int(entry.prefix(10)))
      let expected = Array("\(i + 1) 0 obj".utf8)
      #expect(Array(bytes[offset..<(offset + expected.count)]) == expected)
    }
  }

  @Test(arguments: [OutputFormat.png, .jpeg]) func carriesTheScanDPI(format: OutputFormat) throws {
    let data = try OutputWriter.encode(try noisyImage(), format: format, dpi: 300, quality: 85)
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let props =
      try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect((props[kCGImagePropertyDPIWidth] as? Double) == 300)
  }

  @Test func jpegQualityChangesSize() throws {
    let image = try noisyImage()
    let low = try OutputWriter.encode(image, format: .jpeg, dpi: 300, quality: 20)
    let high = try OutputWriter.encode(image, format: .jpeg, dpi: 300, quality: 95)
    #expect(low.count < high.count)
  }

  private var date: Date {
    var parts = DateComponents()
    parts.year = 2026
    parts.month = 12
    parts.day = 20
    parts.hour = 14
    parts.minute = 35
    parts.second = 2
    return Calendar.current.date(from: parts)!
  }

  @Test func nextURLUsesTimestampName() {
    let folder = URL(fileURLWithPath: "/scans")
    let pdf = OutputNaming.nextURL(in: folder, format: .pdf, date: date) { _ in false }
    #expect(pdf.lastPathComponent == "scan-20261220-143502.pdf")
    let jpg = OutputNaming.nextURL(in: folder, format: .jpeg, date: date) { _ in false }
    #expect(jpg.lastPathComponent == "scan-20261220-143502.jpg")
  }

  @Test func nextURLAddsSuffixWhenTaken() {
    let folder = URL(fileURLWithPath: "/scans")
    let taken: Set<String> = ["scan-20261220-143502.pdf"]
    let second = OutputNaming.nextURL(in: folder, format: .pdf, date: date) {
      taken.contains($0.lastPathComponent)
    }
    #expect(second.lastPathComponent == "scan-20261220-143502-2.pdf")
    let more = taken.union(["scan-20261220-143502-2.pdf"])
    let third = OutputNaming.nextURL(in: folder, format: .pdf, date: date) {
      more.contains($0.lastPathComponent)
    }
    #expect(third.lastPathComponent == "scan-20261220-143502-3.pdf")
  }

  @Test func writeCreatesMissingFolder() throws {
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("a/b/scan.png")
    try OutputWriter.write(try noisyImage(), format: .png, dpi: 300, quality: 85, to: url)
    #expect(FileManager.default.fileExists(atPath: url.path))
  }

  @Test func writeToReadOnlyFolderThrowsNotWritable() throws {
    let root = try temporaryFolder()
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
      try? FileManager.default.removeItem(at: root)
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
    let url = root.appendingPathComponent("scan.png")
    do {
      try OutputWriter.write(try noisyImage(), format: .png, dpi: 300, quality: 85, to: url)
      Issue.record("expected notWritable")
    } catch let error as OutputError {
      guard case .notWritable = error else {
        Issue.record("wrong error \(error)")
        return
      }
    }
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }
}

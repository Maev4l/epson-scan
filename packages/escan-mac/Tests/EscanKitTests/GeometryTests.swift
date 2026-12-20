import CoreGraphics
import Foundation
import Testing

@testable import EscanKit

private let device = Device(
  product: "PID 0852", commandLevel: "B", opticalDPI: 2400, minDPI: 50, maxDPI: 2400,
  flatbedPixels: 20400, flatbedLines: 28080)

private func area(_ paper: PaperSize, w: Double = 100, h: Double = 100) -> ScanArea {
  ScanArea(paper: paper, customWidthMM: w, customHeightMM: h)
}

@Suite struct GeometryTests {
  @Test func a4At300MatchesVueScan() throws {
    let p = try Geometry.parameters(
      dpi: 300, color: true, gamma: 2.2, area: area(.a4), device: device)
    #expect(p.width == 2480 && p.height == 3508 && p.x == 0 && p.y == 0)
    #expect(p.dpi == 300 && p.color && p.gamma == 2.2)
  }

  @Test func letterIsClampedToTheBed() throws {
    let p = try Geometry.parameters(
      dpi: 300, color: true, gamma: 2.2, area: area(.letter), device: device)
    #expect(p.width == 2550 && p.height == 3300)
  }

  @Test func wholeGlassPreviewAt75() {
    let p = Geometry.previewParameters(gamma: 2.2, device: device)
    #expect(p.dpi == 75 && p.color && p.width == 637 && p.height == 877)
  }

  @Test func customAreaInPixels() throws {
    let p = try Geometry.parameters(
      dpi: 600, color: false, gamma: 2.2, area: area(.custom, w: 85, h: 55), device: device)
    #expect(p.width == 2008 && p.height == 1299 && !p.color)
  }

  @Test func customAreaMustBePositive() {
    let a = area(.custom, w: 0, h: 55)
    #expect(throws: GeometryError.invalidArea) {
      try Geometry.parameters(dpi: 300, color: true, gamma: 2.2, area: a, device: device)
    }
    #expect(Geometry.outline(area: a, device: device) == nil)
  }

  @Test func hugeOrInfiniteCustomSizeIsClampedNotTrapped() throws {
    for v in [Double.infinity, 1e300] {
      let p = try Geometry.parameters(
        dpi: 2400, color: true, gamma: 2.2, area: area(.custom, w: v, h: v), device: device)
      #expect(p.width == 20400 && p.height == 28080)
    }
  }

  @Test func a4OutlineFractions() throws {
    let r = try #require(Geometry.outline(area: area(.a4), device: device))
    #expect(abs(r.minX) < 0.0001 && abs(r.minY) < 0.0001)
    #expect(abs(r.width - 210 / 215.9) < 0.0001)
    #expect(abs(r.height - 297 / 297.18) < 0.0001)
  }

  @Test func outlineIsClampedToTheBed() throws {
    let r = try #require(Geometry.outline(area: area(.custom, w: 500, h: 500), device: device))
    #expect(r.width == 1 && r.height == 1)
  }

  @Test func areaLabels() {
    let w = device.widthMM
    let h = device.heightMM
    #expect(area(.a4).label(bedWidthMM: w, bedHeightMM: h) == "A4 · 210 × 297 mm")
    #expect(area(.custom, w: 85, h: 55).label(bedWidthMM: w, bedHeightMM: h) == "85 × 55 mm")
    #expect(
      area(.wholeGlass).label(bedWidthMM: w, bedHeightMM: h) == "Whole glass · 215.9 × 297.2 mm")
  }
}

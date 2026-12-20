import CoreGraphics
import Foundation
import Testing

@testable import EscanKit

private let device = Device(
  product: "PID 0852", commandLevel: "B", opticalDPI: 2400, minDPI: 50, maxDPI: 2400,
  flatbedPixels: 20400, flatbedLines: 28080)

private func area(
  _ paper: PaperSize, w: Double = 100, h: Double = 100, x: Double = 0, y: Double = 0
) -> ScanArea {
  ScanArea(paper: paper, customWidthMM: w, customHeightMM: h, customXMM: x, customYMM: y)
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

  @Test func customAreaOffsetInPixels() throws {
    let p = try Geometry.parameters(
      dpi: 600, color: true, gamma: 2.2, area: area(.custom, w: 120, h: 90, x: 40, y: 60),
      device: device)
    #expect(p.x == 945 && p.y == 1417 && p.width == 2835 && p.height == 2126)
  }

  @Test func customAreaPartlyOffGlassIsClipped() throws {
    let a = area(.custom, w: 100, h: 100, x: 150, y: 250)
    let r = try #require(Geometry.outline(area: a, device: device))
    #expect(abs(r.minX - 150 / 215.9) < 0.0001)
    #expect(abs(r.width - 65.9 / 215.9) < 0.0001)
    #expect(abs(r.height - 47.18 / 297.18) < 0.0001)
    #expect(a.label(bedWidthMM: device.widthMM, bedHeightMM: device.heightMM) == "65.9 × 47.2 mm")
    let p = try Geometry.parameters(dpi: 300, color: true, gamma: 2.2, area: a, device: device)
    #expect(p.x == 1772 && p.x + p.width <= 2550)
  }

  @Test func invalidCustomPositions() {
    var areas: [ScanArea] = []
    for x in [-1, Double.nan, .infinity, 1e300, 215.9] { areas.append(area(.custom, x: x)) }
    for y in [-1, Double.nan, 297.18] { areas.append(area(.custom, y: y)) }
    for a in areas {
      #expect(a.rectMM(bedWidthMM: device.widthMM, bedHeightMM: device.heightMM) == nil)
      #expect(Geometry.outline(area: a, device: device) == nil)
      #expect(throws: GeometryError.invalidArea) {
        try Geometry.parameters(dpi: 300, color: true, gamma: 2.2, area: a, device: device)
      }
    }
  }

  @Test func cornerAreaStaysWithinBedAt2400() throws {
    let a = area(.custom, w: 100, h: 100, x: 115.9, y: 197.18)
    let p = try Geometry.parameters(dpi: 2400, color: true, gamma: 2.2, area: a, device: device)
    #expect(p.x + p.width <= 20400 && p.y + p.height <= 28080)
    #expect(p.width > 0 && p.height > 0)
  }

  @Test func paperSwitchKeepsCustomPosition() throws {
    var a = area(.custom, w: 50, h: 50, x: 40, y: 60)
    a.paper = .a4
    let whole = try #require(Geometry.outline(area: a, device: device))
    #expect(whole.minX == 0 && whole.minY == 0)
    a.paper = .custom
    let back = try #require(Geometry.outline(area: a, device: device))
    #expect(abs(back.minX - 40 / 215.9) < 0.0001 && abs(back.minY - 60 / 297.18) < 0.0001)
  }
}

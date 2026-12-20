import CoreGraphics
import Foundation
import Testing

@testable import EscanKit

private let bedW = 215.9
private let bedH = 297.18

private func custom(x: Double = 50, y: Double = 50, w: Double = 100, h: Double = 100) -> ScanArea {
  ScanArea(paper: .custom, customWidthMM: w, customHeightMM: h, customXMM: x, customYMM: y)
}

private func expectArea(
  _ a: ScanArea, x: Double, y: Double, w: Double, h: Double,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  #expect(abs(a.customXMM - x) < 0.001, "x", sourceLocation: sourceLocation)
  #expect(abs(a.customYMM - y) < 0.001, "y", sourceLocation: sourceLocation)
  #expect(abs(a.customWidthMM - w) < 0.001, "w", sourceLocation: sourceLocation)
  #expect(abs(a.customHeightMM - h) < 0.001, "h", sourceLocation: sourceLocation)
}

@Suite struct AreaEditingTests {
  @Test func moveSnapsToWholeMillimetres() {
    let a = custom(x: 10, y: 20, w: 100, h: 50)
      .moved(by: CGSize(width: 5.4, height: 7.6), bedWidthMM: bedW, bedHeightMM: bedH)
    expectArea(a, x: 15, y: 28, w: 100, h: 50)
  }

  @Test func moveStopsAtEachEdge() {
    let lo = custom().moved(
      by: CGSize(width: -1000, height: -1000), bedWidthMM: bedW, bedHeightMM: bedH)
    expectArea(lo, x: 0, y: 0, w: 100, h: 100)
    let hi = custom().moved(
      by: CGSize(width: 1000, height: 1000), bedWidthMM: bedW, bedHeightMM: bedH)
    expectArea(hi, x: 115.9, y: 197.18, w: 100, h: 100)
  }

  @Test func resizeKeepsOppositeCornerFixed() {
    func r(_ c: AreaCorner, _ x: Double, _ y: Double) -> ScanArea {
      custom().resized(corner: c, to: CGPoint(x: x, y: y), bedWidthMM: bedW, bedHeightMM: bedH)
    }
    expectArea(r(.bottomTrailing, 180.3, 170.6), x: 50, y: 50, w: 130, h: 121)
    expectArea(r(.topLeading, 20.4, 30.6), x: 20, y: 31, w: 130, h: 119)
    expectArea(r(.topTrailing, 170, 40), x: 50, y: 40, w: 120, h: 110)
    expectArea(r(.bottomLeading, 40, 160), x: 40, y: 50, w: 110, h: 110)
  }

  @Test func resizeNeverBelowFiveMillimetresNorFlips() {
    let a = custom().resized(
      corner: .bottomTrailing, to: .zero, bedWidthMM: bedW, bedHeightMM: bedH)
    expectArea(a, x: 50, y: 50, w: 5, h: 5)
    let b = custom().resized(
      corner: .topLeading, to: CGPoint(x: 300, y: 300), bedWidthMM: bedW, bedHeightMM: bedH)
    expectArea(b, x: 145, y: 145, w: 5, h: 5)
  }

  @Test func resizeStopsAtTheGlass() {
    let a = custom().resized(
      corner: .bottomTrailing, to: CGPoint(x: 1000, y: 1000), bedWidthMM: bedW, bedHeightMM: bedH)
    expectArea(a, x: 50, y: 50, w: 165.9, h: 247.18)
    let b = custom().resized(
      corner: .topLeading, to: CGPoint(x: -50, y: -50), bedWidthMM: bedW, bedHeightMM: bedH)
    expectArea(b, x: 0, y: 0, w: 150, h: 150)
  }

  @Test func narrowAreaAtTheEdgeStaysOnTheGlass() {
    let a = custom(x: 0, y: 0, w: 3, h: 3)
    for corner in AreaCorner.allCases {
      let r = a.resized(
        corner: corner, to: CGPoint(x: -10, y: -10), bedWidthMM: bedW, bedHeightMM: bedH)
      #expect(r.customXMM >= 0 && r.customYMM >= 0)
      #expect(r.rectMM(bedWidthMM: bedW, bedHeightMM: bedH) != nil)
    }
  }

  @Test func editingStartsFromTheClippedArea() {
    let a = custom(x: 150, y: 50, w: 100, h: 100)
      .moved(by: CGSize(width: -10, height: 0), bedWidthMM: bedW, bedHeightMM: bedH)
    expectArea(a, x: 140, y: 50, w: 65.9, h: 100)
  }

  @Test func paperSizesAreNotEdited() {
    let a4 = ScanArea(paper: .a4, customWidthMM: 100, customHeightMM: 100)
    #expect(a4.moved(by: CGSize(width: 10, height: 10), bedWidthMM: bedW, bedHeightMM: bedH) == a4)
    #expect(
      a4.resized(corner: .topLeading, to: CGPoint(x: 5, y: 5), bedWidthMM: bedW, bedHeightMM: bedH)
        == a4)
    let bad = custom(w: 0)
    #expect(
      bad.moved(by: CGSize(width: 10, height: 10), bedWidthMM: bedW, bedHeightMM: bedH) == bad)
    #expect(
      bad.resized(
        corner: .bottomTrailing, to: CGPoint(x: 90, y: 90), bedWidthMM: bedW, bedHeightMM: bedH)
        == bad)
  }
}

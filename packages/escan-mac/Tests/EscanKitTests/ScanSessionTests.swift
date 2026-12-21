import Foundation
import Testing

@testable import EscanKit

private let bed = Device(
  product: "PID 0852", commandLevel: "B", opticalDPI: 2400, minDPI: 50, maxDPI: 2400,
  flatbedPixels: 20400, flatbedLines: 28080)

/// 2026-12-20 14:35:02 in the current time zone, matching `OutputNaming`.
private func fixedNow() -> Date {
  var c = DateComponents()
  c.year = 2026
  c.month = 12
  c.day = 20
  c.hour = 14
  c.minute = 35
  c.second = 2
  return Calendar.current.date(from: c)!
}

@MainActor private struct Harness {
  let fake: FakeScannerService
  let defaults: UserDefaults
  let folder: URL
  let session: ScanSession
  private let suite: String

  init(settings: Bool = true) {
    suite = "escan-test-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)!
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("escan-session-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    fake = FakeScannerService(device: bed)
    session = ScanSession(service: fake, defaults: defaults, now: fixedNow)
    if settings { session.settings.saveFolder = folder }
  }

  func files() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
  }

  func cleanUp() {
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    try? FileManager.default.removeItem(at: folder)
    defaults.removePersistentDomain(forName: suite)
  }
}

/// Polls until `condition` holds; the session runs its operations in tasks.
@MainActor private func eventually(
  _ what: String, _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
  for _ in 0..<600 {
    if condition() { return }
    try? await Task.sleep(for: .milliseconds(5))
  }
  Issue.record("timed out waiting for \(what)", sourceLocation: sourceLocation)
}

@MainActor private func settled(_ h: Harness) async {
  await eventually("idle", { !h.session.isBusy })
}

@Suite @MainActor struct ScanSessionTests {
  @Test func connectSuccessMarksReady() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    #expect(h.session.status == .ready(bed))
    #expect(h.session.statusText == "EPSON PX710W — ready")
  }

  @Test func connectFailureMarksUnreachable() async {
    let h = Harness()
    defer { h.cleanUp() }
    h.fake.failIdentify(with: TransportError.unreachable(host: "EPSONPX710W.local", reason: "x"))
    await h.session.connect()
    #expect(h.session.statusText == "Scanner not reachable")
    #expect(
      h.session.unreachableExplanation
        == "Can't reach EPSONPX710W.local on port 1865. Check that the printer is on and on the same Wi-Fi, or set its IP address in Settings."
    )
    #expect(!h.session.canStart)
  }

  @Test func lockRefusedMarksUnreachableWithReadableReason() async {
    let h = Harness()
    defer { h.cleanUp() }
    h.fake.failIdentify(with: TransportError.lockRefused(reply: [0x15]))
    await h.session.connect()
    #expect(h.session.statusText == "Scanner not reachable")
    #expect(h.session.unreachableExplanation.contains("in use by another computer"))
  }

  @Test func previewUsesWholeGlassAt75DpiColor() async {
    let h = Harness()
    defer { h.cleanUp() }
    h.session.settings.mode = .gray
    h.session.settings.dpi = 600
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let p = h.fake.parameters.last
    #expect(p?.dpi == 75 && p?.color == true && p?.width == 637 && p?.height == 877)
    #expect(h.session.previewImage != nil)
  }

  @Test func previewShowsWarmUpThenProgress() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.fake.script(events: [.warmingUp], suspendAfterEvents: true)
    h.session.preview()
    await eventually("suspended", { h.fake.isSuspended })
    #expect(h.session.overlayText == "Warming up the lamp…")
    #expect(h.session.statusText == "EPSON PX710W — busy")
    #expect(h.session.isBusy)
    h.fake.release()
    await settled(h)

    h.fake.script(events: [.progress(done: 1, total: 4)], suspendAfterEvents: true)
    h.session.preview()
    await eventually("suspended", { h.fake.isSuspended })
    #expect(h.session.overlayText == "Previewing… 25%")
    h.fake.release()
    await settled(h)
    #expect(h.session.overlayText == nil)
  }

  @Test func scanOverlayNamesResolution() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.fake.script(events: [.progress(done: 2, total: 5)], suspendAfterEvents: true)
    h.session.scan()
    await eventually("suspended", { h.fake.isSuspended })
    #expect(h.session.overlayText == "Scanning at 300 dpi… 40%")
    #expect(h.session.statusText == "EPSON PX710W — scanning")
    h.fake.release()
    await settled(h)
  }

  @Test func onlyFailedAndCancelledBannersAreDismissable() {
    #expect(ScanSession.Banner.saved(URL(fileURLWithPath: "/tmp/a.pdf")).isDismissable == false)
    #expect(ScanSession.Banner.failed("x").isDismissable)
    #expect(ScanSession.Banner.cancelled.isDismissable)
  }

  @Test func scanSavesTimestampedFile() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.scan()
    await settled(h)
    let url = h.folder.appendingPathComponent("scan-20261220-143502.pdf")
    #expect(h.files() == ["scan-20261220-143502.pdf"])
    #expect(h.session.banner == .saved(url))
    #expect(h.session.bannerText == "Saved scan-20261220-143502.pdf")
    let p = h.fake.parameters.last
    #expect(p?.width == 2480 && p?.height == 3508 && p?.dpi == 300)
  }

  @Test func cancelKeepsPreviewAndSavesNothing() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let preview = h.session.previewImage
    #expect(preview != nil)

    h.fake.script(events: [], suspendAfterEvents: true)
    h.session.scan()
    await eventually("suspended", { h.fake.isSuspended })
    h.session.cancel()
    await settled(h)
    #expect(h.session.banner == .cancelled)
    #expect(h.session.bannerText == "Scan cancelled. Nothing was saved.")
    #expect(h.files().isEmpty)
    #expect(h.session.previewImage === preview)
  }

  @Test func scanFailureKeepsPreviewAndSavesNothing() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let preview = h.session.previewImage

    h.fake.script(events: [.progress(done: 1, total: 4)], thenFail: TransportError.timedOut)
    h.session.scan()
    await settled(h)
    let text = h.session.bannerText ?? ""
    #expect(text.hasPrefix("Scan failed: ") && text.hasSuffix(". Nothing was saved."))
    #expect(!text.contains(".."))
    #expect(h.files().isEmpty)
    #expect(h.session.previewImage === preview)
  }

  @Test func unwritableFolderShowsFailedBanner() async throws {
    let h = Harness()
    defer { h.cleanUp() }
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: h.folder.path)
    await h.session.connect()
    h.session.scan()
    await settled(h)
    guard case .failed = h.session.banner else {
      Issue.record("expected a failed banner, got \(String(describing: h.session.banner))")
      return
    }
    #expect(h.session.bannerText?.contains(h.folder.path) == true)
  }

  @Test func invalidSettingsDisableStart() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    #expect(h.session.canStart)
    h.session.settings.area = ScanArea(paper: .custom, customWidthMM: 0, customHeightMM: 55)
    #expect(!h.session.canStart)
    h.session.settings.area = ScanArea(paper: .a4, customWidthMM: 0, customHeightMM: 55)
    #expect(h.session.canStart)
    h.session.settings.gamma = 0
    #expect(!h.session.canStart)
  }

  @Test func startIsIgnoredWhenNotStartable() async {
    let h = Harness()
    defer { h.cleanUp() }
    // Never connected: status is not ready, so nothing may start.
    h.session.scan()
    h.session.preview()
    #expect(!h.session.isBusy)
    #expect(h.fake.scanHosts.isEmpty)
  }

  @Test func settingsPersistAcrossSessions() async {
    let h = Harness()
    defer { h.cleanUp() }
    h.session.settings.dpi = 600
    h.session.settings.format = .png
    let other = ScanSession(service: h.fake, defaults: h.defaults, now: fixedNow)
    #expect(other.settings.dpi == 600 && other.settings.format == .png)
  }

  @Test func firstLaunchUsesCliDefaults() {
    let h = Harness(settings: false)
    defer { h.cleanUp() }
    let s = h.session.settings
    #expect(s == ScanSettings())
    #expect(s.dpi == 300 && s.mode == .color && s.area.paper == .a4 && s.format == .pdf)
    #expect(s.jpegQuality == 85 && s.gamma == 2.2 && s.host == "EPSONPX710W.local")
    #expect(s.timeoutSeconds == 120 && ScanSettings.timeoutChoices == [30, 60, 120, 300])
    #expect(s.saveFolder.path.hasSuffix("/Documents/Scans"))
  }

  @Test func changingHostRechecksStatus() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.settings.host = "192.168.1.35"
    await eventually("recheck", { h.fake.identifyHosts.last == "192.168.1.35" })
    await eventually("ready", { h.session.status == .ready(bed) })
    h.session.preview()
    await settled(h)
    #expect(h.fake.scanHosts.last == "192.168.1.35")
  }

  @Test func changingHostToUnreachableOneMarksUnreachable() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.fake.failIdentify(with: TransportError.unreachable(host: "10.0.0.9", reason: "x"))
    h.session.settings.host = "10.0.0.9"
    await eventually("unreachable", { h.session.statusText == "Scanner not reachable" })
    #expect(!h.session.canStart)
  }

  @Test func settingsChangeDuringScanDefersTheRecheck() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.fake.script(events: [], suspendAfterEvents: true)
    h.session.scan()
    await eventually("suspended", { h.fake.isSuspended })
    let checks = h.fake.identifyHosts.count
    h.session.settings.host = "192.168.1.35"
    h.session.settings.timeoutSeconds = 30
    try? await Task.sleep(for: .milliseconds(50))
    // The scanner is locked by this very scan: a second connection would be refused.
    #expect(h.fake.identifyHosts.count == checks)
    #expect(h.session.statusText.hasSuffix("scanning"))
    h.fake.release()
    await settled(h)
    await eventually("deferred check", { h.fake.identifyHosts.last == "192.168.1.35" })
    await eventually("ready", { h.session.status == .ready(bed) })
  }

  @Test func overlappingChecksNeverRunConcurrently() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.fake.delayIdentify(by: .milliseconds(40))
    h.session.settings.timeoutSeconds = 30
    h.session.settings.timeoutSeconds = 60
    h.session.settings.host = "10.0.0.7"
    await eventually("last check", { h.fake.identifyHosts.last == "10.0.0.7" })
    await eventually("ready", { h.session.status == .ready(bed) })
    #expect(h.fake.maxConcurrentIdentifies == 1)
  }

  @Test func outlineFollowsAreaWithoutNewPreview() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let scans = h.fake.scanHosts.count
    h.session.settings.area.paper = .a5
    let width = h.session.outline?.width ?? 0
    #expect(abs(width - 148 / 215.9) < 0.001)
    #expect(h.fake.scanHosts.count == scans)
    #expect(h.session.areaLabel == "A5 · 148 × 210 mm")
  }

  @Test func shutdownCancelsRunningScan() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.fake.script(events: [], suspendAfterEvents: true)
    h.session.scan()
    await eventually("suspended", { h.fake.isSuspended })
    await h.session.shutdown()
    #expect(h.fake.sawCancellation)
    #expect(h.session.activity == .idle)
  }

  @Test func newOperationClearsBanner() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.scan()
    await settled(h)
    #expect(h.session.banner != nil)
    h.fake.script(events: [], suspendAfterEvents: true)
    h.session.preview()
    await eventually("suspended", { h.fake.isSuspended })
    #expect(h.session.banner == nil)
    h.fake.release()
    await settled(h)
  }

  @Test func oldSettingsWithoutPositionKeepTheirArea() throws {
    let json = #"{"area":{"paper":"custom","customWidthMM":85,"customHeightMM":55},"dpi":600}"#
    let s = try JSONDecoder().decode(ScanSettings.self, from: Data(json.utf8))
    #expect(s.area.paper == .custom)
    #expect(s.area.customWidthMM == 85 && s.area.customHeightMM == 55)
    #expect(s.area.customXMM == 0 && s.area.customYMM == 0)
    #expect(s.dpi == 600)
  }

  private func custom(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> ScanArea {
    ScanArea(paper: .custom, customWidthMM: w, customHeightMM: h, customXMM: x, customYMM: y)
  }

  @Test func dragMovesAreaAndPersists() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    let start = custom(0, 0, 100, 100)
    h.session.settings.area = start
    h.session.moveArea(from: start, by: CGSize(width: 40, height: 60))
    #expect(h.session.settings.area.customXMM == 40 && h.session.settings.area.customYMM == 60)
    let reloaded = ScanSession(service: h.fake, defaults: h.defaults, now: fixedNow)
    #expect(reloaded.settings.area.customXMM == 40 && reloaded.settings.area.customYMM == 60)
    h.session.resizeArea(corner: .bottomTrailing, to: CGPoint(x: 190, y: 190))
    #expect(h.session.settings.area.customWidthMM == 150)
    #expect(h.session.settings.area.customHeightMM == 130)
  }

  @Test func dragIsRefusedForPaperSizes() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.settings.area = ScanArea(paper: .a4, customWidthMM: 100, customHeightMM: 100)
    let before = h.session.settings.area
    #expect(!h.session.canDragArea)
    h.session.moveArea(from: before, by: CGSize(width: 10, height: 10))
    #expect(h.session.settings.area == before)
  }

  @Test func dragIsRefusedWhileBusy() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    let area = custom(10, 10, 100, 100)
    h.session.settings.area = area
    #expect(h.session.canDragArea)
    h.fake.script(events: [], suspendAfterEvents: true)
    h.session.scan()
    await eventually("suspended", { h.fake.isSuspended })
    #expect(!h.session.canDragArea)
    h.session.moveArea(from: area, by: CGSize(width: 20, height: 20))
    h.session.resizeArea(corner: .bottomTrailing, to: CGPoint(x: 150, y: 150))
    #expect(h.session.settings.area == area)
    h.session.cancel()
    await settled(h)
  }

  @Test func dragIsRefusedWithoutKnownDevice() {
    let h = Harness()
    defer { h.cleanUp() }
    h.session.settings.area = custom(0, 0, 100, 100)
    #expect(!h.session.canDragArea)
    #expect(h.session.bedSizeMM == nil)
  }

  @Test func outlineFollowsTypedPosition() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let scans = h.fake.parameters.count
    h.session.settings.area = custom(40, 60, 120, 90)
    let o = h.session.outline
    #expect(abs((o?.minX ?? 0) - 40 / bed.widthMM) < 1e-9)
    #expect(abs((o?.minY ?? 0) - 60 / bed.heightMM) < 1e-9)
    #expect(h.session.areaLabel == "120 × 90 mm")
    #expect(h.fake.parameters.count == scans)
  }

  @Test func offGlassAreaDisablesStart() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.settings.area = custom(300, 0, 100, 100)
    #expect(!h.session.canStart)
    h.session.settings.area = custom(40, 0, 100, 100)
    #expect(h.session.canStart)
  }

  @Test func placeholderMentionsCornerOnlyForPaperSizes() {
    let h = Harness()
    defer { h.cleanUp() }
    h.session.settings.area = custom(0, 0, 100, 100)
    #expect(
      h.session.placeholderText
        == "No preview yet. Place the document face down on the glass, then click Preview.")
    h.session.settings.area = ScanArea(paper: .a4, customWidthMM: 100, customHeightMM: 100)
    #expect(
      h.session.placeholderText
        == "No preview yet. Place the document face down in the top-left corner, then click Preview."
    )
  }

  @Test func secondPreviewResetsAreaToDefault() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    h.session.settings.area = custom(40, 60, 80, 50)
    let identifies = h.fake.identifyHosts.count
    h.session.preview()
    await settled(h)
    let area = h.session.settings.area
    #expect(area == ScanSettings().area)
    #expect(area.paper == .a4)
    #expect(area.customXMM == 0 && area.customYMM == 0)
    #expect(area.customWidthMM == 100 && area.customHeightMM == 100)
    #expect(h.fake.identifyHosts.count == identifies)
    let reloaded = ScanSession(service: h.fake, defaults: h.defaults, now: fixedNow)
    #expect(reloaded.settings.area == ScanSettings().area)
  }

  @Test func secondPreviewResetsPaperSizeToA4() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    h.session.settings.area.paper = .letter
    h.session.preview()
    await settled(h)
    #expect(h.session.settings.area == ScanSettings().area)
  }

  @Test func firstPreviewKeepsArea() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    let area = custom(40, 60, 80, 50)
    h.session.settings.area = area
    h.session.preview()
    await settled(h)
    #expect(h.session.previewImage != nil)
    #expect(h.session.settings.area == area)
  }

  @Test func cancelledSecondPreviewKeepsArea() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let first = h.session.previewImage
    let area = custom(40, 60, 80, 50)
    h.session.settings.area = area
    h.fake.script(events: [], suspendAfterEvents: true)
    h.session.preview()
    await eventually("suspended", { h.fake.isSuspended })
    h.session.cancel()
    await settled(h)
    #expect(h.session.banner == .cancelled)
    #expect(h.session.previewImage === first)
    #expect(h.session.settings.area == area)
  }

  @Test func failedSecondPreviewKeepsArea() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let area = custom(40, 60, 80, 50)
    h.session.settings.area = area
    h.fake.script(events: [], thenFail: TransportError.timedOut)
    h.session.preview()
    await settled(h)
    guard case .failed = h.session.banner else {
      Issue.record("expected a failed banner, got \(String(describing: h.session.banner))")
      return
    }
    #expect(h.session.settings.area == area)
  }

  @Test func unreachableSecondPreviewKeepsArea() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let area = custom(40, 60, 80, 50)
    h.session.settings.area = area
    h.fake.script(
      events: [], thenFail: TransportError.unreachable(host: "EPSONPX710W.local", reason: "x"))
    h.session.preview()
    await settled(h)
    #expect(h.session.statusText == "Scanner not reachable")
    #expect(h.session.settings.area == area)
  }

  @Test func scanAfterPreviewKeepsArea() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    let area = custom(40, 60, 80, 50)
    h.session.settings.area = area
    h.session.scan()
    await settled(h)
    #expect(h.session.settings.area == area)
  }

  @Test func secondPreviewKeepsOtherSettings() async {
    let h = Harness()
    defer { h.cleanUp() }
    await h.session.connect()
    h.session.preview()
    await settled(h)
    h.session.settings.dpi = 600
    h.session.settings.mode = .gray
    h.session.settings.format = .jpeg
    h.session.settings.jpegQuality = 50
    h.session.settings.gamma = 1.8
    h.session.settings.area = custom(40, 60, 80, 50)
    var expected = h.session.settings
    expected.area = ScanSettings().area
    h.session.preview()
    await settled(h)
    #expect(h.session.settings == expected)
  }
}

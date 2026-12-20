import AppKit
import EscanKit
import SwiftUI

/// One session shared by the window and the app delegate, so quitting can
/// stop a running scan through the same object the window shows.
@MainActor
enum AppModel {
  static let session = ScanSession(service: NetworkScannerService())
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let session = AppModel.session
    guard session.isBusy else { return .terminateNow }
    // Quitting mid-scan must send CAN and unlock first, or the scanner stays
    // locked and refuses the next connection until it is power-cycled.
    Task { @MainActor in
      await session.shutdown()
      NSApp.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
}

@main
struct EscanApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

  var body: some Scene {
    // A single window: reopening a second one would race two scanner connections.
    Window("Scan", id: "main") {
      MainWindow(session: AppModel.session)
    }
    .windowResizability(.contentMinSize)

    Settings {
      SettingsView(session: AppModel.session)
    }
  }
}

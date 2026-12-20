import AppKit
import EscanKit
import SwiftUI

struct MainWindow: View {
  @Bindable var session: ScanSession

  var body: some View {
    VStack(spacing: 0) {
      StatusBar(session: session)
      Divider()
      if session.banner != nil {
        BannerView(session: session)
      }
      HStack(alignment: .top, spacing: 12) {
        PreviewPane(session: session)
        SidePanel(session: session)
      }
      .padding(12)
      Divider()
      footer
    }
    .frame(minWidth: 760, minHeight: 520)
    // Checked once at launch; Retry and Settings changes re-run it from the session.
    .task { await session.connect() }
  }

  private var footer: some View {
    HStack {
      Text("Save to: \(abbreviatedFolder)")
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer()
      Button("Change…", action: chooseFolder)
        .buttonStyle(.link)
        .disabled(session.isBusy)
    }
    .font(.callout)
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
  }

  private var abbreviatedFolder: String {
    (session.settings.saveFolder.path as NSString).abbreviatingWithTildeInPath
  }

  private func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.directoryURL = session.settings.saveFolder
    if panel.runModal() == .OK, let url = panel.url {
      session.settings.saveFolder = url
    }
  }
}

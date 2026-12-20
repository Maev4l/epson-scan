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
    FolderChooser.abbreviated(session.settings.saveFolder)
  }

  private func chooseFolder() {
    if let url = FolderChooser.choose(startingAt: session.settings.saveFolder) {
      session.settings.saveFolder = url
    }
  }
}

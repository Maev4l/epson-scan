import AppKit
import EscanKit
import SwiftUI

struct BannerView: View {
  let session: ScanSession

  var body: some View {
    HStack {
      Text(session.bannerText ?? "")
      Spacer()
      if case .saved(let url) = session.banner {
        Button("Show in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        .buttonStyle(.link)
      }
      if session.banner?.isDismissable == true {
        Button("Dismiss") { session.dismissBanner() }
          .buttonStyle(.link)
      }
    }
    .font(.callout)
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(.quaternary)
    .overlay(alignment: .bottom) { Divider() }
  }
}

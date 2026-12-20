import EscanKit
import SwiftUI

struct StatusBar: View {
  let session: ScanSession

  var body: some View {
    HStack {
      HStack(spacing: 6) {
        Image(systemName: isReachable ? "circle.fill" : "circle")
          .font(.system(size: 8))
          .accessibilityHidden(true)
        Text(session.statusText)
      }
      Spacer()
      if case .unreachable = session.status {
        Button("Retry") { Task { await session.connect() } }
          .buttonStyle(.link)
      } else {
        Text(session.settings.host)
          .foregroundStyle(.secondary)
      }
    }
    .font(.callout)
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(.bar)
  }

  private var isReachable: Bool {
    if case .ready = session.status { return true }
    return false
  }
}

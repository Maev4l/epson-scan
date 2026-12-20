import EscanKit
import SwiftUI

struct PreviewPane: View {
  let session: ScanSession

  var body: some View {
    ZStack {
      Rectangle().fill(.quaternary)
      content
      if let text = session.overlayText {
        busyOverlay(text)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipShape(RoundedRectangle(cornerRadius: 4))
    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
  }

  @ViewBuilder
  private var content: some View {
    if case .unreachable = session.status {
      unreachable
    } else if let image = session.previewImage {
      // The outline is a fraction of the glass, and the image is the whole
      // glass, so drawing it as an overlay of the fitted image keeps them aligned.
      Image(decorative: image, scale: 1)
        .resizable()
        .aspectRatio(contentMode: .fit)
        .overlay { areaOutline }
        .padding(10)
    } else {
      Text(
        "No preview yet. Place the document face down in the top-left corner, then click Preview."
      )
      .multilineTextAlignment(.center)
      .foregroundStyle(.secondary)
      .padding(24)
    }
  }

  private var areaOutline: some View {
    GeometryReader { proxy in
      if let rect = session.outline {
        let frame = CGRect(
          x: rect.minX * proxy.size.width, y: rect.minY * proxy.size.height,
          width: rect.width * proxy.size.width, height: rect.height * proxy.size.height)
        Rectangle()
          .strokeBorder(.primary, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
          .frame(width: frame.width, height: frame.height)
          .overlay(alignment: .bottomTrailing) {
            if let label = session.areaLabel {
              Text(label)
                .font(.caption)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(.background)
                .border(.separator)
                .padding(4)
            }
          }
          .offset(x: frame.minX, y: frame.minY)
      }
    }
  }

  private var unreachable: some View {
    VStack(spacing: 12) {
      Text(session.unreachableExplanation)
        .multilineTextAlignment(.center)
      HStack(spacing: 16) {
        Button("Retry") { Task { await session.connect() } }
        SettingsLink { Text("Open Settings…") }
      }
    }
    .padding(24)
  }

  private func busyOverlay(_ text: String) -> some View {
    VStack(spacing: 10) {
      Text(text)
      progressBar
        .frame(width: 260)
      Button("Cancel") { session.cancel() }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.regularMaterial)
  }

  @ViewBuilder
  private var progressBar: some View {
    switch session.activity {
    case .previewing(.progress(let fraction)), .scanning(.progress(let fraction)):
      ProgressView(value: fraction)
    default:
      ProgressView().progressViewStyle(.linear)
    }
  }
}

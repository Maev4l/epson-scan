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
      Text(session.placeholderText)
        .multilineTextAlignment(.center)
        .foregroundStyle(.secondary)
        .padding(24)
    }
  }

  // The area as it was when the current move started: the pointer translation is
  // relative to the drag start, so applying it to the live area would compound.
  // GestureState, unlike State, is reset when the gesture is cancelled or its
  // view disappears mid-drag (onEnded is not called then), so a stale start can
  // never leak into the next drag.
  // Bare type: the Command Line Tools ship no SwiftUI macro plugin.
  private let moveStart = GestureState<ScanArea?>(initialValue: nil)
  // Distance from the pointer to the dragged corner at mouse-down, so the corner
  // follows the pointer by the same offset instead of jumping to it.
  private let handleGrab = GestureState<CGSize?>(initialValue: nil)

  private static let handleDrawn: CGFloat = 8
  private static let handleHit: CGFloat = 14
  private static let space = "previewOverlay"

  private var areaOutline: some View {
    GeometryReader { proxy in
      if let rect = session.outline {
        let size = proxy.size
        let frame = CGRect(
          x: rect.minX * size.width, y: rect.minY * size.height,
          width: rect.width * size.width, height: rect.height * size.height)
        ZStack(alignment: .topLeading) {
          dimming(frame: frame, in: size)
          border(frame: frame)
          if session.canDragArea, let bed = session.bedSizeMM {
            moveSurface(frame: frame, size: size, bed: bed)
            ForEach(AreaCorner.allCases, id: \.self) { corner in
              handle(corner, frame: frame, size: size, bed: bed)
            }
          }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .coordinateSpace(name: Self.space)
      }
    }
  }

  /// The glass outside the area is dimmed so the area reads as the part that
  /// will be scanned, for paper sizes as well as Custom.
  private func dimming(frame: CGRect, in size: CGSize) -> some View {
    Path { path in
      path.addRect(CGRect(origin: .zero, size: size))
      path.addRect(frame)
    }
    .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
    .allowsHitTesting(false)
  }

  /// A dark halo on both sides of the accent line keeps it visible on a white
  /// page and on a dark photo alike.
  private func border(frame: CGRect) -> some View {
    ZStack {
      Rectangle().strokeBorder(Color.black.opacity(0.6), lineWidth: 4)
      Rectangle().strokeBorder(Color.accentColor, lineWidth: 2)
        .padding(1)
    }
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
    .allowsHitTesting(false)
  }

  private func moveSurface(frame: CGRect, size: CGSize, bed: CGSize) -> some View {
    Color.clear
      .contentShape(Rectangle())
      .frame(width: frame.width, height: frame.height)
      .pointerStyle(moveStart.wrappedValue == nil ? .grabIdle : .grabActive)
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
          .updating(moveStart) { _, state, _ in
            if state == nil { state = session.settings.area }
          }
          .onChanged { value in
            let start = moveStart.wrappedValue ?? session.settings.area
            session.moveArea(
              from: start,
              by: CGSize(
                width: value.translation.width * bed.width / size.width,
                height: value.translation.height * bed.height / size.height))
          }
      )
      .offset(x: frame.minX, y: frame.minY)
  }

  // Handles sit above the move surface in the stack, so on a small area a press
  // on a corner resizes instead of moving.
  private func handle(_ corner: AreaCorner, frame: CGRect, size: CGSize, bed: CGSize)
    -> some View
  {
    let centre = CGPoint(
      x: corner.isLeading ? frame.minX : frame.maxX,
      y: corner.isTop ? frame.minY : frame.maxY)
    return Rectangle()
      .fill(.white)
      .overlay(Rectangle().stroke(Color.black.opacity(0.8), lineWidth: 1))
      .frame(width: Self.handleDrawn, height: Self.handleDrawn)
      .frame(width: Self.handleHit, height: Self.handleHit)
      .contentShape(Rectangle())
      .pointerStyle(.frameResize(position: corner.resizePosition))
      .gesture(
        // A click without a drag must not move the corner.
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
          .updating(handleGrab) { value, state, _ in
            if state == nil {
              state = CGSize(
                width: centre.x - value.startLocation.x, height: centre.y - value.startLocation.y)
            }
          }
          .onChanged { value in
            let grab =
              handleGrab.wrappedValue
              ?? CGSize(
                width: centre.x - value.startLocation.x, height: centre.y - value.startLocation.y)
            session.resizeArea(
              corner: corner,
              to: CGPoint(
                x: (value.location.x + grab.width) * bed.width / size.width,
                y: (value.location.y + grab.height) * bed.height / size.height))
          }
      )
      .position(centre)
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

extension AreaCorner {
  fileprivate var isLeading: Bool { self == .topLeading || self == .bottomLeading }
  fileprivate var isTop: Bool { self == .topLeading || self == .topTrailing }
  fileprivate var resizePosition: FrameResizePosition {
    switch self {
    case .topLeading: .topLeading
    case .topTrailing: .topTrailing
    case .bottomLeading: .bottomLeading
    case .bottomTrailing: .bottomTrailing
    }
  }
}

import EscanKit
import SwiftUI

struct SidePanel: View {
  @Bindable var session: ScanSession
  // Declared as the bare State type: the Command Line Tools ship no SwiftUI macro
  // plugin, so the @State attribute does not compile there.
  private let advancedOpen = State(initialValue: false)
  // Return inside a number field must only commit its value; as the default button,
  // Scan would otherwise take the keystroke and start a scan the owner did not ask for.
  @FocusState private var fieldFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      // Settings are frozen during an operation: the running scan uses a
      // snapshot, so edits would silently not apply.
      Group {
        row("Resolution") {
          Picker("Resolution", selection: $session.settings.dpi) {
            ForEach(ESCI.resolutions, id: \.self) { Text("\($0) dpi").tag($0) }
          }
        }
        row("Mode") {
          Picker("Mode", selection: $session.settings.mode) {
            ForEach(ColorMode.allCases, id: \.self) { Text($0.label).tag($0) }
          }
        }
        row("Area") {
          Picker("Area", selection: $session.settings.area.paper) {
            ForEach(PaperSize.allCases, id: \.self) { Text($0.label).tag($0) }
          }
        }
        if session.settings.area.paper == .custom {
          row("X (mm)") { millimetreField("X", $session.settings.area.customXMM) }
          row("Y (mm)") { millimetreField("Y", $session.settings.area.customYMM) }
          row("Width (mm)") { millimetreField("Width", $session.settings.area.customWidthMM) }
          row("Height (mm)") { millimetreField("Height", $session.settings.area.customHeightMM) }
        }
        row("Format") {
          Picker("Format", selection: $session.settings.format) {
            ForEach(OutputFormat.allCases, id: \.self) { Text($0.label).tag($0) }
          }
        }
        if session.settings.format.usesQuality {
          row("JPEG quality") {
            HStack {
              Slider(value: quality, in: 1...100)
              Text("\(session.settings.jpegQuality)")
                .monospacedDigit()
                .frame(width: 28, alignment: .trailing)
            }
          }
        }
        Divider()
        DisclosureGroup("Advanced", isExpanded: advancedOpen.projectedValue) {
          row("Gamma") {
            TextField("Gamma", value: $session.settings.gamma, format: .number)
              .multilineTextAlignment(.trailing)
              .frame(width: 80)
              .focused($fieldFocused)
          }
          .padding(.top, 4)
        }
      }
      .disabled(session.isBusy)

      Spacer()

      HStack(spacing: 8) {
        Button("Preview") { session.preview() }
          .frame(maxWidth: .infinity)
        Button("Scan") { session.scan() }
          .keyboardShortcut(fieldFocused ? nil : .defaultAction)
          .buttonStyle(.borderedProminent)
          .frame(maxWidth: .infinity)
      }
      .controlSize(.large)
      .disabled(!session.canStart)
    }
    .labelsHidden()
    .frame(width: 250)
  }

  private var quality: Binding<Double> {
    Binding(
      get: { Double(session.settings.jpegQuality) },
      set: { session.settings.jpegQuality = Int($0.rounded()) })
  }

  private func millimetreField(_ title: String, _ value: Binding<Double>) -> some View {
    TextField(title, value: value, format: .number.precision(.fractionLength(0...1)))
      .multilineTextAlignment(.trailing)
      .frame(width: 80)
      .focused($fieldFocused)
  }

  private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content)
    -> some View
  {
    HStack {
      Text(title)
      Spacer()
      content()
    }
  }
}

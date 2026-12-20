import EscanKit
import SwiftUI

/// The rarely changed values that the CLI took as flags: host, timeout, save folder.
struct SettingsView: View {
  @Bindable var session: ScanSession
  // The host is edited in a local draft and committed on Return or focus loss:
  // every committed change re-checks the scanner, so per-keystroke writes would
  // open a connection for each character typed.
  // Bare State type: the Command Line Tools ship no SwiftUI macro plugin, so @State does not compile.
  private let hostDraft = State(initialValue: "")
  @FocusState private var hostFocused: Bool

  var body: some View {
    Form {
      TextField("Scanner host or IP", text: hostDraft.projectedValue)
        .focused($hostFocused)
        .onSubmit(commitHost)
        .onChange(of: hostFocused) { _, focused in
          if !focused { commitHost() }
        }
        .autocorrectionDisabled()

      Picker("Network timeout", selection: $session.settings.timeoutSeconds) {
        ForEach(ScanSettings.timeoutChoices, id: \.self) { seconds in
          Text(Self.label(forTimeout: seconds)).tag(seconds)
        }
      }

      LabeledContent("Save scans to") {
        HStack {
          Text(abbreviatedFolder)
            .lineLimit(1)
            .truncationMode(.middle)
          Button("Choose…", action: chooseFolder)
            .buttonStyle(.link)
        }
      }
    }
    // Every setting is locked during a preview or scan, like the side panel.
    .disabled(session.isBusy)
    .formStyle(.grouped)
    .frame(width: 460)
    .fixedSize(horizontal: false, vertical: true)
    .onAppear { hostDraft.wrappedValue = session.settings.host }
    .onDisappear(perform: commitHost)
  }

  // Pinned to English so the labels match the rest of the app, whose copy is English only.
  static func label(forTimeout seconds: Int) -> String {
    Duration.seconds(seconds).formatted(
      .units(allowed: [.minutes, .seconds], width: .wide).locale(Locale(identifier: "en_US")))
  }

  private func commitHost() {
    let trimmed = hostDraft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
    // An empty host could never connect; fall back to the stored one.
    guard !trimmed.isEmpty else {
      hostDraft.wrappedValue = session.settings.host
      return
    }
    hostDraft.wrappedValue = trimmed
    session.settings.host = trimmed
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

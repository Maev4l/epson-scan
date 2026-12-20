import AppKit

/// The save-folder picker shared by the main window footer and the Settings window,
/// so a change to how the folder is chosen or displayed (sandbox access, bookmarks)
/// cannot reach only one of them.
@MainActor
enum FolderChooser {
  /// Home-relative form ("~/Pictures") keeps long paths short in narrow layouts.
  static func abbreviated(_ folder: URL) -> String {
    (folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
  }

  /// Runs the modal open panel; returns nil when the user cancels.
  static func choose(startingAt folder: URL) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.directoryURL = folder
    return panel.runModal() == .OK ? panel.url : nil
  }
}

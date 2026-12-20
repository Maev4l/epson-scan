import Foundation

public enum ColorMode: String, CaseIterable, Codable, Sendable {
  case color, gray

  public var label: String {
    switch self {
    case .color: "Color"
    case .gray: "Gray"
    }
  }
}

/// Everything the user can set; persisted as one JSON value. Defaults equal the CLI's.
public struct ScanSettings: Codable, Equatable, Sendable {
  public var dpi: Int = 300
  public var mode: ColorMode = .color
  public var area = ScanArea(paper: .a4, customWidthMM: 100, customHeightMM: 100)
  public var format: OutputFormat = .pdf
  public var jpegQuality: Int = 85
  public var gamma: Double = 2.2
  public var host: String = "EPSONPX710W.local"
  public var timeoutSeconds: Int = 120
  public var saveFolder: URL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Documents/Scans", isDirectory: true)

  public var timeout: Duration { .seconds(timeoutSeconds) }

  public static let timeoutChoices = [30, 60, 120, 300]

  public init() {}

  // A hand-written decoder so settings saved by an older build, which lack a
  // newer field, keep their other values instead of resetting everything.
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let d = ScanSettings()
    dpi = try c.decodeIfPresent(Int.self, forKey: .dpi) ?? d.dpi
    mode = try c.decodeIfPresent(ColorMode.self, forKey: .mode) ?? d.mode
    area = try c.decodeIfPresent(ScanArea.self, forKey: .area) ?? d.area
    format = try c.decodeIfPresent(OutputFormat.self, forKey: .format) ?? d.format
    jpegQuality = try c.decodeIfPresent(Int.self, forKey: .jpegQuality) ?? d.jpegQuality
    gamma = try c.decodeIfPresent(Double.self, forKey: .gamma) ?? d.gamma
    host = try c.decodeIfPresent(String.self, forKey: .host) ?? d.host
    timeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? d.timeoutSeconds
    saveFolder = try c.decodeIfPresent(URL.self, forKey: .saveFolder) ?? d.saveFolder
  }
}

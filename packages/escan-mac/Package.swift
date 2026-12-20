// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "escan-mac",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "EscanKit", targets: ["EscanKit"]),
    .executable(name: "Escan", targets: ["Escan"]),
  ],
  targets: [
    .target(name: "EscanKit"),
    .executableTarget(name: "Escan", dependencies: ["EscanKit"]),
    .testTarget(name: "EscanKitTests", dependencies: ["EscanKit"]),
  ],
  swiftLanguageModes: [.v6]
)

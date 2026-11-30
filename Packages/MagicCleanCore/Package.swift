// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "MagicCleanCore",
  platforms: [.macOS(.v14)],
  products: [.library(name: "MagicCleanCore", targets: ["MagicCleanCore"])],
  targets: [
    .target(name: "MagicCleanCore"),
    .testTarget(name: "MagicCleanCoreTests", dependencies: ["MagicCleanCore"]),
  ]
)

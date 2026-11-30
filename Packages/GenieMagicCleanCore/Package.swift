// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "GenieMagicCleanCore",
  platforms: [.macOS(.v14)],
  products: [.library(name: "GenieMagicCleanCore", targets: ["GenieMagicCleanCore"])],
  targets: [
    .target(name: "GenieMagicCleanCore"),
    .testTarget(name: "GenieMagicCleanCoreTests", dependencies: ["GenieMagicCleanCore"]),
  ]
)

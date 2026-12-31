// swift-tools-version: 5.10
import PackageDescription
import Foundation

// Prepared by Tools/build-tinyasr.sh before SwiftPM compiles the app.
let tiny = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(".build/tinyasr")

let package = Package(
  name: "VoXcribe", platforms: [.macOS("14.2")],
  targets: [
    .executableTarget(
      name: "VoXcribe",
      swiftSettings: [.unsafeFlags(["-I", tiny.appendingPathComponent("include").path])],
      linkerSettings: [.unsafeFlags([tiny.appendingPathComponent("target/release/libtinyasr.a").path])])
  ])

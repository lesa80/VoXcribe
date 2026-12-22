// swift-tools-version: 5.10
import PackageDescription

let package = Package(
  name: "VoXcribe", platforms: [.macOS("14.2")],
  dependencies: [
    .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.2.0")
  ],
  targets: [
    .executableTarget(
      name: "VoXcribe", dependencies: [.product(name: "WhisperKit", package: "argmax-oss-swift")])
  ])

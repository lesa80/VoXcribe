// swift-tools-version: 5.10
import PackageDescription

let package = Package(
  name: "VoXcribe", platforms: [.macOS("14.2")],
  dependencies: [
    .package(url: "https://github.com/swiftlang/swift-cmark", exact: "0.9.0"),
    .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.2.0")
  ],
  targets: [
    .target(
      name: "MarkdownUI", dependencies: [
        .product(name: "cmark-gfm", package: "swift-cmark"),
        .product(name: "cmark-gfm-extensions", package: "swift-cmark")
      ], path: "Vendor/MarkdownUI", exclude: ["LICENSE", "README.md"]),
    .executableTarget(
      name: "VoXcribe", dependencies: ["MarkdownUI", .product(name: "WhisperKit", package: "argmax-oss-swift")])
  ])

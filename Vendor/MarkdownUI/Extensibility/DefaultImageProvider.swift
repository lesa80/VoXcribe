import SwiftUI

/// The default image provider, which displays an offline placeholder.
public struct DefaultImageProvider: ImageProvider {
  public func makeImage(url: URL?) -> some View {
    Image(systemName: "photo")
  }
}

extension ImageProvider where Self == DefaultImageProvider {
  /// The default image provider, which displays an offline placeholder.
  ///
  /// Use the `markdownImageProvider(_:)` modifier to configure this image provider for a view hierarchy.
  public static var `default`: Self {
    .init()
  }
}

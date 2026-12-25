# MarkdownUI 2.4.1

Swift sources from [gonzalezreal/swift-markdown-ui](https://github.com/gonzalezreal/swift-markdown-ui/tree/5f613358148239d0292c0cef674a3c2314737f9e/Sources/MarkdownUI), MIT (see LICENSE). Documentation catalog omitted.

Local changes for VoXcribe:
- Use a SwiftUI.State type alias in four views to support the standalone macOS 27 Command Line Tools without the SwiftUIMacros plugin.
- Replace the two network image providers with local placeholders. Opening generated documents must never fetch remote images. No NetworkImage dependency is required.

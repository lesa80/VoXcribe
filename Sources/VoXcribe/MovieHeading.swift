import CoreText
import Foundation
import ImageIO

// A title belongs to the recording, independently of the current journal or export style.
struct MovieTitleOverride: Codable, Equatable {
  var enabled = false
  var text = ""
  private var fileNumber: UInt64?
  private static let key = "movieRecordingTitles"

  static func load(for file: RecordingTrash.File, original: String, from defaults: UserDefaults) -> Self {
    let path = file.id.standardizedFileURL.path
    if let data = defaults.dictionary(forKey: key)?[path] as? Data,
       let value = try? JSONDecoder().decode(Self.self, from: data), value.fileNumber == file.fileNumber {
      return value
    }
    return Self(text: original, fileNumber: file.fileNumber)
  }

  func save(for file: RecordingTrash.File, to defaults: UserDefaults) {
    guard fileNumber == file.fileNumber, let data = try? JSONEncoder().encode(self) else { return }
    var titles = defaults.dictionary(forKey: Self.key) ?? [:]
    titles[file.id.standardizedFileURL.path] = data
    defaults.set(titles, forKey: Self.key)
  }

  static func remove(_ files: [URL], from defaults: UserDefaults) {
    guard var titles = defaults.dictionary(forKey: key) else { return }
    for file in files { titles.removeValue(forKey: file.standardizedFileURL.path) }
    defaults.set(titles, forKey: key)
  }
}

struct MovieTitleFormat: Codable, Equatable {
  enum Overflow: String, Codable, CaseIterable {
    case wrap = "Перенос", truncate = "Многоточие", shrink = "Уменьшить шрифт"
  }
  enum Cut: String, Codable, CaseIterable {
    case start = "В начале", middle = "В середине", end = "В конце"
    var type: CTLineTruncationType {
      switch self {
      case .start: .start
      case .middle: .middle
      case .end: .end
      }
    }
  }
  static let widthRange = 0.15...1.0
  static let scaleRange = 0.5...1.5
  var automatic = true
  var width = 0.40
  var scale = 1.0
  var overflow = Overflow.wrap
  var lines = 2
  var cut = Cut.end
  var icon = true
  var date = true
  var time = true

  var valid: Bool {
    Self.widthRange.contains(width) && Self.scaleRange.contains(scale) && (1...3).contains(lines)
  }
}

struct MovieHeading {
  var name: String
  let date: String
  private let day: String?
  private let cache = Cache()

  init(name: String, date: String, day: String? = nil) {
    self.name = name
    self.date = date
    self.day = day
  }

  // The video reader may keep an older snapshot while the user edits the preview.
  // Cache only raster content. Moving a badge doesn't require another text layout.
  private struct Key: Equatable {
    let name: String
    let format: MovieTitleFormat
    let alpha: Double
    let limit: CGFloat
  }
  private final class Cache {
    let lock = NSLock()
    var item: (Key, CGImage)?
  }

  struct Layout {
    let bounds: CGRect
    let travel: CGSize
    let image: CGImage?
  }

  static func area(_ style: MovieStyle) -> ClosedRange<CGFloat> {
    let chat = style.sideChat ? style.chatWidth : 0
    return style.chatPlacement == .left ? chat...1 : 0...(1 - chat)
  }

  // Positions are top-left fractions of the available travel. At full width the
  // horizontal safety insets collapse so the badge can reach both edges.
  static func horizontal(_ area: ClosedRange<CGFloat>, width: CGFloat) -> (start: CGFloat, travel: CGFloat) {
    let free = max(0, area.upperBound - area.lowerBound - width)
    let inset = min(20.0 / 1280, free / 2)
    return (area.lowerBound + inset, free - 2 * inset)
  }

  static func resize(_ style: MovieStyle, from rect: CGRect, left: Bool, delta: CGFloat) -> MovieStyle.TitleStyle {
    let area = area(style)
    var title = style.title
    let width = min(area.upperBound - area.lowerBound,
      max(MovieTitleFormat.widthRange.lowerBound, rect.width + (left ? -delta : delta)))
    let horizontal = horizontal(area, width: width)
    let origin = left ? rect.maxX - width : rect.minX
    title.format.automatic = false
    title.format.width = width
    if horizontal.travel > 0 {
      title.position.x = min(1, max(0, (origin - horizontal.start) / horizontal.travel))
    }
    return title
  }

  func layout(_ style: MovieStyle) -> Layout {
    let area = Self.area(style)
    let title = style.title
    let limit = floor(1280 * min(area.upperBound - area.lowerBound, title.format.width))
    let key = Key(name: name, format: title.format, alpha: 1 - title.transparency, limit: limit)
    let image = cache.lock.withLock { () -> CGImage? in
      if let item = cache.item, item.0 == key { return item.1 }
      guard let image = render(key) else { return nil }
      cache.item = (key, image)
      return image
    }
    let size = CGSize(width: CGFloat(image?.width ?? 0) / 2560, height: CGFloat(image?.height ?? 0) / 1440)
    let horizontal = Self.horizontal(area, width: size.width)
    let y: CGFloat = 20.0 / 720
    let travel = CGSize(width: horizontal.travel, height: 1 - 2 * y - size.height)
    let origin = CGPoint(x: horizontal.start + title.position.x * travel.width,
                         y: y + title.position.y * travel.height)
    return Layout(bounds: CGRect(origin: origin, size: size), travel: travel, image: image)
  }

  private static let emblem: CGImage? = {
    let url = Bundle.main.url(forResource: "VoXcribe", withExtension: "icns")
      ?? URL(fileURLWithPath: "Branding/VoXcribe.icns")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256
    ] as CFDictionary)
  }()

  private static func width(_ line: CTLine) -> CGFloat {
    ceil(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
  }

  private static func typeset(_ text: String, format: MovieTitleFormat, width: CGFloat) -> ([CTLine], CGFloat) {
    var point = 21 * format.scale
    var full = MoviePresentation.line(text, size: point, bold: true)
    if format.overflow == .shrink && self.width(full) > width {
      point = max(10, point * width / self.width(full))
      full = MoviePresentation.line(text, size: point, bold: true)
    }
    if self.width(full) <= width { return ([full], point) }
    var lines = [CTLine]()
    if format.overflow == .wrap && format.lines > 1 {
      let value = NSAttributedString(string: text, attributes: [
        .init(kCTFontAttributeName as String): CTFontCreateWithName("HelveticaNeue-Bold" as CFString, point, nil),
        .init(kCTForegroundColorFromContextAttributeName as String): true])
      let setter = CTTypesetterCreateWithAttributedString(value)
      var start = 0
      while lines.count < format.lines - 1 && start < value.length {
        let count = CTTypesetterSuggestLineBreak(setter, start, width)
        guard count > 0, start + count < value.length else { break }
        lines.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)))
        start += count
      }
      full = MoviePresentation.line((text as NSString).substring(from: start), size: point, bold: true)
    }
    let token = MoviePresentation.line("…", size: point, bold: true)
    lines.append(self.width(full) <= width ? full : (CTLineCreateTruncatedLine(full, width, format.cut.type, token) ?? token))
    return (lines, point)
  }

  private func render(_ key: Key) -> CGImage? {
    let format = key.format, scale = format.scale
    let icon = format.icon ? Self.emblem : nil
    let pad = 15 * scale
    let leading = icon == nil ? pad : 72 * scale
    let maxText = key.limit - leading - pad
    let (lines, point) = Self.typeset(name, format: format, width: maxText)
    let parts = date.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }
    let clock = format.time && parts.count > 1 ? parts.last : nil
    func metadata(_ dateText: String?) -> String {
      [format.date ? dateText : nil, clock].compactMap { $0 }.joined(separator: "  ·  ")
    }
    var info = metadata(day ?? parts.first)
    var detailPoint = 15 * scale
    var wave = info.isEmpty ? 0 : 29 * scale
    var detail = MoviePresentation.line(info, size: detailPoint)
    if Self.width(detail) + wave > maxText {
      info = metadata(parts.first)
      detail = MoviePresentation.line(info, size: detailPoint)
    }
    if Self.width(detail) + wave > maxText {
      wave = 0
      detailPoint *= maxText / Self.width(detail)
      detail = MoviePresentation.line(info, size: detailPoint)
    }
    let natural = leading + max(lines.map(Self.width).max() ?? 0, Self.width(detail) + wave) + pad
    let width = format.automatic ? min(key.limit, ceil(natural)) : key.limit
    let lineHeight = ceil(point * 1.19)
    let textHeight = lineHeight * CGFloat(lines.count) + (info.isEmpty ? 0 : ceil(detailPoint * 1.22) + 4 * scale)
    let height = ceil(max(icon == nil ? 0 : 68 * scale, textHeight + 22 * scale))
    let rect = CGRect(x: 0, y: 0, width: width, height: height)
    guard let ctx = CGContext(data: nil, width: Int(width * 2), height: Int(height * 2),
      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: MoviePresentation.bitmap) else { return nil }
    ctx.scaleBy(x: 2, y: 2)
    let radius = min(height / 2, 17 * scale)
    let path = CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let colors = [CGColor(red: 0.085, green: 0.145, blue: 0.245, alpha: key.alpha),
                  CGColor(red: 0.025, green: 0.05, blue: 0.105, alpha: key.alpha)]
    if let fill = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil) {
      ctx.drawLinearGradient(fill, start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: [])
    }
    ctx.restoreGState()
    ctx.addPath(path)
    ctx.setStrokeColor(gray: 1, alpha: key.alpha * 0.24)
    ctx.setLineWidth(1)
    ctx.strokePath()
    if let icon {
      ctx.interpolationQuality = .high
      let side = 59 * scale
      ctx.draw(icon, in: CGRect(x: 5 * scale, y: (height - side) / 2, width: side, height: side))
    }
    ctx.textMatrix = .identity
    ctx.setShadow(offset: CGSize(width: 0, height: -scale), blur: 3 * scale,
                  color: CGColor(gray: 0, alpha: 0.38 + (1 - key.alpha) * 0.52))
    ctx.setFillColor(gray: 1, alpha: 1)
    var y = (height + textHeight) / 2 - point * 0.92
    for line in lines {
      ctx.textPosition = CGPoint(x: leading, y: y)
      CTLineDraw(line, ctx)
      y -= lineHeight
    }
    if !info.isEmpty {
      let baseline = (height - textHeight) / 2 + detailPoint * 0.22
      ctx.setFillColor(red: 0.88, green: 0.92, blue: 1, alpha: 1)
      ctx.textPosition = CGPoint(x: leading + wave, y: baseline)
      CTLineDraw(detail, ctx)
      if wave > 0 {
        for (i, h) in [4.0, 10, 15, 8, 5].enumerated() {
          ctx.setFillColor(red: 0.17 + Double(i) * 0.15, green: 0.8 - Double(i) * 0.08, blue: 1, alpha: 1)
          let bar = CGRect(x: leading + Double(i) * 4.6 * scale, y: baseline + (5.5 - h / 2) * scale,
                           width: 2.6 * scale, height: h * scale)
          ctx.addPath(CGPath(roundedRect: bar, cornerWidth: scale, cornerHeight: scale, transform: nil))
          ctx.fillPath()
        }
      }
    }
    return ctx.makeImage()
  }
}

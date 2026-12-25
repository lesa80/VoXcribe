import Accelerate
import AVFoundation
import CoreText

struct MovieStyle: Equatable, Codable {
  enum Overlay: String, CaseIterable, Codable {
    case off = "Нет", speakers = "Плашки", chat = "Чат"
  }
  enum ChatPlacement: String, CaseIterable, Codable {
    case over = "Поверх видео", left = "Слева", right = "Справа"
  }
  enum Subtitles: String, CaseIterable, Codable {
    case off = "Нет", embedded = "Дорожка в MP4", srt = "Файл SRT рядом", burned = "Впечатать в кадр"
  }
  var highlight: String?
  var overlay = Overlay.off
  var subtitles = Subtitles.off
  static let scaleRange = 0.40...1.00
  static let chatWidthRange = 0.10...0.25
  var chatPlacement = ChatPlacement.over
  var chatWidth = 0.20
  // Older presets have no overlap key and reserve the whole column.
  private var storedChatOverlap: Double?
  var chatOverlap: Double {
    get { storedChatOverlap ?? 0 }
    set { storedChatOverlap = newValue == 0 ? nil : newValue }
  }
  struct TitleStyle: Codable, Equatable {
    var enabled = false
    var position = CGPoint.zero
    var transparency = 0.15
  }
  private var storedTitle: TitleStyle?
  var title: TitleStyle {
    get { storedTitle ?? TitleStyle() }
    set { storedTitle = newValue == TitleStyle() ? nil : newValue }
  }
  var holdSeconds = 3
  var sideChat: Bool { overlay == .chat && chatPlacement != .over }

  // Keep the complete 16:9 composition in the same rectangle in the player and the MP4.
  func videoRect(in size: CGSize) -> CGRect {
    guard sideChat else { return CGRect(origin: .zero, size: size) }
    let fraction = 1 - chatWidth * (1 - chatOverlap)
    let w = size.width * fraction, h = size.height * fraction
    return CGRect(x: chatPlacement == .left ? size.width - w : 0, y: (size.height - h) / 2,
      width: w, height: h)
  }
  var names = true
  var wave = true
  var position = CGPoint(x: 0, y: 1)
  var transparency = 0.15
  var scale = 1.0
  var separate = false
  var encoding = MovieEncoding()

  var needsAudio: Bool { overlay == .speakers || (overlay == .chat && wave) }
  var needsText: Bool { overlay == .chat || subtitles != .off }
  var draws: Bool { overlay != .off || subtitles == .burned || title.enabled }
}

// 50 samples per second per voice, independent of screen size and output FPS.
struct MovieVoice {
  let id: Int
  let name: String
  let levels: [UInt8]

  static func read(_ media: Media, track: Track) async throws -> Self {
    let reader = try PCMReader(media, track, sampleRate: 16000)
    var levels = [UInt8](repeating: 0, count: Int(ceil(media.duration * 50)))
    while let samples = try await reader.packet() {
      try Task.checkCancellation()
      let first = Int((reader.packetTime * 16000).rounded())
      samples.withUnsafeBufferPointer { buffer in
        guard let base = buffer.baseAddress else { return }
        var i = 0
        while i < buffer.count {
          let start = first + i
          let count = min(buffer.count - i, 320 - max(0, start) % 320)
          let slot = start / 320
          if levels.indices.contains(slot) {
            var rms: Float = 0
            vDSP_rmsqv(base + i, 1, &rms, vDSP_Length(count))
            levels[slot] = max(levels[slot], UInt8(min(255, sqrt(rms) * 410)))
          }
          i += count
        }
      }
    }
    return Self(id: track.id, name: media.label(for: track), levels: levels)
  }

  let firstSound: Double?
  init(id: Int, name: String, levels: [UInt8]) {
    self.id = id
    self.name = name
    self.levels = levels
    firstSound = levels.firstIndex { $0 >= 26 }.map { Double($0) / 50 }
  }

  func level(_ slot: Int) -> UInt8 { levels.indices.contains(slot) ? levels[slot] : 0 }
  func speaking(_ slot: Int) -> Bool {
    // Keep the badge through short gaps between syllables.
    (max(0, slot - 12)...max(0, slot)).contains { level($0) >= 26 }
  }
}

// Fixed recording metadata, rendered once at double resolution and shared by preview and export.
struct MovieHeading {
  let name: String
  let date: String
  let image: CGImage

  init(name: String, date: String) throws {
    self.name = name
    self.date = date
    let title = MoviePresentation.line(name, size: 19, bold: true)
    let detail = MoviePresentation.line(date, size: 15, bold: false)
    let width = min(576, ceil(max(CTLineGetTypographicBounds(title, nil, nil, nil),
      CTLineGetTypographicBounds(detail, nil, nil, nil))))
    let size = CGSize(width: width + 28, height: 62)
    let error = Failure("Не удалось подготовить плашку с названием записи.")
    guard let ctx = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2),
      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: MoviePresentation.bitmap) else { throw error }
    ctx.scaleBy(x: 2, y: 2)
    ctx.setFillColor(red: 0.035, green: 0.075, blue: 0.14, alpha: 1)
    ctx.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: 12,
      cornerHeight: 12, transform: nil))
    ctx.fillPath()
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: 14, y: 34)
    ctx.setFillColor(gray: 1, alpha: 1)
    let ellipsis = MoviePresentation.line("…", size: 19, bold: true)
    CTLineDraw(CTLineCreateTruncatedLine(title, width, .end, ellipsis) ?? title, ctx)
    ctx.textPosition = CGPoint(x: 14, y: 12)
    ctx.setFillColor(red: 0.80, green: 0.87, blue: 0.96, alpha: 1)
    CTLineDraw(detail, ctx)
    guard let image = ctx.makeImage() else { throw error }
    self.image = image
  }

  // Normalized top-left coordinates, with a safety margin and space for the chat.
  func layout(_ style: MovieStyle) -> (bounds: CGRect, travel: CGSize) {
    let chat = style.sideChat ? style.chatWidth : 0
    let x = (style.chatPlacement == .left ? chat : 0) + 20.0 / 1280
    let y = 20.0 / 720
    let size = CGSize(width: Double(image.width) / 2560, height: Double(image.height) / 1440)
    let travel = CGSize(width: 1 - chat - 40.0 / 1280 - size.width, height: 1 - 2 * y - size.height)
    let origin = CGPoint(x: x + style.title.position.x * travel.width,
      y: y + style.title.position.y * travel.height)
    return (CGRect(origin: origin, size: size), travel)
  }
}

struct MoviePresentation {
  var style = MovieStyle()
  var voices = [MovieVoice]()
  var captions = MovieCaptions.empty
  var extraTracks = [Track]()
  var heading: MovieHeading?

  // All drawing uses a 1280 x 720 coordinate space with the origin at bottom left.
  // UI positions are fractions of the available travel, measured from top left.
  private struct Tile {
    let id: Int
    let title: String
    let voice: MovieVoice?
    let body: [String]
    let fontSize: CGFloat
    var emphasis: NSRange? = nil
    var lineHeight: CGFloat { fontSize + 6 }
    var height: CGFloat { 70 + lineHeight * CGFloat(body.count) }
    var width: CGFloat { body.isEmpty ? (voice == nil ? 344 : 510) : 646 }
  }

  private func tiles(_ ms: Int) -> [Tile] {
    switch style.overlay {
    case .off: return []
    case .speakers:
      return voices.filter { $0.speaking(ms / 20) }.map {
        Tile(id: $0.id, title: $0.name, voice: style.wave ? $0 : nil, body: [], fontSize: 25)
      }
    case .chat:
      if !style.sideChat {
        return captions.recent(at: ms, holdSeconds: style.holdSeconds).map {
          message($0, at: ms, width: 646)
        }
      }
      // Start at the playhead, including after a backwards seek. Stop laying out
      // messages as soon as the visible column is full, even for long meetings.
      var visible = [Tile](), height: CGFloat = 0
      for line in captions.history(at: ms).reversed() {
        let tile = message(line, at: ms, width: panelCardWidth / style.scale)
        let next = height + tile.height * style.scale + (visible.isEmpty ? 0 : 10)
        if next > 692 && !visible.isEmpty { break }
        visible.append(tile)
        height = next
      }
      return visible.reversed()
    }
  }

  private var panelMargin: CGFloat { 1280 * style.chatWidth * 0.04 }
  private var panelCardWidth: CGFloat { 1280 * style.chatWidth - 2 * panelMargin }
  private var cardInset: CGFloat {
    style.sideChat ? min(16, panelCardWidth / style.scale * 0.08) : 25
  }

  private func message(_ line: MovieCaptions.Line, at ms: Int, width: CGFloat) -> Tile {
    let voice = style.wave && ms < line.end ? voices.first { $0.id == line.track } : nil
    func card(_ size: CGFloat) -> Tile {
      Tile(id: line.track ?? 0, title: line.speaker.isEmpty ? "Реплика" : line.speaker,
        voice: voice, body: Self.wrap(line.text, width: width - 2 * cardInset, size: size),
        fontSize: size, emphasis: line.highlight(ms, mode: style.highlight))
    }
    var tile = card(style.sideChat ? min(25, panelCardWidth / 6) : 25)
    // Reflow a tall message across the full panel before scaling down the entire card.
    if style.sideChat && tile.height * style.scale > 692 {
      let ratio = sqrt(692 / (tile.height * style.scale))
      tile = card(max(10, floor(tile.fontSize * ratio)))
    }
    return tile
  }

  fileprivate static func line(_ text: String, size: CGFloat, bold: Bool = false) -> CTLine {
    let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
    let string = NSAttributedString(string: text, attributes: [
      .init(kCTFontAttributeName as String): font,
      .init(kCTForegroundColorFromContextAttributeName as String): true])
    return CTLineCreateWithAttributedString(string)
  }

  private static func wrap(_ text: String, width: CGFloat, size: CGFloat) -> [String] {
    let value = NSAttributedString(string: text, attributes: [
      .init(kCTFontAttributeName as String): CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)])
    let typesetter = CTTypesetterCreateWithAttributedString(value)
    var result = [String](), start = 0
    while start < value.length {
      let length = CTTypesetterSuggestLineBreak(typesetter, start, width)
      guard length > 0 else { break }
      result.append(value.attributedSubstring(from: NSRange(location: start, length: length)).string)
      start += length
    }
    return result
  }

  @discardableResult
  func draw(in ctx: CGContext, size: CGSize, seconds: Double, previewCC: Bool = false) -> CGRect? {
    defer {
      if style.title.enabled, style.title.transparency < 1, let heading {
        let rect = heading.layout(style).bounds
        ctx.saveGState()
        ctx.setAlpha(1 - style.title.transparency)
        ctx.draw(heading.image, in: CGRect(x: size.width * rect.minX, y: size.height * (1 - rect.maxY),
          width: size.width * rect.width, height: size.height * rect.height))
        ctx.restoreGState()
      }
    }
    let ms = Int((seconds * 1000).rounded(.down))
    let badges = tiles(ms)
    let show = style.subtitles == .burned || (previewCC && style.subtitles != .off)
    let subtitles = show ? captions.active(at: ms) : []
    guard style.sideChat || !badges.isEmpty || !subtitles.isEmpty else { return nil }
    ctx.saveGState()
    defer { ctx.restoreGState() }
    ctx.scaleBy(x: size.width / 1280, y: size.height / 720)
    ctx.textMatrix = .identity
    let white = CGColor(gray: 1, alpha: 1)
    func text(_ value: String, x: CGFloat, y: CGFloat, width: CGFloat, point: CGFloat,
      color: CGColor, bold: Bool = false, centered: Bool = false, emphasis: NSRange? = nil) {
      let line = Self.line(value, size: point, bold: bold)
      let length = CTLineGetTypographicBounds(line, nil, nil, nil)
      let fitted = length > width
        ? CTLineCreateTruncatedLine(line, width, .end, Self.line("…", size: point, bold: bold)) ?? line : line
      ctx.saveGState()
      ctx.setFillColor(color)
      ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: CGColor(gray: 0, alpha: 0.85))
      ctx.textPosition = CGPoint(x: x + (centered ? max(0, (width - length) / 2) : 0), y: y)
      if let range = emphasis, range.length > 0 {
        let left = CTLineGetOffsetForStringIndex(fitted,range.location,nil)
        let right = CTLineGetOffsetForStringIndex(fitted,NSMaxRange(range),nil)
        let rect = CGRect(x:ctx.textPosition.x+min(left,right)-1,y:y-point*0.22,
          width:abs(right-left)+2,height:point*1.08)
        ctx.setFillColor(red:0.02,green:0.42,blue:0.91,alpha:0.96)
        ctx.addPath(CGPath(roundedRect:rect,cornerWidth:4,cornerHeight:4,transform:nil))
        ctx.fillPath()
        ctx.setFillColor(color)
      }
      CTLineDraw(fitted, ctx)
      ctx.restoreGState()
    }
    func portion(_ range: NSRange?, _ offset: Int, _ value: String) -> NSRange? {
      guard let range else { return nil }
      let cut = NSIntersectionRange(range,NSRange(location:offset,length:value.utf16.count))
      return cut.length == 0 ? nil : NSRange(location:cut.location-offset,length:cut.length)
    }
    func plate(_ rect: CGRect, alpha: CGFloat) {
      ctx.setFillColor(red: 0.035, green: 0.075, blue: 0.14, alpha: alpha)
      ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 17, cornerHeight: 17, transform: nil))
      ctx.fillPath()
    }
    // Messages stay anchored to the frame. Only fill the strip outside the video,
    // so the overlapped image remains visible between and behind the messages.
    let left = style.chatPlacement == .left
    let panelWidth = style.sideChat ? 1280 * style.chatWidth : 0
    let panelX = left ? 0 : 1280 - panelWidth
    if style.sideChat {
      let video = style.videoRect(in: CGSize(width: 1280, height: 720))
      ctx.setFillColor(red: 0.12, green: 0.16, blue: 0.23, alpha: 1)
      ctx.fill(CGRect(x: left ? 0 : video.maxX, y: 0, width: 1280 - video.width, height: 720))
    }
    var bottom: CGFloat = 30
    if !subtitles.isEmpty {
      let lines = subtitles.flatMap { caption -> [(String,NSRange?)] in
        var offset = 0
        let mark = style.subtitles == .burned ? caption.highlight(ms,mode:style.highlight,names:style.names) : nil
        return Self.wrap(caption.display(names:style.names),width:1130,size:32).map { part in
          defer { offset += part.utf16.count }
          return (part,portion(mark,offset,part))
        }
      }
      let height = CGFloat(lines.count) * 40 + 16
      // Keep preview subtitles clear of the whole chat, including its floating part.
      let scale = min((1280 - panelWidth) / 1280, 254 / height)
      ctx.saveGState()
      ctx.translateBy(x: 640 + (left ? panelWidth : -panelWidth) / 2, y: bottom)
      ctx.scaleBy(x: scale, y: scale)
      plate(CGRect(x: -585, y: 0, width: 1170, height: height), alpha: 0.83)
      for (i, line) in lines.reversed().enumerated() {
        text(line.0, x: -565, y: 18 + CGFloat(i) * 40, width: 1130, point: 32, color: white, centered: true, emphasis:line.1)
      }
      ctx.restoreGState()
      bottom += height * scale + 12
    }
    guard !badges.isEmpty else { return nil }
    let side = style.sideChat
    let gap: CGFloat = side ? 10 / style.scale : 10
    let h = badges.reduce(CGFloat(0)) { $0 + $1.height + gap } - gap
    let w = side ? panelCardWidth / style.scale : badges.map(\.width).max() ?? 0
    let scale = side ? min(style.scale, 692 / h) : min(style.scale, 1200 / w, (690 - bottom) / h)
    let x = side ? panelX + panelMargin : 40 + (1200 - scale * w) * style.position.x
    let y = side ? 14 + h * scale : 690 - (690 - bottom - scale * h) * style.position.y
    let inset = cardInset
    ctx.translateBy(x: x, y: y)
    ctx.scaleBy(x: scale, y: scale)
    var top: CGFloat = 0
    let colors = [CGColor(red: 0.44, green: 0.92, blue: 1, alpha: 1),
      CGColor(red: 0.84, green: 0.7, blue: 1, alpha: 1),
      CGColor(red: 0.52, green: 1, blue: 0.78, alpha: 1),
      CGColor(red: 1, green: 0.78, blue: 0.51, alpha: 1)]
    for tile in badges {
      let tint = colors[max(0, tile.id) % colors.count]
      let compact = side && w < 210
      let pitch: CGFloat = compact ? 4 : 6
      let bars = side ? min(18, Int(w / 18)) : 26
      let waveX = w - inset - CGFloat(bars) * pitch
      let titleSize: CGFloat = compact ? max(17, w / 8.0) : 26
      plate(CGRect(x: 0, y: top - tile.height, width: w, height: tile.height), alpha: 1 - style.transparency)
      let titleEnd = tile.voice == nil ? w - inset : waveX - (compact ? 6 : 10)
      text(tile.title, x: inset, y: top - 35 - titleSize * 0.35, width: titleEnd - inset,
        point: titleSize, color: tile.body.isEmpty ? white : tint, bold: true)
      if let voice = tile.voice {
        ctx.setFillColor(tint)
        for i in 0..<bars {
          let level = CGFloat(voice.level(ms / 20 - bars + 1 + i)) / 255
          let height = 4 + level * 42
          let bar = CGRect(x: waveX + CGFloat(i) * pitch, y: top - 35 - height / 2,
            width: pitch - 2, height: height)
          ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 2, cornerHeight: 2, transform: nil))
        }
        ctx.fillPath()
      }
      var offset = 0
      for (i, part) in tile.body.enumerated() {
        defer { offset += part.utf16.count }
        text(part, x: inset, y: top - 53 - tile.fontSize - CGFloat(i) * tile.lineHeight,
          width: w - inset * 2, point: tile.fontSize, color: white, emphasis:portion(tile.emphasis,offset,part))
      }
      top -= tile.height + gap
    }
    return CGRect(x: x / 1280, y: (720 - y) / 720, width: scale * w / 1280, height: scale * h / 720)
  }

  static let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
  func preview(at seconds: Double, cc: Bool) -> (image: CGImage, bounds: CGRect?)? {
    guard style.draws || (cc && style.subtitles != .off),
      let ctx = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: Self.bitmap) else { return nil }
    let bounds = draw(in: ctx, size: CGSize(width: 1280, height: 720), seconds: seconds, previewCC: cc)
    guard let image = ctx.makeImage() else { return nil }
    return (image, bounds)
  }
}

// Composition output can repeat the same buffer for a static frame. Never draw
// into the reader's buffer, or a previous speaker would remain on later frames.
final class MovieFramePainter {
  let pool: CVPixelBufferPool
  let presentation: MoviePresentation
  init(size: CGSize, presentation: MoviePresentation) throws {
    self.presentation = presentation
    var pool: CVPixelBufferPool?
    let config: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
      kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
    guard CVPixelBufferPoolCreate(nil, nil, config as CFDictionary, &pool) == kCVReturnSuccess,
      let pool else { throw Failure("Не удалось подготовить буферы оформления.") }
    self.pool = pool
  }

  func paint(_ source: CVPixelBuffer, at time: CMTime, duration: CMTime) throws -> CMSampleBuffer {
    try autoreleasepool {
      let w = CVPixelBufferGetWidth(source), h = CVPixelBufferGetHeight(source)
      var output: CVPixelBuffer?
      let failure = Failure("Не удалось наложить оформление на кадр.")
      guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess, let output,
        CVPixelBufferGetWidth(output) == w, CVPixelBufferGetHeight(output) == h,
        CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA,
        CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { throw failure }
      defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
      guard CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { throw failure }
      do {
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let src = CVPixelBufferGetBaseAddress(source), let dst = CVPixelBufferGetBaseAddress(output),
          let ctx = CGContext(data: dst, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(output), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: MoviePresentation.bitmap) else { throw failure }
        let size = CGSize(width: w, height: h)
        let srcStride = CVPixelBufferGetBytesPerRow(source), dstStride = CVPixelBufferGetBytesPerRow(output)
        let rect = presentation.style.videoRect(in: size)
        if rect.width < size.width {
          ctx.setFillColor(red: 0.08, green: 0.11, blue: 0.17, alpha: 1)
          ctx.fill(CGRect(origin: .zero, size: size))
          var input = vImage_Buffer(data: src, height: vImagePixelCount(h), width: vImagePixelCount(w),
            rowBytes: srcStride)
          // Round once so the scaled image ends exactly at the opposite edge.
          let width = Int(rect.width.rounded())
          let x = presentation.style.chatPlacement == .left ? w - width : 0
          let offset = Int(rect.minY.rounded()) * dstStride + x * 4
          var target = vImage_Buffer(data: dst.advanced(by: offset), height: vImagePixelCount(rect.height.rounded()),
            width: vImagePixelCount(width), rowBytes: dstStride)
          guard vImageScale_ARGB8888(&input, &target, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError
            else { throw failure }
        } else {
          for row in 0..<h {
            memcpy(dst.advanced(by: row * dstStride), src.advanced(by: row * srcStride), w * 4)
          }
        }
        presentation.draw(in: ctx, size: size, seconds: time.seconds)
      }
      var format: CMVideoFormatDescription?
      var result: CMSampleBuffer?
      var stamp = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
      guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: output,
        formatDescriptionOut: &format) == noErr, let format,
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: output, formatDescription: format,
          sampleTiming: &stamp, sampleBufferOut: &result) == noErr, let result else { throw failure }
      return result
    }
  }
}

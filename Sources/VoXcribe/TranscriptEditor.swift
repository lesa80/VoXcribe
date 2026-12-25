import AppKit
import SwiftUI

extension NSColor {
  static let diffGreen = NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? .systemGreen : NSColor(srgbRed: 0.02, green: 0.43, blue: 0.25, alpha: 1)
  }
  static let diffRed = NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? .systemRed : NSColor(srgbRed: 0.76, green: 0.12, blue: 0.18, alpha: 1)
  }
}

// Layout-only emphasis never enters the text buffer, Undo, or the saved TXT.
final class TimedTextView: NSTextView {
  var jump: ((Int) -> Bool)?
  var manual: (() -> Void)?
  var selectRow: (() -> Void)?
  var version: UUID?
  var emphasis = [NSRange]()
  var lastPhrase: NSRange?
  var lastJump = -1
  var syncing = false
  var rowID: Int?

  override init(frame: NSRect, textContainer: NSTextContainer?) {
    super.init(frame: frame, textContainer: textContainer)
  }
  required init?(coder: NSCoder) { fatalError() }
  convenience init(editable: Bool) {
    let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
    let layout = NSLayoutManager()
    let storage = NSTextStorage()
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
    self.init(frame: .zero, textContainer: container)
    container.widthTracksTextView = true
    container.lineFragmentPadding = 0
    drawsBackground = false
    isEditable = editable
    isSelectable = true
    isRichText = false
    allowsUndo = editable
    isVerticallyResizable = true
    isHorizontallyResizable = false
    autoresizingMask = [.width]
    maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    isAutomaticTextReplacementEnabled = false
    isAutomaticQuoteSubstitutionEnabled = false
    isAutomaticDashSubstitutionEnabled = false
    setAccessibilityLabel("Текст расшифровки")
  }
  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if (event.clickCount == 2 && !isEditable) || event.modifierFlags.contains(.option) {
      if jump?(characterIndexForInsertion(at: point)) == true { return }
    }
    super.mouseDown(with: event)
    if isEditable || selectedRange().length > 0 { manual?() }
    else if event.clickCount == 1 { selectRow?() }
  }

  func show(_ doc: TranscriptDocument, row: TranscriptDocument.Row? = nil) {
    guard version != doc.id || rowID != row?.id else { return }
    version = doc.id
    rowID = row?.id
    let area = row?.body ?? NSRange(location: 0, length: doc.display.utf16.count)
    let body = row.map { _ in (doc.display as NSString).substring(with: area) } ?? doc.display
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = row == nil ? 6 : 3
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: row == nil ? 16 : 15),
      .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
    ]
    if isEditable && string.utf8.elementsEqual(body.utf8) {
      if string.isEmpty { typingAttributes = attrs }
      return
    }
    let rich = NSMutableAttributedString(string: body, attributes: attrs)
    for change in row?.changes ?? doc.changes {
      let match = NSIntersectionRange(area, change.range)
      guard match.length > 0 else { continue }
      let r = NSRange(location: match.location-area.location, length: match.length)
      let ink: NSColor = change.removed ? .diffRed : .diffGreen
      let decoration: NSAttributedString.Key = change.removed ? .strikethroughStyle : .underlineStyle
      rich.addAttributes([.foregroundColor: ink, .backgroundColor: ink.withAlphaComponent(0.10),
        decoration: NSUnderlineStyle.single.rawValue], range: r)
    }
    syncing = true
    textStorage?.setAttributedString(rich)
    typingAttributes = attrs
    syncing = false
    lastPhrase = nil
  }

  func highlight(_ hits: [TranscriptDocument.Hit], offset: Int, tint: NSColor) {
    guard let layout = layoutManager, let storage = textStorage else { return }
    for r in emphasis where NSMaxRange(r) <= storage.length {
      layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: r)
    }
    emphasis.removeAll(keepingCapacity: true)
    func mark(_ span: NSRange, _ alpha: CGFloat) {
      let range = NSRange(location: span.location-offset, length: span.length)
      guard range.location >= 0, range.length > 0, NSMaxRange(range) <= storage.length else { return }
      layout.addTemporaryAttribute(.backgroundColor, value: tint.withAlphaComponent(alpha), forCharacterRange: range)
      emphasis.append(range)
    }
    for hit in hits {
      mark(hit.phrase, 0.14)
      if let word = hit.word { mark(word, 0.38) }
    }
  }

  func follow(_ phrase: NSRange?, jump: Int) {
    guard let phrase, phrase != lastPhrase || jump != lastJump,
      let layout = layoutManager, let container = textContainer,
      let clip = enclosingScrollView?.contentView, clip.bounds.height > 0,
      NSMaxRange(phrase) <= (textStorage?.length ?? 0)
    else { return }
    let force = jump != lastJump
    lastPhrase = phrase
    lastJump = jump
    let glyphs = layout.glyphRange(forCharacterRange: phrase, actualCharacterRange: nil)
    let y = layout.boundingRect(forGlyphRange: glyphs, in: container).minY + textContainerOrigin.y
    let visible = clip.bounds
    if force || y < visible.minY + 8 || y > visible.maxY - 54 {
      let target = max(0, min(bounds.height-visible.height, y - visible.height*0.4))
      NSAnimationContext.runAnimationGroup { context in
        context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
        clip.animator().setBoundsOrigin(NSPoint(x: 0, y: target))
      }
    }
  }
}

struct TranscriptEditor: NSViewRepresentable {
  @ObservedObject var job: Transcription
  @ObservedObject var focus: TranscriptFocus
  let doc: TranscriptDocument
  let url: URL
  var preview = false
  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    let job: Transcription
    let focus: TranscriptFocus
    init(_ job: Transcription, _ focus: TranscriptFocus) { self.job = job; self.focus = focus }
    @objc func didScroll() { focus.suspend() }
    func textDidChange(_ notification: Notification) {
      guard let view = notification.object as? TimedTextView, view.isEditable, !view.syncing else { return }
      didScroll()
      view.highlight([], offset: 0, tint: .clear)
      job.text = view.string
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(job, focus) }
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    scroll.autohidesScrollers = true
    let view = TimedTextView(editable: !preview && !job.review)
    view.frame = scroll.contentView.bounds
    view.textContainerInset = NSSize(width: 12, height: 12)
    view.delegate = context.coordinator
    view.manual = { [weak focus] in focus?.suspend() }
    scroll.documentView = view
    NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.didScroll),
      name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = scroll.documentView as? TimedTextView else { return }
    view.show(doc)
    view.jump = { [weak job, weak focus] index in
      guard let job, let cue = doc.cues.first(where: { NSLocationInRange(index, $0.range) }) else { return false }
      job.files.play(url, from: cue.start)
      focus?.follow()
      return true
    }
    guard !view.isEditable || doc.display == job.text else { return }
    view.highlight(focus.hits, offset: 0, tint: .controlAccentColor)
    if focus.following { view.follow(focus.hits.first?.phrase, jump: focus.jump) }
  }
}

struct ChatBody: NSViewRepresentable {
  @AppStorage("chatEmphasis") private var emphasis = "Слово"
  let row: TranscriptDocument.Row
  let doc: TranscriptDocument
  let color: Color
  let hits: [TranscriptDocument.Hit]
  let seek: (Double) -> Void
  let manual: () -> Void
  let selectRow: () -> Void
  func makeNSView(context: Context) -> TimedTextView {
    let view = TimedTextView(editable: false)
    view.isVerticallyResizable = false
    view.autoresizingMask = []
    return view
  }
  func updateNSView(_ view: TimedTextView, context: Context) {
    view.show(doc, row: row)
    view.manual = manual
    view.selectRow = selectRow
    view.jump = { index in
      guard let cue = row.cues.first(where: { NSLocationInRange(row.body.location+index, $0.range) }) else { return false }
      seek(cue.start)
      return true
    }
    let visible = emphasis == "Выкл." ? [] : hits.map {
      TranscriptDocument.Hit(row:$0.row, phrase:$0.phrase, word:emphasis == "Слово" ? $0.word : nil)
    }
    view.highlight(visible, offset: row.body.location, tint: NSColor(color))
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView view: TimedTextView, context: Context) -> CGSize? {
    guard let container = view.textContainer, let layout = view.layoutManager else { return nil }
    let width = max(1, proposal.width ?? 520)
    container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
    layout.ensureLayout(for: container)
    let size = layout.usedRect(for: container).size
    return CGSize(width: min(width, max(4, ceil(size.width)+1)), height: max(20, ceil(size.height)+2))
  }
}

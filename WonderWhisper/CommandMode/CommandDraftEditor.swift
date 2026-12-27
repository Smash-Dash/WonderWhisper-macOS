import AppKit
import SwiftUI

/// The text of the Command panel: the draft, editable when the session allows it, with a bar
/// beside the lines that changed and a dotted line under words that are kept. As tall as its text, up to `maximumHeight`; then it scrolls.
struct CommandDraftEditor: NSViewRepresentable {
  static let controlID = "command.panel.draft"
  private static let lineHeight: CGFloat = 23
  /// An empty line is the space between two paragraphs.
  private static let paragraphGap: CGFloat = 12

  let text: CommandPanelContent.Text
  let maximumHeight: CGFloat
  let onEdit: (String, _ isPasted: Bool) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let textView = CommandDraftTextView(usingTextLayoutManager: false)
    textView.delegate = context.coordinator
    textView.drawsBackground = false
    textView.isRichText = false
    textView.allowsUndo = false
    textView.usesFontPanel = false
    // Every one of these would change words or punctuation the user did not touch.
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isVerticallyResizable = true
    textView.autoresizingMask = [.width]
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    textView.textContainerInset = .zero
    textView.textContainer?.widthTracksTextView = true
    textView.textContainer?.lineFragmentPadding = CommandDraftTextView.gutter
    textView.setAccessibilityIdentifier(Self.controlID)

    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.autohidesScrollers = true
    scroll.verticalScrollElasticity = .none
    scroll.documentView = textView
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.onEdit = onEdit
    guard let textView = scroll.documentView as? CommandDraftTextView else { return }
    // Never under an input method that is composing a word.
    guard !textView.hasMarkedText() else { return }
    let shown: String
    var changed: Set<Int> = []
    var isEditable = false
    var isArriving = false
    var arrivingLine: Int?
    var kept: [NSRange] = []
    var color = NSColor(DesignTokens.Palette.primary)
    switch text {
    case .spoken(let words):
      shown = words
      color = NSColor(DesignTokens.Palette.CommandPanel.spokenText)
    case .arriving(let draft, let line):
      shown = draft
      isArriving = true
      arrivingLine = line
    case .draft(let draft, let lines, let ranges, let editable):
      shown = draft
      changed = lines
      kept = ranges
      isEditable = editable
    }
    let old = textView.string
    let isNew = old != shown
    let caret = textView.selectedRange()
    if isNew { textView.string = shown }
    textView.isEditable = isEditable
    textView.isSelectable = !isArriving
    textView.insertionPointColor = color
    // The line being written: the one named, otherwise the last.
    let arriving = !isArriving ? nil : Self.range(ofLine: arrivingLine, in: shown)
    style(textView, color: color, dimmed: arriving, kept: kept)
    textView.changedLines = changed
    textView.setAccessibilityLabel(isEditable ? "Draft, editable" : "Draft")
    if isNew {
      if isEditable {
        // A fact can fill its gap while the user is typing somewhere else in the draft.
        textView.setSelectedRange(Self.caret(caret, from: old, to: shown))
      }
      if let arriving {
        textView.scrollRangeToVisible(NSRange(location: NSMaxRange(arriving), length: 0))
      }
    }
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context
  ) -> CGSize? {
    guard let textView = scroll.documentView as? NSTextView, let width = proposal.width,
          width.isFinite, width > 0, let container = textView.textContainer,
          let layout = textView.layoutManager else { return nil }
    if textView.frame.width != width { textView.setFrameSize(NSSize(width: width, height: textView.frame.height)) }
    layout.ensureLayout(for: container)
    let height = max(Self.lineHeight, layout.usedRect(for: container).height.rounded(.up))
    return CGSize(width: width, height: min(height, maximumHeight))
  }

  /// Where the cursor of `old` belongs in `new`: beside the same words when all that changed is a
  /// gap that was filled in, otherwise at the end.
  static func caret(_ range: NSRange, from old: String, to new: String) -> NSRange {
    let (old, new) = (old as NSString, new as NSString)
    let end = NSRange(location: new.length, length: 0)
    guard NSMaxRange(range) < old.length else { return end }
    let shared = min(old.length, new.length)
    var start = 0
    while start < shared, old.character(at: start) == new.character(at: start) { start += 1 }
    var tail = 0
    while tail < shared - start,
          old.character(at: old.length - 1 - tail) == new.character(at: new.length - 1 - tail) {
      tail += 1
    }
    let replaced = old.substring(with: NSRange(location: start, length: old.length - tail - start))
    guard replaced.hasPrefix(CommandAnswerParser.gapStart) else { return end }
    if NSMaxRange(range) <= start { return range }
    guard range.location >= old.length - tail else { return end }
    return NSRange(location: range.location + new.length - old.length, length: range.length)
  }

  /// The line with this number, counted by "\n"; the last one for nil.
  static func range(ofLine line: Int?, in text: String) -> NSRange {
    let text = text as NSString
    var start = 0
    var passed = 0
    while line.map({ passed < $0 }) ?? true {
      let end = text.range(
        of: "\n", range: NSRange(location: start, length: text.length - start)
      )
      guard end.location != NSNotFound else { break }
      start = NSMaxRange(end)
      passed += 1
    }
    let end = text.range(of: "\n", range: NSRange(location: start, length: text.length - start))
    return NSRange(
      location: start, length: (end.location == NSNotFound ? text.length : end.location) - start
    )
  }

  private func style(
    _ textView: NSTextView, color: NSColor, dimmed: NSRange?, kept: [NSRange]
  ) {
    guard let storage = textView.textStorage else { return }
    let base = Self.attributes(color: color, lineHeight: Self.lineHeight)
    let string = storage.string as NSString
    let whole = NSRange(location: 0, length: string.length)
    storage.beginEditing()
    storage.setAttributes(base, range: whole)
    // Drafts separate paragraphs with an empty line, which would be a whole line high.
    let gap = Self.attributes(color: color, lineHeight: Self.paragraphGap)
    string.enumerateSubstrings(in: whole, options: [.byParagraphs]) { line, _, enclosing, _ in
      if line?.isEmpty == true, NSMaxRange(enclosing) < string.length {
        storage.setAttributes(gap, range: enclosing)
      }
    }
    if let dimmed {
      storage.addAttribute(
        .foregroundColor, value: NSColor(DesignTokens.Palette.CommandPanel.arrivingText),
        range: dimmed
      )
    }
    for range in kept where NSMaxRange(range) <= string.length {
      storage.addAttributes([
        .underlineStyle: NSUnderlineStyle([.single, .patternDot]).rawValue,
        .underlineColor: NSColor(DesignTokens.Palette.CommandPanel.secondaryText)
      ], range: range)
    }
    storage.endEditing()
    textView.typingAttributes = base
  }

  private static func attributes(
    color: NSColor, lineHeight: CGFloat
  ) -> [NSAttributedString.Key: Any] {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
    let font = NSFont.preferredFont(forTextStyle: .title3)
    let natural = font.ascender - font.descender + font.leading
    return [
      .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
      // A taller line puts its text at the bottom; this centres it.
      .baselineOffset: max(0, (lineHeight - natural) / 2)
    ]
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var onEdit: (String, Bool) -> Void = { _, _ in }

    func textDidChange(_ notification: Notification) {
      guard let textView = notification.object as? NSTextView, !textView.hasMarkedText() else {
        return
      }
      let draft = textView as? CommandDraftTextView
      onEdit(textView.string, draft?.isPasting == true)
      draft?.isPasting = false
    }
  }
}

/// Draws a bar in the gutter beside changed lines.
final class CommandDraftTextView: NSTextView {
  static let barWidth: CGFloat = 2
  /// The bar and the space between it and the text.
  static let gutter: CGFloat = 14

  var changedLines: Set<Int> = [] {
    didSet { if changedLines != oldValue { needsDisplay = true } }
  }

  /// Something came in from outside and the change it makes has not been told yet.
  fileprivate(set) var isPasting = false

  /// Every paste, drop and service comes through here.
  override func readSelection(
    from pboard: NSPasteboard, type: NSPasteboard.PasteboardType
  ) -> Bool {
    isPasting = true
    let isRead = super.readSelection(from: pboard, type: type)
    if !isRead { isPasting = false }
    return isRead
  }

  /// The bars, one per run of changed lines, in the view's coordinates.
  var changeBars: [NSRect] {
    guard !changedLines.isEmpty, let layoutManager, let textContainer else { return [] }
    var bars: [NSRect] = []
    var last: Int?
    var line = 0
    var location = 0
    for text in string.components(separatedBy: "\n") {
      let length = (text as NSString).length
      if changedLines.contains(line), length > 0 {
        let glyphs = layoutManager.glyphRange(
          forCharacterRange: NSRange(location: location, length: length), actualCharacterRange: nil
        )
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        let bar = NSRect(x: 0, y: rect.minY, width: Self.barWidth, height: rect.height)
        if let previous = bars.last, last == line - 1 {
          bars[bars.count - 1] = previous.union(bar)
        } else {
          bars.append(bar)
        }
        last = line
      }
      location += length + 1
      line += 1
    }
    return bars
  }

  override func drawBackground(in rect: NSRect) {
    super.drawBackground(in: rect)
    NSColor(DesignTokens.Palette.primary).setFill()
    for bar in changeBars where bar.intersects(rect) { bar.fill() }
  }

  /// A click both gives the panel the keyboard and places the cursor.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

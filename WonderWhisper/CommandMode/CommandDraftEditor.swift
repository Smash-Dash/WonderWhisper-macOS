import AppKit
import SwiftUI

/// The text of the Command panel: the draft, editable when the session allows it, with a bar
/// beside the lines that changed. As tall as its text, up to `maximumHeight`; then it scrolls.
struct CommandDraftEditor: NSViewRepresentable {
  static let controlID = "command.panel.draft"
  private static let lineHeight: CGFloat = 23
  /// An empty line is the space between two paragraphs.
  private static let paragraphGap: CGFloat = 12

  let text: CommandPanelContent.Text
  let maximumHeight: CGFloat
  let onEdit: (String) -> Void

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
    var color = NSColor(DesignTokens.Palette.primary)
    switch text {
    case .spoken(let words):
      shown = words
      color = NSColor(DesignTokens.Palette.CommandPanel.spokenText)
    case .arriving(let draft):
      shown = draft
      isArriving = true
    case .draft(let draft, let lines, let editable):
      shown = draft
      changed = lines
      isEditable = editable
    }
    let isNew = textView.string != shown
    if isNew { textView.string = shown }
    textView.isEditable = isEditable
    textView.isSelectable = !isArriving
    textView.insertionPointColor = color
    style(textView, color: color, dimsEnd: isArriving)
    textView.changedLines = changed
    textView.setAccessibilityLabel(isEditable ? "Draft, editable" : "Draft")
    if isNew {
      let end = NSRange(location: (shown as NSString).length, length: 0)
      if isEditable { textView.setSelectedRange(end) }
      if isArriving { textView.scrollRangeToVisible(end) }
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

  private func style(_ textView: NSTextView, color: NSColor, dimsEnd: Bool) {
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
    if dimsEnd {
      let start = string.range(of: "\n", options: .backwards).upperBound(or: 0)
      storage.addAttribute(
        .foregroundColor, value: NSColor(DesignTokens.Palette.CommandPanel.arrivingText),
        range: NSRange(location: start, length: string.length - start)
      )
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
    var onEdit: (String) -> Void = { _ in }

    func textDidChange(_ notification: Notification) {
      guard let textView = notification.object as? NSTextView, !textView.hasMarkedText() else {
        return
      }
      onEdit(textView.string)
    }
  }
}

private extension NSRange {
  /// The end of a range that was found, otherwise `start`.
  func upperBound(or start: Int) -> Int { location == NSNotFound ? start : NSMaxRange(self) }
}

/// Draws a bar in the gutter beside changed lines.
final class CommandDraftTextView: NSTextView {
  static let barWidth: CGFloat = 2
  /// The bar and the space between it and the text.
  static let gutter: CGFloat = 14

  var changedLines: Set<Int> = [] {
    didSet { if changedLines != oldValue { needsDisplay = true } }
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

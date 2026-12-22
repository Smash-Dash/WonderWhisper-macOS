import ApplicationServices
import Foundation

/// Reads the selection and the focused field of one app through Accessibility. Nothing is read
/// before `ContextPrivacyGate` allows it, only the text around the cursor is fetched, and the
/// whole read ends at its deadline however many calls the app is slow to answer.
struct ContextTextReader {
  /// UTF-16 units read on each side of the cursor.
  static let leadingUnits = 2_000
  static let trailingUnits = 1_000
  /// Children looked at per level when the focused element has no text of its own.
  static let childLimit = 40
  static let timeBudget: TimeInterval = 0.75

  private let application: any ContextAXElement
  private let gate: ContextPrivacyGate
  private let deadline: TimeInterval
  private let now: () -> TimeInterval

  init(
    application: any ContextAXElement,
    gate: ContextPrivacyGate = ContextPrivacyGate(),
    now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  ) {
    self.application = application
    self.gate = gate
    self.now = now
    self.deadline = now() + Self.timeBudget
  }

  private var hasTimeLeft: Bool { now() < deadline }

  // MARK: - Focused field

  /// The focused field's text around its insertion point. Highlighted text changes neither:
  /// whether a selection is read instead is the caller's choice
  /// (`DictationController.readTextContext`), and with the Selected Text setting off the field
  /// is all the model gets.
  func activeTextField() -> ActiveTextFieldContext? {
    switch gate.focus(of: application) {
    case .blocked(let verdict):
      AppLog.screen.log("Focused field not read: \(verdict.rawValue, privacy: .public)")
      return nil
    case .nothingExposed:
      return nil
    case .element(let element):
      if let own = text(around: element) { return own }
      // The cursor belongs to the focused element, so it is not reported with a child's text.
      return childText(of: element).map { ActiveTextFieldContext(text: $0, cursorLocation: nil) }
    }
  }

  private func childText(of element: any ContextAXElement, depth: Int = 0) -> String? {
    guard hasTimeLeft else { return nil }
    let children = element.children(limit: Self.childLimit)
    for child in children {
      guard hasTimeLeft else { return nil }
      if ContextPrivacyGate.allowsReading(child), let text = text(around: child)?.text, !text.isEmpty {
        return text
      }
    }
    guard depth == 0 else { return nil }
    for child in children {
      if let text = childText(of: child, depth: depth + 1) { return text }
    }
    return nil
  }

  /// The element's text around its cursor: the bounded range read first, the whole value only
  /// when the app cannot answer that.
  private func text(around element: any ContextAXElement) -> ActiveTextFieldContext? {
    guard hasTimeLeft else { return nil }
    let position = element.answers(
      for: [kAXSelectedTextRangeAttribute as String, kAXNumberOfCharactersAttribute as String]
    )
    let count = (position[kAXNumberOfCharactersAttribute as String]?.value as? NSNumber)?.intValue
    let caret = position[kAXSelectedTextRangeAttribute as String]?.range?.location
    if count == 0 { return ActiveTextFieldContext(text: "", cursorLocation: nil) }

    if let window = Self.window(caret: caret, count: count) {
      guard hasTimeLeft else { return nil }
      let answer = element.string(in: window)
      if answer.error == .success, let text = answer.text, !text.isEmpty {
        return Self.context(text, from: window, caret: caret, count: count)
      }
      // A hung or closed app: asking for the whole document would only take longer.
      if [.cannotComplete, .apiDisabled, .invalidUIElement].contains(answer.error) { return nil }
    }

    guard hasTimeLeft else { return nil }
    let value = element.answers(for: [kAXValueAttribute as String])[kAXValueAttribute as String]
    return value?.text.map { Self.excerpt(of: $0, caret: caret) }
  }

  /// The part of a document to read: around the cursor, or its end when the cursor is unknown
  /// (where a dictation usually continues). With no character count only the text before the
  /// cursor is sure to exist. Nil when neither is known.
  static func window(caret: Int?, count: Int?) -> CFRange? {
    let caret = caret.flatMap { $0 >= 0 && $0 <= count ?? $0 && $0 != NSNotFound ? $0 : nil }
    guard let caret else {
      guard let count, count > 0 else { return nil }
      let length = min(count, leadingUnits + trailingUnits)
      return CFRange(location: count - length, length: length)
    }
    let start = max(0, caret - leadingUnits)
    let end = count.map { min($0, caret + trailingUnits) } ?? caret
    return end > start ? CFRange(location: start, length: end - start) : nil
  }

  /// Text returned for `window`, with the cursor's offset inside it. An app that returned a
  /// different length than it was asked for counts differently, so the cursor is then unknown.
  static func context(
    _ text: String, from window: CFRange, caret: Int?, count: Int?
  ) -> ActiveTextFieldContext {
    var cursor: Int?
    if let caret, text.utf16.count == window.length,
       caret >= window.location, caret <= window.location + window.length {
      cursor = caret - window.location
    }
    // The window can start or end inside a surrogate pair, which leaves half a character.
    var scalars = Substring(text).unicodeScalars
    if window.location > 0, scalars.first == "\u{FFFD}" {
      scalars.removeFirst()
      cursor = cursor.map { max(0, $0 - 1) }
    }
    if window.location + window.length < count ?? 0, scalars.last == "\u{FFFD}" {
      scalars.removeLast()
    }
    let trimmed = String(scalars)
    return ActiveTextFieldContext(
      text: trimmed, cursorLocation: cursor.map { min($0, trimmed.utf16.count) }
    )
  }

  /// The same window cut from a whole value.
  static func excerpt(of value: String, caret: Int?) -> ActiveTextFieldContext {
    let whole = value as NSString
    guard let window = window(caret: caret, count: whole.length) else {
      return ActiveTextFieldContext(text: value, cursorLocation: nil)
    }
    let range = whole.rangeOfComposedCharacterSequences(
      for: NSRange(location: window.location, length: window.length)
    )
    let offset = caret.map { $0 - range.location }
    return ActiveTextFieldContext(
      text: whole.substring(with: range),
      cursorLocation: offset.flatMap { $0 >= 0 && $0 <= range.length ? $0 : nil }
    )
  }

  // MARK: - Selection

  /// The focused element's selection. `canFallBack` is true only when the gate allows reading
  /// and Accessibility could not read the selection (see `selectionNeedsCopyFallback`), never
  /// when it answered that nothing is selected.
  func selection() -> (text: String?, canFallBack: Bool) {
    switch gate.focus(of: application) {
    case .blocked(let verdict):
      AppLog.screen.log("Selection not read: \(verdict.rawValue, privacy: .public)")
      return (nil, false)
    case .nothingExposed:
      return (nil, true)
    case .element(let element):
      return selection(of: element)
    }
  }

  private func selection(of element: any ContextAXElement) -> (text: String?, canFallBack: Bool) {
    let missing = ContextAXAnswer(error: .failure, value: nil)
    let answers = element.answers(
      for: [kAXSelectedTextAttribute as String, kAXSelectedTextRangeAttribute as String]
    )
    let selected = answers[kAXSelectedTextAttribute as String] ?? missing
    if let text = selected.text, !text.isEmpty { return (text, true) }

    let rangeAnswer = answers[kAXSelectedTextRangeAttribute as String] ?? missing
    let range = rangeAnswer.range
    if let range, range.length > 0, hasTimeLeft,
       let text = element.string(in: range).text, !text.isEmpty {
      return (text, true)
    }
    let needsCopy = Self.selectionNeedsCopyFallback(
      selectedText: selected.error, selectedRange: rangeAnswer.error, rangeLength: range?.length
    )
    return (nil, needsCopy)
  }

  /// Whether an AX error means the app does not expose the asked-for value through
  /// Accessibility at all, which is the only case the pasteboard copy fallback is for.
  /// Success (even with nothing selected), Accessibility being off, or a bad argument are
  /// answers in their own right and never start a synthetic Command-C.
  static func axCannotRead(_ error: AXError) -> Bool {
    switch error {
    case .attributeUnsupported, .parameterizedAttributeUnsupported, .noValue,
         .notImplemented, .cannotComplete, .failure:
      return true
    default:
      return false
    }
  }

  /// Whether the pasteboard copy fallback may run after an AX read that returned no text.
  /// `rangeLength` is the selection range's length when AX reported the range.
  static func selectionNeedsCopyFallback(
    selectedText: AXError, selectedRange: AXError, rangeLength: Int?
  ) -> Bool {
    if selectedRange == .success, let rangeLength {
      // AX knows the selection: empty means nothing is selected; non-empty means text is
      // selected but its string could not be read.
      return rangeLength > 0
    }
    // No range. An empty selected-text answer is still an answer.
    if selectedText == .success { return false }
    return axCannotRead(selectedText) && axCannotRead(selectedRange)
  }
}

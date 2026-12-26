import Foundation

/// Decides whether a draft may still be pasted where its session started. Everything that was
/// known about the place then must be so now; what was not known has to be made up for by what
/// was. Any doubt is a refusal.
enum CommandPasteGuard {
  /// Nil when the paste may go ahead. `replacing` is the selected text the draft takes the place
  /// of. `copiedSelection` is what is selected now in an app that only tells through a copy.
  static func mismatch(
    from start: CommandPlace, to now: CommandPlace, replacing: String?,
    copiedSelection: String? = nil
  ) -> CommandPlaceMismatch? {
    guard now.isRunning else { return .appClosed }
    guard now.processIdentifier == start.processIdentifier, now.isFrontmost else {
      return .otherApp
    }
    if case .secure = now.field { return .secureField }
    guard let window = start.windowNumber, let currentWindow = now.windowNumber else {
      return .unknownPlace
    }
    guard window == currentWindow else { return .otherWindow }
    guard now.hasSameTitle(as: start) else { return .otherTitle }
    if let mismatch = fieldMismatch(from: start, to: now) { return mismatch }
    return selectionMismatch(
      from: start.selection, to: now.selection, replacing: replacing,
      copiedSelection: copiedSelection
    )
  }

  private static func fieldMismatch(
    from start: CommandPlace, to now: CommandPlace
  ) -> CommandPlaceMismatch? {
    switch (start.field, now.field) {
    case (.element(let field), .element(let current)):
      return current.isSameElement(as: field) ? nil : .otherField
    case (.notExposed, .notExposed):
      // Only the window can say that this is the same place, so its title has to be known.
      return now.windowTitle == nil ? .unknownPlace : nil
    case (.notExposed, .element):
      // The app tells its field only now. Nothing says that it is another one, or the same.
      return .unknownPlace
    case (.element, .notExposed):
      return .otherField
    case (.secure, _), (.unknown, _), (_, .unknown), (_, .secure):
      return .unknownPlace
    }
  }

  private static func selectionMismatch(
    from start: CommandPlace.Selection, to now: CommandPlace.Selection, replacing: String?,
    copiedSelection: String?
  ) -> CommandPlaceMismatch? {
    guard let replacing else {
      // Text selected since then would be overwritten.
      if case .text = now, now != start { return .selectionChanged }
      // Nothing was selected then, and now the app does not say.
      if start == .none, now == .unreadable { return .unknownPlace }
      return nil
    }
    switch now {
    case .text(let text, let location):
      if case .text(_, let startLocation) = start, startLocation != location {
        return .selectionChanged
      }
      return text == replacing ? nil : .selectionChanged
    case .none:
      return .selectionChanged
    case .unreadable:
      return copiedSelection == replacing ? nil : .selectionChanged
    }
  }

  /// Whether what was pasted has arrived in the field that was `earlier` before: the field has
  /// changed, and the text before its cursor ends with the pasted text, or holds it once more
  /// than before when something was typed after it. Apps change line ends and spaces, so only the
  /// other characters are compared.
  static func isPasted(
    _ text: String, from earlier: ActiveTextFieldContext?, to field: ActiveTextFieldContext?
  ) -> Bool {
    guard let field, field != earlier else { return false }
    let whole = letters(of: text)
    let pasted = String(whole.suffix(200))
    guard !pasted.isEmpty else { return false }
    // Without a cursor, as in a field that lost the focus, the end of the text says nothing: it
    // may always have been there.
    if let earlier, field.cursorLocation == nil || earlier.cursorLocation == nil {
      return letters(of: field.text).occurrences(of: pasted)
        > letters(of: earlier.text).occurrences(of: pasted)
    }
    let before = beforeCursor(of: field)
    // A field that told nothing before can have held the text already, unless it holds no other.
    guard let earlier else { return before.hasSuffix(pasted) && whole.hasSuffix(before) }
    return before.hasSuffix(pasted)
      || before.occurrences(of: pasted) > beforeCursor(of: earlier).occurrences(of: pasted)
  }

  /// The text in front of the cursor, or all of it, without spaces and line ends.
  private static func beforeCursor(of field: ActiveTextFieldContext) -> String {
    let text = field.cursorLocation.map {
      String(decoding: Array(field.text.utf16.prefix($0)), as: UTF16.self)
    } ?? field.text
    return letters(of: text)
  }

  private static func letters(of text: String) -> String { text.filter { !$0.isWhitespace } }
}

private extension String {
  func occurrences(of part: String) -> Int { components(separatedBy: part).count - 1 }
}

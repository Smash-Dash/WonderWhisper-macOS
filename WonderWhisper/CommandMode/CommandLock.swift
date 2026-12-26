import Foundation

/// Words the user asked to keep, for the whole session.
struct CommandLock: Codable, Equatable, Sendable {
  let phrase: String
  /// The turn that asked for it.
  let turn: Int
  /// The turns that said it may change again. More than one when they started from different drafts.
  var releasedIn: Set<Int> = []

  /// As written: `==` takes two spellings of one letter for the same.
  func isFor(_ phrase: String) -> Bool { self.phrase.utf8.elementsEqual(phrase.utf8) }
}

/// Finds locked words in a draft. Everything is compared as written, never by how it looks: a
/// letter with a separate accent is not the same as the one with it built in.
enum CommandLockedPhrase {
  /// Where `phrase` is, whole words only when it is there as whole words at all.
  static func ranges(of phrase: String, in text: String) -> [Range<String.Index>] {
    let found = matches(of: phrase, in: text)
    let whole = found.filter(\.isWhole)
    return (whole.isEmpty ? found : whole).map(\.range)
  }

  static func contains(_ phrase: String, in text: String) -> Bool {
    !matches(of: phrase, in: text).isEmpty
  }

  /// Whether `draft` has `phrase` at least as often as `base` does.
  static func isKept(_ phrase: String, from base: String, to draft: String) -> Bool {
    let before = matches(of: phrase, in: base), after = matches(of: phrase, in: draft)
    let whole = before.count(where: \.isWhole)
    return whole == 0
      ? after.count >= before.count : after.count(where: \.isWhole) >= whole
  }

  private struct Match {
    let range: Range<String.Index>
    /// Not a part of a longer word.
    let isWhole: Bool
  }

  private static func matches(of phrase: String, in text: String) -> [Match] {
    guard let first = phrase.first, let last = phrase.last else { return [] }
    var matches: [Match] = []
    var start = text.startIndex
    while start < text.endIndex,
          let range = text.range(of: phrase, options: .literal, range: start..<text.endIndex) {
      start = text.unicodeScalars.index(after: range.lowerBound)
      // Not inside a combined emoji or an accented letter.
      guard String.Index(range.lowerBound, within: text) != nil,
            String.Index(range.upperBound, within: text) != nil else { continue }
      let before = range.lowerBound > text.startIndex ? text[..<range.lowerBound].last : nil
      let after = text[range.upperBound...].first
      matches.append(Match(
        range: range, isWhole: !(isWord(first) && isWord(before)) && !(isWord(last) && isWord(after))
      ))
    }
    return matches
  }

  private static func isWord(_ character: Character?) -> Bool {
    character.map { $0.isLetter || $0.isNumber } ?? false
  }
}

import Foundation

/// A regular expression over a dictation or an answer. Capitals make no difference.
struct LocalCleanupPattern: @unchecked Sendable {
  /// One match: group 0 is all of it, a group that took no part is nil.
  struct Match {
    let groups: [String?]
    let range: Range<String.Index>

    var text: String { self[0] }
    subscript(_ index: Int) -> String { groups[index] ?? "" }
  }

  /// Immutable and documented as safe to share across threads.
  private let regex: NSRegularExpression?

  init(_ pattern: String) {
    regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines])
    assert(regex != nil, "Invalid pattern: \(pattern)")
  }

  func matches(_ text: String) -> Bool {
    regex?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
  }

  func all(in text: String) -> [Match] {
    let found = regex?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
    return found.compactMap { result in
      guard let range = Range(result.range, in: text) else { return nil }
      return Match(
        groups: (0..<result.numberOfRanges).map { index in
          Range(result.range(at: index), in: text).map { String(text[$0]) }
        },
        range: range)
    }
  }

  func replacing(in text: String, with replacement: (Match) -> String) -> String {
    var result = ""
    var end = text.startIndex
    for match in all(in: text) {
      result += text[end..<match.range.lowerBound] + replacement(match)
      end = match.range.upperBound
    }
    return result + text[end...]
  }
}

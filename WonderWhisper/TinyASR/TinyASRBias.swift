import Foundation

/// Words the recognizer should prefer when it hears something like them. They never leave the
/// recognizer, which runs on this Mac.
struct TinyASRBias: Equatable, Sendable {
  /// The user's Vocabulary: counts most, and neighbouring words of a term are also tried together.
  var vocabulary: [String] = []
  /// Terms of the window dictated into, when Screen Context is on.
  var screenTerms: [String] = []

  static let none = TinyASRBias()

  /// The library's `title`, its strongest source.
  var title: String? { Self.joined(vocabulary) }
  /// The library's `caption`.
  var caption: String? { Self.joined(screenTerms) }
  var isEmpty: Bool { title == nil && caption == nil }

  /// How much each piece of a matching word gains: upstream's own default.
  static let score: Float = 1.3

  /// The library also pairs neighbouring words. A lone dot between two terms keeps it from pairing
  /// the end of one with the start of the next.
  private static func joined(_ terms: [String]) -> String? {
    let terms = terms.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
      .filter { !$0.isEmpty }
    return terms.isEmpty ? nil : terms.joined(separator: " · ")
  }
}

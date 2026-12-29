import Foundation

/// Guesses the next words of a clean answer from the dictation it was made from.
///
/// Follows the answer through the dictation word by word. Punctuation and new words leave the
/// place unchanged, a dropped word moves it on, and two words in a row find it again anywhere.
struct LocalCleanupCopyGuide {
  struct Piece: Equatable {
    let token: Int
    /// Lower case, without spaces. Empty for a piece that is only punctuation or spaces.
    let word: String
    /// The same piece as the first word of a sentence, and as the first word of a line.
    var sentenceStart: Int?
    var lineStart: Int?
  }

  private enum Position { case line, sentence, middle }

  private static let reach = 24

  private let source: [Piece]
  private(set) var place = 0
  /// False after a word the dictation does not have here: guessing then costs more than it saves.
  private(set) var isFollowing = true
  /// Guesses in a row with nothing right. After two, the next word has to match first.
  private var misses = 0
  private var hasMatched = false
  private var lastWord = ""
  private var position = Position.line

  init(source: [Piece]) { self.source = source }

  /// Lower case letters and digits of a piece; empty when it has none.
  static func word(_ text: String) -> String {
    text.lowercased().filter { $0.isLetter || $0.isNumber }
  }

  mutating func follow(_ text: String) {
    let word = Self.word(text)
    if text.contains("\n") {
      position = .line
    } else if let last = text.last(where: { !$0.isWhitespace }), ".!?:".contains(last) {
      position = .sentence
    } else if !word.isEmpty {
      position = .middle
    }
    guard !word.isEmpty else { return }
    defer {
      lastWord = word
      hasMatched = isFollowing
    }
    if place < source.count, source[place].word == word {
      place += 1
      isFollowing = true
      return
    }
    isFollowing = true
    let pairs = source.indices.dropFirst().filter {
      source[$0].word == word && source[$0 - 1].word == lastWord
    }
    if let nearest = pairs.min(by: { abs($0 - place) < abs($1 - place) }) {
      place = nearest + 1
    } else if let next = source[min(place, source.count)..<min(place + Self.reach, source.count)]
      .firstIndex(where: { $0.word == word }) {
      place = next + 1
    } else {
      isFollowing = false
    }
  }

  mutating func noteGuess(right: Int) {
    misses = right == 0 ? misses + 1 : 0
    hasMatched = false
  }

  func guess(_ count: Int) -> [Int] {
    guard isFollowing, misses < 2 || hasMatched else { return [] }
    let pieces = source[min(place, source.count)..<min(place + count, source.count)]
    guard let first = pieces.first else { return [] }
    let opening = switch position {
    case .line: first.lineStart ?? first.token
    case .sentence: first.sentenceStart ?? first.token
    case .middle: first.token
    }
    return [opening] + pieces.dropFirst().map(\.token)
  }
}

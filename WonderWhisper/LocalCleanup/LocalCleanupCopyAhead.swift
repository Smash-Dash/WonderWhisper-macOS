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

  mutating func follow(token: Int, text: String) {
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

#if canImport(MLXLLM)
import MLX
import MLXLMCommon

/// A sliding window cache that can take back its newest entries. MLX's own one writes in a circle,
/// so a wrong guess would already have replaced an entry that is still needed.
final class LocalCleanupWindowCache: KVCache {
  private static let step = 256

  private let window: Int
  private var keys: MLXArray?
  private var values: MLXArray?
  private var held = 0
  private(set) var offset = 0

  var maxSize: Int? { window }
  var isTrimmable: Bool { true }

  init(window: Int) { self.window = window }

  func innerState() -> [MLXArray] { [keys, values].compactMap { $0 } }

  var state: [MLXArray] {
    get { [keys, values].compactMap { $0?[.ellipsis, ..<held, 0...] } }
    set { fatalError("A clean-up window cache is copied, never restored.") }
  }
  var metaState: [String] = [""]

  func update(keys newKeys: MLXArray, values newValues: MLXArray) -> (MLXArray, MLXArray) {
    let count = newKeys.dim(2)
    let end = held + count
    if end > (keys?.dim(2) ?? 0) {
      keys = Self.grown(keys, held: held, by: newKeys)
      values = Self.grown(values, held: held, by: newValues)
    }
    keys![.ellipsis, held..<end, 0...] = newKeys
    values![.ellipsis, held..<end, 0...] = newValues
    let start = max(0, held - (window - 1))
    held = end
    offset += count
    return (keys![.ellipsis, start..<end, 0...], values![.ellipsis, start..<end, 0...])
  }

  private static func grown(_ array: MLXArray?, held: Int, by new: MLXArray) -> MLXArray {
    let room = (new.dim(2) + step - 1) / step * step
    let empty = MLXArray.zeros([new.dim(0), new.dim(1), room, new.dim(3)], dtype: new.dtype)
    guard let array else { return empty }
    return concatenated([array[.ellipsis, ..<held, 0...], empty], axis: 2)
  }

  @discardableResult
  func trim(_ n: Int) -> Int {
    let count = min(held, n)
    held -= count
    offset -= count
    return count
  }

  func makeMask(
    n: Int, windowSize: Int?, returnArray: Bool
  ) -> MLXFast.ScaledDotProductAttentionMaskMode {
    guard n > 1 else { return .none }
    let before = min(held, window - 1)
    guard returnArray || before + n > window else { return .causal }
    return .array(createCausalMask(n: n, offset: before, windowSize: window))
  }

  /// Older entries than the window can never be read again, so the copy leaves them out.
  func copy() -> any KVCache {
    let new = LocalCleanupWindowCache(window: window)
    let kept = min(held, window)
    new.keys = keys?[.ellipsis, (held - kept)..<held, 0...]
    new.values = values?[.ellipsis, (held - kept)..<held, 0...]
    new.held = kept
    new.offset = offset
    return new
  }
}
#endif

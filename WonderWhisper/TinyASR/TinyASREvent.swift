import Foundation

/// A recognized word as TinyASR writes it, with its punctuation.
struct TinyASRWord: Decodable, Equatable, Sendable {
  let text: String
  /// Seconds from the start of the audio.
  let start: Double
  let end: Double
  /// Written without a space before it: line breaks, and languages that use none between words.
  let joinsPrevious: Bool

  init(_ text: String, start: Double = 0, end: Double = 0, joinsPrevious: Bool = false) {
    self.text = text
    self.start = start
    self.end = end
    self.joinsPrevious = joinsPrevious
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    text = try values.decode(String.self, forKey: .text)
    start = try values.decodeIfPresent(Double.self, forKey: .start) ?? 0
    end = try values.decodeIfPresent(Double.self, forKey: .end) ?? 0
    joinsPrevious = try values.decodeIfPresent(Bool.self, forKey: .join) ?? false
  }

  private enum CodingKeys: String, CodingKey { case text, start, end, join }

  /// Moved later by `seconds`: the words of a part, on the clock of the whole.
  func shifted(by seconds: Double) -> TinyASRWord {
    TinyASRWord(text, start: start + seconds, end: end + seconds, joinsPrevious: joinsPrevious)
  }

  var isLineBreak: Bool { text.allSatisfy(\.isNewline) }

  /// The words in the library's JSON answer for a file.
  static func parse(_ json: String) throws -> [TinyASRWord] {
    try TinyASRJSON.decode([TinyASRWord].self, from: json)
  }
}

private enum TinyASRJSON {
  static func decode<Value: Decodable>(_ type: Value.Type, from json: String) throws -> Value {
    do {
      return try JSONDecoder().decode(type, from: Data(json.utf8))
    } catch {
      // The decoding error quotes the text, so it goes no further.
      throw TinyASRError.badOutput
    }
  }
}

/// What a live session reports, in order.
enum TinyASREvent: Equatable, Sendable {
  /// Words that are not final yet; they take the place of the previous partial's.
  case partial([TinyASRWord])
  /// Final words, after the ones before.
  case commit([TinyASRWord])
  /// At the end: every committed word again, now in paragraphs.
  case replace([TinyASRWord])
  /// Whether a pause ends the sentence.
  case endOfUtterance(probability: Double)

  /// The events in the library's JSON answer. A kind this app doesn't know is left out.
  static func parse(_ json: String) throws -> [TinyASREvent] {
    try TinyASRJSON.decode([Payload].self, from: json).compactMap(\.event)
  }

  private struct Payload: Decodable {
    let type: String
    let words: [TinyASRWord]?
    let open: [TinyASRWord]?
    let tail: [TinyASRWord]?
    let p: Double?

    var event: TinyASREvent? {
      switch type {
      case "partial": return .partial((open ?? []) + (tail ?? []))
      case "commit": return .commit(words ?? [])
      case "replace": return .replace(words ?? [])
      case "eou": return .endOfUtterance(probability: p ?? 0)
      default: return nil
      }
    }
  }
}

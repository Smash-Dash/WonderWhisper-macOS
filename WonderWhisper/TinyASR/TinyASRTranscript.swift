import Foundation

/// The words of a live session, put together from its events.
struct TinyASRTranscript: Equatable, Sendable {
  private(set) var committed: [TinyASRWord] = []
  /// Shown, not final.
  private(set) var partial: [TinyASRWord] = []

  var words: [TinyASRWord] { committed + partial }

  mutating func apply(_ events: [TinyASREvent]) {
    for event in events {
      switch event {
      case .partial(let words): partial = words
      case .commit(let words): committed += words
      case .replace(let words): committed = words
      case .endOfUtterance: break
      }
    }
  }

  static func text(of words: [TinyASRWord]) -> String {
    words.reduce(into: "") { text, word in
      let isSpaced = !word.joinsPrevious && !text.isEmpty && !(text.last.map("。？！".contains) ?? false)
      text += isSpaced ? " " + word.text : word.text
    }
    .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The text of a finished dictation. The library ends speech it thinks was cut off with "...",
  /// a short "Yes" included; a dictation ends where the user stopped, so that mark is left out.
  static func finalText(of words: [TinyASRWord]) -> String {
    let text = text(of: words)
    return text.hasSuffix("...") ? String(text.dropLast(3)) : text
  }
}

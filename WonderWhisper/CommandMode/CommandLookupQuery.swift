import Foundation

/// The only place that decides which words leave the Mac for a web search: those in the brackets
/// of the gap they are for, and nothing else. The writer has read untrusted text, so its wording
/// goes out by itself only when the user has just said it. Anything else waits for a click, with
/// the words in sight.
enum CommandLookupQuery {
  static let characterLimit = 200

  /// What is in the brackets, without characters nobody would see there.
  static func words(of gap: String) -> String {
    let hidden: Set<Unicode.GeneralCategory> = [
      .control, .format, .privateUse, .unassigned, .surrogate
    ]
    // A tab is a control character too, and stands between two words.
    let visible = CommandGap.request(of: gap).unicodeScalars.filter {
      $0.properties.isWhitespace || !hidden.contains($0.properties.generalCategory)
    }
    return String(String.UnicodeScalarView(visible)).split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
  }

  /// Whether the search for `gap` may start without a click: one of `turns` asks for a fact and
  /// has every word of the gap that says something, and the gap is about nobody's own details.
  static func startsByItself(_ gap: String, asked turns: [String]) -> Bool {
    let words = words(of: gap)
    let plain = CommandSpokenCue.plain(words).split(separator: " ").map(String.init)
    let telling = plain.filter { !joining.contains($0) }
    guard !telling.isEmpty, words.count <= characterLimit, personal.isDisjoint(with: plain) else {
      return false
    }
    return turns.contains { turn in
      let cue = CommandSpokenCue(turn)
      return cue.asksForLookup && telling.allSatisfy(cue.names)
    }
  }

  /// Words that join others and say nothing by themselves. The writer adds them.
  private static let joining: Set<String> = [
    "a", "an", "and", "at", "for", "from", "in", "is", "of", "on", "or", "the", "to", "what", "with"
  ]

  private static let personal: Set<String> = ["my", "our", "his", "her", "their", "your"]
}

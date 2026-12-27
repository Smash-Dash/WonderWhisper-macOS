import Foundation

/// The only place that decides which words leave the Mac for a web search. It is given what the
/// user said and the writer's own wording, and nothing else: no draft, selection or context can
/// reach it. The writer has read untrusted text, so its wording is only ever a choice among words
/// the user spoke. Every word returned is one the user said in this session, as transcribed.
enum CommandLookupQuery {
  static let characterLimit = 200

  /// Words that join others and say nothing by themselves. The writer adds them; when the user
  /// did not say them they are left out rather than sent.
  private static let joining: Set<String> = [
    "a", "an", "and", "at", "for", "from", "in", "is", "of", "on", "or", "the", "to", "what", "with"
  ]

  /// - Parameters:
  ///   - wanted: what the writer says is missing.
  ///   - asking: the turns that ask for it.
  ///   - said: every turn of the session so far.
  static func words(wanted: String, asking: [String], said: [String]) -> String? {
    if let chosen = spokenForm(of: wanted, said: said) { return chosen }
    return asking.reversed().lazy.compactMap(request).first
  }

  /// The same when the user has asked for the search with a click, which needs no cue in what was
  /// said: without wording of the writer that can be used, the whole request is sent.
  static func confirmedWords(wanted: String, asking: [String], said: [String]) -> String? {
    if let chosen = spokenForm(of: wanted, said: said) { return chosen }
    guard let turn = asking.last else { return nil }
    let whole = tokens(turn).joined(separator: " ")
    guard whole.count > characterLimit else { return whole.isEmpty ? nil : whole }
    if let request = request(in: turn) { return request }
    // Its end: what is asked for mostly comes after what is dictated.
    let end = whole.suffix(characterLimit)
    let isCutInWord = whole.dropLast(characterLimit).last != " "
    let start = isCutInWord ? end.firstIndex(of: " ") : nil
    return String(end[(start ?? end.startIndex)...]).trimmingCharacters(in: .whitespaces)
  }

  /// `wanted` in the user's own words; nil when one of them was never said.
  private static func spokenForm(of wanted: String, said: [String]) -> String? {
    var spoken: [String: String] = [:]
    for word in said.flatMap(tokens) { spoken[plain(word)] = trimmed(word) }
    var chosen: [String] = []
    var saysSomething = false
    for word in tokens(wanted).map(plain) where !word.isEmpty {
      if let own = spoken[word] {
        chosen.append(own)
        saysSomething = saysSomething || !joining.contains(word)
      } else if !joining.contains(word) {
        return nil
      }
    }
    let query = chosen.joined(separator: " ")
    return saysSomething && query.count <= characterLimit ? query : nil
  }

  /// The sentence of `turn` that asks, cut to the words around the request when it is long.
  private static func request(in turn: String) -> String? {
    let sentence = turn
      .replacingOccurrences(of: sentenceEnd, with: "\n", options: .regularExpression)
      .split(whereSeparator: \.isNewline).map(String.init)
      .last { CommandSpokenCue($0).asksForLookup } ?? turn
    let words = tokens(sentence)
    // The request starts at the last word from which on it is still one.
    guard let cue = words.indices.last(where: {
      CommandSpokenCue(words[$0...].joined(separator: " ")).asksForLookup
    }) else { return nil }
    var first = cue, last = cue
    var count = words[cue].count
    while true {
      if last + 1 < words.count, count + words[last + 1].count < characterLimit {
        last += 1
        count += words[last].count + 1
      } else if first > 0, count + words[first - 1].count < characterLimit {
        first -= 1
        count += words[first].count + 1
      } else {
        break
      }
    }
    let query = words[first...last].joined(separator: " ")
    return query.count <= characterLimit ? query : nil
  }

  /// Not the point of "St. Paul's" or "7.30".
  private static let sentenceEnd =
    #"[?!]|(?<!\b(?:St|Dr|Mr|Mrs|Ms|Mt|Prof))\.(?=\s|$)"#

  private static func tokens(_ text: String) -> [String] {
    text.split(whereSeparator: \.isWhitespace).map(String.init)
  }

  private static func plain(_ word: String) -> String {
    CommandSpokenCue.plain(word).trimmingCharacters(in: .whitespaces)
  }

  /// Without the punctuation around it.
  private static func trimmed(_ word: String) -> String {
    word.trimmingCharacters(in: .alphanumerics.inverted)
  }
}

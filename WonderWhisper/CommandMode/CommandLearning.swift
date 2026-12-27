import Foundation

/// What the user changed in a session, for the learning request after a paste. The Memory page
/// promises what that request holds: changes the user asked for or typed. Never the rest of the
/// draft, what was first dictated, or anything read from the screen.
enum CommandLearning {
  struct Change: Equatable, Sendable {
    enum Kind: String, Sendable {
      case asked
      case typed
    }

    let kind: Kind
    let words: String
  }

  /// A pasted session, as it was at the paste.
  struct Source: Sendable {
    let session: CommandSession
    /// Everything that was read for the session, also what the user has taken out since.
    var read: [String] = []
    /// False for a session from an earlier day: nobody knows any more what was read for it.
    var knowsWhatWasRead = true
    /// The versions a learning request has had already, counted from the first.
    var learntVersions = 0
  }

  static let changeLimit = 20
  private static let askedLimit = 400
  /// More words than this are a passage, not a preference.
  private static let removedLimit = 12
  private static let addedLimit = 40

  /// The changes behind the pasted draft, in order. Drafts it was not made from do not count. Once
  /// something was pasted or dropped into it nobody can tell what is typed and what is not, also
  /// when it is typed into: from there on only requests are told.
  static func changes(in source: Source) -> [Change] {
    let session = source.session
    let withheld = Withheld(
      texts: withheldTexts(in: source), isComplete: source.knowsWhatWasRead
    )
    let line = session.line(of: session.currentVersion?.id).reversed()
    let pasted = line.first { $0.hasPastedText == true }?.id
    let changes = line.filter { $0.id >= source.learntVersions }
      .flatMap { version -> [Change] in
        if let words = asked(in: version, of: session) {
          return [Change(kind: .asked, words: String(words.prefix(askedLimit)))]
        }
        guard case .hand(let base) = version.origin, version.id < pasted ?? .max else { return [] }
        return edits(from: session.versions[base].text, to: version.text, withholding: withheld)
          .map { Change(kind: .typed, words: $0) }
      }
    return Array(changes.suffix(changeLimit))
  }

  /// The words of the turn behind `version`, when they were a request about a draft and nothing
  /// else. Words that were said together with others are read together, so they do not count.
  private static func asked(in version: CommandVersion, of session: CommandSession) -> String? {
    guard version.base != nil, version.reading == .instruction, let turn = version.turn,
          let spoken = session.exchanges.last(where: {
            $0.answer != nil && $0.spoken.last?.id == turn
          })?.spoken, spoken.count == 1 else { return nil }
    return spoken.first?.transcript
  }

  /// What no change may tell: the words the user dictated, selected or had on the screen, and what
  /// a search found.
  struct Withheld {
    /// Each is left out when a change took it away, and so is a word made of one of them.
    var words: Set<String> = []
    /// So many of them in a row were put in with a paste and not typed.
    var runs: Set<[String]> = []
    /// False when more was read than anybody knows now: then no removed word is told at all.
    let isComplete: Bool
    static let runLength = 4

    init(texts: [String], isComplete: Bool = true) {
      self.isComplete = isComplete
      for text in texts {
        let keys = CommandLearning.words(text).map(CommandLearning.key)
        words.formUnion(keys)
        words.formUnion(CommandLearning.parts(of: text))
        runs.formUnion(Self.runs(of: keys))
      }
    }

    func holds(_ word: String) -> Bool {
      words.contains(CommandLearning.key(word))
        || !words.isDisjoint(with: CommandLearning.parts(of: word))
    }

    func has(_ added: [String]) -> Bool {
      !runs.isDisjoint(with: Self.runs(of: added.map(CommandLearning.key)))
    }

    private static func runs(of keys: [String]) -> [[String]] {
      guard keys.count >= runLength else { return [] }
      return (0...(keys.count - runLength)).map { Array(keys[$0..<($0 + runLength)]) }
    }
  }

  private static func withheldTexts(in source: Source) -> [String] {
    let session = source.session
    let asked = Set(session.versions.filter { self.asked(in: $0, of: session) != nil }
      .compactMap(\.turn))
    let dictated = session.turns.filter { !asked.contains($0.id) }.map(\.transcript)
    let selected = session.versions.filter { $0.origin == .selection }.map(\.text)
    return dictated + selected + session.facts.map(\.fact.text) + source.read
  }

  // MARK: - What was typed

  /// One line for each place the user changed by hand.
  static func edits(
    from old: String, to new: String, withholding withheld: Withheld
  ) -> [String] {
    var old = words(old)[...], new = words(new)[...]
    while let word = old.first, word == new.first { old.removeFirst(); new.removeFirst() }
    while let word = old.last, word == new.last { old.removeLast(); new.removeLast() }
    return hunks(from: Array(old), to: Array(new)).compactMap { removed, added in
      line(removed: removed, added: added, withholding: withheld)
    }
  }

  private static func line(
    removed: [String], added: [String], withholding withheld: Withheld
  ) -> String? {
    // Only the punctuation of a word changed: the word itself is the rest of the draft.
    if removed.count == added.count, zip(removed, added).allSatisfy({ letters($0) == letters($1) }) {
      let marks = zip(removed, added).map { (onlyMarks($0), onlyMarks($1)) }.filter { $0 != $1 }
      guard !marks.isEmpty else { return nil }
      return "Changed \(quoted(marks.map(\.0))) to \(quoted(marks.map(\.1)))"
    }
    let isTyped = added.count <= addedLimit && !withheld.has(added)
    let addedText = isTyped ? quoted(added) : "\(added.count) words"
    guard !removed.isEmpty else { return "Added \(addedText)" }
    let told = removed.count > removedLimit
      ? nil : told(of: removed, replacedBy: added, withholding: withheld)
    let one = removed.allSatisfy(isFigure) ? "a number" : "a word"
    let removedText = told.map(quoted) ?? (removed.count == 1 ? one : "\(removed.count) words")
    return added.isEmpty ? "Removed \(removedText)" : "Changed \(removedText) to \(addedText)"
  }

  /// Nil when nothing of it may be told. A number or an address may be what the user dictated, in
  /// the writer's form: "4279" for "four two seven nine". So neither is told, unless the same
  /// number came back in another form, which is what teaches how to write it.
  private static func told(
    of removed: [String], replacedBy added: [String], withholding withheld: Withheld
  ) -> [String]? {
    guard withheld.isComplete else { return nil }
    let isOnlyRewritten = CommandLearningFigure.isSame(removed, added)
    let told = removed.map { word in
      let isPrivate = word.contains("@") || word.contains("://")
        || word.contains(where: \.isNumber) && !(isOnlyRewritten && isFigure(word))
      return isPrivate || withheld.holds(word) ? "…" : word
    }
    guard told.contains(where: { $0 != "…" }) else { return nil }
    return told.reduce(into: []) { if !($1 == "…" && $0.last == "…") { $0.append($1) } }
  }

  /// The places where the two differ, as what went and what came.
  private static func hunks(
    from old: [String], to new: [String]
  ) -> [(removed: [String], added: [String])] {
    // The comparison takes time and room with both lengths. A whole rewrite is one change.
    guard !old.isEmpty, !new.isEmpty, old.count * new.count <= 1_000_000 else {
      return old.isEmpty && new.isEmpty ? [] : [(old, new)]
    }
    var gone = Set<Int>(), came = Set<Int>()
    // A word that only got other punctuation is the same word, and is not told.
    func isSame(_ one: String, _ other: String) -> Bool {
      one == other || !letters(one).isEmpty && letters(one) == letters(other)
    }
    for change in new.difference(from: old, by: isSame) {
      switch change {
      case .remove(let offset, _, _): gone.insert(offset)
      case .insert(let offset, _, _): came.insert(offset)
      }
    }
    var hunks: [(removed: [String], added: [String])] = []
    var from = 0, to = 0
    while from < old.count || to < new.count {
      var removed: [String] = [], added: [String] = []
      while gone.contains(from) { removed.append(old[from]); from += 1 }
      while came.contains(to) { added.append(new[to]); to += 1 }
      if removed.isEmpty, added.isEmpty {
        if old[from] != new[to] { hunks.append(([old[from]], [new[to]])) }
        from += 1
        to += 1
      } else {
        hunks.append((removed, added))
      }
    }
    return hunks
  }

  private static func words(_ text: String) -> [String] {
    text.split(whereSeparator: \.isWhitespace).map(String.init)
  }

  private static func letters(_ word: String) -> String {
    word.filter { $0.isLetter || $0.isNumber }
  }

  /// A word for comparing: without case and punctuation, or the word when it has nothing else.
  private static func key(_ word: String) -> String {
    let letters = letters(word).lowercased()
    return letters.isEmpty ? word : letters
  }

  /// The words inside a text or a word: "smith" and "jones" for "Smith-Jones". The end of "can't"
  /// is no word.
  private static func parts(of text: String) -> [String] {
    text.lowercased().replacing(#/['’](?:t|s|d|m|re|ve|ll)\b/#, with: " ")
      .split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }

  /// A number, a date or a time: no letters but those that belong to one.
  private static func isFigure(_ word: String) -> Bool {
    word.contains(where: \.isNumber)
      && ["", "am", "pm", "h", "st", "nd", "rd", "th"]
        .contains(word.lowercased().filter(\.isLetter))
  }

  /// "word." for "message.": what changed, without the word it changed on.
  private static func onlyMarks(_ word: String) -> String {
    let marks = word.split(omittingEmptySubsequences: false) { $0.isLetter || $0.isNumber }
    guard marks.count > 1, let first = marks.first, let last = marks.last else { return word }
    return first + "word" + last
  }

  private static func quoted(_ words: [String]) -> String {
    CommandMemoryCopy.quoted(words.joined(separator: " "))
  }
}

import Foundation

/// Puts right what the model inside the app gets wrong in the form of an answer, never its words:
/// lines it wrote again beside the ones it changed, list numbers, a stray end tag and what it
/// copied around a request to remember. `CommandAnswerResolver` still decides what is done.
struct CommandLocalAnswer {
  /// The draft the turn was about, or nil.
  let draft: String?
  let spoken: String
  /// Words that stay, unless this turn lets go of them.
  let locks: [String]
  let allowsChange: Bool

  func repaired(_ raw: String) -> String {
    var answer = raw
    for tag in ["DRAFT", "EDIT"] where !answer.contains("<\(tag)") {
      answer = answer.replacingOccurrences(of: "</\(tag)>", with: "")
    }
    answer = withOwnWords(rememberIn: withSearchableGaps(answer))
    answer = withEditsThatFit(answer)
    let cue = CommandSpokenCue(turns: [spoken])
    if allowsChange, !answer.contains("<UNLOCK>") {
      answer += locks.filter(cue.names).map { "\n<UNLOCK>\(CommandPrompt.tags.escaping($0))</UNLOCK>" }
        .joined()
    }
    guard !answer.contains("<READING>") else { return answer }
    // A mixed turn: words to protect or remember count only when the answer marks them.
    let isText = draft == nil && !answer.contains("<REMEMBER>") && !answer.contains("<LOCK")
    return "<READING>\(isText ? "content" : "mixed")</READING>\n" + answer
  }

  /// A gap for a fact that the user asked for, written without "look up:".
  private func withSearchableGaps(_ answer: String) -> String {
    guard !answer.contains(CommandAnswerParser.gapStart),
          CommandSpokenCue(turns: [spoken]).asksForLookup else { return answer }
    let isWritten = #/[(]?\blook up: ([^\[\]\n.)(<]{6,})[)]?/#.ignoresCase()
    if answer.contains(isWritten) {
      return answer.replacing(isWritten) { "\(CommandAnswerParser.gapStart) \($0.output.1)]" }
    }
    return answer.replacing(#/\[([^\[\]\n]{6,})\]/#) { match in
      let words = String(match.output.1)
      let isOwn = words.range(
        of: #"(?i)\b(?:my|our|your|b\d+)\b"#, options: .regularExpression) != nil
      return isOwn || draft?.contains(match.output.0) == true
        ? String(match.output.0) : "\(CommandAnswerParser.gapStart) \(words)]"
    }
  }

  /// What is to be remembered, in the user's own words: from "always", "never" and the like on,
  /// and as it was said when the model changed it.
  private func withOwnWords(rememberIn answer: String) -> String {
    let mark = #/<REMEMBER>([^<]*?)\b(always|never|remember|from now on)\b([^<]*)/#.ignoresCase()
    return answer.replacing(mark) { match in
      let cue = String(match.output.2)
      let before = String(match.output.1).trimmingCharacters(in: .whitespacesAndNewlines)
      let isCondition = before.range(
        of: #"^(?:in|on|for|with|when|whenever|if)\b"#, options: [.regularExpression, .caseInsensitive]
      ) != nil
      var words = cue + match.output.3
      if !CommandSpokenCue.plain(spoken).contains(CommandSpokenCue.plain(words)),
         let said = spoken.range(of: cue, options: [.caseInsensitive, .backwards]) {
        words = String(spoken[said.lowerBound...])
      }
      return "<REMEMBER>" + (isCondition ? before + " " : "") + words
    }
  }

  // MARK: - Edits

  /// Edits that name a missing block or one outside their scope stay as they are, for the resolver
  /// to refuse.
  private func withEditsThatFit(_ answer: String) -> String {
    let parts = CommandAnswerParser.parts(of: answer)
    guard let draft, let scope = parts.scope, !parts.edits.isEmpty, !parts.isMalformed,
          !parts.isLastEditOpen, !parts.hasUnreadableScope, !parts.hasUnreadableLock else { return answer }
    let blocks = CommandDraftBlocks(draft)
    guard (try? blocks.applying(parts.edits, within: scope)) != nil else { return answer }
    let edits = parts.edits.map { edit in
      let labelled: ClosedRange<Int>
      switch edit.place {
      case .replacing(let range): labelled = range
      case .after(let block): labelled = block...(block + 1)
      }
      let text = blocks.withoutLabels(edit.text, startingIn: labelled)
      return Self.takingIn(CommandEdit(place: edit.place, text: text), blocks: blocks.blocks.map(\.text))
    }
    guard let changed = try? blocks.applying(edits, within: .all).text else { return answer }
    let text = Self.renumbered(changed, asIn: blocks)
    guard let fitting = try? blocks.edits(toward: CommandDraftBlocks(text), within: .all),
          !fitting.isEmpty, fitting.allSatisfy({ Self.keeps(blocks, outside: scope, after: $0) })
    else { return answer }
    let places = fitting.map { edit in
      switch edit.place {
      case .replacing(let range): (CommandScope.text(range), "block=\"\(CommandScope.text(range))\"")
      case .after(let block): (CommandScope.label(block) + "+", "after=\"\(CommandScope.label(block))\"")
      }
    }
    let body = zip(fitting, places).map {
      "<EDIT \($1.1)>\(CommandPrompt.tags.escaping($0.text))</EDIT>"
    }
    let rest = answer.matches(of: #/<(LOCK|UNLOCK|REMEMBER)\b[^>]*>[^<]*</\1>/#).map { String($0.output.0) }
    let number = parts.draftNumber.map { " draft=\"\($0)\"" } ?? ""
    return (["<SCOPE\(number)>\(places.map(\.0).joined(separator: ", "))</SCOPE>"] + body + rest)
      .joined(separator: "\n")
  }

  /// Whether all that `edit` changes outside `scope` is the number of a list item.
  private static func keeps(
    _ blocks: CommandDraftBlocks, outside scope: CommandScope, after edit: CommandEdit
  ) -> Bool {
    guard case .replacing(let range) = edit.place else { return true }
    let lines = CommandDraftBlocks(edit.text).blocks.map { unnumbered($0.text) }
    return range.allSatisfy {
      scope.allows(block: $0) || lines.contains(unnumbered(blocks.blocks[$0 - 1].text))
    }
  }

  /// An edit that also repeats the lines next to its own takes those lines in, so that they are
  /// not there twice.
  private static func takingIn(_ edit: CommandEdit, blocks: [String]) -> CommandEdit {
    let lines = CommandDraftBlocks(edit.text).blocks.map { bare($0.text) }
    guard lines.count > 1 else { return edit }
    var first: Int, last: Int
    switch edit.place {
    case .replacing(let range): (first, last) = (range.lowerBound, range.upperBound)
    case .after(let block): (first, last) = (block + 1, block)
    }
    var line = 0
    while last < blocks.count,
          let next = lines[line...].firstIndex(of: bare(blocks[last])) {
      last += 1
      line = next + 1
      if line == lines.count { break }
    }
    if case .after = edit.place, first > 1, lines[0] == bare(blocks[first - 2]) { first -= 1 }
    guard first <= last else { return edit }
    return CommandEdit(place: .replacing(first...last), text: edit.text)
  }

  private static func unnumbered(_ line: String) -> String {
    line.trimmingCharacters(in: .whitespaces).replacing(#/^\d{1,3}[.)]\s+/#, with: "")
  }

  /// A line as it is found again.
  private static func bare(_ line: String) -> String { unnumbered(line).lowercased() }

  // MARK: - List numbers

  private struct Item {
    let indent: Substring
    let number: Int
    let rest: Substring

    init?(_ line: String) {
      guard let match = line.wholeMatch(of: #/(\s*)(\d{1,3})([.)]\s.*)/#),
            let number = Int(match.output.2) else { return nil }
      (indent, self.number, rest) = (match.output.1, number, match.output.3)
    }
  }

  /// The numbers of each list in `text` in a row again, when they were in the draft before.
  private static func renumbered(_ text: String, asIn before: CommandDraftBlocks) -> String {
    let old = before.blocks.map { Item($0.text) }
    guard old.contains(where: { $0 != nil }), counts(old) else { return text }
    var next: [Substring: Int] = [:]
    return CommandDraftBlocks(text).mappingBlocks { line in
      guard let item = Item(line) else {
        let indent = line.prefix { $0.isWhitespace }
        next = next.filter { $0.key.count < indent.count }
        return line
      }
      next = next.filter { $0.key.count <= item.indent.count }
      let number = next[item.indent] ?? 1
      next[item.indent] = number + 1
      return "\(item.indent)\(number)\(item.rest)"
    }
  }

  /// Whether every list counts 1, 2, 3.
  private static func counts(_ items: [Item?]) -> Bool {
    var last: [Substring: Int] = [:]
    for item in items {
      guard let item else {
        last = [:]
        continue
      }
      guard item.number == (last[item.indent] ?? 0) + 1 else { return false }
      last[item.indent] = item.number
    }
    return true
  }
}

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
    // "<SCOPE all</SCOPE>"
    answer = answer.replacing(#/<SCOPE ?(all|none|b\d[b\d, +-]*)</SCOPE>/#) { "<SCOPE>\($0.output.1)</SCOPE>" }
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

  /// Edits whose form is certain to be wrong, put right: a line next to the edit that was written
  /// again, and the numbers of a list that got longer or shorter. In any doubt, and for edits the
  /// resolver would refuse, the answer stays the model's own.
  private func withEditsThatFit(_ answer: String) -> String {
    let parts = CommandAnswerParser.parts(of: answer)
    guard let draft, let scope = parts.scope, !parts.edits.isEmpty, !parts.isMalformed,
          !parts.isLastEditOpen, !parts.hasUnreadableScope, !parts.hasUnreadableLock else { return answer }
    let blocks = CommandDraftBlocks(draft)
    guard (try? blocks.applying(parts.edits, within: scope)) != nil else { return answer }
    let lists = CommandDraftLists(blocks.blocks.map(\.text))
    let cue = CommandSpokenCue(turns: [spoken])
    let written = parts.edits.map { edit in
      let labelled: ClosedRange<Int>
      switch edit.place {
      case .replacing(let range): labelled = range
      case .after(let block): labelled = block...(block + 1)
      }
      return CommandEdit(
        place: edit.place, text: blocks.withoutLabels(edit.text, startingIn: labelled))
    }
    // Whether a repeat is asked for can only be told in English.
    let once = LocalCleanupLanguage.detected(in: spoken) == nil && !cue.asksForRepeat
      ? written.map { withoutNeighbours($0, blocks: blocks, lists: lists, cue: cue) } : written
    let (edits, others) = numbered(once, blocks: blocks, lists: lists, cue: cue)
    guard edits != written || !others.isEmpty else { return answer }

    var allowed = scope
    if case .blocks(let ranges, let after) = scope {
      allowed = .blocks(ranges + others.keys.sorted().map { $0...$0 }, after: after)
    }
    let body = (edits + others.sorted { $0.key < $1.key }.map {
      CommandEdit(place: .replacing($0.key...$0.key), text: $0.value)
    }).map { edit in
      let place = switch edit.place {
      case .replacing(let range): "block=\"\(CommandScope.text(range))\""
      case .after(let block): "after=\"\(CommandScope.label(block))\""
      }
      return "<EDIT \(place)>\(CommandPrompt.tags.escaping(edit.text))</EDIT>"
    }
    func own(_ tags: Regex<(Substring, Substring)>) -> [String] {
      answer.matches(of: tags).map { String($0.output.0) }
    }
    let number = parts.draftNumber.map { " draft=\"\($0)\"" } ?? ""
    return (own(#/<(READING)>[^<]*</READING>/#)
      + ["<SCOPE\(number)>\(allowed.text)</SCOPE>"] + body
      + own(#/<(LOCK|UNLOCK|REMEMBER)\b[^>]*>[^<]*</\1>/#)).joined(separator: "\n")
  }

  /// `edit` without the lines at its ends that are those next to it in the draft. They stay there,
  /// so no line is lost. Not when the user said them: then they may be wanted twice.
  private func withoutNeighbours(
    _ edit: CommandEdit, blocks: CommandDraftBlocks, lists: CommandDraftLists, cue: CommandSpokenCue
  ) -> CommandEdit {
    let old = blocks.blocks.map(\.text), new = CommandDraftBlocks(edit.text)
    let lines = new.blocks.map(\.text)
    let before: Int, after: Int
    switch edit.place {
    case .replacing(let range): (before, after) = (range.lowerBound - 1, range.upperBound)
    case .after(let block): (before, after) = (block, block)
    }
    let list = lists.list(at: edit.place)
    func isAgain(_ line: Int, _ block: Int) -> Bool {
      guard CommandSpokenCue.plain(old[block]) != " ",
            !cue.names(CommandDraftLists.unnumbered(old[block])) else { return false }
      if lines[line] == old[block] { return true }
      // The same item with the number it is about to get.
      return list != nil && list == lists.member(of: block) && lists.countsUp(list)
        && CommandDraftLists.isSameItem(lines[line], old[block])
    }
    var kept = lines.indices
    let most = min(lines.count - 1, old.count - after)
    if most > 0, let count = (1...most).last(where: { count in
      (0..<count).allSatisfy { isAgain(lines.count - count + $0, after + $0) }
    }) { kept = kept.dropLast(count) }
    let left = min(kept.count - 1, before)
    if left > 0, let count = (1...left).last(where: { count in
      (0..<count).allSatisfy { isAgain($0, before - count + $0) }
    }) { kept = kept.dropFirst(count) }
    guard kept.count < lines.count,
          let text = new.text(of: (kept.lowerBound + 1)...kept.upperBound) else { return edit }
    return CommandEdit(place: edit.place, text: text)
  }

  /// The edits with the numbers of the lists they add to or take from in a row again, and the
  /// items of those lists that get another number without an edit of their own, by block.
  private func numbered(
    _ edits: [CommandEdit], blocks: CommandDraftBlocks, lists: CommandDraftLists,
    cue: CommandSpokenCue
  ) -> (edits: [CommandEdit], others: [Int: String]) {
    struct Line {
      let text: String
      /// The block it is, or the edit it is from and its place there.
      let block: Int?
      var edit: (index: Int, line: Int) = (0, 0)
    }
    var starts: [Int: Int] = [:], added: [Int: [Int]] = [:], taken: Set<Int> = []
    for (index, edit) in edits.enumerated() {
      switch edit.place {
      case .replacing(let range):
        starts[range.lowerBound] = index
        taken.formUnion(range)
      case .after(let block): added[block, default: []].append(index)
      }
    }
    var texts = edits.map { CommandDraftBlocks($0.text).blocks.map(\.text) }
    var lines: [Line] = []
    func add(_ edit: Int) {
      lines += texts[edit].enumerated().map { Line(text: $1, block: nil, edit: (edit, $0)) }
    }
    for number in 0...blocks.blocks.count {
      if let edit = starts[number] { add(edit) }
      if number > 0, !taken.contains(number) {
        lines.append(Line(text: blocks.blocks[number - 1].text, block: number))
      }
      added[number]?.forEach(add)
    }

    let now = CommandDraftLists(lines.map(\.text))
    var others: [Int: String] = [:]
    for list in 0..<now.count {
      let items = lines.indices.filter { now.member(of: $0) == list }
      let own = items.compactMap { lines[$0].block }
      let new = items.filter { lines[$0].block == nil }
      let before = Set(own.compactMap { lists.member(of: $0 - 1) })
      guard before.count == 1, let old = before.first, lists.countsUp(old),
            // Not a list that has come apart, one nothing was done to, or lines from elsewhere.
            own.count == lists.blocks(of: old).filter({ !taken.contains($0) }).count,
            !new.isEmpty || own.count < lists.blocks(of: old).count,
            new.allSatisfy({ lists.list(at: edits[lines[$0].edit.index].place) == old }),
            // A number that was said with its line stays.
            !new.contains(where: { cue.names(lines[$0].text) }) else { continue }
      let numbers = items.enumerated().map { place, line in
        (line, CommandDraftLists.numbering(lines[line].text, place + 1))
      }.filter { $1 != lines[$0].text }
      let changed = numbers.compactMap { line, text in lines[line].block.map { ($0, text) } }
      guard changed.isEmpty || !cue.protectsTheRest,
            !changed.contains(where: { block, text in
              locks.contains { blocks.blocks[block - 1].text.contains($0) && !text.contains($0) }
            }) else { continue }
      for (line, text) in numbers where lines[line].block == nil {
        texts[lines[line].edit.index][lines[line].edit.line] = text
      }
      others.merge(changed) { $1 }
    }
    let result = edits.enumerated().map { index, edit in
      var rest = texts[index][...]
      let text = CommandDraftBlocks(edit.text).mappingBlocks { _ in rest.removeFirst() }
      return CommandEdit(place: edit.place, text: text)
    }
    return (result, others)
  }
}

/// The numbered lists in the lines of a draft. A list goes on over lines that are indented further
/// than its items, and ends at any other line.
struct CommandDraftLists {
  private var lists: [Int?] = []
  private var numbers: [[Int]] = []

  init(_ lines: [String]) {
    var open: [(indent: Int, list: Int)] = []
    for line in lines {
      let indent = line.prefix(while: \.isWhitespace).count
      guard let number = Self.item(line)?.number else {
        open.removeAll { $0.indent >= indent }
        lists.append(nil)
        continue
      }
      open.removeAll { $0.indent > indent }
      if open.last?.indent != indent {
        open.append((indent, numbers.count))
        numbers.append([])
      }
      let list = open[open.count - 1].list
      numbers[list].append(number)
      lists.append(list)
    }
  }

  var count: Int { numbers.count }
  /// The list that the line at `index` is an item of.
  func member(of index: Int) -> Int? { lists.indices.contains(index) ? lists[index] : nil }
  /// Its lines, counted from 1 like blocks.
  func blocks(of list: Int) -> [Int] { lists.indices.filter { lists[$0] == list }.map { $0 + 1 } }
  /// Whether it is numbered 1, 2, 3.
  func countsUp(_ list: Int?) -> Bool {
    list.map { numbers[$0] == Array(1...numbers[$0].count) } == true
  }

  /// The list an edit there adds to, changes or takes from.
  func list(at place: CommandEdit.Place) -> Int? {
    switch place {
    case .replacing(let range): return range.lazy.compactMap { member(of: $0 - 1) }.first
    case .after(let block): return member(of: block - 1) ?? member(of: block)
    }
  }

  static func unnumbered(_ line: String) -> String {
    item(line).map { String($0.rest.dropFirst()) } ?? line
  }

  /// Whether two items differ in their number only.
  static func isSameItem(_ one: String, _ other: String) -> Bool {
    guard let one = item(one), let other = item(other) else { return false }
    return one.indent == other.indent && one.rest == other.rest
  }

  static func numbering(_ line: String, _ number: Int) -> String {
    item(line).map { "\($0.indent)\(number)\($0.rest)" } ?? line
  }

  private static func item(_ line: String) -> (indent: Substring, number: Int, rest: Substring)? {
    guard let match = line.wholeMatch(of: #/(\s*)(\d{1,3})([.)]\s.*)/#),
          let number = Int(match.output.2) else { return nil }
    return (match.output.1, number, match.output.3)
  }
}

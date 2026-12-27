import Foundation

/// Finds a line that edits took out, or wrote twice, although nobody asked for it. A model that
/// counts list items instead of blocks puts the second item in the place of the first: every rule
/// is kept, and one step of the user's list is gone.
///
/// Asking again costs the user a second request, so only what is certain counts: a line with
/// nothing at all in its place, and more lines than were replaced with a neighbour among them.
struct CommandLostLine: Sendable {
  /// Whether the user asked for fewer or other lines, or in a language nobody can read here, so
  /// that nothing is looked for. Every ordinary "remove the last point" stays a single request.
  private let isExpected: Bool
  private let base: String

  init(_ exchange: CommandExchange) {
    let cue = CommandSpokenCue(turns: exchange.spoken.map(\.transcript))
    isExpected = cue.asksForOtherLines || !cue.isEnglish
    base = exchange.start ?? ""
  }

  /// Throws when the edits of `answer` leave nothing in the place of a line, or write the line
  /// next to them once more. A line that moved, was reworded or was joined to another is there.
  func check(_ answer: CommandAnswer) throws {
    guard !isExpected, case .edits(let edits, _) = answer.form else { return }
    let old = Self.lines(of: base)
    let lost = Self.lost(from: old, to: Self.lines(of: answer.draft))
    guard !lost.isEmpty || edits.contains(where: { Self.repeats(old, in: $0) }) else { return }
    let labels = lost.map { CommandScope.label($0 + 1) }.joined(separator: ", ")
    let what = lost.isEmpty ? "has the same line twice" : "leaves nothing in place of \(labels)"
    throw CommandAnswerSlip(name: "lostLine", correction: """
      That answer \(what), and the turn may not ask for that. Check the labels: in \
      "[b4] 3. Test the brakes" the block is b4, not b3. Answer the turn again in the same form. \
      If the turn does ask for it, give the same answer again.
      """, isScopeInDoubt: true)
  }

  /// The lines of `old` that are gone with nothing in their place. New text that shares a word
  /// with one, wherever it is, can be that line, moved and reworded.
  private static func lost(from old: [String], to new: [String]) -> [Int] {
    var removed: Set<Int> = [], inserted: Set<Int> = []
    for change in new.difference(from: old) {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }
    let fresh = inserted.reduce(into: Set<String>()) { $0.formUnion(stems(of: new[$1])) }
    var lost: [Int] = []
    var from = 0, to = 0
    while from < old.count || to < new.count {
      let start = from, newStart = to
      while from < old.count, removed.contains(from) { from += 1 }
      while to < new.count, inserted.contains(to) { to += 1 }
      if from == start, to == newStart {
        from += 1
        to += 1
      } else if to == newStart {
        lost += (start..<from).filter { index in
          let words = stems(of: old[index])
          return !words.isEmpty && words.isDisjoint(with: fresh)
            && !new.contains { $0.contains(old[index]) }
        }
      }
    }
    return lost
  }

  /// The beginnings of the longer words, so that "test" and "testing" are the same. None for a
  /// line in which nothing can be recognised that way.
  private static func stems(of line: String) -> Set<String> {
    Set(line.split { !$0.isLetter }.filter { $0.count > 3 && $0.allSatisfy(\.isASCII) }
      .map { String($0.prefix(4)) })
  }

  /// Whether `edit` puts more lines than it replaces, and the same one twice in a row, counting
  /// the lines around it.
  private static func repeats(_ old: [String], in edit: CommandEdit) -> Bool {
    let replaced: Range<Int>
    switch edit.place {
    case .replacing(let range): replaced = range.lowerBound - 1..<range.upperBound
    case .after(let block): replaced = block..<block
    }
    let written = lines(of: edit.text)
    guard written.count > max(1, replaced.count), replaced.upperBound <= old.count else {
      return false
    }
    let before = old[..<replaced.lowerBound].suffix(1)
    let after = old[replaced.upperBound...].prefix(1)
    let was = before + old[replaced] + after, now = before + written + after
    return zip(now, now.dropFirst()).contains { line, next in
      line == next && now.count { $0 == line } > was.count { $0 == line }
    }
  }

  /// The lines with text, without what a change of place alters: the number or bullet of a list
  /// item and the indentation. One without any other text is left as it is.
  private static func lines(of text: String) -> [String] {
    CommandDraftBlocks(text).blocks.map { block in
      let line = block.text.trimmingCharacters(in: .whitespaces).lowercased()
      let item = line.replacing(#/^(?:[-*+•◦‣▪]|[0-9]{1,3}[.)]|[a-z][.)])\s+/#, with: "")
      return item.isEmpty ? line : item
    }
  }
}

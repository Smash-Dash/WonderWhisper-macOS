import Foundation

/// Finds a line that edits took out, or wrote twice, although nobody asked for it. A model that
/// counts list items instead of blocks puts the second item in the place of the first: every rule
/// is kept, and one step of the user's list is gone.
struct CommandLostLine: Sendable {
  /// Whether the user asked for fewer or other lines, so that nothing has to be looked for. It
  /// must hold for every ordinary "remove the last point", which stays a single request.
  private let isExpected: Bool
  private let base: String

  init(_ exchange: CommandExchange) {
    let turns = exchange.spoken.map(\.transcript)
    // "Never start with a greeting" is for this draft too, and takes its greeting out.
    let forLater = CommandMemoryRequest(turns: turns, reading: .instruction, marked: [])
    isExpected = CommandSpokenCue(turns: turns).asksForOtherLines
      || forLater?.instructions.contains {
        CommandSpokenCue.plain($0.words).contains(#/ (?:never|no|without) /#)
      } == true
    base = exchange.start ?? ""
  }

  /// Throws when the edits of `answer` leave nothing in the place of a line, or repeat the line
  /// next to one. Lines that moved, or that were joined to another, are still there.
  func check(_ answer: CommandAnswer) throws {
    guard !isExpected, case .edits = answer.form else { return }
    let old = Self.lines(of: base), new = Self.lines(of: answer.draft)
    let lost = Self.lost(from: old, to: new)
    guard !lost.isEmpty || Self.repeats(new, since: old) else { return }
    let labels = lost.map { CommandScope.label($0 + 1) }.joined(separator: ", ")
    let what = lost.isEmpty ? "has the same line twice" : "leaves nothing in place of \(labels)"
    throw CommandAnswerSlip(name: "lostLine", correction: """
      That answer \(what), and the turn may not ask for that. Check the labels: in \
      "[b4] 3. Test the brakes" the block is b4, not b3. Answer the turn again in the same form. \
      If the turn does ask for it, give the same answer again.
      """, isScopeInDoubt: true)
  }

  /// The lines of `old` that are gone, wherever more of them went than new ones came.
  private static func lost(from old: [String], to new: [String]) -> [Int] {
    var removed: Set<Int> = [], inserted: Set<Int> = []
    for change in new.difference(from: old) {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }
    var lost: [Int] = []
    var from = 0, to = 0
    while from < old.count || to < new.count {
      let start = from, newStart = to
      while from < old.count, removed.contains(from) { from += 1 }
      while to < new.count, inserted.contains(to) { to += 1 }
      if from == start, to == newStart {
        from += 1
        to += 1
        continue
      }
      let gone = (start..<from).filter { index in !new.contains { $0.contains(old[index]) } }
      let fresh = (newStart..<to).filter { !old.contains(new[$0]) }
      if gone.count > fresh.count { lost += gone }
    }
    return lost
  }

  private static func repeats(_ new: [String], since old: [String]) -> Bool {
    zip(new, new.dropFirst()).contains { line, next in
      line == next && new.count { $0 == line } > old.count { $0 == line }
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

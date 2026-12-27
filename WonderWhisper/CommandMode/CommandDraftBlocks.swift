import Foundation

/// A draft as labelled blocks. A block is one line with text in it: a paragraph, a list item, a
/// line of a signature. The line ends and empty lines between them belong to the app, so the
/// blocks always join to the same bytes again and an edit only ever replaces what it names.
struct CommandDraftBlocks: Equatable, Sendable {
  struct Block: Equatable, Sendable {
    /// The whole line, with its indentation and any spaces at its end.
    var text: String
    /// Everything up to the next block: line ends and empty lines.
    var gap: String
  }

  private(set) var lead = ""
  private(set) var blocks: [Block] = []

  init(_ draft: String) {
    var line = ""
    func endLine(_ lineEnd: String) {
      if line.contains(where: { !$0.isWhitespace }) {
        blocks.append(Block(text: line, gap: lineEnd))
      } else if blocks.isEmpty {
        lead += line + lineEnd
      } else {
        blocks[blocks.count - 1].gap += line + lineEnd
      }
      line = ""
    }
    for character in draft {
      if character.isNewline {
        endLine(String(character))
      } else {
        line.append(character)
      }
    }
    endLine("")
  }

  var text: String { blocks.reduce(into: lead) { $0 += $1.text + $1.gap } }

  /// The text with every block changed by `change`.
  func mappingBlocks(_ change: (String) -> String) -> String {
    blocks.reduce(into: lead) { $0 += change($1.text) + $1.gap }
  }

  // MARK: - Labels

  /// The draft as the writer sees it, each block behind its label: "[b4] 3. Test the brakes".
  var labelled: String {
    var lines = ""
    for (index, block) in blocks.enumerated() {
      lines += "[\(CommandScope.label(index + 1))] \(block.text)"
      if index < blocks.count - 1 {
        lines += String(repeating: "\n", count: max(1, Self.lineBreaks(in: block.gap)))
      }
    }
    return lines
  }

  /// `text` without the block labels a writer copied along. They count as copied only when the
  /// draft was sent with labels and has no such lines itself, every line of `text` has one, they
  /// go up, and they fit: from a block in `range` for an edit; for a whole text from 1, or with a
  /// line that is still the block of its number. Otherwise they are text like any other.
  func withoutLabels(_ text: String, startingIn range: ClosedRange<Int>? = nil) -> String {
    func split(_ line: String) -> (number: Int, text: String)? {
      guard let prefix = line.range(of: #"^\[b[0-9]+\] ?"#, options: .regularExpression),
            let number = CommandScope.block(line[prefix].trimmingCharacters(in: .whitespaces)) else {
        return nil
      }
      return (number, String(line[prefix.upperBound...]))
    }
    var copy = CommandDraftBlocks(text)
    let lines = copy.blocks.compactMap { split($0.text) }
    guard let first = lines.first?.number, lines.count == copy.blocks.count,
          zip(lines, lines.dropFirst()).allSatisfy({ $0.number < $1.number }),
          !blocks.isEmpty, !blocks.contains(where: { split($0.text) != nil }) else { return text }
    let isCopied = range?.contains(first) ?? (first == 1 || lines.contains {
      (1...blocks.count).contains($0.number) && blocks[$0.number - 1].text == $0.text
    })
    guard isCopied else { return text }
    for (index, line) in lines.enumerated() { copy.blocks[index].text = line.text }
    return copy.text
  }

  // MARK: - Applying edits

  struct Applied: Equatable, Sendable {
    let text: String
    /// The line the last edit ends on, counted by "\n"; nil when it only removed something.
    let line: Int?
  }

  /// The draft with every edit made, or none: one that names a missing block, a block outside
  /// `scope` or a block another edit has taken rejects them all.
  func applying(_ edits: [CommandEdit], within scope: CommandScope) throws -> Applied {
    var replacements: [Int: Int] = [:]
    var additions: [Int: [Int]] = [:]
    var taken: Set<Int> = []
    for (index, edit) in edits.enumerated() {
      switch edit.place {
      case .replacing(let range):
        guard range.lowerBound >= 1, range.upperBound <= blocks.count else {
          throw CommandEditError.missingBlock
        }
        guard range.allSatisfy(scope.allows(block:)) else { throw CommandEditError.outsideScope }
        guard taken.isDisjoint(with: range) else { throw CommandEditError.overlap }
        taken.formUnion(range)
        replacements[range.lowerBound] = index
      case .after(let block):
        guard block >= 0, block <= blocks.count else { throw CommandEditError.missingBlock }
        guard scope.allows(after: block) else { throw CommandEditError.outsideScope }
        guard !edit.text.isEmpty else { throw CommandEditError.malformed }
        additions[block, default: []].append(index)
      }
    }

    var pieces: [(block: Block, edit: Int?)] = []
    func add(after number: Int) {
      for index in additions[number] ?? [] {
        let text = withOwnLineEnds(edits[index].text)
        let separator = separator(for: text, after: number)
        var gap = separator
        if let last = pieces.indices.last {
          gap = pieces[last].block.gap
          pieces[last].block.gap = separator
        }
        pieces.append((Block(text: text, gap: gap), index))
      }
    }
    add(after: 0)
    var number = 1
    while number <= blocks.count {
      guard let index = replacements[number], case .replacing(let range) = edits[index].place else {
        pieces.append((blocks[number - 1], nil))
        add(after: number)
        number += 1
        continue
      }
      // New text inside a range that is replaced as a whole has no place.
      guard !range.dropLast().contains(where: { additions[$0] != nil }) else {
        throw CommandEditError.overlap
      }
      let gap = blocks[range.upperBound - 1].gap
      if !edits[index].text.isEmpty {
        pieces.append((Block(text: withOwnLineEnds(edits[index].text), gap: gap), index))
      } else if let last = pieces.indices.last,
                Self.lineBreaks(in: gap) > Self.lineBreaks(in: pieces[last].block.gap) {
        // Of the two spaces around a removed block the wider one stays.
        pieces[last].block.gap = gap
      }
      add(after: range.upperBound)
      number = range.upperBound + 1
    }
    guard let last = pieces.indices.last else { throw CommandEditError.nothingLeft }
    // The draft ends the way it did.
    pieces[last].block.gap = blocks.last?.gap ?? ""

    var text = lead
    var line: Int?
    for piece in pieces {
      text += piece.block.text
      if let edit = piece.edit, edit == edits.count - 1 {
        line = text.components(separatedBy: "\n").count - 1
      }
      text += piece.block.gap
    }
    return Applied(text: text, line: line)
  }

  private func withOwnLineEnds(_ text: String) -> String {
    let plain = text.replacingOccurrences(of: "\r\n", with: "\n")
    return lineEnd == "\n" ? plain : plain.replacingOccurrences(of: "\n", with: lineEnd)
  }

  /// The line end the draft uses.
  private var lineEnd: String {
    blocks.lazy.compactMap { $0.gap.first }.first.map(String.init) ?? "\n"
  }

  /// What goes between block `number` and new text after it: a line end inside a list, otherwise
  /// an empty line when the draft uses them.
  private func separator(for text: String, after number: Int) -> String {
    let lineEnd = lineEnd
    let neighbour = max(number, 1)
    if neighbour <= blocks.count, Self.isListItem(text),
       Self.isListItem(blocks[neighbour - 1].text) {
      for first in [neighbour - 1, neighbour]
      where first >= 1 && first < blocks.count && Self.isListItem(blocks[first - 1].text)
        && Self.isListItem(blocks[first].text) {
        return blocks[first - 1].gap
      }
      return lineEnd
    }
    let usesEmptyLines = blocks.count < 2
      || blocks.dropLast().contains { Self.lineBreaks(in: $0.gap) > 1 }
    return usesEmptyLines ? lineEnd + lineEnd : lineEnd
  }

  private static func isListItem(_ text: String) -> Bool {
    text.range(
      of: #"^\s*(?:[-*+•◦‣▪]|\[[ xX]\]|[0-9]{1,3}[.)]|[A-Za-z][.)])\s"#, options: .regularExpression
    ) != nil
  }

  private static func lineBreaks(in gap: String) -> Int { gap.count(where: \.isNewline) }

  // MARK: - Whole texts

  /// What a rewritten whole text changes, as edits to these blocks. Changes to blocks outside
  /// `scope`, or in `kept`, are left out, which puts those blocks back. Throws when it is not
  /// clear which part of the new text stands for them.
  func edits(
    toward rewritten: CommandDraftBlocks, within scope: CommandScope, keeping kept: Set<Int> = []
  ) throws -> [CommandEdit] {
    let old = blocks.map(\.text), new = rewritten.blocks.map(\.text)
    let difference = new.difference(from: old) { $0.utf8.elementsEqual($1.utf8) }
    var removed: Set<Int> = [], inserted: Set<Int> = []
    for change in difference {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }
    func mayChange(_ index: Int) -> Bool {
      scope.allows(block: index + 1) && !kept.contains(index + 1)
    }
    var edits: [CommandEdit] = []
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
      let was = start..<from, now = newStart..<to
      if was.count == now.count {
        for (index, other) in zip(was, now) where mayChange(index) {
          edits.append(CommandEdit(place: .replacing((index + 1)...(index + 1)), text: new[other]))
        }
      } else if was.isEmpty {
        if scope.allows(after: start) {
          edits.append(CommandEdit(place: .after(start), text: rewritten.joined(now)))
        }
      } else if was.allSatisfy(mayChange) {
        edits.append(
          CommandEdit(place: .replacing((start + 1)...from), text: rewritten.joined(now))
        )
      } else if was.contains(where: mayChange) {
        throw CommandEditError.outsideScope
      }
    }
    return edits
  }

  /// The blocks at `indices` with what is between them.
  private func joined(_ indices: Range<Int>) -> String {
    indices.reduce(into: "") { text, index in
      text += blocks[index].text
      if index < indices.upperBound - 1 { text += blocks[index].gap }
    }
  }

  /// The text of the blocks `range`, as it is in the draft; nil when one of them is missing.
  func text(of range: ClosedRange<Int>) -> String? {
    guard range.lowerBound >= 1, range.upperBound <= blocks.count else { return nil }
    return joined((range.lowerBound - 1)..<range.upperBound)
  }

  /// The numbers of the blocks that `phrase` is in.
  func numbers(containing phrase: String) -> Set<Int> {
    let text = text
    let ranges = CommandLockedPhrase.ranges(of: phrase, in: text).map {
      text.utf8.distance(from: text.startIndex, to: $0.lowerBound)
        ..< text.utf8.distance(from: text.startIndex, to: $0.upperBound)
    }
    var numbers: Set<Int> = []
    var start = lead.utf8.count
    for (index, block) in blocks.enumerated() {
      let end = start + block.text.utf8.count
      if ranges.contains(where: { $0.overlaps(start..<end) }) { numbers.insert(index + 1) }
      start = end + block.gap.utf8.count
    }
    return numbers
  }
}

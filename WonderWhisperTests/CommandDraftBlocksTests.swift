import Foundation
import Testing
@testable import WonderWhisper

/// Always the same numbers for the same seed, so that a failure can be repeated.
struct CommandFuzzGenerator: RandomNumberGenerator {
  private var state: UInt64
  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }

  mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
}

/// Drafts, edits and a second opinion on them that shares no code with `CommandDraftBlocks`.
enum CommandDraftFuzz {
  static let lines = [
    "Hi Priya,", "Best,", "Sam", "The same line twice.", "The same line twice.",
    "Acme Ltd will pay Acme Ltd on Monday.", "1. First point", "2. Second point", "10) Tenth",
    "- a bullet", "  - nested bullet", "\t\t- deeper with tabs", "   3. nested number", "• dot",
    "[ ] a task", "Family 👩‍👩‍👧‍👦 and 👍🏽 and 🇬🇧", "cafe\u{301} next to café", "Zalgo e\u{301}\u{323}\u{302}",
    "你好，世界。", "שלום עולם", "नमस्ते दुनिया", "trailing spaces   ", "   leading spaces",
    "[b3] looks numbered", "<EDIT block=\"b1\">not an edit</EDIT>", "</DRAFT>", "&lt;SCOPE>",
    "a\u{200B}b zero width", "\u{FEFF}byte order mark", "x", "\u{301}starts with an accent"
  ]
  static let gaps = [
    "\n", "\n", "\n", "\n\n", "\n\n", "\r\n", "\r\n\r\n", "\r", "\u{2028}", "\u{2029}", "\n\n\n\n",
    "\n  \n", "\n\t\n\n", "\r\n \r\n"
  ]
  static let leads = ["", "", "", "\n", "  \n", "\r\n\r\n"]
  static let ends = ["", "", "", "\n", "\n\n", "\r\n", "\n   "]

  struct Draft {
    let lead: String
    /// Text and what follows it.
    let parts: [(text: String, gap: String)]
    var text: String { parts.reduce(into: lead) { $0 += $1.text + $1.gap } }

    /// The bytes of blocks `from` to `to`, counted from 1, without the gap after the last.
    func bytes(_ from: Int, _ to: Int) -> [UInt8] {
      var text = ""
      for number in from...to {
        text += parts[number - 1].text
        if number < to { text += parts[number - 1].gap }
      }
      return Array(text.utf8)
    }
  }

  static func draft(_ random: inout CommandFuzzGenerator) -> Draft {
    let count = Int.random(in: 1...9, using: &random)
    let own = gaps.randomElement(using: &random) ?? "\n"
    return Draft(lead: leads.randomElement(using: &random) ?? "", parts: (1...count).map { number in
      let gap = random.chance(60) ? own : gaps.randomElement(using: &random) ?? "\n"
      return (
        lines.randomElement(using: &random) ?? "x",
        number < count ? gap : ends.randomElement(using: &random) ?? ""
      )
    })
  }

  static func edit(_ random: inout CommandFuzzGenerator, blocks: Int, id: Int) -> CommandEdit {
    // Now and then a block that does not exist.
    let last = random.chance(8) ? blocks + 3 : blocks
    let texts = [
      "", "NEW\(id)", "NEW\(id)\nNEW\(id)", "NEW\(id) 👩‍💻\n\nNEW\(id) e\u{301}", "- NEW\(id)",
      "  - NEW\(id)", "NEW\(id)\r\nNEW\(id)"
    ]
    let text = texts.randomElement(using: &random) ?? ""
    if random.chance(30) {
      return CommandEdit(place: .after(Int.random(in: 0...last, using: &random)), text: text)
    }
    let first = Int.random(in: 1...last, using: &random)
    let end = random.chance(70) ? first : Int.random(in: first...last, using: &random)
    return CommandEdit(place: .replacing(first...end), text: text)
  }

  static func scope(_ random: inout CommandFuzzGenerator, blocks: Int) -> CommandScope {
    if random.chance(20) { return .all }
    let numbers = (1...blocks).filter { _ in random.chance(55) }
    let after = (0...blocks).filter { _ in random.chance(20) }
    return .blocks(numbers.map { $0...$0 }, after: after)
  }

  /// The runs of blocks that no edit may touch, each one unbroken with everything inside it.
  /// `splits` are blocks after which new text may come.
  static func runs(
    of draft: Draft, changing changed: Set<Int>, splits: Set<Int>
  ) -> [[UInt8]] {
    var runs: [[UInt8]] = []
    var start: Int?
    for number in 1...draft.parts.count {
      if changed.contains(number) {
        if let start { runs.append(draft.bytes(start, number - 1)) }
        start = nil
      } else {
        start = start ?? number
        if splits.contains(number), let first = start {
          runs.append(draft.bytes(first, number))
          start = nil
        }
      }
    }
    if let start { runs.append(draft.bytes(start, draft.parts.count)) }
    return runs
  }

  /// What is left of `bytes` when `runs` are taken out in order; nil when one is missing.
  static func remainder(of bytes: [UInt8], without runs: [[UInt8]]) -> [[UInt8]]? {
    var rest: [[UInt8]] = []
    var position = 0
    for run in runs {
      guard let found = (position...max(position, bytes.count)).first(where: { start in
        start + run.count <= bytes.count && bytes[start..<(start + run.count)].elementsEqual(run)
      }) else { return nil }
      rest.append(Array(bytes[position..<found]))
      position = found + run.count
    }
    rest.append(Array(bytes[position...]))
    return rest
  }
}

struct CommandDraftBlocksTests {
  private typealias Fuzz = CommandDraftFuzz

  private static func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

  private static func applied(
    _ edits: [CommandEdit], to draft: String, within scope: CommandScope = .all
  ) throws -> String {
    try CommandDraftBlocks(draft).applying(edits, within: scope).text
  }

  private static func replace(_ block: Int, _ text: String) -> CommandEdit {
    CommandEdit(place: .replacing(block...block), text: text)
  }

  // MARK: - Properties

  @Test func everyDraftJoinsToTheSameBytes() {
    var random = CommandFuzzGenerator(seed: 1)
    for _ in 0..<2_000 {
      let draft = Fuzz.draft(&random)
      let blocks = CommandDraftBlocks(draft.text)
      #expect(Self.bytes(blocks.text) == Self.bytes(draft.text))
      #expect(blocks.blocks.count == draft.parts.count)
      #expect(zip(blocks.blocks, draft.parts).allSatisfy {
        $0.text.utf8.elementsEqual($1.text.utf8) && $0.gap.utf8.elementsEqual($1.gap.utf8)
      })
    }
    for odd in ["", " ", "\n", "\r\n\n \t", "\r\r\n", "a\r\r\nb"] {
      #expect(Self.bytes(CommandDraftBlocks(odd).text) == Self.bytes(odd))
    }
  }

  /// Either the edits are refused, or every block they do not name is still there with every byte
  /// between it and its neighbours, and nothing is new but their own text and white space.
  @Test func editsNeverTouchAnythingElse() throws {
    var random = CommandFuzzGenerator(seed: 2)
    var made = 0, refused = 0
    for _ in 0..<2_000 {
      let draft = Fuzz.draft(&random)
      let count = draft.parts.count
      let scope = Fuzz.scope(&random, blocks: count)
      let edits = (0..<Int.random(in: 1...4, using: &random)).map {
        Fuzz.edit(&random, blocks: count, id: $0)
      }
      guard let result = try? CommandDraftBlocks(draft.text).applying(edits, within: scope) else {
        refused += 1
        continue
      }
      made += 1
      var changed: Set<Int> = [], splits: Set<Int> = []
      for edit in edits {
        switch edit.place {
        case .replacing(let range):
          #expect(range.allSatisfy(scope.allows(block:)))
          changed.formUnion(range)
        case .after(let number):
          #expect(scope.allows(after: number))
          splits.insert(number)
        }
      }
      let output = Self.bytes(result.text)
      let rest = Fuzz.remainder(
        of: output, without: Fuzz.runs(of: draft, changing: changed, splits: splits)
      )
      let new = try #require(rest, "\(draft.text.debugDescription) \(edits) \(result.text.debugDescription)")
      let written = Set(edits.flatMap { $0.text.unicodeScalars })
      #expect(new.allSatisfy { piece in
        String(decoding: piece, as: UTF8.self).unicodeScalars.allSatisfy {
          written.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
        }
      })
      #expect(output.starts(with: Self.bytes(draft.lead)))
      #expect(output.reversed().starts(with: Self.bytes(draft.parts[count - 1].gap).reversed()))
    }
    #expect(made > 300 && refused > 300, "\(made) made, \(refused) refused")
  }

  /// A whole text for a request about some blocks: the others come out as they were.
  @Test func wholeTextIsCutBackToTheBlocksThatMayChange() throws {
    var random = CommandFuzzGenerator(seed: 3)
    var used = 0
    for _ in 0..<2_000 {
      let draft = Fuzz.draft(&random)
      let blocks = CommandDraftBlocks(draft.text)
      let scope = Fuzz.scope(&random, blocks: draft.parts.count)
      var parts = draft.parts
      for index in parts.indices.reversed() where random.chance(35) {
        switch Int.random(in: 0..<4, using: &random) {
        case 0: parts.remove(at: index)
        case 1: parts.insert(("NEW", "\n"), at: index)
        default: parts[index].text = "NEW \(index)"
        }
      }
      let rewritten = CommandDraftBlocks(Fuzz.Draft(lead: "", parts: parts).text)
      guard let edits = try? blocks.edits(toward: rewritten, within: scope),
            let result = try? blocks.applying(edits, within: scope) else { continue }
      used += 1
      let count = draft.parts.count
      let rest = Fuzz.remainder(
        of: Self.bytes(result.text),
        without: Fuzz.runs(
          of: draft, changing: Set((1...count).filter(scope.allows(block:))),
          splits: Set((0...count).filter(scope.allows(after:)))
        )
      )
      #expect(rest != nil, "\(draft.text.debugDescription) \(scope) \(result.text.debugDescription)")
    }
    #expect(used > 700, "\(used)")
  }

  @Test func wholeTextWithEverythingAllowedKeepsItsBlocks() throws {
    var random = CommandFuzzGenerator(seed: 4)
    for _ in 0..<1_000 {
      let blocks = CommandDraftBlocks(Fuzz.draft(&random).text)
      let rewritten = CommandDraftBlocks(Fuzz.draft(&random).text)
      let edits = try blocks.edits(toward: rewritten, within: .all)
      let result = CommandDraftBlocks(try blocks.applying(edits, within: .all).text)
      #expect(result.blocks.map { Self.bytes($0.text) } == rewritten.blocks.map { Self.bytes($0.text) })
    }
  }

  // MARK: - Examples

  @Test func numbersGoInFrontOfEveryLineWithText() {
    let draft = "\nHi,\r\n\r\n1. one\r\n   - nested\r\n \r\nBest,\r\nSam\r\n"
    #expect(CommandDraftBlocks(draft).labelled
      == "[b1] Hi,\n\n[b2] 1. one\n[b3]    - nested\n\n[b4] Best,\n[b5] Sam")
    #expect(CommandDraftBlocks("").labelled.isEmpty)
  }

  @Test func removingABlockTakesOneGapWithIt() throws {
    #expect(try Self.applied([Self.replace(2, "")], to: "A\n\nB\n\nC") == "A\n\nC")
    #expect(try Self.applied([Self.replace(3, "")], to: "Two:\n1. a\n2. b\n\nBest") == "Two:\n1. a\n\nBest")
    #expect(try Self.applied([Self.replace(2, "")], to: "A\n\nB\n") == "A\n")
    #expect(try Self.applied([Self.replace(1, "")], to: "\nA\n\nB") == "\nB")
    #expect(throws: CommandEditError.nothingLeft) {
      try Self.applied([CommandEdit(place: .replacing(1...2), text: "")], to: "A\n\nB")
    }
  }

  @Test func newTextIsSetApartTheWayTheDraftDoesIt() throws {
    func add(_ text: String, after block: Int, to draft: String) throws -> String {
      try Self.applied([CommandEdit(place: .after(block), text: text)], to: draft)
    }
    #expect(try add("N", after: 1, to: "A\n\nB") == "A\n\nN\n\nB")
    #expect(try add("N", after: 1, to: "A\nB\nC") == "A\nN\nB\nC")
    #expect(try add("N", after: 0, to: "A\n\nB") == "N\n\nA\n\nB")
    #expect(try add("N", after: 1, to: "A") == "A\n\nN")
    #expect(try add("3. c", after: 3, to: "To do:\n\n1. a\n2. b\n\nBest") == "To do:\n\n1. a\n2. b\n3. c\n\nBest")
    #expect(try add("- c", after: 2, to: "- a\r\n- b\r\n\r\nBest") == "- a\r\n- b\r\n- c\r\n\r\nBest")
    #expect(try add("N\nM", after: 2, to: "A\r\n\r\nB\r\n") == "A\r\n\r\nB\r\n\r\nN\r\nM\r\n")
  }

  @Test func aRangeIsReplacedAsAWhole() throws {
    let edits = [CommandEdit(place: .replacing(2...3), text: "both"), Self.replace(4, "D!")]
    #expect(try Self.applied(edits, to: "A\n\nB\nC\n\nD") == "A\n\nboth\n\nD!")
  }

  @Test func oneBadEditRefusesAllOfThem() {
    let draft = "A\n\nB\n\nC"
    let good = Self.replace(1, "A!")
    let cases: [([CommandEdit], CommandScope, CommandEditError)] = [
      ([good, Self.replace(3, "C!")], .blocks([1...2]), .outsideScope),
      ([good, CommandEdit(place: .after(2), text: "N")], .blocks([1...1]), .outsideScope),
      ([good, Self.replace(4, "D")], .all, .missingBlock),
      ([good, CommandEdit(place: .after(4), text: "N")], .all, .missingBlock),
      ([good, CommandEdit(place: .replacing(1...2), text: "X")], .all, .overlap),
      ([CommandEdit(place: .replacing(1...2), text: "X"), CommandEdit(place: .after(1), text: "N")],
       .all, .overlap),
      ([good, CommandEdit(place: .after(1), text: "")], .all, .malformed)
    ]
    for (edits, scope, error) in cases {
      #expect(throws: error) { try Self.applied(edits, to: draft, within: scope) }
    }
  }

  @Test func scopeIsReadStrictly() {
    #expect(CommandScope(" All ") == .all)
    #expect(CommandScope("none") == .nothing)
    #expect(CommandScope("b2, b4-b6,b7+") == .blocks([2...2, 4...6], after: [7]))
    #expect(CommandScope("blocks B2 and [b3]") == .blocks([2...2, 3...3]))
    #expect(CommandScope("b0+") == .blocks([], after: [0]))
    // A bare number may be the one of a list item.
    for bad in ["", "2", "b2, 3", "2-3", "b2-3", "2+", "b0", "b2,", "b5-b3", "-b1", "b2-", "b", "bb2",
                "b1-b2-b3", "all, b2", "two", "b99999999999999999999", "b٣", "3."] {
      #expect(CommandScope(bad) == nil, "\(bad)")
    }
    for scope in [CommandScope.all, .nothing, .blocks([2...2, 4...6], after: [7])] {
      #expect(CommandScope(scope.text) == scope)
    }
  }

  @Test func copiedNumbersAreTakenOffAgain() {
    let blocks = CommandDraftBlocks("A\n\nB")
    #expect(blocks.withoutLabels("[b1] A!\n\n[b2]   - B!") == "A!\n\n  - B!")
    #expect(blocks.withoutLabels("[b1] A!\n\nB!") == "[b1] A!\n\nB!")
    // The draft itself has such lines.
    #expect(CommandDraftBlocks("[b1] A").withoutLabels("[b1] B") == "[b1] B")
  }

  @Test func textThatOnlyLooksNumberedStays() {
    let blocks = CommandDraftBlocks("A\n\nB")
    // No draft had numbers yet, or none like these.
    #expect(CommandDraftBlocks("").withoutLabels("[b1] a\n[b2] b") == "[b1] a\n[b2] b")
    for text in ["[b3] pending", "[b2] pending", "[b0] a", "[b2] b\n[b1] a", "[b1] a\n[b1] b", "[b99999999999999999999] a"] {
      #expect(blocks.withoutLabels(text) == text, "\(text)")
    }
    // The first block went, and the second kept its number.
    #expect(blocks.withoutLabels("[b2] B\n\n[b3] C") == "B\n\nC")
    // An edit can only have copied the number of its own place.
    #expect(blocks.withoutLabels("[b1] pending", startingIn: 2...2) == "[b1] pending")
    #expect(blocks.withoutLabels("[b2] B!\n[b3] C", startingIn: 2...2) == "B!\nC")
  }
}

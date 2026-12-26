import Foundation

/// Turns an answer into the next draft, or refuses it. The writer proposes; what may change and
/// what stays is decided here, against the draft the request was made from. Nothing of an answer
/// that breaks a rule is used.
struct CommandAnswerResolver: Sendable {
  enum Refusal: Error, Equatable {
    /// Nothing usable came. Asking for the whole text can help.
    case unusable
    /// It changes something the user said to leave alone.
    case outsideScope
    /// These locked words did not survive. `asked`: the ones this very turn asked to keep.
    case brokenLock([String], asked: [String])

    /// For the log, which never carries text of the user.
    var name: String {
      switch self {
      case .unusable: return "unusable"
      case .outsideScope: return "outsideScope"
      case .brokenLock: return "brokenLock"
      }
    }
  }

  /// The draft as far as the answer has come.
  struct Partial: Equatable, Sendable {
    let text: String
    /// The line being written; nil for the end of the text.
    var line: Int?
  }

  private let base: String?
  private let blocks: CommandDraftBlocks
  private let draftNumber: Int?
  private let locks: [String]
  /// Words whose lock the user took off by hand after asking for it.
  private let letGo: [String]
  /// Words that the refused answer before this one was asked to keep. The next one is held to
  /// them, whether it names them or not.
  private var askedBefore: [String] = []
  private let cue: CommandSpokenCue
  private let readAs: CommandReading?
  /// The request asked for the whole text because edits had failed: locked blocks are put back.
  private var restoresLocked: Bool
  /// The blocks the refused answer before this one named. A whole text that names none itself is
  /// held to them.
  private var statedBefore: CommandScope?
  private let spellingRules: String

  init(_ exchange: CommandExchange, spellingRules: String = "") {
    base = exchange.start
    blocks = CommandDraftBlocks(exchange.start ?? "")
    draftNumber = exchange.draftNumber
    locks = exchange.locks
    letGo = exchange.letGo
    cue = CommandSpokenCue(exchange.spoken.map(\.transcript).joined(separator: "\n"))
    readAs = exchange.readAs
    restoresLocked = exchange.hint == .wholeText
    self.spellingRules = spellingRules
  }

  /// What judges the answer to the one automatic second request after `refusal`; nil when asking
  /// again would not help.
  func forSecondTry(after refusal: Refusal, to raw: String) -> CommandAnswerResolver? {
    let parts = CommandAnswerParser.parts(of: raw)
    var second = self
    second.askedBefore = rules(for: parts).asked.filter {
      CommandLockedPhrase.contains($0, in: base ?? "")
    }
    guard refusal == .unusable else { return second }
    // Without a draft there were no edits to go wrong.
    guard !blocks.blocks.isEmpty else { return nil }
    second.restoresLocked = true
    second.statedBefore = usableScope(of: parts)
    return second
  }

  /// The blocks an answer named, unless they do not fit the draft or its own edits.
  private func usableScope(of parts: CommandAnswerParser.Parts) -> CommandScope? {
    guard case .blocks(let ranges, let after)? = parts.scope, !parts.hasUnreadableScope,
          !(ranges.isEmpty && after.isEmpty), parts.draftNumber.map({ $0 == draftNumber }) != false,
          ranges.allSatisfy({ $0.upperBound <= blocks.blocks.count }),
          after.allSatisfy({ $0 <= blocks.blocks.count }), let scope = parts.scope else { return nil }
    let staysInside = parts.edits.allSatisfy { edit in
      switch edit.place {
      case .replacing(let range): return range.allSatisfy(scope.allows(block:))
      case .after(let block): return scope.allows(after: block)
      }
    }
    return staysInside ? scope : nil
  }

  // MARK: - While it arrives

  func partial(of raw: String) -> Partial? {
    let parts = CommandAnswerParser.parts(of: raw)
    if case .blocks = parts.scope { return editing(parts) }
    if !parts.edits.isEmpty { return editing(parts) }
    guard let draft = parts.draft, !claimsTooMuch(parts) else { return nil }
    return Partial(text: withoutNumbers(draft))
  }

  private func editing(_ parts: CommandAnswerParser.Parts) -> Partial? {
    var edits = parts.edits
    // An empty edit removes its block, but not before it is known to stay empty.
    if parts.isLastEditOpen, edits.last?.text.isEmpty == true { edits.removeLast() }
    guard !edits.isEmpty, let applied = try? apply(edits, of: parts) else { return nil }
    return Partial(text: applied.text, line: applied.line)
  }

  // MARK: - The finished answer

  func answer(in raw: String) throws -> CommandAnswer {
    var parts = CommandAnswerParser.parts(of: raw)
    if let statedBefore, parts.edits.isEmpty, !parts.hasUnreadableScope,
       (parts.scope ?? .all) == .all {
      parts.scope = statedBefore
    }
    let (isOrder, released, held, asked) = rules(for: parts)
    let kept = held + asked

    var answer = try written(parts, isOrder: isOrder, keeping: kept)
    let broken = kept.filter {
      !CommandLockedPhrase.isKept($0, from: base ?? "", to: answer.draft)
    }
    guard broken.isEmpty else {
      throw Refusal.brokenLock(
        broken, asked: asked.filter { CommandLockedPhrase.contains($0, in: base ?? "") }
      )
    }
    answer.reading = readAs ?? parts.reading
    answer.locks = asked.filter { CommandLockedPhrase.contains($0, in: answer.draft) }
    answer.releases = released
    return answer
  }

  /// What the turn and this answer to it say about locks.
  private func rules(
    for parts: CommandAnswerParser.Parts
  ) -> (isOrder: Bool, released: [String], held: [String], asked: [String]) {
    // Words to write up are not orders, whatever they say.
    let isOrder = (readAs ?? parts.reading) != .content
    let claimed = locks.filter { lock in parts.unlocks.contains { Self.isSame($0, lock) } }
    let released = isOrder ? cue.releases(claimed, of: locks) : []
    let held = locks.filter { !released.contains($0) }
    let before = askedBefore.filter { phrase in !held.contains { Self.isSame($0, phrase) } }
    let asked = before + (isOrder ? phrasesToLock(in: parts, besides: held + before) : [])
    return (isOrder, released, held, asked)
  }

  private func phrasesToLock(
    in parts: CommandAnswerParser.Parts, besides held: [String]
  ) -> [String] {
    var phrases: [String] = []
    for lock in parts.locks {
      let phrase: String?
      switch lock {
      case .words(let words): phrase = words
      case .blocks(let range): phrase = blocks.text(of: range)
      }
      // Words the user did not say themselves have to be in the draft they were looking at. The
      // writer could otherwise take some from the screen into the new draft and lock them there.
      guard let phrase, cue.asksToKeep(phrase),
            cue.names(phrase) || CommandLockedPhrase.contains(phrase, in: base ?? ""),
            !letGo.contains(where: { phrase.contains($0) || $0.contains(phrase) }),
            !(held + phrases).contains(where: { Self.isSame($0, phrase) }) else { continue }
      phrases.append(phrase)
    }
    return phrases
  }

  /// The new draft, with everything but the locks checked.
  private func written(
    _ parts: CommandAnswerParser.Parts, isOrder: Bool, keeping kept: [String]
  ) throws -> CommandAnswer {
    guard !blocks.blocks.isEmpty else {
      let text = parts.draft ?? parts.plainText ?? (try? apply(parts.edits, of: parts).text)
      guard var draft = text.map({ spelled($0, keeping: kept) })
              ?? parts.lookup.map({ _ in "" }) else { throw Refusal.unusable }
      if let gap = gap(for: parts, in: draft) { draft += (draft.isEmpty ? "" : " ") + gap }
      return CommandAnswer(draft: draft, lookup: parts.lookup)
    }
    guard !parts.hasUnreadableScope else { throw Refusal.unusable }
    if isOrder, claimsTooMuch(parts) { throw Refusal.outsideScope }

    if !parts.edits.isEmpty || (parts.isMalformed && parts.draft == nil) {
      do {
        guard !parts.isMalformed, !parts.isLastEditOpen else { throw CommandEditError.malformed }
        return try edited(parts.edits, of: parts, keeping: kept)
      } catch let error as CommandEditError {
        // The same answer may still hold the whole text.
        guard let draft = parts.draft else {
          throw error == .outsideScope && cue.protectsTheRest ? Refusal.outsideScope : .unusable
        }
        return try whole(draft, of: parts, keeping: kept, restoring: true)
      }
    }
    if let draft = parts.draft ?? parts.plainText {
      return try whole(draft, of: parts, keeping: kept, restoring: restoresLocked)
    }
    if let lookup = parts.lookup { return try lookupAlone(lookup, of: parts) }
    // Nothing about the text was asked, or only that some of it stays.
    if parts.scope == .nothing || !parts.locks.isEmpty || !parts.unlocks.isEmpty {
      return try edited([], of: parts, keeping: kept)
    }
    throw Refusal.unusable
  }

  private func edited(
    _ edits: [CommandEdit], of parts: CommandAnswerParser.Parts, keeping kept: [String]
  ) throws -> CommandAnswer {
    var edits = edits.map { edit in
      CommandEdit(
        place: edit.place, text: spelled(withoutNumbers(edit.text, at: edit.place), keeping: kept)
      )
    }
    if let last = edits.lastIndex(where: { !$0.text.isEmpty }),
       let gap = gap(for: parts, in: edits.map(\.text).joined(separator: "\n")) {
      edits[last].text += " " + gap
    }
    let draft = edits.isEmpty ? blocks.text : try apply(edits, of: parts).text
    return CommandAnswer(
      draft: draft, lookup: parts.lookup, form: .edits(edits, scope: parts.scope ?? .nothing)
    )
  }

  private func whole(
    _ draft: String, of parts: CommandAnswerParser.Parts, keeping kept: [String], restoring: Bool
  ) throws -> CommandAnswer {
    let rewritten = CommandDraftBlocks(withoutNumbers(draft))
    let locked = !restoring ? [] : kept.filter {
      !CommandLockedPhrase.isKept($0, from: blocks.text, to: rewritten.text)
    }
    let scope = parts.scope ?? .all
    func asWritten() -> CommandAnswer {
      var text = spelled(rewritten.text, keeping: kept)
      if let gap = gap(for: parts, in: text) { text += " " + gap }
      return CommandAnswer(draft: text, lookup: parts.lookup)
    }
    guard scope != .all || !locked.isEmpty else { return asWritten() }
    let protected = locked.reduce(into: Set<Int>()) { $0.formUnion(blocks.numbers(containing: $1)) }
    do {
      let edits = try blocks.edits(toward: rewritten, within: scope, keeping: protected)
      // All it changed is something it may not.
      guard !edits.isEmpty || rewritten.blocks.map(\.text) == blocks.blocks.map(\.text) else {
        throw CommandEditError.outsideScope
      }
      var parts = parts
      parts.scope = scope
      // These edits come from the text. What was wrong with the answer's own does not matter.
      parts.isMalformed = false
      return try edited(edits, of: parts, keeping: kept)
    } catch is CommandEditError {
      // With everything allowed only the locks are in the way, and those are checked next.
      guard scope == .all else { throw Refusal.outsideScope }
      return asWritten()
    }
  }

  /// A request for a fact that came without a text: its gap goes to the end of the last block
  /// that may change.
  private func lookupAlone(
    _ lookup: String, of parts: CommandAnswerParser.Parts
  ) throws -> CommandAnswer {
    let scope = parts.scope ?? .all
    guard let number = (1...blocks.blocks.count).last(where: scope.allows(block:)),
          let text = blocks.text(of: number...number) else { throw Refusal.unusable }
    var parts = parts
    parts.scope = scope
    let separator = text.last?.isWhitespace == true ? "" : " "
    return CommandAnswer(
      draft: try apply(
        [CommandEdit(place: .replacing(number...number), text: text + separator + gap(lookup))],
        of: parts
      ).text,
      lookup: lookup
    )
  }

  private func apply(
    _ edits: [CommandEdit], of parts: CommandAnswerParser.Parts
  ) throws -> CommandDraftBlocks.Applied {
    guard !parts.isMalformed, !parts.hasUnreadableScope else { throw CommandEditError.malformed }
    guard let scope = parts.scope else { throw CommandEditError.noScope }
    if let number = parts.draftNumber, let draftNumber, number != draftNumber {
      throw CommandEditError.staleDraft
    }
    return try blocks.applying(edits, within: scope)
  }

  /// Whether the user said that the rest stays, and the answer still claims all of it.
  private func claimsTooMuch(_ parts: CommandAnswerParser.Parts) -> Bool {
    guard blocks.blocks.count > 1, (readAs ?? parts.reading) != .content else { return false }
    return (parts.scope ?? .all) == .all && cue.protectsTheRest
  }

  // MARK: - Text

  /// `text` without the block numbers the writer copied along, going by where it belongs.
  private func withoutNumbers(_ text: String, at place: CommandEdit.Place? = nil) -> String {
    switch place {
    case .replacing(let range): return blocks.withoutNumbers(text, startingIn: range)
    case .after(let block): return blocks.withoutNumbers(text, startingIn: block...(block + 1))
    case nil: return blocks.withoutNumbers(text)
    }
  }

  /// The gap for a fact that has to be looked up, when the text has none.
  private func gap(for parts: CommandAnswerParser.Parts, in text: String) -> String? {
    guard let lookup = parts.lookup, !text.contains(CommandAnswerParser.gapStart) else { return nil }
    return gap(lookup)
  }

  private func gap(_ lookup: String) -> String { "\(CommandAnswerParser.gapStart) \(lookup)]" }

  /// `text` with the user's spelling rules applied, except to lines where that would change
  /// words that stay as they are.
  private func spelled(_ text: String, keeping kept: [String]) -> String {
    let changed = TextReplacement.apply(to: text, withRules: spellingRules)
    func keepsAll(_ new: String, of old: String) -> Bool {
      kept.allSatisfy { CommandLockedPhrase.isKept($0, from: old, to: new) }
    }
    guard !keepsAll(changed, of: text) else { return changed }
    let lines = CommandDraftBlocks(text).mappingBlocks { line in
      let new = TextReplacement.apply(to: line, withRules: spellingRules)
      return keepsAll(new, of: line) ? new : line
    }
    return keepsAll(lines, of: text) ? lines : text
  }

  private static func isSame(_ one: String, _ other: String) -> Bool {
    one.utf8.elementsEqual(other.utf8)
  }
}

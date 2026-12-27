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

  /// What the panel shows of an answer that is still arriving.
  enum Preview: Equatable, Sendable {
    /// Whatever it shows already.
    case nothingNew
    /// The draft as it was: by what is known now, the finished answer would be refused.
    case draft
    case text(Partial)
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
  private let spoken: [String]
  /// Words the user named to stay. An answer says so last, and its text is on screen before that.
  private let saidToStay: [String]
  private let readAs: CommandReading?
  /// Whether this turn can need a search at all. Asked with every piece of an answer.
  private let mayLookUp: Bool
  /// The request asked for the whole text because edits had failed: locked blocks are put back.
  private var restoresLocked: Bool
  /// The blocks the refused answers before this one named. A whole text that names none itself is
  /// held to them, and when the rest is to be left alone, every answer is.
  private var statedBefore: CommandScope?
  private let spellingRules: String
  /// What in an answer is a piece of a tag, and what is text.
  private let pieces: CommandTagPieces

  init(_ exchange: CommandExchange, spellingRules: String = "") {
    spoken = exchange.spoken.map(\.transcript)
    base = exchange.start
    blocks = CommandDraftBlocks(exchange.start ?? "")
    draftNumber = exchange.draftNumber
    locks = exchange.locks
    letGo = exchange.letGo
    cue = CommandSpokenCue(turns: spoken)
    saidToStay = cue.namedToStay(in: exchange.start ?? "")
    pieces = CommandTagPieces(draft: exchange.start, spoken: spoken)
    readAs = exchange.readAs
    mayLookUp = exchange.readAs != .content && cue.asksForLookup
    restoresLocked = exchange.hint == .wholeText
    statedBefore = exchange.named
    self.spellingRules = spellingRules
  }

  /// Whether there is a text to change.
  var hasDraft: Bool { !blocks.blocks.isEmpty }

  /// What judges the answer to the one automatic second request after `refusal`; nil when asking
  /// again would not help.
  func forSecondTry(after refusal: Refusal, to raw: String) -> CommandAnswerResolver? {
    var second = forSecondTry(afterSlipIn: raw)
    guard refusal == .unusable else { return second }
    // Without a draft there were no edits to go wrong, only the text itself.
    guard hasDraft || raw.contains(where: { !$0.isWhitespace }) else { return nil }
    second.restoresLocked = true
    return second
  }

  /// The same when `raw` had the right form and nothing was refused, but it has to be written
  /// again. `isScopeInDoubt`: it was probably about the wrong blocks, which must not bind the next.
  func forSecondTry(
    afterSlipIn raw: String, isScopeInDoubt: Bool = false
  ) -> CommandAnswerResolver {
    let parts = parts(of: raw)
    var second = self
    second.askedBefore = rules(for: parts).asked.filter {
      CommandLockedPhrase.contains($0, in: base ?? "")
    }
    if !isScopeInDoubt { second.statedBefore = named(in: parts) }
    return second
  }

  private func parts(of raw: String, isArriving: Bool = false) -> CommandAnswerParser.Parts {
    CommandAnswerParser.parts(of: raw, pieces: pieces, isArriving: isArriving)
  }

  /// The blocks that `raw`, or else a refused answer before it, named. The answer to "Try again"
  /// is held to them.
  func named(in raw: String) -> CommandScope? {
    let named = named(in: parts(of: raw))
    return named == .nothing ? nil : named
  }

  private func named(in parts: CommandAnswerParser.Parts) -> CommandScope? {
    let own = statedScope(of: parts)
    guard let statedBefore, let own, protectsTheRest else { return own ?? statedBefore }
    let both = own.narrowed(to: statedBefore, blocks: blocks.blocks.count)
    return (1...blocks.blocks.count).contains(where: both.allows(block:)) ? both : statedBefore
  }

  /// The blocks of this draft that a refused answer said it would change, whether or not its edits
  /// kept to them; nil when it named none, or all. When the rest is to be left alone and there is
  /// no scope to go by, the blocks its edits were for count.
  private func statedScope(of parts: CommandAnswerParser.Parts) -> CommandScope? {
    guard hasDraft, !isStale(parts) else { return nil }
    let stated: CommandScope
    if let scope = parts.scope, !parts.hasUnreadableScope {
      guard scope != .all else { return nil }
      if scope == .nothing { return protectsTheRest ? .nothing : nil }
      stated = scope
    } else if protectsTheRest {
      var ranges: [ClosedRange<Int>] = [], after: [Int] = []
      for edit in parts.edits {
        switch edit.place {
        case .replacing(let range): ranges.append(range)
        case .after(let block): after.append(block)
        }
      }
      stated = .blocks(ranges, after: after)
    } else {
      return nil
    }
    let count = blocks.blocks.count
    let own = stated.narrowed(to: .all, blocks: count)
    return own == .nothing || own.coversAll(of: count) ? nil : own
  }

  /// The answer with its scope cut to what the one before it named; nil when nothing is left of it.
  private func bounded(_ parts: CommandAnswerParser.Parts) -> CommandAnswerParser.Parts? {
    guard let statedBefore, !parts.hasUnreadableScope else { return parts }
    var parts = parts
    if protectsTheRest {
      let own = parts.scope ?? .all
      parts.scope = own.narrowed(to: statedBefore, blocks: blocks.blocks.count)
      return parts.scope == .nothing && own != .nothing ? nil : parts
    }
    if parts.edits.isEmpty, (parts.scope ?? .all) == .all { parts.scope = statedBefore }
    return parts
  }

  /// Whether the user said that everything else stays. Only their own choice to use the words as
  /// text is stronger, never the writer's reading of them.
  private var protectsTheRest: Bool {
    blocks.blocks.count > 1 && readAs != .content && cue.protectsTheRest
  }

  // MARK: - While it arrives

  /// What of `raw` the panel can show: only what the finished answer could still be used for.
  func preview(of raw: String) -> Preview {
    let all = parts(of: raw, isArriving: true)
    guard hasDraft else {
      if let draft = all.draft { return .text(Partial(text: draft)) }
      return all.isMalformed ? .draft : .nothingNew
    }
    guard let parts = bounded(all), !all.hasUnreadableScope, !claimsTooMuch(parts),
          !hasStaleScope(all), !(all.hasUnreadableLock && cue.mayAskToKeep) else { return .draft }
    let (_, held, asked) = rules(for: parts)
    let kept = held + asked + expectedLocks(for: parts)
    func keepsAll(_ text: String) -> Bool {
      kept.allSatisfy { CommandLockedPhrase.isKept($0, from: blocks.text, to: text) }
    }
    guard parts.edits.isEmpty else {
      return editing(parts, keepsAll: keepsAll).map(Preview.text) ?? .draft
    }
    guard !parts.isMalformed else { return .draft }
    guard let draft = parts.draft else { return .nothingNew }
    // Which of its lines will be used is only known at the end.
    guard parts.scope ?? .all == .all else { return .draft }
    let text = withoutLabels(draft)
    return keepsAll(text) ? .text(Partial(text: text)) : .draft
  }

  /// The draft with the edits that have arrived. The last one waits when it is not known yet that
  /// it removes its block, or while words that stay are missing in it.
  private func editing(
    _ parts: CommandAnswerParser.Parts, keepsAll: (String) -> Bool
  ) -> Partial? {
    var edits = parts.edits
    var isOpen = parts.isLastEditOpen
    if isOpen, edits.last?.text.isEmpty == true {
      edits.removeLast()
      isOpen = false
    }
    while !edits.isEmpty, let applied = try? apply(edits, of: parts) {
      if keepsAll(applied.text) { return Partial(text: applied.text, line: applied.line) }
      guard isOpen else { return nil }
      edits.removeLast()
      isOpen = false
    }
    return nil
  }

  private func expectedLocks(for parts: CommandAnswerParser.Parts) -> [String] {
    guard reading(of: parts) != .content else { return [] }
    return saidToStay.filter { phrase in
      !letGo.contains { phrase.contains($0) || $0.contains(phrase) }
    }
  }

  /// What the answer needs looked up, as soon as it has said so. The writer reads the screen, so
  /// its word is not enough: the user must have asked for a fact in this very turn.
  func lookupRequest(in raw: String) -> String? {
    guard mayLookUp else { return nil }
    let hasGap = raw.contains(CommandAnswerParser.gapStart)
    guard hasGap || raw.range(of: "</LOOKUP>", options: .caseInsensitive) != nil else { return nil }
    if let lookup = parts(of: raw, isArriving: true).lookup { return lookup }
    guard case .text(let partial) = preview(of: raw) else { return nil }
    return CommandGap.new(in: partial.text, since: base).map(CommandGap.request)
  }

  // MARK: - The finished answer

  func answer(in raw: String) throws -> CommandAnswer {
    let all = parts(of: raw)
    guard !hasStaleScope(all) else { throw Refusal.unusable }
    guard let parts = bounded(all) else { throw Refusal.outsideScope }
    // Half a text looks like a whole one. Nobody would notice what is missing.
    guard !parts.isDraftOpen, !parts.isLastEditOpen || hasDraft else {
      throw Refusal.unusable
    }
    guard !parts.hasUnreadableLock || !hasDraft || !cue.mayAskToKeep else {
      throw Refusal.unusable
    }
    let (released, held, asked) = rules(for: parts)
    let kept = held + asked
    let isAskedOfDraft = asked.contains { CommandLockedPhrase.contains($0, in: base ?? "") }
    let settlesLocks = !released.isEmpty || isAskedOfDraft || parts.locks.contains { lock in
      phrase(of: lock, in: parts).map { phrase in
        held.contains { Self.isSame($0, phrase) }
      } == true
    }

    var answer = try written(parts, keeping: kept, settlesLocks: settlesLocks)
    let broken = kept.filter {
      !CommandLockedPhrase.isKept($0, from: base ?? "", to: answer.draft)
    }
    guard broken.isEmpty else {
      throw Refusal.brokenLock(
        broken, asked: asked.filter { CommandLockedPhrase.contains($0, in: base ?? "") }
      )
    }
    answer.reading = reading(of: parts)
    answer.locks = asked.filter { CommandLockedPhrase.contains($0, in: answer.draft) }
    answer.releases = released
    answer.remembers = remembers(in: parts)
    return answer
  }

  private func remembers(in parts: CommandAnswerParser.Parts) -> CommandMemoryRequest? {
    CommandMemoryRequest(turns: spoken, reading: reading(of: parts), marked: parts.remembers)
  }

  /// What the turn and this answer to it say about locks.
  private func rules(
    for parts: CommandAnswerParser.Parts
  ) -> (released: [String], held: [String], asked: [String]) {
    // Words to write up are not orders, whatever they say.
    let isOrder = reading(of: parts) != .content
    let claimed = locks.filter { lock in parts.unlocks.contains { Self.isSame($0, lock) } }
    let released = isOrder ? cue.releases(claimed, of: locks) : []
    let held = locks.filter { !released.contains($0) }
    let before = askedBefore.filter { phrase in !held.contains { Self.isSame($0, phrase) } }
    let asked = before + (isOrder ? phrasesToLock(in: parts, besides: held + before) : [])
    return (released, held, asked)
  }

  private func reading(of parts: CommandAnswerParser.Parts) -> CommandReading? {
    // A turn that asked to keep words was no text only, whatever the second answer says.
    readAs ?? (parts.reading == .content && !askedBefore.isEmpty ? .mixed : parts.reading)
  }

  private func phrase(
    of lock: CommandAnswerParser.Lock, in parts: CommandAnswerParser.Parts
  ) -> String? {
    switch lock {
    case .words(let words): return words
    // The numbers of another draft stand for other words here.
    case .blocks(let range): return isStale(parts) ? nil : blocks.text(of: range)
    }
  }

  private func phrasesToLock(
    in parts: CommandAnswerParser.Parts, besides held: [String]
  ) -> [String] {
    var phrases: [String] = []
    for lock in parts.locks {
      // Words the user did not say themselves have to be in the draft they were looking at. The
      // writer could otherwise take some from the screen into the new draft and lock them there.
      guard let phrase = phrase(of: lock, in: parts), cue.asksToKeep(phrase),
            cue.names(phrase) || CommandLockedPhrase.contains(phrase, in: base ?? ""),
            !letGo.contains(where: { phrase.contains($0) || $0.contains(phrase) }),
            !(held + phrases).contains(where: { Self.isSame($0, phrase) }) else { continue }
      phrases.append(phrase)
    }
    return phrases
  }

  /// The new draft, with everything but the locks checked.
  private func written(
    _ parts: CommandAnswerParser.Parts, keeping kept: [String], settlesLocks: Bool
  ) throws -> CommandAnswer {
    guard hasDraft else {
      let text = parts.draft ?? parts.plainText ?? (try? apply(parts.edits, of: parts).text)
      guard var draft = text.map({ spelled($0, keeping: kept) })
              ?? parts.lookup.map({ _ in "" }) else { throw Refusal.unusable }
      if let gap = gap(for: parts, in: draft) { draft += (draft.isEmpty ? "" : " ") + gap }
      return CommandAnswer(draft: draft, lookup: parts.lookup)
    }
    guard !parts.hasUnreadableScope else { throw Refusal.unusable }
    if claimsTooMuch(parts) { throw Refusal.outsideScope }

    if !parts.edits.isEmpty || (parts.isMalformed && parts.draft == nil) {
      do {
        guard !parts.isMalformed, !parts.isLastEditOpen else { throw CommandEditError.malformed }
        return try edited(parts.edits, of: parts, keeping: kept)
      } catch let error as CommandEditError {
        // The same answer may still hold the whole text.
        guard let draft = parts.draft else {
          throw error == .outsideScope && protectsTheRest ? Refusal.outsideScope : .unusable
        }
        return try whole(draft, of: parts, keeping: kept, restoring: true)
      }
    }
    if let draft = parts.draft ?? parts.plainText {
      return try whole(draft, of: parts, keeping: kept, restoring: restoresLocked)
    }
    if let lookup = parts.lookup { return try lookupAlone(lookup, of: parts) }
    // Nothing about the text was asked, only that some of it stays, or something for later.
    let isForLater = parts.scope == nil && !parts.remembers.isEmpty && remembers(in: parts) != nil
    if parts.scope == .nothing || settlesLocks || isForLater, !isStale(parts) {
      return try edited([], of: parts, keeping: kept)
    }
    throw Refusal.unusable
  }

  private func edited(
    _ edits: [CommandEdit], of parts: CommandAnswerParser.Parts, keeping kept: [String]
  ) throws -> CommandAnswer {
    var edits = try spelled(edits.map { edit in
      CommandEdit(place: edit.place, text: withoutLabels(edit.text, at: edit.place))
    }, of: parts, keeping: kept)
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
    let rewritten = CommandDraftBlocks(withoutLabels(draft))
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
    let edit = CommandEdit(
      place: .replacing(number...number), text: text + separator + gap(lookup)
    )
    guard let applied = try? apply([edit], of: parts) else { throw Refusal.unusable }
    return CommandAnswer(draft: applied.text, lookup: lookup)
  }

  private func apply(
    _ edits: [CommandEdit], of parts: CommandAnswerParser.Parts
  ) throws -> CommandDraftBlocks.Applied {
    guard !parts.isMalformed, !parts.hasUnreadableScope else { throw CommandEditError.malformed }
    guard let scope = parts.scope else { throw CommandEditError.noScope }
    guard !isStale(parts) else { throw CommandEditError.staleDraft }
    return try blocks.applying(edits, within: scope)
  }

  /// Whether the numbers belong to another draft.
  private func isStale(_ parts: CommandAnswerParser.Parts) -> Bool {
    guard let number = parts.draftNumber, let draftNumber else { return false }
    return number != draftNumber
  }

  /// Whether it names blocks by the numbers of another draft.
  private func hasStaleScope(_ parts: CommandAnswerParser.Parts) -> Bool {
    if case .blocks? = parts.scope { return hasDraft && isStale(parts) }
    return false
  }

  /// Whether the user said that the rest stays, and the answer still claims all of it, in one
  /// word or block by block.
  private func claimsTooMuch(_ parts: CommandAnswerParser.Parts) -> Bool {
    protectsTheRest && (parts.scope ?? .all).coversAll(of: blocks.blocks.count)
  }

  // MARK: - Text

  /// `text` without the block labels the writer copied along, going by where it belongs.
  private func withoutLabels(_ text: String, at place: CommandEdit.Place? = nil) -> String {
    switch place {
    case .replacing(let range): return blocks.withoutLabels(text, startingIn: range)
    case .after(let block): return blocks.withoutLabels(text, startingIn: block...(block + 1))
    case nil: return blocks.withoutLabels(text)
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

  /// The same for edits. Words that stay can go over the end of a block, so the whole draft is
  /// looked at: an edit whose new spelling would break them there keeps the writer's.
  private func spelled(
    _ edits: [CommandEdit], of parts: CommandAnswerParser.Parts, keeping kept: [String]
  ) throws -> [CommandEdit] {
    guard !edits.isEmpty else { return edits }
    let plain = try apply(edits, of: parts).text
    var edits = edits
    for index in edits.indices {
      var changed = edits
      changed[index].text = spelled(edits[index].text, keeping: kept)
      guard changed != edits else { continue }
      let draft = try apply(changed, of: parts).text
      if kept.allSatisfy({ CommandLockedPhrase.isKept($0, from: plain, to: draft) }) {
        edits = changed
      }
    }
    return edits
  }

  private static func isSame(_ one: String, _ other: String) -> Bool {
    one.utf8.elementsEqual(other.utf8)
  }
}

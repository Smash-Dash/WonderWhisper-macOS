import Foundation

/// One Command Mode session: what was said, every version of the draft, and what may happen next.
/// Pure state. Recording, the writer and the paste report back with the ticket or turn they were
/// started for, and anything that is no longer current changes nothing.
///
/// No version is ever removed: a new one goes to the end, wherever it was made from, and `cursor`
/// only says which one is on screen. Everything the user does is done with that one.
struct CommandSession: Equatable, Sendable {
  enum Failure: Equatable, Sendable {
    /// The recording could not be transcribed. `isInHistory`: it can be tried again from there.
    case transcription(isInHistory: Bool)
    /// Nothing was said.
    case noSpeech
    /// The writer failed. The words are kept.
    case writing
    /// The writer's provider takes no more requests for the moment. The words are kept.
    case busy
    /// The writer changed these locked words twice. The words and the draft are kept.
    case lock([String])
    /// The writer changed what the user said to leave alone. The words and the draft are kept.
    case outsideScope
    /// The user stopped the writer. The words are kept.
    case stopped
  }

  enum State: Equatable, Sendable {
    case listening
    case transcribing
    case writing
    case ready
    case failed(Failure)
    /// A paste was handed over and its outcome is not known yet.
    case pasting
    case pasted(confirmed: Bool)
    case closed
  }

  /// A paste the session has allowed. There is only ever one at a time.
  struct Paste: Equatable, Sendable {
    let text: String
    /// Goes to where the cursor is now, not to where the session started.
    let here: Bool
  }

  enum PasteOutcome: Equatable, Sendable {
    case confirmed
    /// Sent to the app, but the text could not be read back.
    case unconfirmed
    /// Refused before anything was sent.
    case refused(CommandPlaceMismatch)
    /// The paste could not be sent, for this reason.
    case notSent(String?)
  }

  private(set) var state = State.listening
  private(set) var turns: [CommandTurn] = []
  private(set) var versions: [CommandVersion] = []
  private(set) var exchanges: [CommandExchange] = []
  /// The draft as far as it has streamed; only while writing.
  private(set) var partial: String?
  /// The line of `partial` being written; nil for its end.
  private(set) var partialLine: Int?
  /// Why the original place may no longer be pasted into; nil while it may.
  private(set) var placeMismatch: CommandPlaceMismatch?
  /// Why the last paste was not sent, when there is something to say about it.
  private(set) var pasteProblem: String?
  /// The web lookup of the newest answer that needed one, or that the user asked for.
  private(set) var lookup: CommandLookup?
  /// Facts that were put into drafts of this session.
  private(set) var facts: [FilledFact] = []
  /// What was read for the writer besides the session's own text, unless the user took it out.
  private(set) var references: [CommandReference] = []
  /// The session was opened again and the app does not tell its place yet.
  var isWaitingForPlace = false
  /// Words the user asked to keep, also those let go again.
  private var locks: [CommandLock] = []
  /// Locks taken off in the panel, with the last turn there was by then.
  private var letGo: [LetGo] = []

  /// The version on screen.
  private var cursor: Int?
  private var turnID = 1
  private var attempt = 0
  private var nextLookupID = 0
  private var canExtendHandEdit = false
  /// The version the running request starts from.
  private var writingBase: Int?
  private var failedReread: FailedReread?
  private var hint: Hint?
  /// Whether the turn has had its one automatic second request. "Try again" does not bring it back.
  private var hasWrittenAgain = false
  /// The state a paste started in, which a paste that was not sent returns to.
  private var stateBeforePaste = State.ready

  /// A re-read that failed. Its words were answered before, so nothing else says that there is
  /// something to try again. That holds while its version is on screen.
  private struct FailedReread: Equatable {
    let version: Int
    let reading: CommandReading
    /// The state to show there.
    var state: State
  }

  /// A looked-up fact and the version whose gap it filled.
  struct FilledFact: Codable, Equatable, Sendable {
    let fact: CommandFact
    let version: Int
    /// As it was put in. Drafts can differ in the words around the gap.
    let wordings: Set<String>
  }

  struct LetGo: Codable, Equatable, Sendable {
    let phrase: String
    let turn: Int
  }

  /// What the next request from version `base` tells the writer about its last answer.
  private struct Hint: Equatable {
    let kind: CommandExchange.Hint
    let base: Int?
    /// The blocks that answer named, and the turns it was about. Other words may be about others.
    var named: CommandScope?
    var turns: [Int] = []
  }

  // MARK: - Reading the session

  var currentVersion: CommandVersion? { cursor.map { versions[$0] } }
  var draft: String? { currentVersion?.text }
  var hasSelection: Bool { versions.first?.origin == .selection }
  /// The turn being recorded or worked on.
  var currentTurn: Int { turnID }

  /// The number the panel shows; nil without a draft and for the selected text. A draft keeps
  /// its number for as long as the session lives.
  var draftNumber: Int? {
    guard let cursor, versions[cursor].origin != .selection else { return nil }
    return number(of: cursor)
  }
  /// How many drafts there are. The selected text is not one.
  var draftCount: Int { versions.count - (hasSelection ? 1 : 0) }
  /// 0 for the selected text.
  private func number(of version: Int) -> Int { hasSelection ? version : version + 1 }

  /// What the user said that no answer has taken into account yet.
  var unansweredText: String? {
    let text = turns.filter { !$0.isAnswered }.map(\.transcript).joined(separator: "\n")
    return text.isEmpty ? nil : text
  }

  /// The words and reading behind the current version; nil for a hand edit or the selection.
  var currentReading: (turn: CommandTurn, reading: CommandReading?)? {
    guard case .turn(let id, let reading, _) = currentVersion?.origin,
          let turn = turns.first(where: { $0.id == id }) else { return nil }
    return (turn, reading)
  }

  /// The text the current version is a change of; nil when there was none before it.
  var previousText: String? { currentVersion?.base.map { versions[$0].text } }

  /// Version `id` and the ones it was made from, newest first.
  func line(of id: Int?) -> [CommandVersion] {
    Array(sequence(state: id) { next in
      defer { next = next.flatMap { versions[$0].base } }
      return next.map { versions[$0] }
    })
  }

  /// Whether there is a version before the one on screen that can be shown now.
  var canUndo: Bool { isAtRest && (cursor ?? 0) > 0 }
  /// The same for the version after it.
  var canRedo: Bool { isAtRest && cursor.map { $0 < versions.count - 1 } == true }
  var canFlipReading: Bool { state == .ready && currentReading != nil }
  var canRetry: Bool {
    switch state {
    case .failed(.writing), .failed(.busy), .failed(.stopped), .failed(.lock),
         .failed(.outsideScope):
      return unansweredText != nil || failedReread != nil
    default: return false
    }
  }
  /// The locked words the current draft has. Those the user took out by hand are not claimed.
  var lockedPhrases: [String] { phrases(lockedIn: cursor) }
  var canUnlock: Bool { isAtRest }
  var canEdit: Bool { isAtRest && cursor != nil }
  /// Not while a fact is on its way into this draft: a paste now would send the brackets a moment
  /// before it.
  var canPaste: Bool { hasPaste && !isWaitingForPlace && !isLookingUp }
  /// Whether there is something to paste, now or once the app has told where.
  var hasPaste: Bool { isAtRest && pasteText != nil }
  /// Whether the next paste goes to a place the user still has to click.
  var asksForPlace: Bool { hasPaste && placeMismatch != nil }
  /// Whether pasting now would paste the words as spoken, because no draft came of them.
  var pastesAsSpoken: Bool { pasteText != nil && draftCount == 0 }
  var canReopen: Bool {
    switch state {
    // Whatever is on screen: the other drafts come back with it.
    case .closed, .pasted: return unansweredText != nil || versions.contains(where: hasTextToPaste)
    default: return false
    }
  }

  var isPasted: Bool {
    if case .pasted = state { return true }
    return false
  }

  private var isAtRest: Bool {
    switch state {
    case .ready, .failed: return true
    default: return false
    }
  }

  /// What History keeps of a session that ends without a paste: the draft on screen, or the newest
  /// one with text while that is the selected text or an emptied draft.
  var writtenDraft: String? {
    let written = versions.filter { $0.origin != .selection && hasTextToPaste($0) }
    return (written.first { $0.id == cursor } ?? written.last)?.text
  }

  /// The selected text counts from the first draft on: then it is the way back to how it was.
  private func hasTextToPaste(_ version: CommandVersion) -> Bool {
    (version.origin != .selection || draftCount > 0)
      && !version.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// What a paste puts in: the draft on screen, or the words as spoken without one.
  var pasteText: String? {
    if let version = currentVersion, hasTextToPaste(version) { return version.text }
    // An emptied draft is the user's choice; the words behind it are not brought back. And next
    // to drafts, what was said last is a change to one of them.
    return draftCount == 0 ? unansweredText : nil
  }

  // MARK: - Speaking

  /// Makes the selected text version 0. Only before anything was written.
  mutating func setSelection(_ text: String) {
    guard versions.isEmpty, exchanges.isEmpty, state != .closed, !text.isEmpty else { return }
    append(text, origin: .selection)
  }

  /// Starts another turn. False while words are still being transcribed or pasted. An answer
  /// still being written is given up; its words go with the next request.
  mutating func beginTurn() -> Bool {
    switch state {
    case .ready, .failed: break
    case .writing: abandonExchange()
    case .listening, .transcribing, .pasting, .pasted, .closed: return false
    }
    turnID += 1
    if failedReread != nil { hint = nil }
    failedReread = nil
    canExtendHandEdit = false
    pasteProblem = nil
    state = .listening
    return true
  }

  /// The recording ended and is being transcribed.
  mutating func endRecording(turn: Int) {
    guard turn == turnID, state == .listening else { return }
    state = .transcribing
  }

  /// The user gave up this recording. With nothing to go back to, the session closes.
  mutating func cancelRecording() {
    guard state == .listening || state == .transcribing else { return }
    // A transcript still on its way belongs to a turn that no longer exists.
    turnID += 1
    state = restingState ?? .closed
  }

  /// The transcript of `turn`. Returns the ticket to answer it with.
  mutating func receiveTranscript(_ transcript: String, turn: Int) -> CommandTicket? {
    guard turn == turnID, state == .listening || state == .transcribing else { return nil }
    let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
      state = .failed(.noSpeech)
      return nil
    }
    turns.append(CommandTurn(id: turn, transcript: text))
    hasWrittenAgain = false
    return beginWriting(readAs: nil, change: draftChange)
  }

  /// False when that turn is no longer under way.
  @discardableResult
  mutating func transcriptionFailed(turn: Int, isInHistory: Bool) -> Bool {
    guard turn == turnID, state == .listening || state == .transcribing else { return false }
    state = .failed(.transcription(isInHistory: isInHistory))
    return true
  }

  // MARK: - Writing

  mutating func receivePartial(_ draft: String, line: Int? = nil, ticket: CommandTicket) {
    guard isCurrent(ticket) else { return }
    partial = draft
    partialLine = line
  }

  /// What has arrived will not be used, so the draft is shown again.
  mutating func dropPartial(ticket: CommandTicket) {
    guard isCurrent(ticket) else { return }
    partial = nil
    partialLine = nil
  }

  /// Whether the turn still has its one automatic second request.
  var canWriteAgain: Bool { !hasWrittenAgain }

  /// Whether the refused answer to `ticket` may be asked for once more without the user: once a
  /// turn, whatever the reason. Nothing of that answer stays on screen.
  mutating func writeAgain(ticket: CommandTicket) -> Bool {
    guard isCurrent(ticket), !hasWrittenAgain else { return false }
    hasWrittenAgain = true
    lookup?.isCarriedOver = true
    dropPartial(ticket: ticket)
    return true
  }

  /// Whether the answer was used. A late one is not.
  @discardableResult
  mutating func receiveAnswer(_ answer: CommandAnswer, ticket: CommandTicket) -> Bool {
    guard isCurrent(ticket), let index = exchanges.indices.last else { return false }
    var answer = answer
    // A reading the user chose is not the model's to change.
    answer.reading = exchanges[index].readAs ?? answer.reading
    exchanges[index].answer = answer
    for turn in turns.indices { turns[turn].isAnswered = true }
    let base = writingBase
    let held = locks.indices.filter { isInForce(locks[$0], at: base) }
    append(answer.draft, origin: .turn(ticket.turn, reading: answer.reading, base: base))
    placeLookup(answer, ticket: ticket)
    for lock in held where answer.releases.contains(where: locks[lock].isFor) {
      locks[lock].releasedIn.insert(ticket.turn)
    }
    lock(answer.locks, turn: ticket.turn)
    partial = nil
    partialLine = nil
    state = .ready
    return true
  }

  /// The answer was refused. The draft and the words stay as they are. What the turn asked to
  /// keep is kept from now on, although its change did not come about. `named`: the blocks the
  /// refused answers said they would change.
  mutating func refuseAnswer(
    _ refusal: CommandAnswerResolver.Refusal, named: CommandScope? = nil, ticket: CommandTicket
  ) {
    guard isCurrent(ticket) else { return }
    let turns = exchanges.last?.spoken.map(\.id) ?? []
    writingFailed(ticket: ticket)
    func hint(_ kind: CommandExchange.Hint) -> Hint {
      Hint(kind: kind, base: writingBase, named: named, turns: turns)
    }
    switch refusal {
    case .unusable: self.hint = hint(.wholeText)
    case .outsideScope:
      self.hint = hint(.onlyEdits)
      state = .failed(.outsideScope)
    case .brokenLock(let phrases, let asked):
      self.hint = hint(.keepWords)
      state = .failed(.lock(phrases))
      lock(asked, turn: ticket.turn)
    }
  }

  /// `isBusy`: the provider refused the request because of a rate limit.
  mutating func writingFailed(ticket: CommandTicket, isBusy: Bool = false) {
    guard isCurrent(ticket) else { return }
    let failure = State.failed(isBusy ? .busy : .writing)
    if let failed = exchanges.last, failed.change == .reread, let reading = failed.readAs,
       let cursor {
      failedReread = FailedReread(version: cursor, reading: reading, state: failure)
    }
    abandonExchange()
    state = failure
  }

  /// Stops the answer being written and keeps the words.
  mutating func stopWriting() {
    guard state == .writing else { return }
    let wasReread = exchanges.last?.change == .reread
    abandonExchange()
    // Stopping a second reading leaves the draft of the first one.
    state = wasReread ? .ready : .failed(.stopped)
  }

  mutating func retry() -> CommandTicket? {
    guard canRetry else { return nil }
    if let failedReread {
      return beginWriting(readAs: failedReread.reading, change: .reread, rereading: currentTurns)
    }
    return beginWriting(readAs: nil, change: draftChange)
  }

  /// Answers the current version's turn again, read the other way, from the version it was made
  /// from.
  mutating func flipReading() -> CommandTicket? {
    guard canFlipReading, let current = currentReading else { return nil }
    hasWrittenAgain = false
    return beginWriting(
      readAs: (current.reading ?? .instruction).flipped, change: .reread, rereading: currentTurns
    )
  }

  /// Everything the current version answered. Words said while an answer was still being written
  /// were answered together, and a re-read must not lose the ones before the last.
  private var currentTurns: [CommandTurn] {
    guard let turn = currentReading?.turn else { return [] }
    return exchanges.last { $0.answer != nil && $0.spoken.last?.id == turn.id }?.spoken ?? [turn]
  }

  private mutating func beginWriting(
    readAs: CommandReading?, change: CommandExchange.DraftChange, rereading: [CommandTurn]? = nil
  ) -> CommandTicket? {
    let spoken = rereading ?? turns.filter { !$0.isAnswered }
    guard let last = spoken.last else { return nil }
    writingBase = rereading == nil ? cursor : currentVersion?.base
    let ignored: Set<Int> = change == .reread && readAs == .content ? [last.id] : []
    let told = hint?.base == writingBase ? hint : nil
    var hint = told?.kind
    // Said about an answer before; the words that hold now may no longer say so.
    if hint == .onlyEdits, !CommandSpokenCue(turns: spoken.map(\.transcript)).protectsTheRest {
      hint = nil
    }
    exchanges.append(CommandExchange(
      spoken: spoken, readAs: readAs, change: change,
      start: writingBase.map { versions[$0].text }, draftNumber: writingBase.map(number(of:)),
      locks: phrases(lockedIn: writingBase, ignoring: ignored),
      hint: hint, named: told?.turns == spoken.map(\.id) ? told?.named : nil,
      letGo: phrasesLetGo(after: spoken)
    ))
    self.hint = nil
    attempt += 1
    failedReread = nil
    // One search at a time, and this answer may need one.
    lookup = nil
    canExtendHandEdit = false
    pasteProblem = nil
    partial = nil
    partialLine = nil
    state = .writing
    return CommandTicket(turn: last.id, attempt: attempt)
  }

  /// How the draft on screen differs from what the writer last answered.
  private var draftChange: CommandExchange.DraftChange {
    guard let answer = versions.last(where: { $0.turn != nil }), let cursor else { return .none }
    let edits = line(of: cursor).prefix { $0.isHandEdit }.count
    let isLastAnswer = line(of: cursor).dropFirst(edits).first?.id == answer.id
    switch (isLastAnswer, edits > 0) {
    case (true, _):
      guard versions[cursor].text == answer.text else { return .edited }
      return answer.isFilled ? .filled : .none
    // Also when the text is the same: a turn can have changed only what is locked.
    case (false, false): return .wentBack
    case (false, true): return .wentBackAndEdited
    }
  }

  private func isCurrent(_ ticket: CommandTicket) -> Bool {
    state == .writing && ticket.attempt == attempt
  }

  private mutating func abandonExchange() {
    partial = nil
    partialLine = nil
    lookup = nil
    attempt += 1
    // What it was told still holds for the request that takes its place.
    if exchanges.last?.answer == nil {
      hint = exchanges.popLast().flatMap { exchange in
        exchange.hint.map {
          Hint(kind: $0, base: writingBase, named: exchange.named,
               turns: exchange.spoken.map(\.id))
        }
      }
    }
  }

  // MARK: - Locked words

  /// The user takes a lock off in the panel, for every draft.
  mutating func unlock(_ phrase: String) {
    guard canUnlock else { return }
    locks.removeAll { $0.isFor(phrase) }
    letGo.append(LetGo(phrase: phrase, turn: turnID))
  }

  /// The words let go in the panel after `spoken` asked for them. Answering those turns again does
  /// not lock them again; only saying it anew does.
  private func phrasesLetGo(after spoken: [CommandTurn]) -> [String] {
    var phrases: [String] = []
    for released in letGo {
      func isAsked(_ turns: [CommandTurn]) -> Bool {
        CommandSpokenCue(turns: turns.map(\.transcript)).asksToKeep(released.phrase)
      }
      guard isAsked(spoken.filter { $0.id <= released.turn }),
            !isAsked(spoken.filter { $0.id > released.turn }),
            !phrases.contains(released.phrase) else { continue }
      phrases.append(released.phrase)
    }
    return phrases
  }

  private mutating func lock(_ phrases: [String], turn: Int) {
    for phrase in phrases where !phrase.isEmpty {
      let isLocked = locks.contains { $0.isFor(phrase) && isInForce($0, at: cursor) }
      if !isLocked { locks.append(CommandLock(phrase: phrase, turn: turn)) }
    }
  }

  private func isInForce(
    _ lock: CommandLock, at version: Int?, ignoring turns: Set<Int> = []
  ) -> Bool {
    func holds(_ turn: Int) -> Bool { !turns.contains(turn) && self.holds(turn, at: version) }
    return holds(lock.turn) && !lock.releasedIn.contains(where: holds)
  }

  /// Whether what `turn` said about locks holds for this version. A turn speaks for the whole
  /// session, with two exceptions: words that were used as text ask for nothing, and a turn that
  /// did nothing else is one step like any other, so it holds only from its own version on.
  /// Nothing here depends on which versions were looked at.
  private func holds(_ turn: Int, at version: Int?) -> Bool {
    if let own = line(of: version).first(where: { $0.turn == turn }) {
      return own.reading != .content
    }
    guard let last = versions.last(where: { $0.turn == turn }) else { return true }
    return last.reading != .content && !changesNoText(last)
  }

  /// Whether the answer behind the draft on screen did nothing at all: no text is different, and
  /// nothing was kept, let go or saved. The user has to be told, or a long draft looks edited.
  var changedNothing: Bool {
    guard state == .ready, let version = currentVersion, let turn = version.turn,
          changesNoText(version), let exchange = exchanges.last(where: {
            $0.answer != nil && $0.spoken.last?.id == turn
          }), let answer = exchange.answer else { return false }
    // "Change green in line 3, leave the rest alone" wants a change: a lock alone is none, unless
    // the user named words to keep.
    let cue = CommandSpokenCue(turns: exchange.spoken.map(\.transcript))
    let wantsChange = cue.protectsTheRest && cue.asksForMoreThanTheRest
      && cue.namedToStay(in: version.text).isEmpty
    return (answer.locks.isEmpty || wantsChange) && answer.releases.isEmpty
      && answer.remembers == nil
  }

  private func changesNoText(_ version: CommandVersion) -> Bool {
    version.base.map { versions[$0].text.utf8.elementsEqual(version.text.utf8) } == true
  }

  /// The locked words that are in this version, each once.
  private func phrases(lockedIn version: Int?, ignoring turns: Set<Int> = []) -> [String] {
    guard let version else { return [] }
    let text = versions[version].text
    var found: [CommandLock] = []
    for lock in locks where isInForce(lock, at: version, ignoring: turns) {
      guard !found.contains(where: { $0.isFor(lock.phrase) }),
            CommandLockedPhrase.contains(lock.phrase, in: text) else { continue }
      found.append(lock)
    }
    return found.map(\.phrase)
  }

  // MARK: - Looking up a fact

  // A search belongs to the version whose answer left the gap and to what was made from it, not to
  // what is on screen: looking at another draft neither ends it nor loses its result.

  /// Whether a search is under way, for whichever draft.
  var isSearching: Bool { lookup?.state == .searching }

  /// Whether a search is under way for the draft on screen, or for the one being written.
  var isLookingUp: Bool { isSearching && lookup?.gap.map(hasOpenGap) != false }

  /// Whether the fact missing in the draft on screen can be searched for once more.
  var canLookUpAgain: Bool {
    state == .ready && (unfilledLookup == .failed || unfilledLookup == .stopped)
  }

  /// How the search ended whose gap the draft on screen still has open.
  var unfilledLookup: CommandLookup.State? {
    guard let lookup, let gap = lookup.gap, hasOpenGap(gap) else { return nil }
    switch lookup.state {
    // Found, and still open: the same gap a second time, which can be asked for again.
    case .searching, .found: return nil
    case .notFound, .failed, .stopped: return lookup.state
    }
  }

  /// The gaps the writer left that the draft on screen still has, whatever was searched for.
  var writtenGaps: [CommandLookup.Gap] {
    guard let draft else { return [] }
    let line = line(of: cursor)
    return CommandGap.all(in: draft).compactMap { gap in
      // The first that has it; one that came with the selection or was typed is not the writer's.
      line.last { $0.text.contains(gap) }.flatMap { version in
        version.turn.map { _ in CommandLookup.Gap(text: gap, version: version.id) }
      }
    }
  }

  /// The gap a click has searched for: the first, but not again one that nothing was found for.
  /// One search at a time, also not while there is one for another draft.
  var gapToOffer: CommandLookup.Gap? {
    guard state == .ready, !isSearching, !canLookUpAgain else { return nil }
    let given = unfilledLookup == nil ? nil : lookup?.gap
    return writtenGaps.first {
      $0.text != given?.text && !CommandLookupQuery.words(of: $0.text).isEmpty
    }
  }

  /// Whether the writer left a gap that the draft on screen still has.
  var hasWrittenGap: Bool {
    func hasGap(_ text: String) -> Bool { text.contains(CommandAnswerParser.gapStart) }
    return draft.map(hasGap) == true
      && line(of: cursor).contains { $0.turn != nil && hasGap($0.text) }
  }

  /// The pages behind the looked-up facts that the draft on screen still has.
  var sources: [CommandSource] {
    guard let draft else { return [] }
    let filled = facts.filter {
      isMade(cursor, from: $0.version) && $0.wordings.contains(where: draft.contains)
    }
    return filled.flatMap(\.fact.sources).reduce(into: []) { all, one in
      if !all.contains(where: { $0.host == one.host }) { all.append(one) }
    }
  }

  /// The search for `gap` starts for the answer to `ticket`, which is still arriving. One per
  /// answer: a search that the refused answer started goes on if this one lacks the same thing,
  /// and makes way if not.
  mutating func beginLookup(for ticket: CommandTicket, gap: String) -> CommandLookup? {
    guard ticket.attempt == attempt, state == .writing else { return nil }
    if let running = lookup {
      guard running.isCarriedOver else { return nil }
      if CommandGap.isSame(running.words, as: CommandLookupQuery.words(of: gap)) {
        lookup?.isCarriedOver = false
        return nil
      }
    }
    lookup = newLookup(for: ticket, gap: gap)
    return lookup
  }

  /// The same search again, after it failed or was stopped.
  mutating func retryLookup() -> CommandLookup? {
    guard canLookUpAgain, let gap = lookup?.gap else { return nil }
    return search(for: gap)
  }

  /// The search for a gap of the draft on screen.
  mutating func beginLookup(for gap: CommandLookup.Gap) -> CommandLookup? {
    guard state == .ready, !isSearching, writtenGaps.contains(gap) else { return nil }
    return search(for: gap)
  }

  private mutating func search(for gap: CommandLookup.Gap) -> CommandLookup? {
    lookup = newLookup(for: CommandTicket(turn: turnID, attempt: attempt), gap: gap.text)
    lookup?.gap = gap
    return lookup
  }

  private mutating func newLookup(for ticket: CommandTicket, gap: String) -> CommandLookup {
    nextLookupID += 1
    return CommandLookup(
      id: nextLookupID, ticket: ticket, words: CommandLookupQuery.words(of: gap)
    )
  }

  /// The search came to its end. What it found goes into the version with the gap and into those
  /// made from it that still have it, on screen or not, and into no other.
  mutating func finishLookup(_ outcome: CommandLookupOutcome, id: Int) {
    guard var ended = lookup, ended.id == id, ended.state == .searching,
          let gap = ended.gap else { return }
    switch outcome {
    case .notFound: ended.state = .notFound
    case .failed: ended.state = .failed
    case .found(let fact):
      // All of them first: which words are locked in one can depend on the text of another.
      let texts = versions.indices.compactMap { version -> (version: Int, text: String)? in
        guard isMade(version, from: gap.version) else { return nil }
        return filled(versions[version].text, gap: gap.text, with: fact, in: version)
          .map { (version, $0) }
      }
      let wordings = texts.map {
        CommandGap.wording(of: fact.text, for: gap.text, in: versions[$0.version].text)
      }
      for (version, text) in texts {
        versions[version].text = text
        versions[version].isFilled = true
      }
      ended.state = texts.isEmpty ? .notFound : .found(fact)
      if !texts.isEmpty {
        facts.append(FilledFact(fact: fact, version: gap.version, wordings: Set(wordings)))
      }
    }
    lookup = ended
  }

  /// The user gives the search up that the draft on screen waits for.
  mutating func stopLookup() {
    guard state != .writing, isLookingUp else { return }
    lookup?.state = .stopped
  }

  /// Ties the search to the gap it was started for. When the finished answer does not have that
  /// one, the search ends: what it finds belongs nowhere else.
  private mutating func placeLookup(_ answer: CommandAnswer, ticket: CommandTicket) {
    guard let search = lookup, search.ticket == ticket else { return }
    let gaps = CommandGap.allNew(in: answer.draft, since: writingBase.map { versions[$0].text })
    if let cursor, let gap = gaps.first(where: {
      CommandGap.isSame(search.words, as: CommandLookupQuery.words(of: $0))
    }) {
      lookup?.gap = CommandLookup.Gap(text: gap, version: cursor)
    } else {
      lookup = nil
    }
  }

  /// `draft` with the fact in place of the gap, unless that would touch what `version` has locked.
  private func filled(
    _ draft: String, gap: String, with fact: CommandFact, in version: Int
  ) -> String? {
    CommandGap.filling(gap, with: fact.text, in: draft, keeping: phrases(lockedIn: version))
  }

  /// What was typed in the draft on screen, when that was before it had shown the fact.
  private func refilled(_ draft: String) -> String {
    guard let lookup, let gap = lookup.gap, case .found(let fact) = lookup.state,
          let cursor, isMade(cursor, from: gap.version) else { return draft }
    return filled(draft, gap: gap.text, with: fact, in: cursor) ?? draft
  }

  /// Whether the draft on screen is the one that was left with `gap`, or made from it, and still
  /// has it.
  private func hasOpenGap(_ gap: CommandLookup.Gap) -> Bool {
    isMade(cursor, from: gap.version) && draft?.contains(gap.text) == true
  }

  /// Whether `version` is `origin` or was made from it.
  private func isMade(_ version: Int?, from origin: Int) -> Bool {
    line(of: version).contains { $0.id == origin }
  }

  // MARK: - What was read for the writer

  mutating func add(_ reference: CommandReference) {
    guard state != .closed else { return }
    references.removeAll { $0.kind == reference.kind }
    references.append(reference)
  }

  var canRemoveReferences: Bool {
    switch state {
    case .pasting, .pasted, .closed: return false
    default: return true
    }
  }

  /// The user takes it out: no later request has it.
  mutating func removeReference(_ kind: CommandReference.Kind) {
    guard canRemoveReferences else { return }
    references.removeAll { $0.kind == kind }
  }

  // MARK: - Versions

  /// Shows the version before the one on screen. Only looks: nothing else changes, and stepping
  /// back again brings everything back as it was.
  mutating func undo() {
    guard canUndo, let cursor else { return }
    move(to: cursor - 1)
  }

  /// Shows the version after the one on screen.
  mutating func redo() {
    guard canRedo, let cursor else { return }
    move(to: cursor + 1)
  }

  /// The user's own typing. One stretch of typing is one version. `pasting` when the change was
  /// pasted or dropped in.
  mutating func edit(_ text: String, pasting: Bool = false) {
    // Typed into a text that had not shown the fact yet.
    let text = refilled(text)
    guard canEdit, let cursor, versions[cursor].text != text else { return }
    let wasLookingUp = isLookingUp
    if canExtendHandEdit, versions[cursor].isHandEdit {
      versions[cursor].text = text
    } else {
      append(text, origin: .hand(base: cursor))
      canExtendHandEdit = true
    }
    if pasting, let shown = self.cursor { versions[shown].hasPastedText = true }
    // The user typed over the gap: the fact is not wanted any more.
    if wasLookingUp, !isLookingUp { lookup = nil }
  }

  private mutating func move(to index: Int) {
    if failedReread != nil, failedReread?.version == cursor {
      failedReread?.state = state
      state = .ready
    }
    cursor = index
    if let failedReread, failedReread.version == index { state = failedReread.state }
    canExtendHandEdit = false
  }

  /// Adds a version at the end and shows it.
  private mutating func append(_ text: String, origin: CommandVersion.Origin) {
    versions.append(CommandVersion(id: versions.count, text: text, origin: origin))
    move(to: versions.count - 1)
  }

  // MARK: - Pasting and closing

  /// Allows one paste of the current text. Nil while writing, and until the outcome of the paste
  /// before it is known.
  mutating func beginPaste() -> Paste? {
    guard canPaste, let text = pasteText else { return nil }
    stateBeforePaste = state
    pasteProblem = nil
    canExtendHandEdit = false
    state = .pasting
    return Paste(text: text, here: placeMismatch != nil)
  }

  mutating func finishPaste(_ outcome: PasteOutcome) {
    guard state == .pasting else { return }
    switch outcome {
    case .confirmed, .unconfirmed:
      state = .pasted(confirmed: outcome == .confirmed)
      // One that ran for another draft.
      if isSearching { lookup = nil }
    case .refused(let mismatch):
      placeMismatch = mismatch
      state = stateBeforePaste
    case .notSent(let problem):
      pasteProblem = problem
      state = stateBeforePaste
    }
  }

  /// Ends the session. A paste already handed over still reports its outcome.
  mutating func close() {
    guard state != .pasting else { return }
    if state == .writing { abandonExchange() }
    if isSearching { lookup = nil }
    turnID += 1
    canExtendHandEdit = false
    if isPasted { return }
    state = .closed
  }

  /// Brings a closed or pasted session back. What was pasted already is only pasted again where
  /// the user puts the cursor.
  mutating func reopen() -> Bool {
    guard canReopen, let restingState else { return false }
    if case .pasted(let confirmed) = state {
      placeMismatch = confirmed ? .alreadyPasted : .pasteAttempted
    }
    // What went wrong with a second reading before that is over.
    if failedReread != nil { hint = nil }
    failedReread = nil
    pasteProblem = nil
    state = restingState
    return true
  }

  // MARK: - Keeping it for later

  /// What is stored of a session: what was said and every draft. Not what was read for it, and
  /// nothing that was under way.
  struct Kept: Codable, Equatable, Sendable {
    fileprivate(set) var turns: [CommandTurn]
    fileprivate(set) var versions: [CommandVersion]
    fileprivate(set) var exchanges: [CommandExchange]
    fileprivate(set) var locks: [CommandLock]
    fileprivate(set) var letGo: [LetGo]
    fileprivate(set) var facts: [FilledFact]
  }

  var kept: Kept {
    Kept(
      turns: turns, versions: versions, exchanges: exchanges.filter { $0.answer != nil },
      locks: locks, letGo: letGo, facts: facts
    )
  }

  init() {}

  /// A session from an earlier day, with its last draft on screen. Its place is gone, so it is
  /// only pasted where the user puts the cursor. Nil when what was stored does not fit together.
  init?(kept: Kept) {
    let drafts = kept.versions.indices
    let isSound = kept.versions.enumerated().allSatisfy { index, version in
      version.id == index && version.base.map { (0..<index).contains($0) } != false
    } && kept.exchanges.allSatisfy { $0.answer != nil && !$0.spoken.isEmpty }
      && kept.facts.allSatisfy { drafts.contains($0.version) }
      && kept.facts.flatMap(\.fact.sources).allSatisfy {
        CommandSource(address: $0.url.absoluteString, title: $0.title) != nil
      }
    guard isSound else { return nil }
    turns = kept.turns
    versions = kept.versions
    exchanges = kept.exchanges
    locks = kept.locks
    letGo = kept.letGo
    facts = kept.facts
    cursor = drafts.last
    turnID = (kept.turns.map(\.id).max() ?? 0) + 1
    placeMismatch = .earlierSession
    guard let restingState else { return nil }
    state = restingState
  }

  /// Where the session stands with nothing in progress; nil when it holds nothing.
  private var restingState: State? {
    if unansweredText != nil { return .failed(.stopped) }
    return turns.isEmpty && !versions.contains(where: hasTextToPaste) ? nil : .ready
  }
}

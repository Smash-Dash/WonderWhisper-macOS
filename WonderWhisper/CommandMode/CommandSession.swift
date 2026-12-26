import Foundation

/// One Command Mode session: what was said, every version of the draft, and what may happen next.
/// Pure state. Recording, the writer and the paste report back with the ticket or turn they were
/// started for, and anything that is no longer current changes nothing.
struct CommandSession: Equatable, Sendable {
  enum Failure: Equatable, Sendable {
    /// The recording could not be transcribed. `isInHistory`: it can be tried again from there.
    case transcription(isInHistory: Bool)
    /// Nothing was said.
    case noSpeech
    /// The writer failed. The words are kept.
    case writing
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
  /// The session was opened again and the app does not tell its place yet.
  var isWaitingForPlace = false
  /// Words the user asked to keep, also those let go again.
  private var locks: [CommandLock] = []
  /// Turns whose locks do not count: read as text after all, or undone when they did nothing else.
  private var undoneTurns: Set<Int> = []

  private var cursor: Int?
  private var turnID = 1
  private var attempt = 0
  private var nextVersionID = 0
  private var canExtendHandEdit = false
  /// The version the running request starts from.
  private var writingBase: Int?
  /// The reading asked for by a re-read that failed. Its words were answered before, so nothing
  /// else says that there is something to try again.
  private var failedReread: CommandReading?
  /// What the next request tells the writer about its last answer.
  private var hint: CommandExchange.Hint?
  /// Whether the turn has had its one automatic second request. "Try again" does not bring it back.
  private var hasWrittenAgain = false
  /// The state a paste started in, which a paste that was not sent returns to.
  private var stateBeforePaste = State.ready

  // MARK: - Reading the session

  var currentVersion: CommandVersion? { cursor.map { versions[$0] } }
  var draft: String? { currentVersion?.text }
  var hasSelection: Bool { versions.first?.origin == .selection }
  /// The turn being recorded or worked on.
  var currentTurn: Int { turnID }

  /// The number the panel shows; nil without a draft and for the untouched selection.
  var draftNumber: Int? {
    guard let cursor, versions[cursor].origin != .selection else { return nil }
    return hasSelection ? cursor : cursor + 1
  }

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
  var previousText: String? {
    guard let cursor else { return nil }
    if case .turn(_, _, let base) = versions[cursor].origin {
      return base.flatMap { id in versions.first { $0.id == id }?.text }
    }
    return cursor > 0 ? versions[cursor - 1].text : nil
  }

  var canUndo: Bool { isAtRest && (cursor ?? 0) > 0 }
  var canRedo: Bool { isAtRest && cursor.map { $0 < versions.count - 1 } == true }
  var canFlipReading: Bool { state == .ready && currentReading != nil }
  var canRetry: Bool {
    switch state {
    case .failed(.writing), .failed(.stopped), .failed(.lock), .failed(.outsideScope):
      return unansweredText != nil || failedReread != nil
    default: return false
    }
  }
  /// The locked words the current draft has. Those the user took out by hand are not claimed.
  var lockedPhrases: [String] { draft.map { phrases(lockedIn: $0) } ?? [] }
  var canUnlock: Bool { isAtRest }
  var canEdit: Bool { isAtRest && cursor != nil }
  var canPaste: Bool { hasPaste && !isWaitingForPlace }
  /// Whether there is something to paste, now or once the app has told where.
  var hasPaste: Bool { isAtRest && pasteText != nil }
  /// Whether the next paste goes to a place the user still has to click.
  var asksForPlace: Bool { hasPaste && placeMismatch != nil }
  /// Whether pasting now would paste the words as spoken, because no draft came of them.
  var pastesAsSpoken: Bool { pasteText != nil && writtenDraft == nil }
  var canReopen: Bool {
    switch state {
    case .closed, .pasted: return pasteText != nil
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

  /// The current draft, unless it is empty or still the untouched selection.
  var writtenDraft: String? {
    guard let version = currentVersion, version.origin != .selection,
          !version.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return version.text
  }

  private var pasteText: String? {
    if let writtenDraft { return writtenDraft }
    // An emptied draft is the user's choice; the words behind it are not brought back.
    guard cursor == nil || currentVersion?.origin == .selection else { return nil }
    return unansweredText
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

  /// Whether the refused answer to `ticket` may be asked for once more without the user: once a
  /// turn, whatever the reason. What has arrived stays on screen until the new answer does.
  mutating func writeAgain(ticket: CommandTicket) -> Bool {
    guard isCurrent(ticket), !hasWrittenAgain else { return false }
    hasWrittenAgain = true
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
    let isReread = exchanges[index].change == .reread
    append(answer.draft, origin: .turn(ticket.turn, reading: answer.reading, base: base))
    if isReread {
      // The same words, read as text, ask for nothing.
      if answer.reading == .content {
        undoneTurns.insert(ticket.turn)
      } else {
        undoneTurns.remove(ticket.turn)
      }
    }
    for lock in locks.indices where answer.releases.contains(locks[lock].phrase) {
      locks[lock].releasedIn = ticket.turn
    }
    lock(answer.locks, turn: ticket.turn)
    partial = nil
    partialLine = nil
    state = .ready
    return true
  }

  /// The answer was refused. The draft and the words stay as they are. What the turn asked to
  /// keep is kept from now on, although its change did not come about.
  mutating func refuseAnswer(
    _ refusal: CommandAnswerResolver.Refusal, ticket: CommandTicket
  ) {
    guard isCurrent(ticket) else { return }
    writingFailed(ticket: ticket)
    switch refusal {
    case .unusable: hint = .wholeText
    case .outsideScope:
      hint = .onlyEdits
      state = .failed(.outsideScope)
    case .brokenLock(let phrases, let asked):
      hint = .keepWords
      state = .failed(.lock(phrases))
      lock(asked, turn: ticket.turn)
    }
  }

  mutating func writingFailed(ticket: CommandTicket) {
    guard isCurrent(ticket) else { return }
    if let failed = exchanges.last, failed.change == .reread { failedReread = failed.readAs }
    abandonExchange()
    state = .failed(.writing)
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
      return beginWriting(readAs: failedReread, change: .reread, rereading: currentTurns)
    }
    return beginWriting(readAs: nil, change: draftChange)
  }

  /// Answers the current version's turn again, read the other way, from the version before it.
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
    if rereading != nil, case .turn(_, _, let base) = currentVersion?.origin {
      writingBase = base
    } else {
      writingBase = currentVersion?.id
    }
    let start = writingBase.flatMap { id in versions.first { $0.id == id }?.text }
    let ignored: Set<Int> = change == .reread && readAs == .content ? [last.id] : []
    exchanges.append(CommandExchange(
      spoken: spoken, readAs: readAs, change: change, start: start,
      draftNumber: writingBase.map { $0 + 1 },
      locks: start.map { phrases(lockedIn: $0, ignoring: ignored) } ?? [], hint: hint
    ))
    hint = nil
    attempt += 1
    failedReread = nil
    canExtendHandEdit = false
    pasteProblem = nil
    partial = nil
    partialLine = nil
    state = .writing
    return CommandTicket(turn: last.id, attempt: attempt)
  }

  /// How the draft differs from what the writer last answered.
  private var draftChange: CommandExchange.DraftChange {
    guard let answer = exchanges.last(where: { $0.answer != nil })?.answer,
          let version = currentVersion, version.text != answer.draft else { return .none }
    return version.origin == .hand ? .edited : .undone
  }

  private func isCurrent(_ ticket: CommandTicket) -> Bool {
    state == .writing && ticket.attempt == attempt
  }

  private mutating func abandonExchange() {
    partial = nil
    partialLine = nil
    attempt += 1
    // What it was told still holds for the request that takes its place.
    if exchanges.last?.answer == nil { hint = exchanges.popLast()?.hint }
  }

  // MARK: - Locked words

  /// The user takes a lock off in the panel.
  mutating func unlock(_ phrase: String) {
    guard canUnlock else { return }
    locks.removeAll { $0.phrase == phrase }
  }

  private mutating func lock(_ phrases: [String], turn: Int) {
    for phrase in phrases where !phrase.isEmpty {
      guard !locksInForce().contains(where: { $0.phrase == phrase }) else { continue }
      locks.removeAll { $0.phrase == phrase }
      locks.append(CommandLock(phrase: phrase, turn: turn))
    }
  }

  private func locksInForce(ignoring turns: Set<Int> = []) -> [CommandLock] {
    let undone = undoneTurns.union(turns)
    return locks.filter { lock in
      !undone.contains(lock.turn) && lock.releasedIn.map(undone.contains) != false
    }
  }

  private func phrases(lockedIn draft: String, ignoring turns: Set<Int> = []) -> [String] {
    locksInForce(ignoring: turns).map(\.phrase)
      .filter { CommandLockedPhrase.contains($0, in: draft) }
  }

  /// The turn behind version `index` when all it did was to lock or let go of words.
  private func lockOnlyTurn(at index: Int) -> Int? {
    guard index > 0, case .turn(let id, let reading, _) = versions[index].origin,
          reading != .content,
          versions[index].text.utf8.elementsEqual(versions[index - 1].text.utf8) else { return nil }
    return id
  }

  // MARK: - Versions

  mutating func undo() {
    guard canUndo, let cursor else { return }
    if let turn = lockOnlyTurn(at: cursor) { undoneTurns.insert(turn) }
    move(to: cursor - 1)
  }

  mutating func redo() {
    guard canRedo, let cursor else { return }
    move(to: cursor + 1)
    if let turn = lockOnlyTurn(at: cursor + 1) { undoneTurns.remove(turn) }
  }

  /// The user's own typing. One stretch of typing is one version.
  mutating func edit(_ text: String) {
    guard canEdit, let cursor, versions[cursor].text != text else { return }
    if canExtendHandEdit, versions[cursor].origin == .hand {
      versions[cursor].text = text
    } else {
      append(text, origin: .hand)
      canExtendHandEdit = true
    }
  }

  private mutating func move(to index: Int) {
    cursor = index
    hint = nil
    // The re-read was of a version that is no longer the current one.
    if failedReread != nil {
      failedReread = nil
      state = .ready
    }
    canExtendHandEdit = false
  }

  /// Adds a version after the current one. Versions that were undone are gone.
  private mutating func append(_ text: String, origin: CommandVersion.Origin) {
    if let cursor { versions.removeSubrange((cursor + 1)...) }
    versions.append(CommandVersion(id: nextVersionID, text: text, origin: origin))
    nextVersionID += 1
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
    case .confirmed: state = .pasted(confirmed: true)
    case .unconfirmed: state = .pasted(confirmed: false)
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
    pasteProblem = nil
    state = restingState
    return true
  }

  /// Where the session stands with nothing in progress; nil when it holds nothing.
  private var restingState: State? {
    if unansweredText != nil { return .failed(.stopped) }
    return writtenDraft == nil && turns.isEmpty ? nil : .ready
  }
}

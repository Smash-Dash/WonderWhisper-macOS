import AppKit
import Foundation
import Observation

/// Runs Command Mode sessions: takes turns from the recording path, asks the writer, and hands
/// the draft to the paste. One session at a time; the last one can be opened again until the app
/// quits. `CommandSession` decides what is allowed, this carries it out.
@MainActor
@Observable
final class CommandModeController {
  enum TurnStart: Equatable {
    /// Opens a session: the place, the selection and the context are read.
    case first
    /// Another turn of the open session: nothing is read again.
    case next
  }

  /// What was read of the place when the session started.
  fileprivate struct Reading: @unchecked Sendable {
    let place: CommandPlace
    /// The selection exactly as it is in the app, with the spaces around it.
    let selection: String?
    let field: ActiveTextFieldContext?
  }

  /// What belongs to one session besides its state. Work still under way for another session is
  /// recognised by its run not being the current one.
  @ObservationIgnored private var run = Run()
  fileprivate final class Run {
    var target: ContextTarget?
    /// Keeps the target describing its windows while the session is open.
    var exposure = CommandExposure()
    var place: Task<CommandPlace, Never>?
    var reading: Task<Reading, Never>?
    /// Whether the user keeps this app out of what the writer may know.
    var isExcluded = false
    var surroundings: CommandSurroundings?
    var notes: Task<String, Never>?
    var search: Search?
    var selection: String?
    var context = CommandContext()
    var hasContext = false
    var writing: Task<Void, Never>?
    var record = CommandHistoryRecord(transcript: "", output: "")
    /// What its entries in History were made from. The same draft can go to different places with
    /// and without the spaces that were around the selection.
    var saved: [(transcript: String, draft: String)] = []
    var timings: CommandTurnTimings?
    var pastedNotice: Task<Void, Never>?
    /// Names the session on disk and in what is learnt from it, also on another day.
    var sessionID = UUID()
    /// Everything that was read for it, so that none of it is told to the learning step.
    var read: [String] = []
    var pasted: CommandStoredSession.Pasted?
    var learntVersions = 0
    /// What is on disk of it.
    var stored: CommandStoredSession?
    /// Opened from the list: its app and window are not there, only what was kept.
    var isFromEarlier = false
    /// A turn of it was started with the model inside the app. From then on nothing of it goes to
    /// another model, whatever is chosen in Settings.
    var isPrivate = false
  }

  /// A web lookup under way.
  fileprivate struct Search {
    let lookup: Int
    var task: Task<Void, Never>?
    /// What it found while the draft it is for was still being written.
    var outcome: CommandLookupOutcome?
  }

  /// Names one recording: which session it belongs to and which turn it is there. What arrives
  /// for it later says so with this, because a later session counts its turns from 1 again.
  struct Turn {
    fileprivate let run: Run
    fileprivate let number: Int
  }

  private(set) var session: CommandSession? {
    didSet { cancelSearchNobodyWaitsFor() }
  }
  /// Counts the sessions since launch, so that the panel can tell a new one.
  @ObservationIgnored private(set) var sessionNumber = 0
  /// Whether the panel is on screen.
  private(set) var isPresented = false
  private(set) var windowTitle: String?
  /// The words as they are heard, from engines that have a preview.
  private(set) var liveText = ""
  /// The list of earlier sessions.
  let recent: CommandRecentSessions
  /// What Command Mode remembers, as this session uses it.
  var memory: CommandMemoryUse? { services.memory }

  /// Ends the recording under way; it then calls `cancelTurn`.
  @ObservationIgnored var cancelRecording: () -> Void = {}
  @ObservationIgnored weak var panel: (any CommandPanelPresenting)?
  @ObservationIgnored private let services: CommandModeServices
  /// What is on its way into History.
  @ObservationIgnored private var storing: Task<Void, Never>?
  /// How long the app behind the panel gets to have the keyboard back before it is asked where
  /// its focus is.
  @ObservationIgnored private let focusSettle: TimeInterval
  /// How long the pasted text is looked for before the paste counts as not confirmed.
  @ObservationIgnored private let readBackLimit: TimeInterval
  /// How long an app that exposes nothing gets to do so once it was asked to. An Electron app
  /// takes 2 seconds, the first time after it was started; Chrome takes that every time.
  @ObservationIgnored private let exposureLimit: TimeInterval
  /// How long an app that cannot be asked is read again. Safari finds nothing on the first read
  /// after it was started, which wakes it: it answers about 25 ms later. With an app that never
  /// tells anything only a command that is spoken and transcribed within this time has to wait.
  /// Short, because another field clicked meanwhile would be taken for the start.
  @ObservationIgnored private let wakeLimit: TimeInterval
  /// How long the panel says that a paste could not be confirmed.
  @ObservationIgnored private let noticeTime: TimeInterval
  /// How long typed keys wait for the text to show up in the field, and how long in an app that
  /// does not show it. An app has the paste by then, but some let a key overtake it.
  static let keyWait: TimeInterval = 0.3
  static let blindKeyWait: TimeInterval = 0.1

  init(
    services: CommandModeServices, focusSettle: TimeInterval = 0.05,
    readBackLimit: TimeInterval = 0.8, exposureLimit: TimeInterval = 2.5,
    wakeLimit: TimeInterval = 0.2, noticeTime: TimeInterval = 4
  ) {
    self.services = services
    recent = CommandRecentSessions(archive: services.sessions)
    self.focusSettle = focusSettle
    self.readBackLimit = readBackLimit
    self.exposureLimit = exposureLimit
    self.wakeLimit = wakeLimit
    self.noticeTime = noticeTime
  }

  var target: ContextTarget? { run.target }
  /// What is read around the field while the first turn is spoken. No turn waits for it; tests do.
  var readingSurroundings: Task<Void, Never>? { run.surroundings?.reading }
  /// Whether the app of this session may be read for more than its selection.
  var mayReadContext: Bool { !run.isExcluded }
  /// Of the turn that is being transcribed or written.
  var timings: CommandTurnTimings? { run.timings }
  var canReopen: Bool { session?.canReopen == true }
  /// Whether a session is listening, so that the panel stands in for the recording bar.
  var isListening: Bool { session?.state == .listening }

  // MARK: - Turns, from the recording path

  /// The Command key went down. Nil when a turn cannot start now. The place is frozen here,
  /// before anything can move.
  func beginTurn() -> TurnStart? {
    if let old = session, old.state != .closed, !old.isPasted {
      dropContextOfExcludedApp()
      guard var open = session else { return nil }
      guard open.beginTurn() else { return nil }
      keepPrivateIfChosen()
      run.writing?.cancel()
      session = open
      liveText = ""
      recent.close()
      memory?.beginTurn()
      present()
      return .next
    }
    guard let target = services.target() else { return nil }
    run.pastedNotice?.cancel()
    run.exposure.end()
    let run = Run()
    run.target = target
    run.isExcluded = services.preferences().excludes(target.bundleID)
    run.record.target = target
    run.place = exposedPlace(of: target, during: run.exposure, wakeLimit: wakeLimit)
    self.run = run
    keepPrivateIfChosen()
    recent.close()
    memory?.beginSession()
    session = CommandSession()
    sessionNumber += 1
    windowTitle = target.window?.title
    liveText = ""
    present()
    return .first
  }

  /// Settles at the key-down, and again before a request, that the session stays on this Mac.
  private func keepPrivateIfChosen() {
    if services.writerSettings().gateway == .thisMac { run.isPrivate = true }
  }

  /// What every request of the session goes out with. Nothing else here may read the choice in
  /// Settings: it can have changed since the words were spoken.
  var writerSettings: CommandLLMSettings { writerSettings(for: run) }

  private func writerSettings(for run: Run) -> CommandLLMSettings {
    let chosen = services.writerSettings()
    return run.isPrivate ? chosen.onThisMac : chosen
  }

  /// The place in `target` now. An app that tells nothing of it is asked to, and gets a moment.
  /// One that cannot be asked gets a shorter one: the reading itself may have woken it.
  private func exposedPlace(
    of target: ContextTarget, during exposure: CommandExposure, wakeLimit: TimeInterval
  ) -> Task<CommandPlace, Never> {
    let readPlace = services.place
    let askToExpose = services.askToExpose
    let exposureLimit = exposureLimit
    return Task.detached(priority: .userInitiated) {
      exposure.waitForEarlierEnds()
      let place = readPlace(target.processIdentifier)
      guard case .notExposed = place.field else { return place }
      let limit = exposure.ask { askToExpose(target) } ? exposureLimit : wakeLimit
      let deadline = DictationClock.now() + limit
      while DictationClock.now() < deadline, !exposure.hasEnded {
        try? await Task.sleep(nanoseconds: UInt64(limit / 25 * 1_000_000_000))
        let later = readPlace(target.processIdentifier)
        guard later.isSameWindow(as: place) else { break }
        if case .notExposed = later.field { continue }
        return later
      }
      return place
    }
  }

  /// The recorder runs: what the session knows about its place can be read. Not earlier, because
  /// the copy that reads some selections must not meet the reading of the clipboard. Not at all
  /// when Escape has closed the session while the recorder was starting.
  func recordingStarted() {
    let run = run
    guard isListening, run.reading == nil, let target = run.target, let place = run.place else {
      return
    }
    let selectedText = services.selectedText
    let preferences = services.preferences()
    let fieldText = preferences.readsFieldText && !run.isExcluded
      ? services.fieldText : { _ in nil }
    run.reading = Task.detached(priority: .userInitiated) {
      let place = await place.value
      var selection: String?
      switch place.selection {
      case .text(let text, _): selection = text
      case .none: break
      case .unreadable: selection = Task.isCancelled ? nil : selectedText(target)
      }
      if selection?.contains(where: { !$0.isWhitespace }) != true { selection = nil }
      let field = selection == nil && !Task.isCancelled ? fieldText(target) : nil
      return Reading(place: place, selection: selection, field: field)
    }
    if preferences.readsScreen, !run.isExcluded {
      let reading = run.reading
      run.surroundings = CommandSurroundings(
        of: target, in: { await reading?.value.place }, chat: services.messages(target),
        windowText: services.windowText
      )
    }
    Task {
      let reading = await run.reading?.value
      if run === self.run, let title = reading?.place.windowTitle { windowTitle = title }
    }
  }

  func hear(_ text: String) {
    if isListening { liveText = text }
  }

  /// The key was released.
  func recordingStopped(keyUp: TimeInterval) {
    guard var open = session, open.state == .listening else { return }
    open.endRecording(turn: open.currentTurn)
    session = open
    run.timings = CommandTurnTimings(
      turn: open.currentTurn, keyUp: keyUp, panel: DictationClock.now()
    )
    takeKeyboardWhenRead()
  }

  /// Escape, or a stop that recorded nothing.
  func cancelTurn() {
    guard var open = session else { return }
    open.cancelRecording()
    session = open
    guard open.state == .closed else { return }
    run.exposure.end()
    run.reading?.cancel()
    run.surroundings?.cancel()
    dismiss()
  }

  /// `turn` is the one `currentTurn` named when its recording stopped.
  func transcriptionFailed(turn: Turn, isInHistory: Bool) {
    guard turn.run === run, session?.transcriptionFailed(
      turn: turn.number, isInHistory: isInHistory
    ) == true else { return }
    logTimings("transcriptionFailed")
  }

  var currentTurn: Turn { Turn(run: run, number: session?.currentTurn ?? 0) }

  func receive(_ result: DictationController.TranscriptionOnlyResult, turn: Turn) async {
    let run = turn.run
    // They can be those of a later turn by now.
    if run.timings?.turn == turn.number { run.timings?.transcript = DictationClock.now() }
    let hasWords = result.transcript.rangeOfCharacter(from: .alphanumerics) != nil
    let reading = await run.reading?.value
    // A recording without words leaves it for the next one.
    let surroundings = hasWords ? run.surroundings?.take() : nil
    let notes = hasWords ? await readNotes(for: result.transcript, turn: turn) : nil
    let earlier = hasWords ? await findEarlierDraft(for: result.transcript, turn: turn) : nil
    guard run === self.run, var open = session, open.currentTurn == turn.number,
          open.state == .transcribing else {
      // Closed or cancelled meanwhile. The session is not brought back, but the words are kept.
      if hasWords {
        store(services.save(record(of: result, target: run.target)))
      } else {
        discard(result.fileURL)
      }
      return
    }
    guard hasWords else {
      _ = open.receiveTranscript("", turn: turn.number)
      session = open
      var record = record(of: result, target: run.target)
      record.captureOutcome = result.isSilent ? .silent : .transcriptionFailed
      store(services.save(record))
      logTimings("noSpeech")
      return
    }
    if !run.hasContext {
      run.hasContext = true
      run.selection = reading?.selection
      if let selection = reading?.selection {
        open.setSelection(selection.trimmingCharacters(in: .whitespacesAndNewlines))
      }
      run.context = CommandContext(vocabulary: services.preferences().vocabulary)
      if !run.isExcluded {
        run.context.appName = run.target?.appName
        // A password field, or no word of what has the focus: nothing around it is passed on.
        if case .element? = reading?.place.field {
          run.context.fieldText = reading?.field?.text
          run.context.fieldCursor = reading?.field?.cursorLocation
          run.context.screenTerms = result.screenContext
          run.context.clipboardText = result.clipboardText
        }
      }
      run.record.selectedText = reading?.selection
      run.record.fieldText = run.context.fieldText
      run.record.screenTerms = run.context.screenTerms
      run.read += [
        run.selection, run.context.fieldText, run.context.screenTerms, run.context.clipboardText,
        windowTitle
      ].compactMap { $0 }
    }
    if let surroundings { open.add(surroundings) }
    run.surroundings = nil
    if let notes { open.add(CommandReference(kind: .notes, text: notes, turn: turn.number)) }
    if let earlier {
      open.add(CommandReference(kind: .earlierDraft, text: earlier, turn: turn.number))
    }
    run.read += open.references.map(\.text)
    // History can transcribe an entry again from its recording, which then has to hold every
    // word of it. With a second turn neither recording does.
    if open.turns.isEmpty {
      run.record.recording = result.fileURL
    } else {
      discard(run.record.recording)
      discard(result.fileURL)
      run.record.recording = nil
    }
    run.record.transcriptionModel = result.transcriptionModel
    run.record.transcriptionSeconds =
      (run.record.transcriptionSeconds ?? 0) + result.transcriptionSeconds
    let ticket = open.receiveTranscript(result.transcript, turn: turn.number)
    session = open
    if let ticket { write(ticket) }
  }

  /// What the user's notes hold for a turn that asks for them; nil for every other turn.
  private func readNotes(for transcript: String, turn: Turn) async -> String? {
    guard turn.run === run, session?.currentTurn == turn.number, session?.state == .transcribing,
          CommandSpokenCue(transcript).asksForNotes, let reader = services.notes() else {
      return nil
    }
    let task = Task { await reader.read(for: transcript) }
    turn.run.notes = task
    return await task.value
  }

  /// The pasted draft a turn asks for one like; nil for every other turn.
  private func findEarlierDraft(for transcript: String, turn: Turn) async -> String? {
    guard turn.run === run, session?.currentTurn == turn.number, session?.state == .transcribing,
          CommandSpokenCue(transcript).asksForEarlierDraft, let sessions = services.sessions else {
      return nil
    }
    return await sessions.earlierDraft(
      for: transcript, preferences: services.preferences(), includesPrivate: turn.run.isPrivate
    )
  }

  // MARK: - Writing

  /// The user can exclude the app while its session goes on. What was read of it before is not
  /// sent again, and nothing more is read.
  private func dropContextOfExcludedApp() {
    guard !run.isExcluded, services.preferences().excludes(run.target?.bundleID) else { return }
    run.isExcluded = true
    run.surroundings?.cancel()
    run.surroundings = nil
    run.context = CommandContext(vocabulary: run.context.vocabulary)
    run.record.fieldText = nil
    run.record.screenTerms = nil
    session?.removeReference(.windowText)
    session?.removeReference(.messages)
  }

  private func write(_ ticket: CommandTicket) {
    dropContextOfExcludedApp()
    guard let open = session, let exchange = open.exchanges.last else { return }
    let run = run
    let preferences = services.preferences()
    keepPrivateIfChosen()
    let settings = writerSettings
    func messages(
      _ references: [CommandReference], _ memories: [String]
    ) -> [CommandPrompt.Message] {
      CommandPrompt.messages(
        context: run.context, customRules: preferences.customRules,
        americanSpelling: preferences.usesAmericanSpelling, memories: memories,
        references: references, exchanges: open.exchanges
      )
    }
    let memories = memory?.memories(for: run.target?.bundleID).map(\.statement) ?? []
    let request = messages(open.references, memories)
    // Other people's messages and the user's notes are not copied into History, and neither is a
    // memory: deleting everything has to leave none behind.
    run.record.messages = open.references.isEmpty && memories.isEmpty ? request : messages([], [])
    run.record.writerModel = settings.model
    let resolver = CommandAnswerResolver(exchange, spellingRules: preferences.spellingRules)
    run.timings?.request = DictationClock.now()
    let started = DictationClock.now()
    run.writing?.cancel()
    run.writing = Task {
      do {
        let answer = try await answer(
          to: request, settings: settings, resolver: resolver, ticket: ticket, run: run
        )
        guard run === self.run, session?.receiveAnswer(answer, ticket: ticket) == true else {
          return
        }
        lookUpWritten(resolver: resolver)
        settleSearch()
        memory?.markUsed()
        if let request = answer.remembers {
          memory?.remember(request, turn: ticket.turn, target: run.target)
        }
        run.record.writerSeconds =
          (run.record.writerSeconds ?? 0) + DictationClock.now() - started
        if case .edits = answer.form { run.timings?.isEdit = true }
        logTimings("ready")
      } catch let refused as Refused {
        guard run === self.run, !Task.isCancelled else { return }
        AppLog.dictation.error("Command answer refused: \(refused.refusal.name, privacy: .public)")
        session?.refuseAnswer(refused.refusal, named: refused.named, ticket: ticket)
        logTimings("refused")
      } catch {
        guard run === self.run, !Task.isCancelled else { return }
        AppLog.dictation.error(
          "Command writer failed: \(SpeechEngineLog.describe(error), privacy: .public)"
        )
        var isBusy = false
        if case ProviderError.http(status: 429, _) = error { isBusy = true }
        session?.writingFailed(ticket: ticket, isBusy: isBusy)
        logTimings("writerFailed")
      }
    }
  }

  /// Why there is no answer to a turn, and the blocks the answers to it named.
  private struct Refused: Error {
    let refusal: CommandAnswerResolver.Refusal
    let named: CommandScope?
  }

  /// The writer's answer, once the resolver has let it through and it has no slip, such as a line
  /// that went missing. Otherwise it is asked for once more, and only once a turn: every other
  /// turn is a single request.
  private func answer(
    to messages: [CommandPrompt.Message], settings: CommandLLMSettings,
    resolver: CommandAnswerResolver, ticket: CommandTicket, run: Run
  ) async throws -> CommandAnswer {
    let first = try await stream(
      messages, settings: settings, resolver: resolver, ticket: ticket, run: run
    )
    let slips = session?.exchanges.last.map { CommandAnswerCheck($0, messages: messages) }
    do {
      let answer = try resolver.answer(in: first)
      if session?.canWriteAgain == true { try slips?.check(answer) }
      return answer
    } catch where error is CommandAnswerResolver.Refusal || error is CommandAnswerSlip {
      let refusal = error as? CommandAnswerResolver.Refusal ?? .unusable
      let slip = error as? CommandAnswerSlip
      let isScopeInDoubt = slip?.isScopeInDoubt == true
      guard run === self.run else { throw CancellationError() }
      let refused = Refused(
        refusal: refusal, named: isScopeInDoubt ? nil : resolver.named(in: first)
      )
      let next = slip == nil ? resolver.forSecondTry(after: refusal, to: first)
        : resolver.forSecondTry(afterSlipIn: first, isScopeInDoubt: isScopeInDoubt)
      guard let resolver = next,
            session?.writeAgain(ticket: ticket) == true else { throw refused }
      let name = slip?.name ?? refusal.name
      AppLog.dictation.log("Command answer asked for again: \(name, privacy: .public)")
      run.timings?.isSecondTry = true
      let second: String
      do {
        second = try await stream(
          slip?.correcting(first, in: messages) ?? CommandPrompt.correcting(
            first, refused: refusal, hasDraft: resolver.hasDraft, in: messages
          ),
          settings: settings, resolver: resolver, ticket: ticket, run: run
        )
      } catch where !(error is CancellationError || Task.isCancelled) {
        // Why the first answer was refused still holds, and so does what the turn asked to keep.
        AppLog.dictation.error(
          "Command writer failed: \(SpeechEngineLog.describe(error), privacy: .public)"
        )
        throw refused
      }
      do {
        return try resolver.answer(in: second)
      } catch let last as CommandAnswerResolver.Refusal {
        // A broken lock is always worth naming. Otherwise the first reason is the one to tell.
        let named = resolver.named(in: second)
        if case .brokenLock = last { throw Refused(refusal: last, named: named) }
        throw Refused(refusal: refusal, named: named)
      }
    }
  }

  /// One request, shown while it is answered.
  private func stream(
    _ messages: [CommandPrompt.Message], settings: CommandLLMSettings,
    resolver: CommandAnswerResolver, ticket: CommandTicket, run: Run
  ) async throws -> String {
    let latest = LatestText()
    // Text still on its way to the main thread belongs to an answer that is over.
    defer { latest.close() }
    let raw = try await services.write(messages, settings) { text in
      guard latest.replace(with: text) else { return }
      Task { @MainActor [weak self] in
        guard let self, run === self.run, let text = latest.take() else { return }
        self.lookUpArriving(text, resolver: resolver, ticket: ticket)
        switch resolver.preview(of: text) {
        case .nothingNew: break
        case .draft: self.session?.dropPartial(ticket: ticket)
        case .text(let partial): self.show(partial, ticket: ticket)
        }
      }
    }
    try Task.checkCancellation()
    if run === self.run { lookUpArriving(raw, resolver: resolver, ticket: ticket) }
    return raw
  }

  private func show(_ partial: CommandAnswerResolver.Partial, ticket: CommandTicket) {
    session?.receivePartial(partial.text, line: partial.line, ticket: ticket)
    if run.timings?.firstText == nil, session?.partial != nil {
      run.timings?.firstText = DictationClock.now()
    }
  }

  // MARK: - Looking up a fact

  /// Starts the search an answer needs, as soon as its gap is there. One per answer: a second
  /// answer goes on with that of the first only when it lacks the same thing.
  private func lookUpArriving(
    _ raw: String, resolver: CommandAnswerResolver, ticket: CommandTicket
  ) {
    guard session?.lookup?.isCarriedOver != false, canSearch,
          let gap = resolver.gapToSearch(in: raw),
          let lookup = session?.beginLookup(for: ticket, gap: gap) else { return }
    search(for: lookup)
  }

  /// Starts it for the accepted answer, when what was searched for while it arrived is not in it,
  /// or its gap could not be told before.
  private func lookUpWritten(resolver: CommandAnswerResolver) {
    guard session?.lookup == nil, canSearch,
          let gap = session?.writtenGaps.first(where: { resolver.startsByItself($0.text) }),
          let lookup = session?.beginLookup(for: gap) else { return }
    search(for: lookup)
  }

  /// Starts the search for a gap that none started for by itself. Only a click or its key does
  /// this.
  private func lookUpOfferedGap() -> Bool {
    guard canSearch, let gap = session?.gapToOffer,
          let lookup = session?.beginLookup(for: gap) else { return false }
    search(for: lookup)
    return true
  }

  /// Whether the user can have a missing detail looked up that no search was started for.
  var offersLookup: Bool { session?.gapToOffer != nil && canSearch }

  /// Whether lookups are on and the writer's gateway has a search.
  var canSearch: Bool {
    services.preferences().looksUpFacts
      && CommandLookupClient.isAvailable(for: writerSettings)
  }

  private func search(for lookup: CommandLookup) {
    let run = run
    let lookUp = services.lookUp
    let settings = writerSettings
    let started = DictationClock.now()
    run.search = Search(lookup: lookup.id)
    run.search?.task = Task {
      let outcome: CommandLookupOutcome
      do {
        outcome = try await lookUp(lookup.words, settings)
      } catch {
        guard !Task.isCancelled else { return }
        AppLog.dictation.error(
          "Command lookup failed: \(SpeechEngineLog.describe(error), privacy: .public)"
        )
        outcome = .failed
      }
      let line = Self.logLine(outcome, seconds: DictationClock.now() - started)
      AppLog.dictation.log("\(line, privacy: .public)")
      guard !Task.isCancelled, run === self.run, run.search?.lookup == lookup.id else { return }
      run.search?.outcome = outcome
      settleSearch()
    }
  }

  /// Puts what was found into the draft, once both are there.
  private func settleSearch() {
    guard let search = run.search, let outcome = search.outcome, session?.state != .writing else {
      return
    }
    session?.finishLookup(outcome, id: search.lookup)
  }

  /// A new request, Escape, typing over the gap, a paste and closing end the lookup in the
  /// session; its request ends here. Looking at another draft does not.
  private func cancelSearchNobodyWaitsFor() {
    guard let search = run.search, let task = search.task,
          session?.isSearching != true || session?.lookup?.id != search.lookup else { return }
    run.search?.task = nil
    task.cancel()
  }

  /// Numbers only, like the line of a turn.
  static func logLine(_ outcome: CommandLookupOutcome, seconds: TimeInterval) -> String {
    let name: String
    switch outcome {
    case .found: name = "found"
    case .notFound: name = "notFound"
    case .failed: name = "failed"
    }
    return "[CommandLookup] outcome=\(name) ms=\(Int((seconds * 1_000).rounded()))"
  }

  /// Opens the page a fact in the draft is from. Only a click does this.
  func openSource(_ source: CommandSource) {
    guard session?.sources.contains(source) == true else { return }
    services.openPage(source.url)
  }

  // MARK: - Keys and controls of the panel

  func undo() { session?.undo() }
  func redo() { session?.redo() }
  func edit(_ text: String, pasting: Bool = false) { session?.edit(text, pasting: pasting) }
  func unlock(_ phrase: String) { session?.unlock(phrase) }
  func removeReference(_ kind: CommandReference.Kind) { session?.removeReference(kind) }

  func retry() {
    if canSearch, let lookup = session?.retryLookup() {
      search(for: lookup)
      return
    }
    if lookUpOfferedGap() { return }
    guard let ticket = session?.retry() else { return }
    write(ticket)
  }

  func flipReading() {
    guard let ticket = session?.flipReading() else { return }
    // Words that were text after all asked for nothing. Read as a request, they ask again.
    memory?.reread(turn: ticket.turn)
    write(ticket)
  }

  /// The whole draft, or the words as spoken when there is no draft.
  func copy() {
    guard let text = session?.draft ?? session?.unansweredText, !text.isEmpty else { return }
    services.copy(text)
  }

  /// Escape: ends the recording, or stops the writer or the search, otherwise closes.
  func escape() {
    switch session?.state {
    case .listening: cancelRecording()
    case .writing:
      run.writing?.cancel()
      session?.stopWriting()
      logTimings("stopped")
    case .ready where session?.isLookingUp == true: session?.stopLookup()
    default: close()
    }
  }

  func close() {
    guard let open = session, open.state != .pasting else { return }
    recent.close()
    run.writing?.cancel()
    run.surroundings?.cancel()
    run.notes?.cancel()
    run.pastedNotice?.cancel()
    // The session can be opened again, but not once the app has quit.
    keepDrafts(of: open)
    session?.close()
    run.exposure.end()
    dismiss()
  }

  /// Brings the last session back.
  func reopen() {
    guard session?.reopen() == true else { return }
    dropContextOfExcludedApp()
    run.pastedNotice?.cancel()
    if !run.isFromEarlier, let target = run.target {
      let exposure = CommandExposure()
      run.exposure = exposure
      // The first session has woken what the reading alone can wake.
      let place = exposedPlace(of: target, during: exposure, wakeLimit: 0)
      // Until then Return does nothing: a paste would have to wait longer than keys can be held.
      session?.isWaitingForPlace = true
      Task {
        _ = await place.value
        if run === self.run, run.exposure === exposure { session?.isWaitingForPlace = false }
      }
    }
    present()
    panel?.takeKeyboard()
  }

  /// Whether the list of earlier sessions can be opened now: not while something is under way.
  var canShowRecent: Bool {
    switch session?.state {
    case .ready, .failed, .pasted: return recent.isAvailable && isPresented
    default: return false
    }
  }

  /// Whether the session on screen was opened from the list.
  var isFromEarlier: Bool { run.isFromEarlier }

  /// No later request has the memories. The ones already sent are part of the draft.
  func stopMemories() {
    if session?.canRemoveReferences == true { memory?.stopUsing() }
  }

  func toggleRecent() {
    guard !recent.isOpen else { return recent.close() }
    guard canShowRecent else { return }
    // The panel stays for as long as somebody uses it.
    run.pastedNotice?.cancel()
    recent.open(without: run.sessionID)
  }

  /// Shows an earlier session in place of the one on screen, which is closed as by Escape.
  func openRecent(_ id: UUID) async {
    guard let stored = await recent.load(id), canShowRecent,
          let earlier = CommandSession(kept: stored.session) else { return }
    close()
    let run = Run()
    run.isFromEarlier = true
    run.isPrivate = stored.isPrivate == true
    run.sessionID = stored.id
    run.pasted = stored.pasted
    run.learntVersions = stored.learntVersions
    run.stored = stored
    let target = ContextTarget(
      processIdentifier: 0, appName: stored.appName, bundleID: stored.bundleID, window: nil,
      sessionEpoch: 0
    )
    run.target = target
    run.isExcluded = services.preferences().excludes(stored.bundleID)
    run.record.target = target
    self.run = run
    memory?.beginSession()
    session = earlier
    sessionNumber += 1
    windowTitle = nil
    liveText = ""
    present()
    panel?.takeKeyboard()
    // Closing it again without a change makes no second entry.
    run.saved = [savedValues(earlier.writtenDraft ?? "")]
      + (stored.pasted.map { [savedValues($0.text)] } ?? [])
  }

  /// Something else needs the keyboard where the user is working, such as a dictation.
  func yieldKeyboard() {
    if isPresented { panel?.releaseKeyboard() }
  }

  // MARK: - Pasting

  func paste() {
    guard let paste = session?.beginPaste() else { return }
    recent.close()
    let run = run
    // What is typed from here on is meant for after the text.
    let keys = services.holdKeys()
    // The keyboard goes back to the app before anything is checked or sent.
    dismiss()
    Task {
      let outcome = await deliver(paste, run: run, keys: keys)
      await keys.handOver()
      switch outcome {
      case .confirmed, .unconfirmed: run.exposure.end()
      case .refused, .notSent: break
      }
      guard run === self.run else { return }
      session?.finishPaste(outcome)
      switch outcome {
      case .confirmed: learnFromPaste()
      case .unconfirmed:
        learnFromPaste()
        present()
        run.pastedNotice = Task {
          try? await Task.sleep(nanoseconds: UInt64(noticeTime * 1_000_000_000))
          if !Task.isCancelled, run === self.run { close() }
        }
      case .refused, .notSent:
        present()
        panel?.takeKeyboard()
      }
    }
  }

  private func deliver(
    _ paste: CommandSession.Paste, run: Run, keys: CommandKeysHeld
  ) async -> CommandSession.PasteOutcome {
    // A session from an earlier day has no place of its own to go back to.
    let start = await run.reading?.value.place
    guard paste.here || start != nil,
          let target = paste.here ? services.target() : run.target else {
      return .refused(.unknownPlace)
    }
    try? await Task.sleep(nanoseconds: UInt64(focusSettle * 1_000_000_000))
    let readPlace = services.place
    let selectedText = services.selectedText
    let fieldText = services.text
    let probeSelection = services.probeSelection
    let replaced = paste.here ? nil : run.selection
    let now = await Task.detached(priority: .userInitiated) {
      let now = readPlace(target.processIdentifier)
      let copied = replaced != nil && now.selection == .unreadable ? selectedText(target) : nil
      let text = now.element.flatMap { fieldText($0, target) }
      return (place: now, copied: copied, text: text)
    }.value
    let expected = paste.here ? now.place : start ?? now.place
    var mismatch = CommandPasteGuard.mismatch(
      from: expected, to: now.place, replacing: replaced, copiedSelection: now.copied
    )
    if mismatch == nil, !paste.here, replaced == nil, now.place.selection == .unreadable {
      // Text can be selected there that the panel never showed, and the paste would replace it.
      let selected = await Task.detached(priority: .userInitiated) {
        probeSelection(target)
      }.value
      switch selected {
      case .nothing: break
      case .something where now.place.element != nil: mismatch = .selectionChanged
      case .something, .unknown: mismatch = .unknownPlace
      }
    }
    if mismatch == nil {
      await services.prepareInsertion(target)
      // All of that takes a moment, in which the user can go elsewhere in the same app. Nothing
      // is read between this and the insertion.
      let last = await Task.detached(priority: .userInitiated) {
        readPlace(target.processIdentifier)
      }.value
      mismatch = CommandPasteGuard.mismatch(
        from: expected, to: last, replacing: replaced, copiedSelection: now.copied
      )
    }
    if let mismatch {
      await services.discardInsertion()
      AppLog.insertion.log("Command paste refused: \(mismatch.rawValue, privacy: .public)")
      return .refused(mismatch)
    }
    guard keys.mayPaste() else {
      await services.discardInsertion()
      AppLog.insertion.log("Command paste refused: the place took too long to read")
      return .notSent(CommandPanelCopy.notSent)
    }
    let text = Self.text(paste.text, replacing: replaced)
    guard let method = await services.insert(text, target.pasteProcessIdentifier) else {
      return .notSent(CommandPanelCopy.busy)
    }
    guard method.issuedPaste else {
      if method == .targetUnavailable { return .refused(.otherApp) }
      return .notSent(
        method == .notTrusted ? CommandPanelCopy.notTrusted : CommandPanelCopy.notSent
      )
    }
    run.record.target = target
    run.pasted = CommandStoredSession.Pasted(
      text: paste.text, date: Date(), appName: target.appName, bundleID: target.bundleID
    )
    save(paste.text, as: text)
    guard let field = now.place.element else {
      try? await Task.sleep(nanoseconds: UInt64(Self.blindKeyWait * 1_000_000_000))
      return .unconfirmed
    }
    let isConfirmed = await isPasted(
      text, in: field, of: target, from: now.text, keys: keys
    )
    return isConfirmed ? .confirmed : .unconfirmed
  }

  /// The draft with the spaces and line ends the replaced selection had around it.
  static func text(_ draft: String, replacing selection: String?) -> String {
    guard let selection else { return draft }
    let before = selection.prefix(while: \.isWhitespace)
    guard before.count < selection.count else { return draft }
    let after = selection.reversed().prefix(while: \.isWhitespace).reversed()
    return before + draft + String(after)
  }

  /// Looks for the text in the field that was checked, wherever the focus is by now. Keys wait
  /// until it is there, but not for as long as it is looked for.
  private func isPasted(
    _ text: String, in field: any ContextAXElement, of target: ContextTarget,
    from earlier: ActiveTextFieldContext?, keys: CommandKeysHeld
  ) async -> Bool {
    let fieldText = services.text
    let field = CheckedField(element: field)
    let start = DictationClock.now()
    var isHolding = true
    while true {
      let now = await Task.detached(priority: .userInitiated) {
        fieldText(field.element, target)
      }.value
      if CommandPasteGuard.isPasted(text, from: earlier, to: now) { return true }
      let waited = DictationClock.now() - start
      guard waited < readBackLimit else { return false }
      if isHolding, waited > Self.keyWait {
        isHolding = false
        await keys.handOver()
      }
      try? await Task.sleep(nanoseconds: isHolding ? 20_000_000 : 80_000_000)
    }
  }

  /// Sendable: an element is only read, which any thread may do.
  private struct CheckedField: @unchecked Sendable {
    let element: any ContextAXElement
  }

  // MARK: - Quitting

  /// The app may be about to quit: keeps the open session like closing it, whatever it is doing,
  /// and leaves it as it is. The quit can still be called off.
  func saveForQuit() {
    if let session, session.state != .closed { keepDrafts(of: session) }
  }

  /// Keeps the open session and waits until everything on its way into History is on disk. Ends
  /// by itself, because nothing may stop the app from quitting. Without a session and anything it
  /// stored there is nothing to wait for: the disk can be busy with other parts of the app.
  func flushForQuit(limit: Duration = .seconds(2)) async {
    saveForQuit()
    let isOpen = session.map { $0.state != .closed } ?? false
    guard isOpen || storing != nil else { return }
    let (ends, end) = AsyncStream<Void>.makeStream()
    Task {
      await storing?.value
      await services.sessions?.waitForWrites()
      end.finish()
    }
    let timeout = Task {
      try? await Task.sleep(for: limit)
      end.finish()
    }
    for await _ in ends {}
    timeout.cancel()
  }

  // MARK: - Panel, History, log

  private func present() {
    isPresented = true
    panel?.show()
  }

  private func dismiss() {
    isPresented = false
    panel?.hide()
  }

  /// The keyboard stays with the app until its selection has been read: that can take a copy,
  /// which goes to whatever has the keyboard.
  private func takeKeyboardWhenRead() {
    let run = run
    Task {
      _ = await run.reading?.value
      guard run === self.run, isPresented, session?.state != .listening else { return }
      panel?.takeKeyboard()
    }
  }

  /// Keeps a session that ends, or could, with the draft a paste would have had.
  private func keepDrafts(of open: CommandSession) {
    if !open.isPasted {
      // The text of a paste under way, so that the paste makes no second entry.
      let draft = (open.state == .pasting ? open.pasteText : open.writtenDraft) ?? ""
      save(draft, as: draft.isEmpty ? "" : Self.text(draft, replacing: run.selection))
    }
    keepSession()
  }

  /// Keeps the session in History with `draft`, as `output` left it: pasted, or closed without a
  /// paste. A session is one entry; only a later change of its words or its text makes another.
  private func save(_ draft: String, as output: String) {
    var record = run.record
    let values = savedValues(draft)
    record.transcript = values.transcript
    record.output = output
    record.session = storedSession
    guard !(record.transcript.isEmpty && output.isEmpty),
          !run.saved.contains(where: { $0 == values }) else { return }
    run.saved.append(values)
    run.stored = record.session
    store(services.save(record))
    // Its recording has moved into that entry.
    run.record.recording = nil
  }

  private func savedValues(_ draft: String) -> (transcript: String, draft: String) {
    (session?.turns.map(\.transcript).joined(separator: "\n") ?? "", draft)
  }

  /// The session with all its drafts, as it is kept beside its entry in History.
  private var storedSession: CommandStoredSession? {
    guard services.sessions != nil, let kept = session?.kept else { return nil }
    return CommandStoredSession(
      // Where it was started; `pasted` says where its text went.
      id: run.sessionID, date: Date(), appName: run.target?.appName,
      bundleID: run.target?.bundleID, session: kept, pasted: run.pasted,
      learntVersions: run.learntVersions, isPrivate: run.isPrivate ? true : nil
    )
  }

  /// Brings what is kept up to date: there can be more drafts than when the entry was made, and
  /// some that were learnt from. Only looking at a session changes nothing, also not its date.
  private func keepSession() {
    guard let stored = storedSession, let old = run.stored, !stored.isSame(as: old) else { return }
    run.stored = stored
    // In order with `CommandModeServices.save`, which starts a task as well.
    store(Task { services.sessions?.update(stored) })
  }

  private func store(_ saving: Task<Void, Never>?) {
    guard let saving else { return }
    storing = Task { [before = storing] in
      await before?.value
      await saving.value
    }
  }

  /// The learning step gets the changes of a pasted session, once each. Nothing waits for it. An
  /// app the user excluded is left out of it, before the paste and after. So is a private session:
  /// what is learnt goes with later requests, also with those to a cloud model.
  private func learnFromPaste() {
    guard let session, let memory, let pasted = run.pasted, let app = pasted.bundleID else { return }
    let preferences = services.preferences()
    let settings = writerSettings
    if settings.gateway != .thisMac, !run.isExcluded, !preferences.excludes(app), !preferences.excludes(run.target?.bundleID) {
      memory.learn(
        from: CommandMemoryLearner.Paste(
          sessionID: run.sessionID, bundleID: app, date: pasted.date,
          source: CommandLearning.Source(
            session: session, read: run.read, knowsWhatWasRead: !run.isFromEarlier,
            learntVersions: run.learntVersions
          )
        ),
        settings: settings
      )
    }
    run.learntVersions = session.versions.count
    keepSession()
  }

  private func discard(_ recording: URL?) {
    if let recording { services.discard(recording) }
  }

  private func record(
    of result: DictationController.TranscriptionOnlyResult, target: ContextTarget?
  ) -> CommandHistoryRecord {
    CommandHistoryRecord(
      recording: result.fileURL, target: target, transcript: result.transcript, output: "",
      transcriptionModel: result.transcriptionModel,
      transcriptionSeconds: result.transcriptionSeconds
    )
  }

  private func logTimings(_ outcome: String) {
    guard var timings = run.timings else { return }
    run.timings = nil
    if outcome == "ready" { timings.ready = DictationClock.now() }
    AppLog.dictation.log("\(timings.logLine(outcome: outcome), privacy: .public)")
  }
}

/// The newest streamed text on its way to the main thread. However fast it arrives, only one
/// update is ever waiting there.
private final class LatestText: @unchecked Sendable {
  private let lock = NSLock()
  private var text: String?
  private var isClosed = false

  /// True when nothing was waiting, so an update has to be scheduled.
  func replace(with newer: String) -> Bool {
    lock.withLock {
      guard !isClosed else { return false }
      defer { text = newer }
      return text == nil
    }
  }

  func close() {
    lock.withLock {
      isClosed = true
      text = nil
    }
  }

  func take() -> String? {
    lock.withLock {
      defer { text = nil }
      return text
    }
  }
}

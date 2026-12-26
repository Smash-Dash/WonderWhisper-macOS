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
  private struct Reading: @unchecked Sendable {
    let place: CommandPlace
    /// The selection exactly as it is in the app, with the spaces around it.
    let selection: String?
    let field: ActiveTextFieldContext?
  }

  /// What belongs to one session besides its state. Work still under way for another session is
  /// recognised by its run not being the current one.
  @ObservationIgnored private var run = Run()
  private final class Run {
    var target: ContextTarget?
    var place: Task<CommandPlace, Never>?
    var reading: Task<Reading, Never>?
    var selection: String?
    var context = CommandContext()
    var hasContext = false
    var writing: Task<Void, Never>?
    var record = CommandHistoryRecord(transcript: "", output: "")
    var savedWords: String?
    var timings: CommandTurnTimings?
    var pastedNotice: Task<Void, Never>?
  }

  private(set) var session: CommandSession?
  /// Counts the sessions since launch, so that the panel can tell a new one.
  @ObservationIgnored private(set) var sessionNumber = 0
  /// Whether the panel is on screen.
  private(set) var isPresented = false
  private(set) var windowTitle: String?
  /// The words as they are heard, from engines that have a preview.
  private(set) var liveText = ""

  /// Ends the recording under way; it then calls `cancelTurn`.
  @ObservationIgnored var cancelRecording: () -> Void = {}
  @ObservationIgnored weak var panel: (any CommandPanelPresenting)?
  @ObservationIgnored private let services: CommandModeServices
  /// How long the app behind the panel gets to have the keyboard back before it is asked where
  /// its focus is.
  @ObservationIgnored private let focusSettle: TimeInterval
  /// How long the pasted text is looked for before the paste counts as not confirmed.
  @ObservationIgnored private let readBackLimit: TimeInterval
  /// How long an app that exposes nothing gets before it is asked once more; browsers and
  /// Electron apps turn their Accessibility on when first asked.
  @ObservationIgnored private let exposureDelay: TimeInterval

  init(
    services: CommandModeServices, focusSettle: TimeInterval = 0.05,
    readBackLimit: TimeInterval = 0.8, exposureDelay: TimeInterval = 0.4
  ) {
    self.services = services
    self.focusSettle = focusSettle
    self.readBackLimit = readBackLimit
    self.exposureDelay = exposureDelay
  }

  var target: ContextTarget? { run.target }
  var canReopen: Bool { session?.canReopen == true }
  /// Whether a session is listening, so that the panel stands in for the recording bar.
  var isListening: Bool { session?.state == .listening }

  // MARK: - Turns, from the recording path

  /// The Command key went down. Nil when a turn cannot start now. The place is frozen here,
  /// before anything can move.
  func beginTurn() -> TurnStart? {
    if var open = session, open.state != .closed, !open.isPasted {
      guard open.beginTurn() else { return nil }
      run.writing?.cancel()
      session = open
      liveText = ""
      present()
      return .next
    }
    guard let target = services.target() else { return nil }
    run.pastedNotice?.cancel()
    let run = Run()
    run.target = target
    run.record.target = target
    let readPlace = services.place
    let delay = exposureDelay
    run.place = Task.detached(priority: .userInitiated) {
      let place = readPlace(target.processIdentifier)
      guard case .notExposed = place.field else { return place }
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      let later = readPlace(target.processIdentifier)
      return later.isSameWindow(as: place) ? later : place
    }
    self.run = run
    session = CommandSession()
    sessionNumber += 1
    windowTitle = target.window?.title
    liveText = ""
    present()
    return .first
  }

  /// The recorder runs: what the session knows about its place can be read. Not earlier, because
  /// the copy that reads some selections must not meet the reading of the clipboard.
  func recordingStarted() {
    let run = run
    guard run.reading == nil, let target = run.target, let place = run.place else { return }
    let selectedText = services.selectedText
    let fieldText = services.preferences().readsFieldText ? services.fieldText : { _ in nil }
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
    Task {
      let reading = await run.reading?.value
      if run === self.run, let title = reading?.place.windowTitle { windowTitle = title }
    }
  }

  func recordingFailedToStart() { cancelTurn() }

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
    run.reading?.cancel()
    dismiss()
  }

  /// `turn` is the one `currentTurn` named when its recording stopped.
  func transcriptionFailed(turn: Int) {
    session?.transcriptionFailed(turn: turn)
    logTimings("transcriptionFailed")
  }

  var currentTurn: Int { session?.currentTurn ?? 0 }

  func receive(_ result: DictationController.TranscriptionOnlyResult, turn: Int) async {
    let run = run
    run.timings?.transcript = DictationClock.now()
    let hasWords = result.transcript.rangeOfCharacter(from: .alphanumerics) != nil
    let reading = await run.reading?.value
    guard run === self.run, var open = session, open.currentTurn == turn,
          open.state == .transcribing else {
      // Closed or cancelled meanwhile. The session is not brought back, but the words are kept.
      if hasWords { services.save(record(of: result, target: run.target)) }
      return
    }
    guard hasWords else {
      _ = open.receiveTranscript("", turn: turn)
      session = open
      var record = record(of: result, target: run.target)
      record.captureOutcome = result.isSilent ? .silent : .transcriptionFailed
      services.save(record)
      logTimings("noSpeech")
      return
    }
    if !run.hasContext {
      run.hasContext = true
      run.selection = reading?.selection
      if let selection = reading?.selection {
        open.setSelection(selection.trimmingCharacters(in: .whitespacesAndNewlines))
      }
      run.context = CommandContext(
        appName: run.target?.appName, fieldText: reading?.field?.text,
        fieldCursor: reading?.field?.cursorLocation, screenTerms: result.screenContext,
        clipboardText: result.clipboardText, vocabulary: services.preferences().vocabulary
      )
      run.record.recording = result.fileURL
      run.record.selectedText = reading?.selection
      run.record.fieldText = reading?.field?.text
      run.record.screenTerms = result.screenContext
    }
    run.record.transcriptionModel = result.transcriptionModel
    run.record.transcriptionSeconds =
      (run.record.transcriptionSeconds ?? 0) + result.transcriptionSeconds
    let ticket = open.receiveTranscript(result.transcript, turn: turn)
    session = open
    if let ticket { write(ticket) }
  }

  // MARK: - Writing

  private func write(_ ticket: CommandTicket) {
    guard let open = session else { return }
    let run = run
    let preferences = services.preferences()
    let settings = services.writerSettings()
    let messages = CommandPrompt.messages(
      context: run.context, customRules: preferences.customRules,
      lockedPhrases: open.lockedPhrases, exchanges: open.exchanges
    )
    run.record.messages = messages
    run.record.writerModel = settings.model
    let start = open.exchanges.last?.start
    let started = DictationClock.now()
    let send = services.write
    let latest = LatestText()
    run.writing?.cancel()
    run.writing = Task {
      do {
        let raw = try await send(messages, settings) { text in
          guard latest.replace(with: text) else { return }
          Task { @MainActor [weak self] in
            guard let self, run === self.run, let text = latest.take(),
                  let draft = CommandAnswerParser.partialDraft(in: text) else { return }
            self.show(partial: draft, ticket: ticket)
          }
        }
        try Task.checkCancellation()
        var answer = try CommandAnswerParser.answer(in: raw, current: start)
        answer.draft = TextReplacement.apply(
          to: answer.draft, withRules: preferences.spellingRules
        )
        guard run === self.run, session?.receiveAnswer(answer, ticket: ticket) == true else {
          return
        }
        run.record.writerSeconds =
          (run.record.writerSeconds ?? 0) + DictationClock.now() - started
        logTimings("ready")
      } catch {
        guard run === self.run, !Task.isCancelled else { return }
        AppLog.dictation.error(
          "Command writer failed: \(SpeechEngineLog.describe(error), privacy: .public)"
        )
        session?.writingFailed(ticket: ticket)
        logTimings("writerFailed")
      }
    }
  }

  private func show(partial: String, ticket: CommandTicket) {
    session?.receivePartial(partial, ticket: ticket)
    if run.timings?.firstText == nil, session?.partial != nil {
      run.timings?.firstText = DictationClock.now()
    }
  }

  // MARK: - Keys and controls of the panel

  func undo() { session?.undo() }
  func redo() { session?.redo() }
  func edit(_ text: String) { session?.edit(text) }

  func retry() {
    guard let ticket = session?.retry() else { return }
    write(ticket)
  }

  func flipReading() {
    guard let ticket = session?.flipReading() else { return }
    write(ticket)
  }

  /// The whole draft, or the words as spoken when there is no draft.
  func copy() {
    guard let text = session?.draft ?? session?.unansweredText, !text.isEmpty else { return }
    services.copy(text)
  }

  /// Escape: ends the recording or stops the writer, otherwise closes.
  func escape() {
    switch session?.state {
    case .listening: cancelRecording()
    case .writing:
      run.writing?.cancel()
      session?.stopWriting()
      logTimings("stopped")
    default: close()
    }
  }

  func close() {
    guard let open = session, open.state != .pasting else { return }
    run.writing?.cancel()
    run.pastedNotice?.cancel()
    // Words no draft was made of would otherwise be gone with the app.
    if !open.isPasted, let words = open.unansweredText, words != run.savedWords {
      run.savedWords = words
      var record = run.record
      record.transcript = words
      // The recording stays with the session, whose own entry may still follow.
      record.recording = nil
      services.save(record)
    }
    session?.close()
    dismiss()
  }

  /// Brings the last session back.
  func reopen() {
    guard session?.reopen() == true else { return }
    present()
    panel?.takeKeyboard()
  }

  /// Something else needs the keyboard where the user is working, such as a dictation.
  func yieldKeyboard() {
    if isPresented { panel?.releaseKeyboard() }
  }

  // MARK: - Pasting

  func paste() {
    guard let paste = session?.beginPaste() else { return }
    let run = run
    // The keyboard goes back to the app before anything is checked or sent.
    dismiss()
    Task {
      let outcome = await deliver(paste, run: run)
      guard run === self.run else { return }
      session?.finishPaste(outcome)
      switch outcome {
      case .confirmed: break
      case .unconfirmed:
        present()
        run.pastedNotice = Task {
          try? await Task.sleep(nanoseconds: 4_000_000_000)
          if !Task.isCancelled, run === self.run { close() }
        }
      case .refused, .notSent:
        present()
        panel?.takeKeyboard()
      }
    }
  }

  private func deliver(
    _ paste: CommandSession.Paste, run: Run
  ) async -> CommandSession.PasteOutcome {
    guard let start = await run.reading?.value.place,
          let target = paste.here ? services.target() : run.target else {
      return .refused(.unknownPlace)
    }
    try? await Task.sleep(nanoseconds: UInt64(focusSettle * 1_000_000_000))
    let readPlace = services.place
    let selectedText = services.selectedText
    let replaced = paste.here ? nil : run.selection
    let now = await Task.detached(priority: .userInitiated) {
      let now = readPlace(target.processIdentifier)
      let copied = replaced != nil && now.selection == .unreadable ? selectedText(target) : nil
      return (place: now, copied: copied)
    }.value
    if let mismatch = CommandPasteGuard.mismatch(
      from: paste.here ? now.place : start, to: now.place, replacing: replaced,
      copiedSelection: now.copied
    ) {
      AppLog.insertion.log("Command paste refused: \(mismatch.rawValue, privacy: .public)")
      return .refused(mismatch)
    }
    let text = Self.text(paste.text, replacing: replaced)
    guard let method = await services.insert(text, target.pasteProcessIdentifier) else {
      return .notSent(CommandPanelCopy.busy)
    }
    guard method.issuedPaste else {
      if method == .targetUnavailable { return .refused(.otherApp) }
      return .notSent(method == .notTrusted ? CommandPanelCopy.notTrusted : CommandPanelCopy.notSent)
    }
    var record = run.record
    record.target = target
    record.transcript = session?.turns.map(\.transcript).joined(separator: "\n") ?? ""
    record.output = text
    services.save(record)
    // Its recording has moved into that entry.
    run.record.recording = nil
    return await isPasted(text, in: target) ? .confirmed : .unconfirmed
  }

  /// The draft with the spaces and line ends the replaced selection had around it.
  static func text(_ draft: String, replacing selection: String?) -> String {
    guard let selection else { return draft }
    let before = selection.prefix(while: \.isWhitespace)
    guard before.count < selection.count else { return draft }
    let after = selection.reversed().prefix(while: \.isWhitespace).reversed()
    return before + draft + String(after)
  }

  private func isPasted(_ text: String, in target: ContextTarget) async -> Bool {
    let fieldText = services.fieldText
    let deadline = DictationClock.now() + readBackLimit
    repeat {
      let field = await Task.detached { fieldText(target) }.value
      if let field, CommandPasteGuard.isPasted(
        text, before: field.cursorLocation, in: field.text
      ) { return true }
      try? await Task.sleep(nanoseconds: 80_000_000)
    } while DictationClock.now() < deadline
    return false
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

  /// True when nothing was waiting, so an update has to be scheduled.
  func replace(with newer: String) -> Bool {
    lock.withLock {
      defer { text = newer }
      return text == nil
    }
  }

  func take() -> String? {
    lock.withLock {
      defer { text = nil }
      return text
    }
  }
}

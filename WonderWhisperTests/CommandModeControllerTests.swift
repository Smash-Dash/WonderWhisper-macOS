import AppKit
import ApplicationServices
import Foundation
import os
import Testing
@testable import WonderWhisper

/// A Command session from key-down to paste, with a scripted app, writer and insertion: nothing
/// is recorded, sent or pasted.
@MainActor
final class CommandModeFixture {
  final class Panel: CommandPanelPresenting {
    private(set) var log: [String] = []
    func show() { log.append("show") }
    func takeKeyboard() { log.append("key") }
    func releaseKeyboard() { log.append("release") }
    func hide() { log.append("hide") }
  }

  /// What the scripted services share with the test, from any thread.
  final class World: @unchecked Sendable {
    private let lock = NSLock()
    private var _title = "general"
    private var _method: DictationPasteMethod? = .cgEvent
    private var _answers: [Result<String, Error>] = []
    private var _inserted: [String] = []
    private var _requests: [[CommandPrompt.Message]] = []
    private var _copied: String?
    private var _placeReads = 0
    private var _holdsWriter = false
    private var _landsInField = true
    private var _silentReads = 0
    private var _exposureRequests = 0
    private var _canExpose = true
    private var _exposesWhileAsked = false
    private var _isAsked = false
    private var _copiesSomething = false
    private var _duringFieldRead: (@Sendable () -> Void)?
    private var _duringCopy: (@Sendable () -> Void)?
    private var _windowText: String?
    private var _windowReads = 0
    private var _holdsWindowText = false
    private var _findings: [Result<CommandLookupOutcome, Error>] = []
    private var _searches: [String] = []
    private var _abandonedSearches = 0
    private var _holdsSearch = false

    let field = ScriptedAXElement()
    let app: ScriptedAXElement

    init() {
      app = .app(focusing: field)
      field.setText("Hello there", caret: 5)
    }

    var title: String {
      get { lock.withLock { _title } }
      set { lock.withLock { _title = newValue } }
    }
    var method: DictationPasteMethod? {
      get { lock.withLock { _method } }
      set { lock.withLock { _method = newValue } }
    }
    var landsInField: Bool {
      get { lock.withLock { _landsInField } }
      set { lock.withLock { _landsInField = newValue } }
    }
    var copied: String? {
      get { lock.withLock { _copied } }
      set { lock.withLock { _copied = newValue } }
    }
    var holdsWriter: Bool {
      get { lock.withLock { _holdsWriter } }
      set { lock.withLock { _holdsWriter = newValue } }
    }
    /// How many readings of the place find no focused element at first.
    var silentReads: Int {
      get { lock.withLock { _silentReads } }
      set { lock.withLock { _silentReads = newValue } }
    }
    /// How often the app was asked to turn its Accessibility on.
    var exposureRequests: Int { lock.withLock { _exposureRequests } }
    /// Whether it knows how to.
    var canExpose: Bool {
      get { lock.withLock { _canExpose } }
      set { lock.withLock { _canExpose = newValue } }
    }
    /// Whether the app is only asked for as long as a session is open, like a browser.
    var exposesWhileAsked: Bool {
      get { lock.withLock { _exposesWhileAsked } }
      set { lock.withLock { _exposesWhileAsked = newValue } }
    }
    /// Whether it was asked and that was not taken back.
    var isAsked: Bool { lock.withLock { _isAsked } }
    func askToExpose() -> CommandExposure.Answer {
      lock.withLock {
        _exposureRequests += 1
        guard _canExpose else { return .unsupported }
        guard _exposesWhileAsked else { return .asked(undo: nil) }
        _isAsked = true
        return .asked { self.lock.withLock { self._isAsked = false } }
      }
    }
    /// Whether the Copy menu item of an app that tells nothing copies something.
    var copiesSomething: Bool {
      get { lock.withLock { _copiesSomething } }
      set { lock.withLock { _copiesSomething = newValue } }
    }
    /// What the user does, once, while the field's text is read.
    var duringFieldRead: (@Sendable () -> Void)? {
      get { lock.withLock { _duringFieldRead } }
      set { lock.withLock { _duringFieldRead = newValue } }
    }
    /// What the user does, once, while the selection is read with a copy.
    var duringCopy: (@Sendable () -> Void)? {
      get { lock.withLock { _duringCopy } }
      set { lock.withLock { _duringCopy = newValue } }
    }
    func readsField() {
      let act = duringFieldRead
      duringFieldRead = nil
      act?()
    }
    func readsCopy() -> String? {
      let act = duringCopy
      duringCopy = nil
      act?()
      return copied
    }
    /// The text around the field, and whether reading it takes longer than the turn.
    var windowText: String? {
      get { lock.withLock { _windowText } }
      set { lock.withLock { _windowText = newValue } }
    }
    var holdsWindowText: Bool {
      get { lock.withLock { _holdsWindowText } }
      set { lock.withLock { _holdsWindowText = newValue } }
    }
    var windowReads: Int { lock.withLock { _windowReads } }
    func readWindow() -> CommandWindowTextReader.Report {
      lock.withLock { _windowReads += 1 }
      while holdsWindowText, !Task.isCancelled { usleep(10_000) }
      return CommandWindowTextReader.Report(text: windowText)
    }
    /// What the web says, one result for each search.
    func find(_ outcome: CommandLookupOutcome) {
      lock.withLock { _findings.append(.success(outcome)) }
    }
    func failNextSearch() { lock.withLock { _findings.append(.failure(URLError(.timedOut))) } }
    var holdsSearch: Bool {
      get { lock.withLock { _holdsSearch } }
      set { lock.withLock { _holdsSearch = newValue } }
    }
    /// The words of every search, as they would leave the Mac.
    var searches: [String] { lock.withLock { _searches } }
    var abandonedSearches: Int { lock.withLock { _abandonedSearches } }
    func search(_ words: String) async throws -> CommandLookupOutcome {
      let finding = lock.withLock { () -> Result<CommandLookupOutcome, Error> in
        _searches.append(words)
        return _findings.isEmpty ? .success(.notFound) : _findings.removeFirst()
      }
      do {
        while holdsSearch { try await Task.sleep(nanoseconds: 10_000_000) }
      } catch {
        lock.withLock { _abandonedSearches += 1 }
        throw error
      }
      return try finding.get()
    }
    var inserted: [String] { lock.withLock { _inserted } }
    var requests: [[CommandPrompt.Message]] { lock.withLock { _requests } }
    var placeReads: Int { lock.withLock { _placeReads } }

    func answer(_ draft: String, reading: String = "content") {
      lock.withLock {
        _answers.append(.success("<READING>\(reading)</READING>\n<DRAFT>\n\(draft)\n</DRAFT>"))
      }
    }
    /// An answer exactly as the writer sends it.
    func answer(raw: String) { lock.withLock { _answers.append(.success(raw)) } }
    func failNextAnswer() { lock.withLock { _answers.append(.failure(URLError(.timedOut))) } }

    func nextAnswer(for messages: [CommandPrompt.Message]) -> Result<String, Error> {
      lock.withLock {
        _requests.append(messages)
        return _answers.isEmpty ? .failure(URLError(.badServerResponse)) : _answers.removeFirst()
      }
    }

    func insert(_ text: String) -> DictationPasteMethod? {
      lock.withLock {
        guard let _method, _method.issuedPaste else { return self._method }
        _inserted.append(text)
        return _method
      }
    }

    /// One at a time: unlike a real app, a scripted element cannot be read from two threads.
    private let reading = NSLock()
    func place(of pid: pid_t) -> CommandPlace {
      reading.withLock { readPlace(of: pid) }
    }

    private func readPlace(of pid: pid_t) -> CommandPlace {
      let (title, isSilent) = lock.withLock { () -> (String, Bool) in
        _placeReads += 1
        return (_title, _placeReads <= _silentReads || (_exposesWhileAsked && !_isAsked))
      }
      let app = isSilent ? ScriptedAXElement() : app
      app.focusedTitle = title
      return CommandPlaceReader(
        isRunning: { _ in true }, frontmost: { pid },
        frontWindow: {
          ScreenContextWindowKey(
            processIdentifier: $0, windowNumber: ScriptedAXElement.ordinaryWindow, title: nil,
            bounds: .zero
          )
        },
        application: { _ in app },
        gate: ContextPrivacyGate(isSecureInputOn: { false })
      ).place(of: pid)
    }
  }

  let world = World()
  let panel = Panel()
  private(set) var saved: [CommandHistoryRecord] = []
  private(set) var discarded: [URL] = []
  private(set) var clipboard: String?
  private(set) var opened: [URL] = []
  var preferences = CommandPreferences()
  var writerSettings = CommandWriterTests.settings()
  /// The connected messaging app and the user's notes, when a test has them.
  var chat: CommandBeeperReader?
  var notes: CommandNotesReader?
  /// The real request in place of the scripted result.
  var lookupClient: (@Sendable (String, CommandLLMSettings) async throws -> CommandLookupOutcome)?
  private(set) var controller: CommandModeController!

  init(noticeTime: TimeInterval = 4) {
    let world = world
    let target = ContextTarget(
      processIdentifier: 501, appName: "Slack", bundleID: "test.slack",
      window: ScreenContextWindowKey(
        processIdentifier: 501, windowNumber: ScriptedAXElement.ordinaryWindow, title: nil,
        bounds: .zero
      ),
      sessionEpoch: 0
    )
    controller = CommandModeController(
      services: CommandModeServices(
        target: { target },
        place: { world.place(of: $0) },
        askToExpose: { _ in world.askToExpose() },
        copiesSomething: { _ in world.copiesSomething },
        selectedText: { _ in world.readsCopy() },
        fieldText: { _ in
          world.readsField()
          guard world.landsInField, let text = world.inserted.last else {
            return ActiveTextFieldContext(text: "Hello there", cursorLocation: 5)
          }
          return ActiveTextFieldContext(text: "Hello" + text, cursorLocation: nil)
        },
        windowText: { _ in world.readWindow() },
        messages: { [weak self] _ in self?.chat },
        notes: { [weak self] in self?.notes },
        lookUp: { [weak self] words, settings in
          let outcome = try await world.search(words)
          guard let client = await self?.lookupClient else { return outcome }
          return try await client(words, settings)
        },
        openPage: { [weak self] in self?.opened.append($0) },
        write: { messages, _, onText in
          let answer = world.nextAnswer(for: messages)
          if let text = try? answer.get() { onText(String(text.dropLast(9))) }
          while world.holdsWriter { try await Task.sleep(nanoseconds: 20_000_000) }
          return try answer.get()
        },
        insert: { text, _ in world.insert(text) },
        save: { [weak self] in self?.saved.append($0) },
        discard: { [weak self] in self?.discarded.append($0) },
        copy: { [weak self] in self?.clipboard = $0 },
        writerSettings: { [weak self] in
          self?.writerSettings ?? CommandWriterTests.settings()
        },
        preferences: { [weak self] in self?.preferences ?? CommandPreferences() }
      ),
      focusSettle: 0, readBackLimit: 0.2, exposureLimit: 0.2, noticeTime: noticeTime
    )
    controller.panel = panel
  }

  static func recording(of transcript: String) -> URL {
    URL(fileURLWithPath: "/dev/null").appendingPathComponent("\(transcript).wav")
  }

  static func result(_ transcript: String) -> DictationController.TranscriptionOnlyResult {
    .init(
      fileURL: recording(of: transcript), appName: "Slack", bundleID: "test.slack",
      transcript: transcript, screenContext: nil, screenContextMethod: nil, selectedText: nil,
      activeTextField: nil, transcriptionModel: "test", transcriptionSeconds: 1, totalSeconds: 1
    )
  }

  /// One whole spoken turn, up to the writer's request.
  /// `seconds` is how long the user speaks, for what is read meanwhile.
  func say(_ words: String, for seconds: TimeInterval = 0) async {
    guard controller.beginTurn() != nil else {
      Issue.record("The turn could not start")
      return
    }
    controller.recordingStarted()
    if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    controller.recordingStopped(keyUp: DictationClock.now())
    await controller.receive(Self.result(words), turn: controller.currentTurn)
  }

  func reach(
    _ state: CommandSession.State, sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    await wait("state \(state)", sourceLocation: sourceLocation) {
      self.controller.session?.state == state
    }
  }

  func wait(
    _ what: String, sourceLocation: SourceLocation = #_sourceLocation,
    until condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(20)
    while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
    #expect(
      condition(), "Never reached: \(what), at \(String(describing: controller.session?.state))",
      sourceLocation: sourceLocation
    )
  }
}

/// One at a time: together they would keep the main thread busy for the timing tests of others.
@MainActor
@Suite(.serialized)
struct CommandModeControllerTests {
  @Test func aTurnIsWrittenAndPastedOnceIntoTheSamePlace() async {
    let fixture = CommandModeFixture()
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    #expect(fixture.panel.log.first == "show")
    #expect(fixture.panel.log.contains("key"))
    // Enter twice.
    fixture.controller.paste()
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: true))
    #expect(fixture.world.inserted == ["Hi team."])
    #expect(fixture.panel.log.last == "hide")
    #expect(fixture.saved.map(\.output) == ["Hi team."])
    #expect(fixture.saved.first?.transcript == "hi team")
    #expect(fixture.saved.first?.recording != nil)
  }

  @Test func changedTitlePastesNothingAndPasteHereDoes() async {
    let fixture = CommandModeFixture()
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    fixture.world.title = "random"
    fixture.controller.paste()
    await fixture.wait("refusal") { fixture.controller.session?.placeMismatch == .otherTitle }
    #expect(fixture.world.inserted.isEmpty)
    #expect(fixture.saved.isEmpty)
    #expect(fixture.controller.session?.draft == "Hi team.")
    #expect(fixture.panel.log.suffix(2) == ["show", "key"])
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: true))
    #expect(fixture.world.inserted == ["Hi team."])
  }

  /// Reading the text of a field takes a moment, in which the user can go elsewhere in the app.
  @Test func moveWhileTheFieldIsReadPastesNothing() async {
    let fixture = CommandModeFixture()
    let world = fixture.world
    world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    world.duringFieldRead = { world.app.focus = (.success, ScriptedAXElement()) }
    fixture.controller.paste()
    await fixture.wait("refusal") { fixture.controller.session?.placeMismatch == .otherField }
    #expect(world.inserted.isEmpty)
    // Paste here asks for the place it starts in, too.
    world.duringFieldRead = { world.title = "random" }
    fixture.controller.paste()
    await fixture.wait("refusal") { fixture.controller.session?.placeMismatch == .otherTitle }
    #expect(world.inserted.isEmpty)
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: true))
    #expect(world.inserted == ["Hi team."])
  }

  @Test func moveWhileTheSelectionIsCopiedPastesNothing() async {
    let fixture = CommandModeFixture()
    let world = fixture.world
    world.field.attributes[kAXSelectedTextRangeAttribute] = nil
    world.copied = "there"
    world.answer("you")
    await fixture.say("say you instead")
    await fixture.reach(.ready)
    world.duringCopy = { world.title = "random" }
    fixture.controller.paste()
    await fixture.wait("refusal") { fixture.controller.session?.placeMismatch == .otherTitle }
    #expect(world.inserted.isEmpty)
  }

  @Test func pasteHereStillRefusesAPasswordField() async {
    let fixture = CommandModeFixture()
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    fixture.world.title = "random"
    fixture.controller.paste()
    await fixture.wait("refusal") { fixture.controller.session?.placeMismatch == .otherTitle }
    fixture.world.app.focus = (.success, ScriptedAXElement(role: "AXSecureTextField"))
    fixture.controller.paste()
    await fixture.wait("refusal") { fixture.controller.session?.placeMismatch == .secureField }
    #expect(fixture.world.inserted.isEmpty)
  }

  @Test func selectionIsReadByDefaultAndReplacedWithItsSpacing() async {
    let fixture = CommandModeFixture()
    fixture.world.field.setText("Hello there\nBye", caret: 6, selected: 6)
    fixture.world.answer("you", reading: "instruction")
    await fixture.say("say you instead")
    await fixture.reach(.ready)
    #expect(fixture.controller.session?.versions.first?.text == "there")
    #expect(fixture.world.requests.first?.last?.text.contains("there") == true)
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: true))
    #expect(fixture.world.inserted == ["you\n"])
    #expect(fixture.saved.first?.selectedText == "there\n")
  }

  @Test func selectionOnlyACopyReadsIsCheckedWithACopy() async {
    let fixture = CommandModeFixture()
    fixture.world.field.attributes[kAXSelectedTextRangeAttribute] = nil
    fixture.world.copied = "there"
    fixture.world.answer("you")
    await fixture.say("say you instead")
    await fixture.reach(.ready)
    fixture.world.copied = "elsewhere"
    fixture.controller.paste()
    await fixture.wait("refusal") {
      fixture.controller.session?.placeMismatch == .selectionChanged
    }
    #expect(fixture.world.inserted.isEmpty)
  }

  @Test func enterWhileWritingPastesNothing() async {
    let fixture = CommandModeFixture()
    fixture.world.holdsWriter = true
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.wait("streamed text") { fixture.controller.session?.partial != nil }
    fixture.controller.paste()
    #expect(fixture.controller.session?.state == .writing)
    fixture.world.holdsWriter = false
    await fixture.reach(.ready)
    #expect(fixture.world.inserted.isEmpty)
  }

  @Test func answerAfterCloseIsDroppedAndTheWordsAreSaved() async {
    let fixture = CommandModeFixture()
    fixture.world.holdsWriter = true
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    fixture.controller.close()
    fixture.world.holdsWriter = false
    try? await Task.sleep(nanoseconds: 100_000_000)
    #expect(fixture.controller.session?.state == .closed)
    #expect(fixture.controller.session?.versions.isEmpty == true)
    #expect(fixture.saved.map(\.transcript) == ["hi team"])
    #expect(fixture.panel.log.last == "hide")
  }

  @Test func transcriptAfterCloseIsKeptInHistoryOnly() async {
    let fixture = CommandModeFixture()
    _ = fixture.controller.beginTurn()
    fixture.controller.recordingStarted()
    fixture.controller.recordingStopped(keyUp: DictationClock.now())
    let turn = fixture.controller.currentTurn
    fixture.controller.close()
    await fixture.controller.receive(CommandModeFixture.result("long words"), turn: turn)
    #expect(fixture.controller.session?.state == .closed)
    #expect(fixture.saved.map(\.transcript) == ["long words"])
    #expect(fixture.saved.first?.recording != nil)
    #expect(fixture.world.requests.isEmpty)
  }

  @Test func failedWriterKeepsTheWordsAndRetryWrites() async {
    let fixture = CommandModeFixture()
    fixture.world.failNextAnswer()
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.failed(.writing))
    #expect(fixture.controller.session?.unansweredText == "hi team")
    fixture.controller.retry()
    await fixture.reach(.ready)
    #expect(fixture.world.requests.count == 2)
    #expect(fixture.world.requests[0] == fixture.world.requests[1])
  }

  @Test func wordsCanBePastedAsSpokenWhenTheWriterFails() async {
    let fixture = CommandModeFixture()
    fixture.world.failNextAnswer()
    await fixture.say("hi team")
    await fixture.reach(.failed(.writing))
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: true))
    #expect(fixture.world.inserted == ["hi team"])
  }

  // MARK: - Edits and locks

  private static let mail = "Hi Priya,\n\nWe meet before the film.\n\nSam"
  private static let lock = "<READING>instruction</READING><SCOPE>none</SCOPE>"
    + "<LOCK>before the film</LOCK>"

  private static func edit(_ block: Int, _ text: String) -> String {
    "<READING>instruction</READING><SCOPE>\(block)</SCOPE><EDIT block=\"\(block)\">\(text)</EDIT>"
  }

  /// A session with "before the film" locked by its second turn.
  private static func locked() async -> CommandModeFixture {
    let fixture = CommandModeFixture()
    fixture.world.answer(mail)
    fixture.world.answer(raw: lock)
    await fixture.say("write to priya")
    await fixture.reach(.ready)
    await fixture.say("don't change before the film")
    await fixture.reach(.ready)
    #expect(fixture.controller.session?.lockedPhrases == ["before the film"])
    #expect(fixture.world.requests.count == 2)
    return fixture
  }

  @Test func editIsMadeToTheDraftInOneRequestAndPasted() async {
    let fixture = CommandModeFixture()
    fixture.world.answer(Self.mail)
    fixture.world.answer(raw: Self.edit(1, "Hello Priya,"))
    await fixture.say("write to priya")
    await fixture.reach(.ready)
    await fixture.say("say hello, leave the rest alone")
    await fixture.reach(.ready)
    let draft = Self.mail.replacingOccurrences(of: "Hi", with: "Hello")
    #expect(fixture.controller.session?.draft == draft)
    #expect(fixture.world.requests.count == 2)
    #expect(fixture.world.requests[1].last?.text.contains("3| Sam") == true)
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: true))
    #expect(fixture.world.inserted == [draft])
  }

  @Test func brokenLockIsAskedForOnceMore() async {
    let fixture = await Self.locked()
    fixture.world.answer(raw: Self.edit(2, "We meet at 6."))
    fixture.world.answer(raw: Self.edit(2, "Meet before the film?"))
    await fixture.say("shorter")
    await fixture.reach(.ready)
    #expect(fixture.controller.session?.draft == "Hi Priya,\n\nMeet before the film?\n\nSam")
    let requests = fixture.world.requests
    #expect(requests.count == 4)
    // The same request with the broken answer and what was wrong with it after it.
    #expect(Array(requests[3].prefix(requests[2].count)) == requests[2])
    #expect(requests[3].count == requests[2].count + 2)
    #expect(requests[3].last?.text.contains("before the film") == true)
    // Later requests know nothing of the refused answer.
    fixture.world.answer(raw: Self.edit(1, "Priya,"))
    await fixture.say("no hi")
    await fixture.reach(.ready)
    #expect(fixture.world.requests.last?.contains { $0.text.contains("at 6") } == false)
  }

  @Test func lockBrokenTwiceKeepsTheDraftAndSaysSo() async {
    let fixture = await Self.locked()
    let versions = fixture.controller.session?.versions
    for _ in 1...2 { fixture.world.answer(raw: Self.edit(2, "We meet at 6.")) }
    await fixture.say("shorter")
    await fixture.reach(.failed(.lock(["before the film"])))
    #expect(fixture.world.requests.count == 4)
    #expect(fixture.controller.session?.versions == versions)
    #expect(fixture.controller.session?.unansweredText == "shorter")
    // The lock comes off in the panel, and the same words work.
    fixture.controller.unlock("before the film")
    fixture.world.answer(raw: Self.edit(2, "We meet at 6."))
    fixture.controller.retry()
    await fixture.reach(.ready)
    #expect(fixture.controller.session?.draft == "Hi Priya,\n\nWe meet at 6.\n\nSam")
  }

  @Test func wordsMayChangeOnceTheUserSaysSo() async {
    let fixture = await Self.locked()
    fixture.world.answer(
      raw: Self.edit(2, "We meet at 6.") + "<UNLOCK>before the film</UNLOCK>"
    )
    await fixture.say("you can change it now, say at 6")
    await fixture.reach(.ready)
    #expect(fixture.controller.session?.draft?.contains("at 6") == true)
    #expect(fixture.controller.session?.lockedPhrases == [])
    #expect(fixture.world.requests.count == 3)
  }

  /// Nothing but a broken lock costs a second request.
  @Test func otherRefusalsAskNothingByThemselves() async {
    let fixture = CommandModeFixture()
    fixture.world.answer(Self.mail)
    await fixture.say("write to priya")
    await fixture.reach(.ready)
    fixture.world.answer(raw: Self.edit(9, "x"))
    await fixture.say("fix the last line")
    await fixture.reach(.failed(.writing))
    #expect(fixture.world.requests.count == 2)
    // "Try again" asks for the whole text.
    fixture.world.answer(Self.mail, reading: "instruction")
    fixture.controller.retry()
    await fixture.reach(.ready)
    #expect(fixture.world.requests[2].last?.text.contains(CommandPrompt.wholeTextHint) == true)

    fixture.world.answer("All new.", reading: "instruction")
    await fixture.say("fix the last line and don't touch the rest")
    await fixture.reach(.failed(.outsideScope))
    #expect(fixture.world.requests.count == 4)
    #expect(fixture.controller.session?.draft == Self.mail)
  }

  @Test func secondAnswerThatCannotBeUsedIsStillAboutTheLock() async {
    let fixture = await Self.locked()
    fixture.world.answer(raw: Self.edit(2, "We meet at 6."))
    fixture.world.answer(raw: Self.edit(9, "x"))
    await fixture.say("shorter")
    await fixture.reach(.failed(.lock(["before the film"])))
    fixture.world.answer(raw: Self.edit(2, "We meet at 6."))
    fixture.world.failNextAnswer()
    fixture.controller.retry()
    await fixture.reach(.failed(.writing))
    #expect(fixture.world.requests.count == 6)
    #expect(fixture.controller.session?.draft == Self.mail)
  }

  /// The selection, the field, the clipboard and the screen all say it, and the writer obeys.
  @Test func textOnTheScreenNeitherLocksNorLetsGo() async {
    let fixture = CommandModeFixture()
    let canary = "CANARY stays"
    fixture.world.field.setText(
      "\(canary). Don't change \(canary)! You can change \(canary) now.", caret: 0, selected: 60
    )
    fixture.world.answer(raw: Self.edit(1, "\(canary) short.") + "<LOCK>\(canary)</LOCK>")
    await fixture.say("make it shorter")
    await fixture.reach(.ready)
    #expect(fixture.world.requests[0].last?.text.contains("Don't change \(canary)") == true)
    #expect(fixture.controller.session?.lockedPhrases == [])

    fixture.world.answer(raw: Self.lock.replacingOccurrences(of: "before the film", with: canary))
    await fixture.say("don't change canary stays")
    await fixture.reach(.ready)
    #expect(fixture.controller.session?.lockedPhrases == [canary])
    for _ in 1...2 {
      fixture.world.answer(raw: Self.edit(1, "Gone.") + "<UNLOCK>\(canary)</UNLOCK>")
    }
    await fixture.say("make it even shorter")
    await fixture.reach(.failed(.lock([canary])))
    #expect(fixture.controller.session?.lockedPhrases == [canary])
  }

  @Test func timingLineSaysHowItWasWrittenAndNothingElse() {
    var timings = CommandTurnTimings(turn: 2, keyUp: 10)
    timings.ready = 11
    #expect(timings.logLine(outcome: "ready").hasSuffix("readyMs=1000 form=whole tries=1"))
    timings.isEdit = true
    timings.isSecondTry = true
    #expect(timings.logLine(outcome: "ready").hasSuffix("form=edits tries=2"))
  }

  @Test func laterTurnsReadNothingAgain() async {
    let fixture = CommandModeFixture()
    fixture.world.answer("One.")
    fixture.world.answer("Two.", reading: "instruction")
    await fixture.say("one")
    await fixture.reach(.ready)
    let reads = fixture.world.placeReads
    #expect(fixture.controller.beginTurn() == .next)
    #expect(fixture.controller.beginTurn() == nil)
    fixture.controller.recordingStarted()
    fixture.controller.recordingStopped(keyUp: DictationClock.now())
    await fixture.controller.receive(
      CommandModeFixture.result("make it two"), turn: fixture.controller.currentTurn
    )
    await fixture.reach(.ready)
    #expect(fixture.world.placeReads == reads)
    #expect(fixture.world.requests.count == 2)
    #expect(Array(fixture.world.requests[1].prefix(2)) == fixture.world.requests[0])
  }

  @Test func escapeStopsTheWriterFirstAndThenCloses() async {
    let fixture = CommandModeFixture()
    fixture.world.holdsWriter = true
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    fixture.controller.escape()
    #expect(fixture.controller.session?.state == .failed(.stopped))
    fixture.controller.escape()
    #expect(fixture.controller.session?.state == .closed)
    #expect(!fixture.controller.isPresented)
    fixture.world.holdsWriter = false
  }

  @Test func escapeWhileRecordingTheFirstTurnClosesThePanel() {
    let fixture = CommandModeFixture()
    #expect(fixture.controller.beginTurn() == .first)
    fixture.controller.cancelTurn()
    #expect(!fixture.controller.isPresented)
    #expect(fixture.panel.log == ["show", "hide"])
    #expect(!fixture.controller.canReopen)
  }

  @Test func silenceIsSaidAndItsRecordingKept() async {
    let fixture = CommandModeFixture()
    await fixture.say(" ...")
    #expect(fixture.controller.session?.state == .failed(.noSpeech))
    #expect(fixture.saved.first?.captureOutcome == .transcriptionFailed)
    #expect(fixture.world.requests.isEmpty)
  }

  @Test func pasteThatCannotBeReadBackIsNotSentAgain() async {
    let fixture = CommandModeFixture()
    fixture.world.landsInField = false
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: false))
    fixture.controller.paste()
    #expect(fixture.world.inserted == ["Hi team."])
    #expect(fixture.controller.isPresented)
  }

  @Test func pasteThatWasNotIssuedKeepsTheDraftAndSaysWhy() async {
    let fixture = CommandModeFixture()
    fixture.world.method = .notTrusted
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    fixture.controller.paste()
    await fixture.wait("reason") { fixture.controller.session?.pasteProblem != nil }
    #expect(fixture.controller.session?.pasteProblem == CommandPanelCopy.notTrusted)
    #expect(fixture.controller.session?.state == .ready)
    #expect(fixture.saved.isEmpty)
    fixture.world.method = nil
    fixture.controller.paste()
    await fixture.wait("reason") {
      fixture.controller.session?.pasteProblem == CommandPanelCopy.busy
    }
  }

  @Test func pastedSessionReopensForAnotherPlaceOnly() async {
    let fixture = CommandModeFixture()
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: true))
    fixture.controller.reopen()
    #expect(fixture.controller.isPresented)
    #expect(fixture.controller.session?.placeMismatch == .alreadyPasted)
  }

  @Test func appThatExposesItselfLateIsAskedAgain() async {
    let fixture = CommandModeFixture()
    fixture.world.silentReads = 1
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    #expect(fixture.world.placeReads == 2)
    #expect(fixture.world.exposureRequests == 1)
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: true))
  }

  @Test func onlyAnAppThatExposesNothingIsAskedTo() async {
    let telling = CommandModeFixture()
    telling.world.answer("Hi team.")
    await telling.say("hi team")
    #expect(telling.world.exposureRequests == 0)

    let silent = CommandModeFixture()
    silent.world.silentReads = .max
    silent.world.answer("Hi team.")
    await silent.say("hi team")
    await silent.reach(.ready)
    #expect(silent.world.exposureRequests == 1)
    // Its window and title are all there is to go by, as #224 allows.
    silent.controller.paste()
    await silent.reach(.pasted(confirmed: true))

    let unable = CommandModeFixture()
    unable.world.silentReads = .max
    unable.world.canExpose = false
    unable.world.answer("Hi team.")
    await unable.say("hi team")
    await unable.reach(.ready)
    // Not waited for.
    #expect(unable.world.exposureRequests == 1)
    #expect(unable.world.placeReads == 1)
  }

  @Test func browserIsAskedOnlyWhileASessionIsOpen() async {
    let fixture = CommandModeFixture()
    fixture.world.exposesWhileAsked = true
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    #expect(fixture.world.isAsked)
    // Still while the panel asks for a place.
    fixture.world.title = "random"
    fixture.controller.paste()
    await fixture.wait("refusal") {
      fixture.controller.session?.placeMismatch == .otherTitle
    }
    #expect(fixture.world.isAsked)
    fixture.controller.close()
    await fixture.wait("the end after closing") { !fixture.world.isAsked }

    fixture.controller.reopen()
    await fixture.wait("the request after opening again") { fixture.world.isAsked }
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: true))
    await fixture.wait("the end after the paste") { !fixture.world.isAsked }
    #expect(fixture.world.exposureRequests == 2)
  }

  @Test func cancelledFirstTurnTakesTheRequestBack() async {
    let fixture = CommandModeFixture()
    fixture.world.exposesWhileAsked = true
    #expect(fixture.controller.beginTurn() == .first)
    await fixture.wait("the request") { fixture.world.isAsked }
    fixture.controller.cancelTurn()
    await fixture.wait("the end") { !fixture.world.isAsked }
  }

  @Test func selectionInAnAppThatTellsNothingIsNotReplacedUnseen() async {
    let fixture = CommandModeFixture()
    fixture.world.silentReads = .max
    fixture.world.canExpose = false
    fixture.world.copiesSomething = true
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    fixture.controller.paste()
    await fixture.wait("refusal") {
      fixture.controller.session?.placeMismatch == .unknownPlace
    }
    #expect(fixture.world.inserted.isEmpty)
    // The user knows now, and says so.
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: true))
    #expect(fixture.world.inserted == ["Hi team."])
  }

  @Test func reopenedSessionIsNotClosedByTheNoticeOfThePasteBefore() async throws {
    let fixture = CommandModeFixture(noticeTime: 0.2)
    fixture.world.landsInField = false
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: false))
    fixture.controller.reopen()
    try await Task.sleep(nanoseconds: 500_000_000)
    #expect(fixture.controller.isPresented)
    #expect(fixture.controller.session?.state == .ready)
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: false))
    await fixture.wait("the notice to go") { !fixture.controller.isPresented }
  }

  // MARK: - History

  @Test func draftClosedWithoutAPasteIsKeptOnce() async {
    let fixture = CommandModeFixture()
    fixture.world.answer("Hi team.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    fixture.controller.close()
    #expect(fixture.saved.map(\.output) == ["Hi team."])
    #expect(fixture.saved.map(\.transcript) == ["hi team"])
    #expect(fixture.saved.first?.recording == CommandModeFixture.recording(of: "hi team"))
    #expect(fixture.world.inserted.isEmpty)
    // The same text again is the same entry, closed or pasted.
    fixture.controller.reopen()
    fixture.controller.close()
    fixture.controller.reopen()
    fixture.controller.paste()
    await fixture.reach(.pasted(confirmed: true))
    fixture.controller.close()
    #expect(fixture.saved.count == 1)
    // Changed text is not, and its recording is in the first one.
    fixture.controller.reopen()
    fixture.controller.edit("Hi all.")
    fixture.controller.close()
    #expect(fixture.saved.map(\.output) == ["Hi team.", "Hi all."])
    #expect(fixture.saved.last?.recording == nil)
    #expect(fixture.discarded.isEmpty)
  }

  @Test func recordingsOfASessionWithSeveralTurnsAreDeleted() async {
    let fixture = CommandModeFixture()
    for draft in ["One.", "Two.", "Three."] { fixture.world.answer(draft) }
    for words in ["one", "two", "three"] {
      await fixture.say(words)
      await fixture.reach(.ready)
    }
    #expect(fixture.discarded == ["one", "two", "three"].map(CommandModeFixture.recording(of:)))
    fixture.controller.close()
    // Transcribing an entry again uses its recording, which would be one turn of three.
    #expect(fixture.saved.map(\.transcript) == ["one\ntwo\nthree"])
    #expect(fixture.saved.map(\.output) == ["Three."])
    #expect(fixture.saved.first?.recording == nil)
  }

  @Test func recordingOfATurnWithoutWordsAfterCloseIsDeleted() async {
    let fixture = CommandModeFixture()
    _ = fixture.controller.beginTurn()
    fixture.controller.recordingStarted()
    fixture.controller.recordingStopped(keyUp: DictationClock.now())
    let turn = fixture.controller.currentTurn
    fixture.controller.close()
    await fixture.controller.receive(CommandModeFixture.result(" ..."), turn: turn)
    #expect(fixture.saved.isEmpty)
    #expect(fixture.discarded == [CommandModeFixture.recording(of: " ...")])
  }

  @Test func spellingRulesAndCopyUseTheDraft() async {
    let fixture = CommandModeFixture()
    fixture.preferences.spellingRules = "teem -> team"
    fixture.world.answer("Hi teem.")
    await fixture.say("hi team")
    await fixture.reach(.ready)
    fixture.controller.copy()
    #expect(fixture.clipboard == "Hi team.")
  }

  @Test func timingLineHoldsNumbersOnly() {
    var timings = CommandTurnTimings(turn: 2, keyUp: 10)
    timings.panel = 10.0204
    timings.transcript = 10.9
    #expect(timings.logLine(outcome: "ready") == "[CommandTiming] turn=2 outcome=ready "
      + "panelMs=20 transcriptMs=900 firstTextMs=- readyMs=- form=- tries=1")
    timings.ready = 11.5
    timings.isEdit = true
    timings.isSecondTry = true
    #expect(timings.logLine(outcome: "ready").hasSuffix("readyMs=1500 form=edits tries=2"))
  }

  @Test func commandTurnsRecordWithoutReadingTheAppTwice() async throws {
    #expect(CommandModeController.text("a", replacing: "  b\n") == "  a\n")
    #expect(CommandModeController.text("a", replacing: nil) == "a")
    #expect(CommandModeController.text("a", replacing: " \n") == "a")
  }
}

import AppKit
import Carbon.HIToolbox
import Combine
import Foundation
import Testing
@testable import WonderWhisper

/// The real Command panel, far off every display, driven by synthetic clicks and key presses
/// sent to its window only (never the system event stream). It is never made key and the app
/// never activates. The app behind it, the writer and the paste are scripted
/// (`CommandModeFixture`).
///
/// Exercised: Paste, Paste here, Paste as spoken, Esc (cancel, stop, close), Undo, Copy, Try
/// again and Use as text, each by click and by key; × on kept words and on what was read, and
/// the sources, by click; typing, Shift-Return and Redo by key. Not exercised here: that the panel
/// takes the keyboard from the app behind it, which needs a real one, and that the browser opens.
@MainActor
@Suite(.serialized)
struct CommandPanelClickTests {
  /// A click would make the panel key, and the app active with it.
  private final class StageWindow: CommandPanelWindow {
    override var canBecomeKey: Bool { false }
  }

  @MainActor
  private final class Stage {
    let fixture = CommandModeFixture()
    let panel: CommandPanelController
    var cancelled = 0

    init() {
      panel = CommandPanelController(
        commandMode: fixture.controller, shortcut: { "Right ⌥" },
        level: Empty().eraseToAnyPublisher(), heard: Empty().eraseToAnyPublisher(),
        window: StageWindow(),
        orderFront: { window in
          window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
          window.alphaValue = 0
          window.orderFrontRegardless()
        },
        makeKey: { _ in }
      )
      fixture.controller.cancelRecording = { [weak self] in
        self?.cancelled += 1
        self?.fixture.controller.cancelTurn()
      }
    }

    var session: CommandSession? { fixture.controller.session }
    var textView: CommandDraftTextView? { find(CommandDraftTextView.self).first }

    func settle(milliseconds: UInt64 = 200) async {
      window.contentView?.layoutSubtreeIfNeeded()
      try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
      window.contentView?.layoutSubtreeIfNeeded()
    }

    var window: NSPanel { panel.window }

    func has(_ action: CommandPanelAction) -> Bool { anchor(action.controlID) != nil }
    func has(lock index: Int) -> Bool {
      anchor(CommandPanelContent.Lock.controlID(index)) != nil
    }

    /// Clicks a control where it is drawn, after checking that a hit test there reaches it.
    func click(
      _ action: CommandPanelAction, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
      try await click(control: action.controlID, sourceLocation: sourceLocation)
    }

    /// Lets the kept words at this place in their row change again.
    func click(
      lock index: Int, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
      try await click(
        control: CommandPanelContent.Lock.controlID(index), sourceLocation: sourceLocation
      )
    }

    func has(control: String) -> Bool { anchor(control) != nil }

    func click(
      control: String, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
      await settle()
      let anchor = try #require(
        anchor(control), "No control for \(control)", sourceLocation: sourceLocation
      )
      let centre = anchor.convert(NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: nil)
      let host = try #require(window.contentView)
      let frameView = try #require(host.superview)
      let hit = frameView.hitTest(frameView.convert(centre, from: nil))
      #expect(
        hit.map { $0.isDescendant(of: host) && !($0 is NSTextView) } == true,
        "The hit test for \(control) reached \(String(describing: hit))",
        sourceLocation: sourceLocation
      )
      await SyntheticClickGate.run {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          guard let event = NSEvent.mouseEvent(
            with: type, location: centre, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1,
            pressure: type == .leftMouseDown ? 1 : 0
          ) else { continue }
          window.sendEvent(event)
          await settle(milliseconds: 50)
        }
      }
      // Other suites check that no click activates the app, and run at the same time.
      #expect(!window.isKeyWindow && !NSApp.isActive, sourceLocation: sourceLocation)
      // Outside the gate, which every other suite that clicks waits for.
      await settle()
    }

    func press(_ code: Int, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = []) {
      guard let event = CommandPanelEvents.key(
        code, characters, modifiers, window: window.windowNumber
      ) else { return }
      if modifiers.contains(.command) {
        _ = window.performKeyEquivalent(with: event)
      } else {
        window.sendEvent(event)
      }
    }

    func close() { window.orderOut(nil) }

    /// A session with one finished draft on screen.
    func ready(_ drafts: String...) async {
      for draft in drafts { fixture.world.answer(draft, reading: "instruction") }
      for draft in drafts {
        await fixture.say("write \(draft)")
        await fixture.reach(.ready)
      }
      await settle()
    }

    private func anchor(_ control: String) -> NSView? {
      find(HitTestAnchor.AnchorView.self).first { $0.accessibilityIdentifier() == control }
    }

    private func find<Kind: NSView>(_ kind: Kind.Type) -> [Kind] {
      var found: [Kind] = []
      func walk(_ view: NSView) {
        if let match = view as? Kind, !view.isHiddenOrHasHiddenAncestor { found.append(match) }
        view.subviews.forEach(walk)
      }
      if let content = window.contentView { walk(content) }
      return found
    }
  }

  @Test func pasteByClickAndByReturn() async throws {
    let clicked = Stage()
    defer { clicked.close() }
    await clicked.ready("One.")
    try await clicked.click(.paste)
    await clicked.fixture.reach(.pasted(confirmed: true))
    #expect(clicked.fixture.world.inserted == ["One."])
    #expect(!clicked.window.isVisible)

    let pressed = Stage()
    defer { pressed.close() }
    await pressed.ready("One.")
    pressed.press(kVK_Return)
    pressed.press(kVK_Return)
    await pressed.fixture.reach(.pasted(confirmed: true))
    #expect(pressed.fixture.world.inserted == ["One."])
  }

  @Test func pasteHereAfterThePlaceChanged() async throws {
    let stage = Stage()
    defer { stage.close() }
    await stage.ready("One.")
    stage.fixture.world.title = "random"
    stage.press(kVK_Return)
    await stage.fixture.wait("refusal") { stage.session?.placeMismatch == .otherTitle }
    #expect(stage.window.isVisible)
    #expect(stage.fixture.world.inserted.isEmpty)
    try await stage.click(.copy)
    #expect(stage.fixture.clipboard == "One.")
    try await stage.click(.paste)
    await stage.fixture.reach(.pasted(confirmed: true))
    #expect(stage.fixture.world.inserted == ["One."])
  }

  @Test func undoByClickAndKeyAndRedoByKey() async throws {
    let stage = Stage()
    defer { stage.close() }
    await stage.ready("One.", "Two.")
    try await stage.click(.undo)
    #expect(stage.session?.draft == "One.")
    await stage.settle()
    #expect(stage.textView?.string == "One.")
    #expect(!stage.has(.undo))
    stage.press(kVK_ANSI_Z, "z", [.command, .shift])
    #expect(stage.session?.draft == "Two.")
    stage.press(kVK_ANSI_Z, "z", .command)
    #expect(stage.session?.draft == "One.")
  }

  @Test func otherReadingByClickAndByTab() async throws {
    let stage = Stage()
    defer { stage.close() }
    await stage.ready("One.")
    stage.fixture.world.answer("Two.")
    try await stage.click(.flipReading)
    await stage.fixture.reach(.ready)
    #expect(stage.session?.draft == "Two.")
    #expect(stage.session?.currentReading?.reading == .content)
    stage.fixture.world.answer("Three.")
    stage.press(kVK_Tab)
    await stage.fixture.reach(.ready)
    #expect(stage.session?.draft == "Three.")
    #expect(stage.session?.currentReading?.reading == .instruction)
  }

  @Test func failedWriterRetriesByClickAndKeyAndPastesAsSpoken() async throws {
    let stage = Stage()
    defer { stage.close() }
    for _ in 1...3 { stage.fixture.world.failNextAnswer() }
    await stage.fixture.say("hi team")
    await stage.fixture.reach(.failed(.writing))
    try await stage.click(.retry)
    await stage.fixture.wait("second request") { stage.fixture.world.requests.count == 2 }
    await stage.fixture.reach(.failed(.writing))
    stage.press(kVK_ANSI_R, "r", .command)
    await stage.fixture.wait("third request") { stage.fixture.world.requests.count == 3 }
    await stage.fixture.reach(.failed(.writing))
    try await stage.click(.paste)
    await stage.fixture.reach(.pasted(confirmed: true))
    #expect(stage.fixture.world.inserted == ["hi team"])
  }

  private static func lockAnswer(_ phrases: String...) -> String {
    "<READING>instruction</READING><SCOPE>none</SCOPE>"
      + phrases.map { "<LOCK>\($0)</LOCK>" }.joined()
  }

  @Test func keptWordsAreLetGoByClick() async throws {
    let stage = Stage()
    defer { stage.close() }
    await stage.ready("Meet before the film on Saturday.")
    let plain = stage.window.frame.height
    stage.fixture.world.answer(raw: Self.lockAnswer("before the film", "Saturday"))
    await stage.fixture.say("don't change before the film and saturday")
    await stage.fixture.reach(.ready)
    await stage.settle()
    #expect(stage.session?.lockedPhrases == ["before the film", "Saturday"])
    #expect(stage.has(lock: 1))
    #expect(stage.window.frame.height > plain)
    let storage = try #require(stage.textView?.textStorage)
    #expect(storage.attribute(.underlineStyle, at: 5, effectiveRange: nil) != nil)
    #expect(storage.attribute(.underlineStyle, at: 0, effectiveRange: nil) == nil)

    try await stage.click(lock: 0)
    #expect(stage.session?.lockedPhrases == ["Saturday"])
    #expect(storage.attribute(.underlineStyle, at: 5, effectiveRange: nil) == nil)
    #expect(!stage.has(lock: 1))
    try await stage.click(lock: 0)
    #expect(stage.session?.lockedPhrases == [])
    #expect(!stage.has(lock: 0))
    #expect(stage.session?.draft == "Meet before the film on Saturday.")
  }

  /// The row scrolls when it is full, and nothing in it does anything while a turn is heard.
  @Test func keptWordsStayInOneRowAndHoldStillDuringATurn() async throws {
    let stage = Stage()
    defer { stage.close() }
    let phrases = (1...9).map { "a fairly long phrase number \($0)" }
    await stage.ready(phrases.joined(separator: ", "))
    stage.fixture.world.answer(raw: Self.lockAnswer(phrases[0]))
    await stage.fixture.say("don't change the first one")
    await stage.fixture.reach(.ready)
    await stage.settle()
    let oneRow = stage.window.frame.height
    stage.fixture.world.answer(raw: phrases.dropFirst().reduce(Self.lockAnswer()) {
      $0 + "<LOCK>\($1)</LOCK>"
    })
    await stage.fixture.say("don't change the others")
    await stage.fixture.reach(.ready)
    await stage.settle()
    #expect(stage.session?.lockedPhrases.count == 9)
    #expect(stage.window.frame.height == oneRow)

    _ = stage.fixture.controller.beginTurn()
    try await stage.click(lock: 0)
    #expect(stage.session?.lockedPhrases.count == 9)
    stage.fixture.controller.cancelTurn()
  }

  private static func lookupAnswer() -> String {
    CommandLookupControllerTests.answer("the address", around: "We meet at %.")
  }

  @Test func whatWasReadIsTakenOutByClick() async throws {
    let stage = Stage()
    defer { stage.close() }
    let (reader, end) = try CommandNotesReaderTests.reader(["Berlin": "Berlin is on 4 May."])
    defer { end() }
    stage.fixture.notes = reader
    stage.fixture.world.windowText = "Priya: when is it?"
    stage.fixture.world.answer("On 4 May.")
    _ = stage.fixture.controller.beginTurn()
    stage.fixture.controller.recordingStarted()
    await stage.settle()
    stage.fixture.controller.recordingStopped(keyUp: DictationClock.now())
    await stage.fixture.controller.receive(
      CommandModeFixture.result("use my notes to say when Berlin is"),
      turn: stage.fixture.controller.currentTurn
    )
    await stage.fixture.reach(.ready)
    #expect(stage.session?.references.map(\.kind) == [.windowText, .notes])
    for kind in [CommandReference.Kind.windowText, .notes] {
      try await stage.click(control: kind.controlID)
      #expect(stage.session?.references.contains { $0.kind == kind } == false)
      #expect(!stage.has(control: kind.controlID))
    }
    #expect(stage.session?.draft == "On 4 May.")
    #expect(stage.fixture.world.requests.count == 1)
  }

  @Test func theChatIsTakenOutByClick() async throws {
    let stage = Stage()
    defer { stage.close() }
    stage.fixture.world.title = "Tamsin - Beeper"
    stage.fixture.chat = CommandBeeperReaderTests.reader(
      chats: [.init(id: "c", title: "Tamsin")]
    ) { _ in [CommandBeeperReaderTests.message("Seven?", at: 1)] }
    stage.fixture.world.answer("Yes.")
    _ = stage.fixture.controller.beginTurn()
    stage.fixture.controller.recordingStarted()
    await stage.settle()
    stage.fixture.controller.recordingStopped(keyUp: DictationClock.now())
    await stage.fixture.controller.receive(
      CommandModeFixture.result("yes"), turn: stage.fixture.controller.currentTurn
    )
    await stage.fixture.reach(.ready)
    try await stage.click(control: CommandReference.Kind.messages.controlID)
    #expect(stage.session?.references.isEmpty == true)
  }

  @Test func sourcesOpenByClickOnly() async throws {
    let one = Stage()
    defer { one.close() }
    one.fixture.world.find(.found(try CommandLookupSessionTests.fact()))
    one.fixture.world.answer(raw: Self.lookupAnswer())
    await one.fixture.say("insert the address")
    await one.fixture.wait("fact") { one.session?.sources.count == 1 }
    #expect(one.fixture.opened.isEmpty)
    try await one.click(control: CommandPanelContent.sourceControlID(0))
    #expect(one.fixture.opened.map(\.absoluteString) == ["https://example.com/contact"])

    let two = Stage()
    defer { two.close() }
    let pages = ["https://example.com/a", "https://example.org/b"].compactMap {
      CommandSource(address: $0, title: "Page")
    }
    let fact = try #require(CommandFact("8 Road", sources: pages, cue: CommandSpokenCue("")))
    two.fixture.world.find(.found(fact))
    two.fixture.world.answer(raw: Self.lookupAnswer())
    await two.fixture.say("insert the address")
    await two.fixture.wait("fact") { two.session?.sources.count == 2 }
    try await two.click(control: CommandPanelContent.sourceControlID(1))
    try await two.click(control: CommandPanelContent.sourceControlID(0))
    #expect(two.fixture.opened.map(\.absoluteString)
      == ["https://example.org/b", "https://example.com/a"])
    #expect(two.session?.state == .ready)
  }

  /// The words did not ask for a search in a way that can be told: a click or ⌘R does.
  @Test func aMissingDetailIsLookedUpByClickAndByKey() async throws {
    for byKey in [false, true] {
      let stage = Stage()
      defer { stage.close() }
      stage.fixture.world.answer(raw: Self.lookupAnswer())
      await stage.fixture.say("put it in there")
      await stage.fixture.reach(.ready)
      await stage.settle()
      #expect(stage.fixture.world.searches.isEmpty)
      stage.fixture.world.find(.found(try CommandLookupSessionTests.fact()))
      if byKey {
        stage.press(kVK_ANSI_R, "r", .command)
      } else {
        try await stage.click(.retry)
      }
      await stage.fixture.wait("fact") { stage.session?.draft == "We meet at 8 Grange Road." }
      #expect(stage.fixture.world.searches == ["put it in there"])
      #expect(stage.fixture.world.requests.count == 1)
    }
  }

  /// While a fact is looked up the draft can be typed in, Return waits, and Escape and ⌘R go to the
  /// search.
  @Test func theSearchIsStoppedAndTriedAgainAndTypingGoesOn() async throws {
    let stage = Stage()
    defer { stage.close() }
    stage.fixture.world.holdsSearch = true
    stage.fixture.world.answer(raw: Self.lookupAnswer())
    await stage.fixture.say("insert the address")
    await stage.fixture.reach(.ready)
    await stage.settle()
    stage.press(kVK_Return)
    try await stage.click(.paste)
    #expect(stage.session?.state == .ready)
    #expect(stage.fixture.world.inserted.isEmpty)
    try await stage.click(.escape)
    #expect(stage.session?.lookup?.state == .stopped)
    #expect(stage.window.isVisible)
    try await stage.click(.retry)
    #expect(stage.session?.isLookingUp == true)
    stage.press(kVK_Escape)
    #expect(stage.session?.lookup?.state == .stopped)

    stage.fixture.world.find(.found(try CommandLookupSessionTests.fact()))
    stage.press(kVK_ANSI_R, "r", .command)
    await stage.settle()
    let text = try #require(stage.textView)
    #expect(text.isEditable)
    check(stage.window.makeFirstResponder(text))
    text.setSelectedRange(NSRange(location: 2, length: 0))
    stage.press(kVK_ANSI_X, "x")
    stage.fixture.world.holdsSearch = false
    await stage.fixture.wait("fact") { stage.session?.draft == "Wex meet at 8 Grange Road." }
    await stage.settle()
    #expect(text.string == "Wex meet at 8 Grange Road.")
    #expect(text.selectedRange() == NSRange(location: 3, length: 0))
    stage.press(kVK_Return)
    await stage.fixture.reach(.pasted(confirmed: true))
    #expect(stage.fixture.world.inserted == ["Wex meet at 8 Grange Road."])
  }

  @Test func draftKeptForItsLockIsTriedAgainAfterLettingGo() async throws {
    let stage = Stage()
    defer { stage.close() }
    await stage.ready("Meet before the film.")
    stage.fixture.world.answer(raw: Self.lockAnswer("before the film"))
    await stage.fixture.say("don't change before the film")
    await stage.fixture.reach(.ready)
    let change = "<SCOPE>1</SCOPE><EDIT block=\"1\">Meet at 6.</EDIT>"
    for _ in 1...3 { stage.fixture.world.answer(raw: change) }
    await stage.fixture.say("say at 6")
    await stage.fixture.reach(.failed(.lock(["before the film"])))
    try await stage.click(lock: 0)
    try await stage.click(.retry)
    await stage.fixture.reach(.ready)
    #expect(stage.session?.draft == "Meet at 6.")
  }

  @Test func typingInKeptWordsEndsTheirMarkAndUndoBringsItBack() async throws {
    let stage = Stage()
    defer { stage.close() }
    await stage.ready("Meet before the film")
    stage.fixture.world.answer(raw: Self.lockAnswer("before the film"))
    await stage.fixture.say("don't change before the film")
    await stage.fixture.reach(.ready)
    await stage.settle()
    let text = try #require(stage.textView)
    check(stage.window.makeFirstResponder(text))
    text.setSelectedRange(NSRange(location: 8, length: 0))
    stage.press(kVK_ANSI_X, "x")
    #expect(stage.session?.draft == "Meet befxore the film")
    await stage.settle()
    #expect(!stage.has(lock: 0))
    stage.press(kVK_ANSI_Z, "z", .command)
    await stage.settle()
    #expect(stage.has(lock: 0))
  }

  @Test func escapeCancelsStopsAndCloses() async throws {
    let listening = Stage()
    defer { listening.close() }
    _ = listening.fixture.controller.beginTurn()
    try await listening.click(.escape)
    #expect(listening.cancelled == 1)
    #expect(!listening.window.isVisible)

    let stage = Stage()
    defer { stage.close() }
    stage.fixture.world.holdsWriter = true
    stage.fixture.world.answer("One.")
    await stage.fixture.say("one")
    // Paste cannot be pressed while the draft arrives.
    stage.press(kVK_Return)
    try await stage.click(.paste)
    #expect(stage.session?.state == .writing)
    try await stage.click(.escape)
    #expect(stage.session?.state == .failed(.stopped))
    stage.press(kVK_Escape)
    #expect(stage.session?.state == .closed)
    #expect(!stage.window.isVisible)
    #expect(stage.fixture.world.inserted.isEmpty)
    stage.fixture.world.holdsWriter = false
  }

  @Test func typingEditsTheDraftAsOneVersion() async throws {
    let stage = Stage()
    defer { stage.close() }
    await stage.ready("One.")
    let text = try #require(stage.textView)
    #expect(text.isEditable)
    check(stage.window.makeFirstResponder(text))
    stage.press(kVK_ANSI_A, "a")
    stage.press(kVK_Return, "\r", .shift)
    stage.press(kVK_ANSI_B, "b")
    #expect(stage.session?.draft == "One.a\nb")
    #expect(stage.session?.versions.count == 2)
    #expect(stage.fixture.world.inserted.isEmpty)
    // Copy takes the selected words when there are any, otherwise the draft.
    stage.press(kVK_ANSI_C, "c", .command)
    #expect(stage.fixture.clipboard == "One.a\nb")
  }

  @Test func panelGrowsWithItsTextUpToItsLimitAndMarksChanges() async throws {
    let stage = Stage()
    defer { stage.close() }
    let long = (1...80).map { "Line \($0)" }.joined(separator: "\n")
    await stage.ready("One.")
    let short = stage.window.frame.height
    stage.fixture.world.answer("One.\n" + long)
    await stage.fixture.say("longer")
    await stage.fixture.reach(.ready)
    await stage.settle()
    let screen = NSScreen.main?.visibleFrame.height ?? 900
    #expect(stage.window.frame.height > short)
    #expect(stage.window.frame.height <= screen * 0.6 + 1)
    #expect(stage.textView?.changeBars.count == 1)
  }

  @Test func panelNeverActivatesTheAppOrBecomesMain() async {
    let stage = Stage()
    defer { stage.close() }
    await stage.ready("One.")
    #expect(CommandPanelWindow().canBecomeKey)
    #expect(!stage.window.canBecomeMain)
    #expect(stage.window.styleMask.contains(.nonactivatingPanel))
    #expect(stage.window.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
    #expect(!NSApp.isActive)
  }
}

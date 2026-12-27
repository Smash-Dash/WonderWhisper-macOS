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
/// Exercised: Paste, Paste here, Paste as spoken, Esc (cancel, stop, close), the previous and next
/// draft, Copy, Try again and Use as text, each by click and by key; × on kept words by click;
/// typing and Shift-Return by key. Not
/// exercised here: that the panel takes the keyboard from the app behind it, which needs a real
/// one.
@MainActor
@Suite(.serialized)
struct CommandPanelClickTests {
  @MainActor
  private final class Announcements {
    var said: [String] = []
    var keyboardTaken = 0
  }

  @MainActor
  private final class Stage {
    let fixture = CommandModeFixture()
    let panel: CommandPanelController
    var cancelled = 0
    /// How often the panel asked for the keyboard.
    var keyboardTaken: Int { announcements.keyboardTaken }
    private let announcements: Announcements

    init(clicks: CommandAppClicks? = nil) {
      let announcements = Announcements()
      self.announcements = announcements
      panel = CommandPanelController(
        commandMode: fixture.controller, shortcut: { "Right ⌥" },
        level: Empty().eraseToAnyPublisher(), heard: Empty().eraseToAnyPublisher(),
        orderFront: { window in
          window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
          window.alphaValue = 0
          // A click would make the panel key, and this app active for every other suite.
          (window as? CommandPanelWindow)?.takesKeyboard = false
          window.orderFrontRegardless()
        },
        makeKey: { _ in announcements.keyboardTaken += 1 },
        announce: { message, _ in announcements.said.append(message) },
        clicks: clicks
      )
      fixture.controller.cancelRecording = { [weak self] in
        self?.cancelled += 1
        self?.fixture.controller.cancelTurn()
      }
    }

    /// Which drafts VoiceOver was told about.
    var announced: [String] {
      announcements.said.filter { $0.contains(" of ") || $0 == CommandPanelCopy.original }
    }
    func size(of action: CommandPanelAction) -> NSSize? { anchor(action.controlID)?.frame.size }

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

    private func click(control: String, sourceLocation: SourceLocation) async throws {
      await settle()
      var isFound = false
      await SyntheticClickGate.run {
        // Only now: the panel can have changed its height while another suite was clicking.
        guard let anchor = anchor(control), let host = window.contentView,
              let frameView = host.superview else { return }
        isFound = true
        let centre = anchor.convert(
          NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: nil
        )
        let hit = frameView.hitTest(frameView.convert(centre, from: nil))
        #expect(
          hit.map { $0.isDescendant(of: host) && !($0 is NSTextView) } == true,
          "The hit test for \(control) reached \(String(describing: hit))",
          sourceLocation: sourceLocation
        )
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          guard let event = NSEvent.mouseEvent(
            with: type, location: centre, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1,
            pressure: type == .leftMouseDown ? 1 : 0
          ) else { continue }
          SyntheticClickGate.send(event, to: window)
          await settle(milliseconds: 50)
        }
      }
      try #require(isFound, "No control for \(control)", sourceLocation: sourceLocation)
      // The other click suites check that this app was left alone.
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

  /// A panel that asks for a place, because the first one has changed.
  private func asking(_ desk: CommandAppClicksDesk, _ drafts: String...) async throws -> Stage {
    let stage = Stage(clicks: desk.clicks)
    for draft in drafts { await stage.ready(draft) }
    desk.click()
    #expect(!desk.isReturnClaimed, "No place is asked for")
    stage.fixture.world.title = "random"
    stage.press(kVK_Return)
    await stage.fixture.wait("refusal") { stage.session?.placeMismatch == .otherTitle }
    await stage.settle()
    try #require(stage.session?.asksForPlace == true)
    return stage
  }

  /// The panel never takes the keyboard because of a click elsewhere, not even to paste.
  @Test func theKeyboardStaysWithTheClickedAppAndReturnPastesThere() async throws {
    let desk = CommandAppClicksDesk()
    let stage = try await asking(desk, "One.")
    defer { stage.close() }
    let taken = stage.keyboardTaken
    desk.click(times: 3, every: 0.3)
    desk.pass(20)
    #expect(stage.keyboardTaken == taken)
    #expect(desk.pressReturn())
    await stage.fixture.reach(.pasted(confirmed: true))
    #expect(stage.fixture.world.inserted == ["One."])
    #expect(!desk.isReturnClaimed)
    desk.click()
    #expect(!desk.isReturnClaimed && stage.keyboardTaken == taken)
  }

  @Test func returnAfterAClickNeverPastesIntoAPasswordField() async throws {
    let desk = CommandAppClicksDesk()
    let stage = try await asking(desk, "One.")
    defer { stage.close() }
    let password = ScriptedAXElement(role: "AXTextField", subrole: "AXSecureTextField")
    stage.fixture.world.app.focus = (.success, password)
    desk.click()
    #expect(desk.pressReturn())
    await stage.fixture.wait("refusal") { stage.session?.placeMismatch == .secureField }
    #expect(stage.fixture.world.inserted.isEmpty)
  }

  /// Without text there is nothing to paste, and no place is asked for.
  @Test func anEmptiedDraftClaimsNothingAndARestoredOneDoes() async throws {
    let desk = CommandAppClicksDesk()
    let stage = try await asking(desk, "One.", "Two.")
    defer { stage.close() }
    let command = try #require(stage.fixture.controller)
    desk.click()
    #expect(desk.isReturnClaimed)
    command.edit("")
    await stage.settle()
    #expect(!desk.isReturnClaimed)
    desk.click()
    #expect(!desk.isReturnClaimed)
    // Typed anew.
    command.edit("Three.")
    await stage.settle()
    desk.click()
    #expect(desk.isReturnClaimed)
    // Closed on an emptied draft, opened again, and back to one with text.
    command.edit("")
    command.close()
    #expect(!desk.isReturnClaimed)
    command.reopen()
    await stage.settle()
    desk.click()
    #expect(!desk.isReturnClaimed)
    command.undo()
    await stage.settle()
    try #require(stage.session?.asksForPlace == true)
    desk.click()
    #expect(desk.isReturnClaimed)
  }

  /// What `DictationViewModel` calls when a dictation or Paste Last begins.
  @Test func returnIsGivenBackWhenADictationBegins() async throws {
    let desk = CommandAppClicksDesk()
    let stage = try await asking(desk, "One.")
    defer { stage.close() }
    let taken = stage.keyboardTaken
    desk.click()
    #expect(desk.isReturnClaimed)
    stage.fixture.controller.yieldKeyboard()
    #expect(!desk.isReturnClaimed)
    desk.pass(10)
    #expect(stage.keyboardTaken == taken && stage.fixture.world.inserted.isEmpty)
  }

  /// An input method has a word open in the draft, but the keyboard is in the other app.
  @Test func aWordLeftOpenInTheDraftDoesNotStopThePaste() async throws {
    let desk = CommandAppClicksDesk()
    let stage = try await asking(desk, "One.")
    defer { stage.close() }
    let text = try #require(stage.textView)
    stage.window.makeFirstResponder(text)
    text.setMarkedText(
      "に", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0)
    )
    try #require(text.hasMarkedText())
    desk.click()
    #expect(desk.pressReturn())
    await stage.fixture.reach(.pasted(confirmed: true))
    #expect(stage.fixture.world.inserted.count == 1)
  }

  @Test func anotherDraftByClickAndByKey() async throws {
    let stage = Stage()
    defer { stage.close() }
    await stage.ready("One.")
    #expect(!stage.has(.undo) && !stage.has(.redo))
    await stage.ready("Two.", "Three.")
    // At the end there is nothing after it, by click or by key.
    try await stage.click(.redo)
    stage.press(kVK_ANSI_RightBracket, "]", .command)
    #expect(stage.session?.draft == "Three.")
    #expect(stage.announced.isEmpty)
    try await stage.click(.undo)
    #expect(stage.session?.draft == "Two.")
    #expect(stage.textView?.string == "Two.")
    #expect(stage.announced == ["Draft 2 of 3"])
    stage.press(kVK_ANSI_LeftBracket, "[", .command)
    #expect(stage.session?.draft == "One.")
    try await stage.click(.undo)
    #expect(stage.session?.draft == "One.")
    try await stage.click(.redo)
    #expect(stage.session?.draft == "Two.")
    stage.press(kVK_ANSI_Z, "z", .command)
    #expect(stage.session?.draft == "One.")
    stage.press(kVK_ANSI_Z, "z", [.command, .shift])
    stage.press(kVK_ANSI_RightBracket, "]", .command)
    #expect(stage.session?.draft == "Three.")
    #expect(stage.announced == [2, 1, 2, 1, 2, 3].map { "Draft \($0) of 3" })
    #expect(stage.session?.versions.map(\.text) == ["One.", "Two.", "Three."])
    for action in [CommandPanelAction.undo, .redo] {
      let size = try #require(stage.size(of: action))
      #expect(size.width >= 24 && size.height >= 24)
    }
  }

  @Test func theDraftOnScreenIsCopiedTypedInAndPasted() async throws {
    let stage = Stage()
    defer { stage.close() }
    await stage.ready("One.", "Two.", "Three.")
    try await stage.click(.undo)
    try await stage.click(.copy)
    #expect(stage.fixture.clipboard == "Two.")
    let text = try #require(stage.textView)
    check(stage.window.makeFirstResponder(text))
    stage.press(kVK_ANSI_A, "a")
    #expect(stage.session?.versions.map(\.text) == ["One.", "Two.", "Three.", "Two.a"])
    #expect(stage.session?.draftNumber == 4)
    await stage.settle()
    try await stage.click(.undo)
    try await stage.click(.undo)
    #expect(stage.textView?.string == "Two.")
    try await stage.click(.paste)
    await stage.fixture.reach(.pasted(confirmed: true))
    #expect(stage.fixture.world.inserted == ["Two."])
    await stage.fixture.reopen()
    await stage.settle()
    #expect(stage.session?.draftNumber == 2)
    #expect(stage.session?.draftCount == 4)
    try await stage.click(.redo)
    #expect(stage.session?.draft == "Three.")
  }

  /// A draft was pasted over the selected text; the Original brings the old text back.
  @Test func theOriginalPutsTheOldTextBack() async throws {
    let stage = Stage()
    defer { stage.close() }
    let field = stage.fixture.world.field
    field.setText("Hello there", caret: 6, selected: 5)
    await stage.ready("you")
    try await stage.click(.paste)
    await stage.fixture.reach(.pasted(confirmed: true))
    await stage.fixture.reopen()
    await stage.settle()
    try await stage.click(.undo)
    #expect(stage.textView?.string == "there")
    #expect(stage.announced == ["Original"])
    // The user selects what was pasted, and says so with Paste here.
    field.setText("Hello you", caret: 6, selected: 3)
    try await stage.click(.paste)
    await stage.fixture.reach(.pasted(confirmed: true))
    #expect(stage.fixture.world.inserted == ["you", "there"])
    await stage.fixture.reopen()
    #expect(stage.session?.draftNumber == nil && stage.session?.draftCount == 1)
    stage.press(kVK_Return)
    await stage.fixture.reach(.pasted(confirmed: true))
    #expect(stage.fixture.world.inserted == ["you", "there", "there"])
  }

  /// Drawn in every state with the number, and doing nothing in those that do something else.
  @Test func chevronsHoldStillWhileATurnIsUnderWay() async throws {
    let stage = Stage()
    defer { stage.close() }
    await stage.ready("One.", "Two.", "Three.")
    try await stage.click(.undo)
    func holdsStill(_ state: CommandSession.State) async throws {
      #expect(stage.session?.state == state)
      try await stage.click(.undo)
      try await stage.click(.redo)
      stage.press(kVK_ANSI_LeftBracket, "[", .command)
      stage.press(kVK_ANSI_Z, "z", [.command, .shift])
      #expect(stage.session?.state == state)
      #expect(stage.session?.draftNumber == 2)
    }
    _ = stage.fixture.controller.beginTurn()
    try await holdsStill(.listening)
    stage.fixture.controller.cancelTurn()

    stage.fixture.world.holdsWriter = true
    stage.fixture.world.failNextAnswer()
    await stage.fixture.say("change it")
    try await holdsStill(.writing)
    stage.fixture.world.holdsWriter = false
    await stage.fixture.reach(.failed(.writing))
    #expect(stage.session?.draftNumber == 2)
    // The words wait beside whichever draft is on screen.
    try await stage.click(.undo)
    #expect(stage.session?.draft == "One.")
    #expect(stage.has(.retry))
    stage.fixture.world.answer("Four.", reading: "instruction")
    try await stage.click(.retry)
    await stage.fixture.reach(.ready)
    #expect(stage.session?.versions.map(\.text) == ["One.", "Two.", "Three.", "Four."])
    #expect(stage.session?.previousText == "One.")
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

  @Test func typingInKeptWordsEndsTheirMarkAndTheDraftBeforeStillHasIt() async throws {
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

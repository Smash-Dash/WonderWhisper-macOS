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
/// again and Use as text, each by click and by key; typing, Shift-Return and Redo by key. Not
/// exercised here: that the panel takes the keyboard from the app behind it, which needs a real
/// one.
@MainActor
@Suite(.serialized)
struct CommandPanelClickTests {
  @MainActor
  private final class Stage {
    let fixture = CommandModeFixture()
    let panel: CommandPanelController
    var cancelled = 0

    init() {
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

    func has(_ action: CommandPanelAction) -> Bool { anchor(action) != nil }

    /// Clicks a control where it is drawn, after checking that a hit test there reaches it.
    func click(
      _ action: CommandPanelAction, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
      await settle()
      var isFound = false
      await SyntheticClickGate.run {
        // Only now: the panel can have changed its height while another suite was clicking.
        guard let anchor = anchor(action), let host = window.contentView,
              let frameView = host.superview else { return }
        isFound = true
        let centre = anchor.convert(
          NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: nil
        )
        let hit = frameView.hitTest(frameView.convert(centre, from: nil))
        #expect(
          hit.map { $0.isDescendant(of: host) && !($0 is NSTextView) } == true,
          "The hit test for \(action) reached \(String(describing: hit))",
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
      try #require(isFound, "No control for \(action)", sourceLocation: sourceLocation)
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

    private func anchor(_ action: CommandPanelAction) -> NSView? {
      find(HitTestAnchor.AnchorView.self).first {
        $0.accessibilityIdentifier() == action.controlID
      }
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

import AppKit
import Carbon.HIToolbox
import Testing
@testable import WonderWhisper

struct CommandPanelContentTests {
  private static func content(
    _ session: CommandSession, liveText: String = ""
  ) -> CommandPanelContent {
    CommandPanelContent(session: session, liveText: liveText, shortcut: "Right ⌥")
  }

  @Test func listeningShowsTheWordsHeard() {
    let content = Self.content(CommandSession(), liveText: "Okay so")
    #expect(content.text == .spoken("Okay so"))
    #expect(content.isListening)
    #expect(content.keys.map(\.title) == ["Cancel"])
    #expect(content.button == nil)
  }

  @Test func laterTurnKeepsTheDraftInViewWhileListening() throws {
    var session = try CommandSessionTests.written("One.")
    check(session.beginTurn())
    let content = Self.content(session, liveText: "make it")
    #expect(content.text == .draft("One.", changed: [], isEditable: false))
    #expect(content.quote == .init(words: "make it"))
    #expect(content.badge == "Draft 1")
  }

  @Test func writingShowsTheDraftArrivingAndCannotPaste() throws {
    var session = CommandSession()
    let ticket = try need(session.receiveTranscript("hi", turn: session.currentTurn))
    #expect(Self.content(session).text == .spoken("hi"))
    session.receivePartial("Hi Mar", ticket: ticket)
    let content = Self.content(session)
    #expect(content.text == .arriving("Hi Mar"))
    #expect(content.keys.map(\.title) == ["Stop"])
    #expect(content.button == .init(title: "Paste", isEnabled: false))
  }

  @Test func readyAfterAChangeMarksItAndOffersTheOtherReading() throws {
    var session = try CommandSessionTests.written("Hi.\n\nBye.")
    let ticket = try CommandSessionTests.say("ask for a date", in: &session)
    CommandSessionTests.answer("Hi.\n\nWhen?\n\nBye.", ticket: ticket, in: &session)
    let content = Self.content(session)
    #expect(content.badge == "Draft 2")
    #expect(content.text == .draft("Hi.\n\nWhen?\n\nBye.", changed: [2], isEditable: true))
    #expect(content.quote == .init(words: "ask for a date", flipTitle: "Use as text"))
    #expect(content.keys.map(\.cap) == ["Right ⌥", "⌘Z", "Esc"])
    #expect(content.button == .init(title: "Paste", isEnabled: true))
  }

  @Test func contentReadingOffersInstructionAndHasNothingToUndo() throws {
    let content = Self.content(try CommandSessionTests.written())
    #expect(content.quote?.flipTitle == "Use as an instruction")
    #expect(content.keys.map(\.title) == ["Change", "Close"])
  }

  @Test func changedPlaceSaysWhyAndOffersPasteHereAndCopy() throws {
    for mismatch in CommandPlaceMismatch.allCases {
      var session = try CommandSessionTests.written()
      _ = session.beginPaste()
      session.finishPaste(.refused(mismatch))
      let content = Self.content(session)
      #expect(content.notices.map(\.title) == [CommandPanelCopy.mismatch(mismatch)])
      #expect(content.notices.first?.detail == CommandPanelCopy.choosePlace)
      #expect(content.keys.map(\.title) == ["Copy", "Close"])
      #expect(content.button == .init(title: "Paste here", isEnabled: true))
    }
  }

  @Test func failedWriterShowsTheWordsAndOffersThem() throws {
    var session = CommandSession()
    let ticket = try need(session.receiveTranscript("long words", turn: session.currentTurn))
    session.writingFailed(ticket: ticket)
    let content = Self.content(session)
    #expect(content.text == .spoken("long words"))
    #expect(content.notices == [.init(title: CommandPanelCopy.writerFailed, tone: .failure)])
    #expect(content.keys.map(\.title) == ["Try again", "Close"])
    #expect(content.button == .init(title: "Paste as spoken", isEnabled: true))
  }

  @Test func failedChangeKeepsTheDraftAndPastesIt() throws {
    var session = try CommandSessionTests.written("One.")
    let ticket = try CommandSessionTests.say("shorter", in: &session)
    session.writingFailed(ticket: ticket)
    let content = Self.content(session)
    #expect(content.text == .draft("One.", changed: [], isEditable: true))
    #expect(content.quote == .init(words: "shorter"))
    #expect(content.button?.title == "Paste")
  }

  @Test func silenceOffersNoPaste() {
    var session = CommandSession()
    _ = session.receiveTranscript("", turn: session.currentTurn)
    let content = Self.content(session)
    #expect(content.button == nil)
    #expect(content.hasNoText)
    #expect(content.keys.map(\.title) == ["Talk", "Close"])
    #expect(content.notices.map(\.title) == [CommandPanelCopy.noSpeech])
  }

  @Test func lostRecordingSendsNobodyToHistory() {
    func titles(isInHistory: Bool) -> [String] {
      var session = CommandSession()
      session.transcriptionFailed(turn: session.currentTurn, isInHistory: isInHistory)
      return Self.content(session).notices.map(\.title)
    }
    #expect(titles(isInHistory: true) == ["Couldn’t transcribe that. Try again from History."])
    #expect(titles(isInHistory: false) == ["Couldn’t transcribe that. Please speak again."])
  }

  @Test func gapIsSaidUntilItIsFilled() throws {
    var session = CommandSession()
    let ticket = try need(session.receiveTranscript("add it", turn: session.currentTurn))
    let answer = CommandAnswer(reading: .content, draft: "At [look up: hours].", lookup: "hours")
    check(session.receiveAnswer(answer, ticket: ticket))
    #expect(Self.content(session).notices.map(\.title) == [CommandPanelCopy.lookup])
    session.edit("At 9.")
    #expect(Self.content(session).notices.isEmpty)
  }

  @Test func changedLinesIgnoreEmptyOnesAndFirstDrafts() {
    #expect(CommandChangedLines.changed(from: nil, to: "a\nb").isEmpty)
    #expect(CommandChangedLines.changed(from: "a", to: "a\n\nb\nc") == [2, 3])
    #expect(CommandChangedLines.changed(from: "a\nb", to: "a").isEmpty)
  }

  @Test func newCopyIsPlain() {
    let mismatches = CommandPlaceMismatch.allCases.map(CommandPanelCopy.mismatch)
    #expect(Set(mismatches).count == mismatches.count)
    #expect(mismatches.allSatisfy { !$0.contains("\u{2014}") && !$0.contains("\u{2013}") })
  }

  @Test func keysMapToTheirActions() throws {
    func press(
      _ code: Int, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = []
    ) throws -> CommandPanelKeyPress? {
      CommandPanelKeyPress(try #require(CommandPanelEvents.key(code, characters, modifiers)))
    }
    #expect(try press(kVK_Return) == .action(.paste))
    #expect(try press(kVK_ANSI_KeypadEnter) == .action(.paste))
    #expect(try press(kVK_Return, "", .shift) == .newline)
    #expect(try press(kVK_Return, "", .option) == .newline)
    #expect(try press(kVK_Escape) == .action(.escape))
    #expect(try press(kVK_Tab) == .action(.flipReading))
    #expect(try press(kVK_ANSI_Z, "z", .command) == .action(.undo))
    #expect(try press(kVK_ANSI_Z, "Z", [.command, .shift]) == .action(.redo))
    #expect(try press(kVK_ANSI_C, "c", .command) == .action(.copy))
    #expect(try press(kVK_ANSI_R, "r", .command) == .action(.retry))
    #expect(try press(kVK_ANSI_A, "a") == nil)
    #expect(try press(kVK_Return, "", .command) == nil)
  }
}

enum CommandPanelEvents {
  static func key(
    _ code: Int, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], window: Int = 0
  ) -> NSEvent? {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window, context: nil,
      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
      keyCode: UInt16(code)
    )
  }
}

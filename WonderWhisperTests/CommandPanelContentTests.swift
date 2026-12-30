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
    #expect(content.badge == "Draft 2 of 2")
    #expect(content.stepper == .init(hasPrevious: true, hasNext: false))
    #expect(content.text == .draft("Hi.\n\nWhen?\n\nBye.", changed: [2], isEditable: true))
    #expect(content.quote == .init(words: "ask for a date", flipTitle: "Use as text"))
    #expect(content.keys.map(\.cap) == ["Right ⌥", "⌘C", "Esc"])
    #expect(content.button == .init(title: "Paste", isEnabled: true))
  }

  @Test func contentReadingOffersInstructionAndHasNoOtherDraft() throws {
    let content = Self.content(try CommandSessionTests.written())
    #expect(content.quote?.flipTitle == "Use as an instruction")
    #expect(content.keys.map(\.title) == ["Change", "Copy", "Close"])
    #expect(content.badge == "Draft 1")
    #expect(content.stepper == nil)
  }

  @Test func changedPlaceSaysWhyAndOffersPasteHereAndCopy() throws {
    for mismatch in CommandPlaceMismatch.allCases {
      var session = try CommandSessionTests.written()
      _ = session.beginPaste()
      session.finishPaste(.refused(mismatch))
      let content = Self.content(session)
      #expect(content.notices.map(\.title) == [CommandPanelCopy.mismatch(mismatch)])
      #expect(content.notices.first?.detail == CommandPanelCopy.choosePlace)
      // An earlier session was opened to go on with it.
      let goOn = mismatch == .earlierSession ? ["Change"] : []
      #expect(content.keys.map(\.title) == goOn + ["Copy", "Close"])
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

  /// "Hi Lena,\n\nMeet before the film." with its end locked.
  private static func locked() throws -> CommandSession {
    var session = try CommandSessionTests.written("Hi Lena,\n\nMeet before the film.")
    let ticket = try CommandSessionTests.say("keep before the film", in: &session)
    check(session.receiveAnswer(
      CommandAnswer(
        reading: .instruction, draft: "Hi Lena,\n\nMeet before the film.",
        locks: ["before the film"]
      ),
      ticket: ticket
    ))
    return session
  }

  @Test func lockedWordsAreMarkedAndCanBeLetGo() throws {
    var session = try Self.locked()
    var content = Self.content(session)
    #expect(content.locks == [.init(phrase: "before the film", isRemovable: true)])
    #expect(content.text == .draft(
      "Hi Lena,\n\nMeet before the film.", changed: [],
      kept: [NSRange(location: 15, length: 15)], isEditable: true
    ))
    #expect(CommandPanelCopy.kept("before the film") == "Kept: “before the film”")
    // Still shown while the next turn is heard and written, but fixed.
    check(session.beginTurn())
    #expect(Self.content(session).locks == [.init(phrase: "before the film", isRemovable: false)])
    session.cancelRecording()
    session.unlock("before the film")
    content = Self.content(session)
    #expect(content.locks.isEmpty)
    #expect(content.text == .draft(
      "Hi Lena,\n\nMeet before the film.", changed: [], isEditable: true
    ))
  }

  @Test func editArrivesInItsLine() throws {
    var session = try CommandSessionTests.written("A\n\nB")
    let ticket = try CommandSessionTests.say("longer", in: &session)
    #expect(Self.content(session).text == .draft("A\n\nB", changed: [], isEditable: false))
    session.receivePartial("Aa\n\nB", line: 0, ticket: ticket)
    #expect(Self.content(session).text == .arriving("Aa\n\nB", line: 0))
  }

  @Test func keptDraftSaysWhyAndOffersToTryAgain() throws {
    var session = try Self.locked()
    var ticket = try CommandSessionTests.say("shorter", in: &session)
    session.refuseAnswer(.brokenLock(["before the film"], asked: []), ticket: ticket)
    var content = Self.content(session)
    #expect(content.notices == [
      .init(title: CommandPanelCopy.keptWordsWouldChange(["before the film"]), tone: .attention)
    ])
    #expect(content.notices[0].title.contains("“before the film”"))
    #expect(content.keys.map(\.title) == ["Try again", "Close"])
    #expect(content.locks.first?.isRemovable == true)
    #expect(content.quote == .init(words: "shorter"))
    #expect(content.button == .init(title: "Paste", isEnabled: true))
    ticket = try need(session.retry())
    session.refuseAnswer(.outsideScope, ticket: ticket)
    content = Self.content(session)
    #expect(content.notices == [.init(title: CommandPanelCopy.restWouldChange, tone: .attention)])
  }

  /// An answer can be right in form and still do nothing, which a long draft does not show.
  @Test(arguments: [
    ("make that word blue and keep Ann", "Hi Ann.", [], true),
    ("make that word blue and keep Ann", "Hello Ann.", [], false),
    ("make that word blue and keep Ann", "Hi Ann.", ["Ann"], false),
    // The model locked the word the user wanted changed.
    ("change Ann to Bea, leave everything else unchanged", "Hi Ann.", ["Ann"], true),
    ("keep Ann and leave the rest alone", "Hi Ann.", ["Ann"], false),
    ("please don't change the others", "Hi Ann.", ["Ann"], false)
  ])
  func anAnswerThatChangesNothingSaysSo(
    turn: String, draft: String, locks: [String], says: Bool
  ) throws {
    var session = CommandSession()
    session.setSelection("Hi Ann.")
    let ticket = try need(session.receiveTranscript(turn, turn: session.currentTurn))
    var answer = CommandAnswer(draft: draft, form: .edits([], scope: .nothing))
    answer.locks = locks
    session.receiveAnswer(answer, ticket: ticket)
    #expect(Self.content(session).notices
      == (says ? [.init(title: CommandPanelCopy.nothingChanged, tone: .attention)] : []))
    session.undo()
    #expect(Self.content(session).notices.isEmpty)
  }

  @Test func longKeptWordsAreShortened() {
    let title = CommandPanelCopy.kept(String(repeating: "word ", count: 40) + "\nlast words")
    #expect(title.count < 60 && title.contains("…") && !title.contains("\n"))
  }

  @Test func arrivingLineIsFoundInEveryDraft() {
    func line(_ number: Int?, _ text: String) -> String {
      (text as NSString).substring(with: CommandDraftEditor.range(ofLine: number, in: text))
    }
    #expect(line(nil, "a\nb") == "b")
    #expect(line(nil, "a\n") == "")
    #expect(line(0, "a\r\nb") == "a\r")
    #expect(line(1, "👩‍💻\nb\nc") == "b")
    #expect(line(9, "a\nb") == "b")
    #expect(line(0, "") == "")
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
    let answer = CommandAnswer(reading: .content, draft: "At [look up: hours].")
    check(session.receiveAnswer(answer, ticket: ticket))
    #expect(Self.content(session).notices.map(\.title) == [CommandPanelCopy.lookup])
    session.edit("At 9.")
    #expect(Self.content(session).notices.isEmpty)
  }

  @Test func aMissingDetailCanBeLookedUpWhenThatIsOffered() throws {
    let session = try CommandSessionTests.written(CommandLookupSessionTests.draft)
    let offered = CommandPanelContent(
      session: session, liveText: "", shortcut: "", offersLookup: true
    )
    #expect(offered.notices.map(\.title)
      == ["This detail is missing. Look it up or fill it in before you paste."])
    #expect(offered.keys.map(\.title) == ["Look it up", "Close"])
    // What it sends is said by the control, and beside the notice once that is not plain.
    #expect(offered.keys.first?.help == "Searches the web for “the address”")
    #expect(offered.notices.first?.detail == nil)
    let several = CommandPanelContent(
      session: try CommandSessionTests.written("[look up: price] [look up: opening hours]"),
      liveText: "", shortcut: "", offersLookup: true
    )
    #expect(several.notices.map(\.detail) == ["“Look it up” searches the web for “price”."])
    #expect(offered.keys.first?.action == .retry && offered.keys.first?.cap == "⌘R")
    #expect(offered.button?.isEnabled == true)
    let content = Self.content(session)
    #expect(content.notices.map(\.title) == [CommandPanelCopy.lookup])
    #expect(content.keys.map(\.title) == ["Change", "Copy", "Close"])
  }

  @Test func aSearchIsSaidInOneLineUntilItEnds() throws {
    var (session, lookup) = try CommandLookupSessionTests.searching()
    let content = Self.content(session)
    #expect(content.status == "Looking it up…")
    #expect(content.notices.isEmpty)
    #expect(content.keys.map(\.title) == ["Change", "Stop"])
    #expect(content.button == .init(title: "Paste", isEnabled: false))
    guard case .draft(_, _, _, let isEditable) = content.text else {
      Issue.record("\(content.text)")
      return
    }
    #expect(isEditable)

    var failed = session
    failed.finishLookup(.failed, id: lookup.id)
    #expect(Self.content(failed).notices.map(\.title) == [CommandPanelCopy.lookupFailed])
    #expect(Self.content(failed).keys.map(\.title) == ["Try again", "Close"])
    #expect(Self.content(failed).keys.first?.help == "Searches the web for “the address”")
    #expect(Self.content(failed).status == nil)
    #expect(Self.content(failed).button?.isEnabled == true)
    var none = session
    none.finishLookup(.notFound, id: lookup.id)
    #expect(Self.content(none).notices.map(\.title) == [CommandPanelCopy.lookupNotFound])
    #expect(Self.content(none).keys.map(\.title) == ["Change", "Copy", "Close"])
    none.edit(CommandLookupSessionTests.filled)
    #expect(Self.content(none).notices.isEmpty)
    var stopped = session
    stopped.stopLookup()
    #expect(Self.content(stopped).notices.map(\.title) == [CommandPanelCopy.lookup])
    #expect(Self.content(stopped).keys.map(\.title) == ["Try again", "Close"])
    // Nothing to try with once lookups are off or the model has no search.
    for session in [failed, stopped] {
      let off = CommandPanelContent(
        session: session, liveText: "", shortcut: "Right ⌥", canSearch: false
      )
      #expect(off.notices.map(\.title) == [CommandPanelCopy.lookup])
      #expect(off.keys.map(\.title) == ["Change", "Copy", "Close"])
    }

    session.finishLookup(.found(try CommandLookupSessionTests.fact()), id: lookup.id)
    let filled = Self.content(session)
    #expect(filled.sources.map(CommandPanelCopy.source) == ["Source: Cinema · example.com"])
    #expect(filled.notices.isEmpty && filled.status == nil)
  }

  /// The panel speaks of the draft on screen only.
  @Test func anotherDraftDuringASearchLooksAsItAlwaysDoes() throws {
    var (session, lookup) = try CommandLookupSessionTests.searching(selection: "Hi Tom,")
    session.undo()
    let during = Self.content(session)
    #expect(during.badge == "Original")
    #expect(during.status == nil && during.notices.isEmpty)
    #expect(during.keys.map(\.title) == ["Change", "Copy", "Close"])
    #expect(during.button == .init(title: "Paste", isEnabled: true))
    session.finishLookup(.notFound, id: lookup.id)
    #expect(Self.content(session) == during)
    session.redo()
    #expect(Self.content(session).notices.map(\.title) == [CommandPanelCopy.lookupNotFound])
  }

  @Test func onlyWhatWasUsedIsShownAndCanBeTakenOut() throws {
    var session = try CommandSessionTests.written("One.")
    #expect(!Self.content(session).hasPills)
    session.add(CommandReference(kind: .windowText, text: "a"))
    session.add(CommandReference(kind: .notes, text: "", turn: 1))
    #expect(Self.content(session).references == [.init(kind: .windowText, isRemovable: true)])
    check(session.beginPaste() != nil)
    #expect(Self.content(session).references == [.init(kind: .windowText, isRemovable: false)])
  }

  /// A fact fills its gap while the user types elsewhere: the cursor stays beside its words.
  @Test func theCursorStaysWithItsWords() {
    let old = CommandLookupSessionTests.draft
    let new = CommandLookupSessionTests.filled
    func caret(_ location: Int) -> Int {
      CommandDraftEditor.caret(NSRange(location: location, length: 0), from: old, to: new).location
    }
    #expect(caret(3) == 3)
    let sam = (old as NSString).range(of: "Sam").location
    #expect(caret(sam) == (new as NSString).range(of: "Sam").location)
    #expect(caret((old as NSString).length) == (new as NSString).length)
    #expect(CommandDraftEditor.caret(NSRange(location: 1, length: 0), from: "One.", to: "Two!")
      == NSRange(location: 4, length: 0))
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
    let kinds = CommandReference.Kind.allCases
    #expect(Set(kinds.map(CommandPanelCopy.reference)).count == kinds.count)
    #expect(Set(kinds.map(CommandPanelCopy.removeReference)).count == kinds.count)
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
    #expect(try press(kVK_ANSI_LeftBracket, "[", .command) == .action(.undo))
    #expect(try press(kVK_ANSI_RightBracket, "]", .command) == .action(.redo))
    #expect(try press(kVK_ANSI_LeftBracket, "[") == nil)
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

import Foundation
import Testing
@testable import WonderWhisper

/// `#expect` and `#require` cannot take a mutating call; these can.
func check(_ condition: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
  #expect(condition, sourceLocation: sourceLocation)
}

func need<Value>(
  _ value: Value?, sourceLocation: SourceLocation = #_sourceLocation
) throws -> Value {
  try #require(value, sourceLocation: sourceLocation)
}

struct CommandSessionTests {
  /// A session whose first turn was answered with `draft`.
  static func written(
    _ draft: String = "First draft.", said: String = "first draft",
    selection: String? = nil, reading: CommandReading = .content
  ) throws -> CommandSession {
    var session = CommandSession()
    if let selection { session.setSelection(selection) }
    let ticket = try need(session.receiveTranscript(said, turn: session.currentTurn))
    check(session.receiveAnswer(CommandAnswer(reading: reading, draft: draft), ticket: ticket))
    return session
  }

  static func say(_ words: String, in session: inout CommandSession) throws -> CommandTicket {
    check(session.beginTurn())
    session.endRecording(turn: session.currentTurn)
    return try need(session.receiveTranscript(words, turn: session.currentTurn))
  }

  static func answer(
    _ draft: String, reading: CommandReading = .instruction, ticket: CommandTicket,
    in session: inout CommandSession
  ) {
    check(session.receiveAnswer(CommandAnswer(reading: reading, draft: draft), ticket: ticket))
  }

  @Test func firstTurnGoesFromListeningToReady() throws {
    var session = CommandSession()
    #expect(session.state == .listening)
    session.endRecording(turn: session.currentTurn)
    #expect(session.state == .transcribing)
    let ticket = try need(session.receiveTranscript("  hello \n", turn: session.currentTurn))
    #expect(session.state == .writing)
    #expect(session.unansweredText == "hello")
    session.receivePartial("Hel", ticket: ticket)
    #expect(session.partial == "Hel")
    Self.answer("Hello.", reading: .content, ticket: ticket, in: &session)
    #expect(session.state == .ready)
    #expect(session.draft == "Hello.")
    #expect(session.draftNumber == 1)
    #expect(session.partial == nil)
    #expect(session.unansweredText == nil)
    #expect(session.currentReading?.reading == .content)
  }

  @Test func selectionIsVersionZeroAndIsPastedOnceThereIsADraft() throws {
    var session = CommandSession()
    session.setSelection("Old text.")
    #expect(session.draft == "Old text.")
    #expect(session.draftNumber == nil)
    var untouched = session
    #expect(!untouched.canPaste)
    untouched.close()
    #expect(!untouched.canReopen)
    let ticket = try need(session.receiveTranscript("shorter", turn: session.currentTurn))
    #expect(session.exchanges.last?.start == "Old text.")
    // Without a draft only the words can be pasted.
    var failed = session
    failed.writingFailed(ticket: ticket)
    #expect(failed.pastesAsSpoken)
    #expect(failed.beginPaste()?.text == "shorter")
    Self.answer("Old.", ticket: ticket, in: &session)
    #expect(session.draftNumber == 1)
    #expect(session.previousText == "Old text.")
    session.undo()
    #expect(session.draft == "Old text.")
    #expect(session.canPaste && !session.pastesAsSpoken)
    #expect(session.beginPaste() == .init(text: "Old text.", here: false))
  }

  @Test func selectionThatArrivesAfterWritingStartedIsIgnored() throws {
    var session = CommandSession()
    _ = try need(session.receiveTranscript("hello", turn: session.currentTurn))
    session.setSelection("late")
    #expect(session.versions.isEmpty)
  }

  @Test func undoAndRedoWalkTheVersionsAndANewOneGoesToTheEnd() throws {
    var session = try Self.written("One")
    Self.answer("Two", ticket: try Self.say("change", in: &session), in: &session)
    #expect(session.canUndo && !session.canRedo)
    session.undo()
    #expect(session.draft == "One")
    #expect(!session.canUndo && session.canRedo)
    session.redo()
    #expect(session.draft == "Two")
    session.undo()
    Self.answer("Three", ticket: try Self.say("other", in: &session), in: &session)
    #expect(session.versions.map(\.text) == ["One", "Two", "Three"])
    #expect(!session.canRedo)
  }

  @Test func goingBackIsReportedToTheWriter() throws {
    var session = try Self.written("One")
    Self.answer("Two", ticket: try Self.say("change", in: &session), in: &session)
    session.undo()
    _ = try Self.say("something else", in: &session)
    #expect(session.exchanges.last?.change == .wentBack)
    #expect(session.exchanges.last?.start == "One")
    // The other draft is still in the session's memory.
    #expect(session.exchanges.compactMap(\.answer?.draft) == ["One", "Two"])
  }

  @Test func oneStretchOfTypingIsOneVersion() throws {
    var session = try Self.written("One")
    session.edit("One a")
    session.edit("One ab")
    #expect(session.versions.map(\.text) == ["One", "One ab"])
    session.undo()
    #expect(session.draft == "One")
    session.redo()
    session.edit("One abc")
    #expect(session.versions.map(\.text) == ["One", "One ab", "One abc"])
    #expect(session.currentReading == nil)
    #expect(!session.canFlipReading)
    _ = try Self.say("go on", in: &session)
    #expect(session.exchanges.last?.change == .edited)
    #expect(session.exchanges.last?.start == "One abc")
  }

  @Test func typingIsRefusedWhileWriting() throws {
    var session = try Self.written("One")
    _ = try Self.say("change", in: &session)
    session.edit("typed")
    #expect(session.draft == "One")
  }

  @Test func flippingTheReadingWritesAgainFromTheVersionBefore() throws {
    var session = try Self.written("One")
    Self.answer("Two", ticket: try Self.say("make it two", in: &session), in: &session)
    let ticket = try need(session.flipReading())
    let request = try #require(session.exchanges.last)
    #expect(request.readAs == .content)
    #expect(request.change == .reread)
    #expect(request.start == "One")
    #expect(request.spoken.map(\.transcript) == ["make it two"])
    // The model cannot take back the reading the user chose.
    Self.answer("One. Make it two.", reading: .instruction, ticket: ticket, in: &session)
    #expect(session.currentReading?.reading == .content)
    #expect(session.previousText == "One")
    // The first reading is one undo away.
    session.undo()
    #expect(session.draft == "Two")
  }

  @Test func flippingKeepsTheWordsAnsweredTogether() throws {
    var session = try Self.written("One")
    _ = try Self.say("add two", in: &session)
    // Said while the change before it was still being written.
    let both = try Self.say("add three", in: &session)
    Self.answer("One. Two. Three.", ticket: both, in: &session)
    let ticket = try need(session.flipReading())
    let words = ["add two", "add three"]
    #expect(session.exchanges.last?.spoken.map(\.transcript) == words)
    #expect(session.exchanges.last?.start == "One")
    session.writingFailed(ticket: ticket)
    let again = try need(session.retry())
    #expect(session.exchanges.last?.spoken.map(\.transcript) == words)
    Self.answer("One. Add two. Add three.", ticket: again, in: &session)
    _ = try need(session.flipReading())
    #expect(session.exchanges.last?.spoken.map(\.transcript) == words)
  }

  @Test func refusedPasteAsksForAPlaceInEveryStateThatCanPaste() throws {
    var written = try Self.written()
    #expect(!written.asksForPlace)
    _ = try need(written.beginPaste())
    written.finishPaste(.refused(.otherField))
    #expect(written.state == .ready && written.asksForPlace)

    // The words as spoken, after the writer failed.
    var spoken = CommandSession()
    let ticket = try need(spoken.receiveTranscript("hi", turn: spoken.currentTurn))
    spoken.writingFailed(ticket: ticket)
    _ = try need(spoken.beginPaste())
    spoken.finishPaste(.refused(.otherWindow))
    #expect(spoken.state == .failed(.writing) && spoken.asksForPlace)
  }

  @Test func mixedAndUnreportedReadingsFlipToContent() {
    #expect(CommandReading.mixed.flipped == .content)
    #expect(CommandReading.instruction.flipped == .content)
    #expect(CommandReading.content.flipped == .instruction)
  }

  @Test func failedFlipKeepsTheDraftAndCanBeTriedAgain() throws {
    var session = try Self.written("One")
    let ticket = try need(session.flipReading())
    session.writingFailed(ticket: ticket)
    #expect(session.state == .failed(.writing))
    #expect(session.draft == "One")
    #expect(session.canRetry)
    _ = try need(session.retry())
    #expect(session.exchanges.last?.readAs == .instruction)
    session.stopWriting()
    #expect(session.state == .ready)
    #expect(session.draft == "One")
  }

  @Test func editAfterAFailedFlipLeavesNothingToRetry() throws {
    var session = try Self.written("One")
    let ticket = try need(session.flipReading())
    session.writingFailed(ticket: ticket)
    session.edit("Mine")
    #expect(session.state == .ready)
    #expect(!session.canRetry)
  }

  @Test func resultForAnOlderTurnIsDropped() throws {
    var session = try Self.written("One")
    let old = try Self.say("first change", in: &session)
    check(session.beginTurn())
    check(!session.receiveAnswer(CommandAnswer(draft: "late"), ticket: old))
    session.receivePartial("late", ticket: old)
    session.writingFailed(ticket: old)
    #expect(session.state == .listening)
    #expect(session.partial == nil)
    let new = try need(session.receiveTranscript("second", turn: session.currentTurn))
    check(!session.receiveAnswer(CommandAnswer(draft: "late"), ticket: old))
    // The words of the turn that was cut off are part of the next request.
    #expect(session.exchanges.last?.spoken.map(\.transcript) == ["first change", "second"])
    Self.answer("Two", ticket: new, in: &session)
    #expect(session.versions.map(\.text) == ["One", "Two"])
    #expect(session.unansweredText == nil)
  }

  @Test func resultOfAnAttemptBeforeARetryIsDropped() throws {
    var session = CommandSession()
    let first = try need(session.receiveTranscript("hello", turn: session.currentTurn))
    session.stopWriting()
    let second = try need(session.retry())
    #expect(first != second)
    check(!session.receiveAnswer(CommandAnswer(draft: "late"), ticket: first))
    Self.answer("Hello.", ticket: second, in: &session)
  }

  @Test func resultAfterCloseIsDropped() throws {
    var session = CommandSession()
    let ticket = try need(session.receiveTranscript("hello", turn: session.currentTurn))
    session.close()
    check(!session.receiveAnswer(CommandAnswer(draft: "late"), ticket: ticket))
    #expect(session.state == .closed)
    #expect(session.versions.isEmpty)

    var recording = CommandSession()
    let turn = recording.currentTurn
    recording.endRecording(turn: turn)
    recording.close()
    check(recording.receiveTranscript("late", turn: turn) == nil)
    recording.transcriptionFailed(turn: turn, isInHistory: true)
    #expect(recording.state == .closed)
    #expect(!recording.canReopen)
  }

  @Test func aTurnCannotStartWhileOneIsHeardOrPasted() throws {
    var session = CommandSession()
    check(!session.beginTurn())
    session.endRecording(turn: session.currentTurn)
    check(!session.beginTurn())
    var ready = try Self.written()
    _ = ready.beginPaste()
    check(!ready.beginTurn())
    ready.finishPaste(.confirmed)
    check(!ready.beginTurn())
  }

  @Test func cancellingTheFirstRecordingClosesAndALaterOneReturnsToTheDraft() throws {
    var session = CommandSession()
    session.cancelRecording()
    #expect(session.state == .closed)

    var later = try Self.written("One")
    check(later.beginTurn())
    let turn = later.currentTurn
    later.cancelRecording()
    #expect(later.state == .ready)
    check(later.receiveTranscript("late", turn: turn) == nil)
    #expect(later.draft == "One")
  }

  @Test func writerFailureKeepsTheWordsPasteableAndRetryable() throws {
    var session = CommandSession()
    let ticket = try need(session.receiveTranscript("long words", turn: session.currentTurn))
    session.writingFailed(ticket: ticket)
    #expect(session.state == .failed(.writing))
    #expect(session.canRetry)
    #expect(session.pastesAsSpoken)
    check(session.beginPaste()?.text == "long words")
  }

  @Test func failedChangePastesTheDraftAndNotTheInstruction() throws {
    var session = try Self.written("One")
    let ticket = try Self.say("make it shorter", in: &session)
    session.writingFailed(ticket: ticket)
    #expect(!session.pastesAsSpoken)
    #expect(session.unansweredText == "make it shorter")
    check(session.beginPaste()?.text == "One")
  }

  @Test func silenceAndFailedTranscriptionLeaveTheDraftAlone() throws {
    var session = try Self.written("One")
    check(session.beginTurn())
    check(session.receiveTranscript(" \n", turn: session.currentTurn) == nil)
    #expect(session.state == .failed(.noSpeech))
    #expect(session.canPaste)
    check(session.beginTurn())
    session.transcriptionFailed(turn: session.currentTurn, isInHistory: true)
    #expect(session.state == .failed(.transcription(isInHistory: true)))
    #expect(session.draft == "One")
    #expect(!session.canRetry)

    var empty = CommandSession()
    check(empty.receiveTranscript("", turn: empty.currentTurn) == nil)
    #expect(!empty.canPaste)
  }

  @Test func onlyOnePasteCanBeUnderWay() throws {
    var session = try Self.written("One")
    check(session.beginPaste() == CommandSession.Paste(text: "One", here: false))
    check(session.beginPaste() == nil)
    session.finishPaste(.confirmed)
    #expect(session.state == .pasted(confirmed: true))
    check(session.beginPaste() == nil)
    session.finishPaste(.refused(.otherApp))
    #expect(session.state == .pasted(confirmed: true))
  }

  @Test func nothingIsPastedWhileWriting() throws {
    var session = try Self.written("One")
    _ = try Self.say("change", in: &session)
    #expect(!session.canPaste)
    check(session.beginPaste() == nil)
  }

  @Test func refusedPasteKeepsTheDraftAndAsksForAPlace() throws {
    var session = try Self.written("One")
    _ = session.beginPaste()
    session.finishPaste(.refused(.otherField))
    #expect(session.state == .ready)
    #expect(session.placeMismatch == .otherField)
    #expect(session.draft == "One")
    check(session.beginPaste() == CommandSession.Paste(text: "One", here: true))
    session.finishPaste(.notSent("Why"))
    #expect(session.pasteProblem == "Why")
    #expect(session.state == .ready)
  }

  @Test func emptiedDraftIsNotPasted() throws {
    var session = try Self.written("One")
    session.edit("  \n")
    #expect(!session.canPaste)
  }

  @Test func closedSessionReopensWhereItWas() throws {
    var session = try Self.written("One")
    session.close()
    #expect(session.canReopen)
    check(session.reopen())
    #expect(session.state == .ready)
    #expect(session.placeMismatch == nil)
  }

  @Test func sessionClosedWhileWritingReopensWithItsWords() throws {
    var session = CommandSession()
    _ = try need(session.receiveTranscript("hello", turn: session.currentTurn))
    session.close()
    check(session.reopen())
    #expect(session.state == .failed(.stopped))
    #expect(session.canRetry)
  }

  @Test func reopenedPasteOnlyGoesWhereTheCursorIsNow() throws {
    var session = try Self.written("One")
    _ = session.beginPaste()
    session.close()
    #expect(session.state == .pasting)
    session.finishPaste(.unconfirmed)
    session.close()
    #expect(session.state == .pasted(confirmed: false))
    check(session.reopen())
    #expect(session.placeMismatch == .pasteAttempted)
    check(session.beginPaste()?.here == true)
    session.finishPaste(.confirmed)
    check(session.reopen())
    #expect(session.placeMismatch == .alreadyPasted)
    check(session.beginPaste()?.here == true)
  }

  @Test func openSessionIsNotReopened() throws {
    var session = try Self.written("One")
    check(!session.reopen())
  }
}

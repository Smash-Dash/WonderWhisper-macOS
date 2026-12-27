import Foundation
import Testing
@testable import WonderWhisper

/// How locks live in a session.
struct CommandSessionLockTests {
  private typealias Base = CommandSessionTests

  private static func answer(
    _ draft: String, reading: CommandReading = .instruction, locks: [String] = [],
    releases: [String] = [], ticket: CommandTicket, in session: inout CommandSession
  ) {
    check(session.receiveAnswer(
      CommandAnswer(reading: reading, draft: draft, locks: locks, releases: releases),
      ticket: ticket
    ))
  }

  /// "One two." with "two" locked by its second turn, which changed nothing else.
  private static func locked(_ draft: String = "One two.") throws -> CommandSession {
    var session = try Base.written("One two.")
    let ticket = try Base.say("don't change two", in: &session)
    answer(draft, locks: ["two"], ticket: ticket, in: &session)
    return session
  }

  @Test func lockHoldsForEveryLaterRequest() throws {
    var session = try Self.locked()
    #expect(session.lockedPhrases == ["two"])
    let ticket = try Base.say("shorter", in: &session)
    #expect(session.exchanges.last?.locks == ["two"])
    Self.answer("two", ticket: ticket, in: &session)
    #expect(session.lockedPhrases == ["two"])
    _ = try Base.say("longer", in: &session)
    #expect(session.exchanges.last?.locks == ["two"])
  }

  @Test func lockCanBeTakenOffInThePanelAtRest() throws {
    var session = try Self.locked()
    _ = session.beginTurn()
    session.unlock("two")
    #expect(session.lockedPhrases == ["two"])
    session.cancelRecording()
    session.unlock("two")
    #expect(session.lockedPhrases.isEmpty)
    _ = try Base.say("shorter", in: &session)
    #expect(session.exchanges.last?.locks == [])
  }

  @Test func spokenReleaseEndsTheLockAndItCanBeSetAgain() throws {
    var session = try Self.locked()
    var ticket = try Base.say("you can change it now", in: &session)
    Self.answer("One 2.", releases: ["two"], ticket: ticket, in: &session)
    #expect(session.lockedPhrases.isEmpty)
    session.undo()
    // Back at the draft before the change. What was said about the lock holds there too.
    #expect(session.draft == "One two.")
    #expect(session.lockedPhrases.isEmpty)
    ticket = try Base.say("lock two again", in: &session)
    Self.answer("One two.", locks: ["two"], ticket: ticket, in: &session)
    #expect(session.lockedPhrases == ["two"])
  }

  @Test func aLockHoldsInEveryDraftUnlessItWasAllTheTurnDid() throws {
    var changed = try Self.locked("Just two.")
    changed.undo()
    #expect(changed.draft == "One two.")
    #expect(changed.lockedPhrases == ["two"])

    var only = try Self.locked()
    only.undo()
    #expect(only.lockedPhrases.isEmpty)
    only.redo()
    #expect(only.lockedPhrases == ["two"])
  }

  @Test func handEditOfLockedWordsWinsAndUndoBringsThemBack() throws {
    var session = try Self.locked()
    session.edit("One 2.")
    #expect(session.lockedPhrases.isEmpty)
    _ = try Base.say("shorter", in: &session)
    #expect(session.exchanges.last?.locks == [])
    session.stopWriting()
    session.undo()
    #expect(session.lockedPhrases == ["two"])
  }

  @Test func wordsUsedAsTextLockNothing() throws {
    var session = try Self.locked()
    var ticket = try need(session.flipReading())
    // The request that reads them as text does not carry the lock they made.
    #expect(session.exchanges.last?.locks == [])
    Self.answer("One two. Don't change two.", reading: .content, ticket: ticket, in: &session)
    #expect(session.lockedPhrases.isEmpty)
    ticket = try need(session.flipReading())
    Self.answer("One two.", locks: ["two"], ticket: ticket, in: &session)
    #expect(session.lockedPhrases == ["two"])
  }

  @Test func releaseReadAsTextIsNoRelease() throws {
    var session = try Self.locked()
    var ticket = try Base.say("you can change two now", in: &session)
    Self.answer("One 2.", releases: ["two"], ticket: ticket, in: &session)
    ticket = try need(session.flipReading())
    #expect(session.exchanges.last?.locks == ["two"])
    Self.answer("One two. You can change two now.", reading: .content, ticket: ticket, in: &session)
    #expect(session.lockedPhrases == ["two"])
  }

  @Test func closedSessionReopensWithItsLocks() throws {
    var session = try Self.locked()
    session.close()
    check(session.reopen())
    #expect(session.lockedPhrases == ["two"])
  }

  @Test func refusedAnswerKeepsDraftWordsAndWhatWasAskedToBeKept() throws {
    var session = try Base.written("One two.")
    let ticket = try Base.say("don't change two and make it shorter", in: &session)
    session.refuseAnswer(.brokenLock(["two"], asked: ["two"]), ticket: ticket)
    #expect(session.state == .failed(.lock(["two"])))
    #expect(session.draft == "One two.")
    #expect(session.versions.count == 1)
    #expect(session.lockedPhrases == ["two"])
    #expect(session.canRetry && session.canPaste && session.canEdit)
    // "Try again" after the lock is off asks for the same words without it.
    session.unlock("two")
    let again = try need(session.retry())
    #expect(session.exchanges.last?.locks == [])
    #expect(session.exchanges.last?.spoken.map(\.transcript) == ["don't change two and make it shorter"])
    // The writer reads "don't change two" once more and asks for the lock again.
    let answer = try CommandAnswerResolver(try need(session.exchanges.last)).answer(in: """
      <READING>instruction</READING>
      <SCOPE>all</SCOPE>
      <LOCK>two</LOCK><LOCK>One two.</LOCK>
      <DRAFT>One.</DRAFT>
      """)
    check(session.receiveAnswer(answer, ticket: again))
    #expect(session.draft == "One.")
    session.undo()
    #expect(session.lockedPhrases.isEmpty)
  }

  /// A turn that only locked words changed no text, and the writer still has to hear of it.
  @Test func writerIsToldThatALockOfTheTurnBeforeIsGone() throws {
    func prompt(_ session: CommandSession) -> String {
      CommandPrompt.messages(
        context: CommandContext(), customRules: nil, exchanges: session.exchanges
      ).last?.text ?? ""
    }
    var session = try Self.locked()
    session.unlock("two")
    _ = try Base.say("make it shorter", in: &session)
    #expect(prompt(session).contains("No words are protected any more."))

    session = try Self.locked()
    session.undo()
    #expect(session.lockedPhrases.isEmpty)
    _ = try Base.say("make it shorter", in: &session)
    #expect(session.exchanges.last?.change == .wentBack)
    #expect(prompt(session).contains("The user went back to an earlier draft."))
    #expect(prompt(session).contains("No words are protected any more."))

    // Taken off before the same words are answered again.
    session = try Base.written("One two.")
    let ticket = try Base.say("shorter, but don't change two", in: &session)
    session.refuseAnswer(.brokenLock(["two"], asked: ["two"]), ticket: ticket)
    session.unlock("two")
    _ = try need(session.retry())
    #expect(prompt(session).hasSuffix("They may change:\ntwo"))
  }

  @Test func whatWasLetGoStaysLetGoInAnEarlierSession() throws {
    var session = try Self.locked()
    session.unlock("two")
    let stored = try JSONEncoder().encode(session.kept)
    session = try need(CommandSession(
      kept: try JSONDecoder().decode(CommandSession.Kept.self, from: stored)
    ))
    #expect(session.lockedPhrases.isEmpty)
    _ = try need(session.flipReading())
    #expect(session.exchanges.last?.letGo == ["two"])
  }

  @Test func onlySayingItAnewLocksWhatWasLetGoInThePanel() throws {
    var session = try Self.locked()
    session.unlock("two")
    // Reading the old words another way and back is not saying them again.
    for _ in 1...2 {
      let ticket = try need(session.flipReading())
      #expect(session.exchanges.last?.letGo == ["two"])
      Self.answer("One two.", ticket: ticket, in: &session)
    }
    var ticket = try Base.say("make it shorter", in: &session)
    #expect(session.exchanges.last?.letGo == [])
    session.writingFailed(ticket: ticket)
    ticket = try Base.say("and don't change two", in: &session)
    #expect(session.exchanges.last?.spoken.count == 2)
    #expect(session.exchanges.last?.letGo == [])
    let answer = try CommandAnswerResolver(try need(session.exchanges.last)).answer(
      in: "<SCOPE>none</SCOPE><LOCK>two</LOCK>"
    )
    check(session.receiveAnswer(answer, ticket: ticket))
    #expect(session.lockedPhrases == ["two"])
  }

  @Test func refusedAnswerTellsTheNextRequestWhy() throws {
    var session = try Base.written("One two.")
    var ticket = try Base.say("shorten one and leave the rest alone", in: &session)
    session.refuseAnswer(.unusable, ticket: ticket)
    #expect(session.state == .failed(.writing))
    ticket = try need(session.retry())
    #expect(session.exchanges.last?.hint == .wholeText)
    // A failed connection does not lose it.
    session.writingFailed(ticket: ticket)
    ticket = try need(session.retry())
    #expect(session.exchanges.last?.hint == .wholeText)
    session.refuseAnswer(.outsideScope, ticket: ticket)
    #expect(session.state == .failed(.outsideScope))
    ticket = try need(session.retry())
    #expect(session.exchanges.last?.hint == .onlyEdits)
    Self.answer("One.", ticket: ticket, in: &session)
    _ = try Base.say("longer", in: &session)
    #expect(session.exchanges.last?.hint == nil)
  }

  /// What an answer named holds for the same words about the same draft, and only for those.
  @Test func namedBlocksHoldForTryAgainOnly() throws {
    let named = CommandScope.blocks([2...2])
    var session = try Base.written("One.\nTwo.\nThree.")
    var ticket = try Base.say("change two and leave the rest alone", in: &session)
    session.refuseAnswer(.unusable, named: named, ticket: ticket)
    var other = session
    ticket = try need(session.retry())
    #expect(session.exchanges.last?.named == named)
    // A failed connection and a stop do not lose it.
    session.writingFailed(ticket: ticket)
    _ = try need(session.retry())
    session.stopWriting()
    ticket = try need(session.retry())
    #expect(session.exchanges.last?.named == named)
    // Nor does an answer that went too far or broke a lock.
    for refusal in [CommandAnswerResolver.Refusal.outsideScope, .brokenLock(["One"], asked: [])] {
      session.refuseAnswer(refusal, named: named, ticket: ticket)
      ticket = try need(session.retry())
      #expect(session.exchanges.last?.named == named)
    }
    // More words can be about another line.
    _ = try Base.say("and three too", in: &other)
    #expect(other.exchanges.last?.hint == .wholeText && other.exchanges.last?.named == nil)
  }

  @Test func aTurnIsAskedForAgainOnceWithoutTheUser() throws {
    var session = try Base.written("One two.")
    var ticket = try Base.say("shorter", in: &session)
    session.receivePartial("One", ticket: ticket)
    var allowed = [session.writeAgain(ticket: ticket)]
    #expect(session.state == .writing)
    // What a refused answer had put on screen goes with it.
    #expect(session.partial == nil)
    allowed.append(session.writeAgain(ticket: ticket))
    session.refuseAnswer(.unusable, ticket: ticket)
    let old = ticket
    ticket = try need(session.retry())
    allowed.append(session.writeAgain(ticket: ticket))
    Self.answer("One.", ticket: ticket, in: &session)
    ticket = try Base.say("longer", in: &session)
    allowed.append(session.writeAgain(ticket: old))
    allowed.append(session.writeAgain(ticket: ticket))
    // The first time, the second, after "Try again", for an old turn, for the next one.
    #expect(allowed == [true, false, false, false, true])
  }

  @Test func laterTurnAboutTheWholeTextIsNotToldToLeaveTheRest() throws {
    var session = try Base.written("One.\nTwo.")
    var ticket = try Base.say("change two and leave the rest alone", in: &session)
    session.refuseAnswer(.outsideScope, ticket: ticket)
    ticket = try Base.say("make it a question", in: &session)
    #expect(session.exchanges.last?.hint == .onlyEdits)
    session.refuseAnswer(.outsideScope, ticket: ticket)
    ticket = try Base.say("never mind, rewrite the whole thing", in: &session)
    #expect(session.exchanges.last?.hint == nil)
    let answer = try CommandAnswerResolver(try need(session.exchanges.last)).answer(
      in: "<SCOPE>all</SCOPE><DRAFT>All new.</DRAFT>"
    )
    check(session.receiveAnswer(answer, ticket: ticket))
    #expect(session.draft == "All new.")
  }

  @Test func reopenedSessionHasNoErrorOfAReadingBefore() throws {
    for isPasted in [false, true] {
      var session = try Self.locked("Just two.")
      let ticket = try need(session.flipReading())
      session.writingFailed(ticket: ticket)
      #expect(session.canRetry)
      // The error waits at its draft while another one is on screen.
      session.undo()
      if isPasted {
        _ = try need(session.beginPaste())
        session.finishPaste(.confirmed)
      }
      session.close()
      check(session.reopen())
      session.redo()
      #expect(session.state == .ready)
      #expect(!session.canRetry)
    }
  }

  @Test func lateRefusalChangesNothing() throws {
    var session = try Base.written("One two.")
    let old = try Base.say("shorter", in: &session)
    session.stopWriting()
    session.refuseAnswer(.brokenLock(["two"], asked: ["two"]), ticket: old)
    #expect(session.state == .failed(.stopped))
    #expect(session.lockedPhrases.isEmpty)
  }

  @Test func rereadThatIsRefusedLeavesTheFirstReading() throws {
    var session = try Self.locked("Just two.")
    let ticket = try need(session.flipReading())
    session.refuseAnswer(.unusable, ticket: ticket)
    #expect(session.draft == "Just two.")
    #expect(session.canRetry)
    #expect(session.lockedPhrases == ["two"])
    session.undo()
    #expect(session.state == .ready)
    session.redo()
    #expect(session.state == .failed(.writing) && session.canRetry)
  }
}

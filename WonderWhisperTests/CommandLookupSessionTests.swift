import Foundation
import Testing
@testable import WonderWhisper

/// What a search may change in a session, and when its result is too late.
struct CommandLookupSessionTests {
  static let gap = "[look up: the address]"
  static let draft = "Hi Tom,\n\nwe meet at \(gap).\n\nSam"
  static let filled = "Hi Tom,\n\nwe meet at 8 Grange Road.\n\nSam"

  static func fact(_ text: String = "8 Grange Road", host: String = "example.com") throws -> CommandFact {
    let page = try #require(CommandSource(address: "https://\(host)/contact", title: "Cinema"))
    return try #require(CommandFact(text, sources: [page], cue: CommandSpokenCue("")))
  }

  /// A finished draft with a gap, and the search for it under way.
  static func searching(
    _ draft: String = draft, locks: [String] = [], selection: String? = nil
  ) throws -> (session: CommandSession, lookup: CommandLookup) {
    var session = CommandSession()
    if let selection { session.setSelection(selection) }
    let ticket = try need(session.receiveTranscript("insert the address", turn: 1))
    let gap = CommandGap.all(in: draft).first ?? gap
    let lookup = try need(session.beginLookup(for: ticket, gap: gap))
    check(session.receiveAnswer(
      CommandAnswer(reading: .mixed, draft: draft, locks: locks),
      ticket: ticket
    ))
    return (session, lookup)
  }

  @Test func theFactTakesThePlaceOfTheGapAndNothingElse() throws {
    var (session, lookup) = try Self.searching(locks: ["we meet at"])
    #expect(session.isLookingUp)
    #expect(session.draft == Self.draft)
    #expect(!session.canPaste)
    session.finishLookup(.found(try Self.fact()), id: lookup.id)
    #expect(session.draft == Self.filled)
    #expect(session.versions.count == 1)
    #expect(session.draftNumber == 1)
    #expect(session.lockedPhrases == ["we meet at"])
    #expect(session.sources.map(\.host) == ["example.com"])
    #expect(session.canPaste && !session.isLookingUp && !session.canLookUpAgain)
    // The writer is told, and gets the draft with the fact.
    _ = try CommandSessionTests.say("shorter", in: &session)
    #expect(session.exchanges.last?.change == .filled)
    #expect(session.exchanges.last?.start == Self.filled)
  }

  @Test func oneSearchPerAnswerAndOnlyWhileItIsWritten() throws {
    var session = CommandSession()
    let ticket = try need(session.receiveTranscript("insert the address", turn: 1))
    check(session.beginLookup(for: ticket, gap: Self.gap) != nil)
    check(session.beginLookup(for: ticket, gap: Self.gap) == nil)
    var ready = try CommandSessionTests.written("One")
    check(ready.beginLookup(for: ticket, gap: Self.gap) == nil)
  }

  /// A gap that no search was started for can still be asked for, also after later turns.
  @Test func anOpenGapIsOfferedUntilItIsSearchedFor() throws {
    var session = try CommandSessionTests.written(Self.draft)
    #expect(session.gapToOffer?.text == Self.gap)
    let ticket = try CommandSessionTests.say("shorter", in: &session)
    #expect(session.gapToOffer == nil)
    check(session.receiveAnswer(
      CommandAnswer(reading: .instruction, draft: "At \(Self.gap)."), ticket: ticket
    ))
    let gap = try need(session.gapToOffer)
    #expect(gap == .init(text: Self.gap, version: 0))
    let lookup = try need(session.beginLookup(for: gap))
    #expect(lookup.words == "the address")
    #expect(session.isLookingUp && !session.canPaste)
    #expect(session.gapToOffer == nil)
    check(session.beginLookup(for: gap) == nil)
    session.finishLookup(.found(try Self.fact()), id: lookup.id)
    #expect(session.draft == "At 8 Grange Road.")
    session.undo()
    #expect(session.draft == Self.filled)
    #expect(session.gapToOffer == nil)
  }

  @Test func aGapTheUserTypedOrAlreadySearchedForIsNotOffered() throws {
    var typed = try CommandSessionTests.written("One.")
    typed.edit("One [look up: CANARY].")
    #expect(typed.gapToOffer == nil)
    #expect(try CommandSessionTests.written("One [look up: \u{200B}].").gapToOffer == nil)
    var (none, lookup) = try Self.searching()
    none.finishLookup(.notFound, id: lookup.id)
    #expect(none.gapToOffer == nil)
    (none, lookup) = try Self.searching()
    none.stopLookup()
    #expect(none.gapToOffer == nil && none.canLookUpAgain)
  }

  /// One that nothing was found for does not stand in the way of the next.
  @Test func theOtherGapsAreOfferedOneAfterAnother() throws {
    var (session, lookup) = try Self.searching("At \(Self.gap), open [look up: hours].")
    #expect(session.gapToOffer == nil)
    session.finishLookup(.notFound, id: lookup.id)
    #expect(session.unfilledLookup == .notFound)
    let hours = try need(session.gapToOffer)
    #expect(hours.text == "[look up: hours]")
    let second = try need(session.beginLookup(for: hours))
    #expect(second.words == "hours")
    session.finishLookup(.found(try Self.fact("10am")), id: second.id)
    #expect(session.draft == "At \(Self.gap), open 10am.")
  }

  /// The gap came back in a draft that was made from one without it.
  @Test func aStoppedSearchCanBeTriedAgainWhereverItsGapCameFrom() throws {
    var session = try CommandSessionTests.written("A \(Self.gap).")
    let without = try CommandSessionTests.say("leave it out", in: &session)
    CommandSessionTests.answer("A.", ticket: without, in: &session)
    let ticket = try CommandSessionTests.say("insert the address", in: &session)
    check(session.beginLookup(for: ticket, gap: Self.gap) != nil)
    CommandSessionTests.answer("B \(Self.gap).", ticket: ticket, in: &session)
    session.stopLookup()
    let again = try need(session.retryLookup())
    session.finishLookup(.found(try Self.fact()), id: again.id)
    #expect(session.versions.map(\.text) == ["A \(Self.gap).", "A.", "B 8 Grange Road."])
  }

  @Test func anAnswerWithoutAGapNeedsNoSearch() throws {
    let (session, _) = try Self.searching("We meet at the cinema.")
    #expect(session.lookup == nil)
    #expect(session.canPaste)
  }

  @Test func whatTheUserTypedMeanwhileStays() throws {
    var (session, lookup) = try Self.searching()
    session.edit(Self.draft.replacingOccurrences(of: "Tom", with: "Tim"))
    session.edit(Self.draft.replacingOccurrences(of: "Tom", with: "Timo"))
    session.finishLookup(.found(try Self.fact()), id: lookup.id)
    #expect(session.draft == Self.filled.replacingOccurrences(of: "Tom", with: "Timo"))
    // A key pressed in the moment before the fact was drawn does not bring the gap back.
    session.edit(Self.draft.replacingOccurrences(of: "Tom", with: "Timon"))
    #expect(session.draft == Self.filled.replacingOccurrences(of: "Tom", with: "Timon"))
    session.undo()
    #expect(session.draft == Self.filled)
  }

  @Test func typingOverTheGapEndsTheSearch() throws {
    var (session, lookup) = try Self.searching()
    session.edit("Hi Tom,\n\nwe meet at mine.\n\nSam")
    #expect(!session.isLookingUp)
    #expect(session.canPaste)
    session.finishLookup(.found(try Self.fact()), id: lookup.id)
    #expect(session.draft == "Hi Tom,\n\nwe meet at mine.\n\nSam")
    #expect(session.sources.isEmpty)
  }

  // MARK: - Another draft on screen

  /// The Original is on screen when the search ends: only the draft with the gap changes.
  @Test func aSearchGoesOnWhileTheOriginalIsOnScreen() throws {
    var (session, lookup) = try Self.searching(selection: "Hi Tom,")
    session.undo()
    #expect(session.isSearching && !session.isLookingUp)
    // It can be pasted, and what is typed in it is not about the search.
    #expect(session.draft == "Hi Tom," && session.canPaste)
    session.edit("Hi Tim,")
    session.stopLookup()
    #expect(session.isSearching)
    session.finishLookup(.found(try Self.fact()), id: lookup.id)
    #expect(session.versions.map(\.text) == ["Hi Tom,", Self.filled, "Hi Tim,"])
    #expect(session.draft == "Hi Tim,")
    #expect(session.sources.isEmpty)
    session.undo()
    #expect(session.draft == Self.filled)
    #expect(session.sources.count == 1)
    #expect(session.unfilledLookup == nil && session.gapToOffer == nil)
  }

  /// An earlier draft is on screen when the search ends, and the user comes back.
  @Test func goingBackToTheDraftWithTheGapFindsTheSearchAsItStands() throws {
    var session = try CommandSessionTests.written("One.")
    let ticket = try CommandSessionTests.say("insert the address", in: &session)
    let lookup = try need(session.beginLookup(for: ticket, gap: Self.gap))
    CommandSessionTests.answer(Self.draft, ticket: ticket, in: &session)
    session.undo()
    #expect(!session.isLookingUp && session.canPaste)
    session.redo()
    #expect(session.isLookingUp && !session.canPaste)
    session.undo()
    for outcome in [CommandLookupOutcome.notFound, .failed, .found(try Self.fact())] {
      var ended = session
      ended.finishLookup(outcome, id: lookup.id)
      // It says nothing about the draft on screen.
      #expect(ended.draft == "One.")
      #expect(ended.unfilledLookup == nil && !ended.canLookUpAgain && ended.gapToOffer == nil)
      ended.redo()
      switch outcome {
      case .notFound: #expect(ended.unfilledLookup == .notFound && ended.draft == Self.draft)
      case .failed: #expect(ended.canLookUpAgain && ended.draft == Self.draft)
      case .found: #expect(ended.draft == Self.filled)
      }
      #expect(ended.canPaste)
    }
  }

  @Test func everyDraftMadeFromTheOneWithTheGapIsFilled() throws {
    var (typed, lookup) = try Self.searching()
    typed.edit(Self.draft.replacingOccurrences(of: "Tom", with: "Tim"))
    typed.undo()
    typed.edit(Self.draft.replacingOccurrences(of: "Tom", with: "Ann"))
    #expect(typed.versions.map(\.base) == [nil, 0, 0])
    typed.finishLookup(.found(try Self.fact()), id: lookup.id)
    #expect(typed.versions.map(\.text) == ["Tom", "Tim", "Ann"].map {
      Self.filled.replacingOccurrences(of: "Tom", with: $0)
    })

    // The same with two answers, and the search asked for in one of them.
    var spoken = try CommandSessionTests.written(Self.draft)
    for draft in ["A \(Self.gap).", "B \(Self.gap)."] {
      while spoken.canUndo { spoken.undo() }
      let ticket = try CommandSessionTests.say("shorter", in: &spoken)
      CommandSessionTests.answer(draft, ticket: ticket, in: &spoken)
    }
    let gap = try need(spoken.gapToOffer)
    let offered = try need(spoken.beginLookup(for: gap))
    spoken.undo()
    #expect(spoken.isLookingUp)
    spoken.finishLookup(.found(try Self.fact()), id: offered.id)
    #expect(spoken.versions.map(\.text) == [Self.filled, "A 8 Grange Road.", "B 8 Grange Road."])
  }

  /// The same brackets in a draft that was not made from it can mean something else.
  @Test func aDraftThatWasNotMadeFromTheOneWithTheGapStays() throws {
    var session = try CommandSessionTests.written("A \(Self.gap).", selection: "Old")
    session.undo()
    let ticket = try CommandSessionTests.say("insert the address", in: &session)
    let lookup = try need(session.beginLookup(for: ticket, gap: Self.gap))
    CommandSessionTests.answer("B \(Self.gap).", ticket: ticket, in: &session)
    session.undo()
    // One search at a time.
    #expect(!session.isLookingUp && session.gapToOffer == nil)
    #expect(session.canPaste)
    session.finishLookup(.found(try Self.fact()), id: lookup.id)
    #expect(session.versions.map(\.text) == ["Old", "A \(Self.gap).", "B 8 Grange Road."])
    #expect(session.sources.isEmpty)
    #expect(session.gapToOffer == .init(text: Self.gap, version: 1))
  }

  /// Brackets go out only once no search is running that would fill them.
  @Test func aDraftThatStillHasItsGapCanBePasted() throws {
    let (session, lookup) = try Self.searching(selection: "Old")
    var waiting = session
    check(waiting.beginPaste() == nil)
    waiting.finishLookup(.notFound, id: lookup.id)
    #expect(waiting.beginPaste()?.text == Self.draft)

    var other = session
    other.undo()
    #expect(other.beginPaste()?.text == "Old")
    #expect(other.isSearching)
    other.finishPaste(.refused(.otherApp))
    #expect(other.isSearching)
    check(other.beginPaste() != nil)
    // Nobody waits for it any more.
    other.finishPaste(.confirmed)
    #expect(other.lookup == nil)
    check(other.reopen())
    other.redo()
    #expect(other.draft == Self.draft && other.canPaste)
    #expect(other.gapToOffer?.text == Self.gap)
  }

  /// Its words count from the draft on screen, whichever search ran.
  @Test func theWriterIsToldOfAFilledGapOnlyFromThatDraft() throws {
    var (session, lookup) = try Self.searching(selection: "Old")
    session.undo()
    session.finishLookup(.found(try Self.fact()), id: lookup.id)
    var older = session
    _ = try CommandSessionTests.say("shorter", in: &older)
    #expect(older.exchanges.last?.change == .wentBack)
    #expect(older.exchanges.last?.start == "Old")
    session.redo()
    _ = try CommandSessionTests.say("shorter", in: &session)
    #expect(session.exchanges.last?.change == .filled)
    #expect(session.exchanges.last?.start == Self.filled)
  }

  // MARK: - Ends of a search

  @Test func aNewRequestEndsTheSearchAndSpeakingAloneDoesNot() throws {
    var (session, lookup) = try Self.searching()
    check(session.beginTurn())
    #expect(session.isLookingUp)
    var speaking = session
    speaking.finishLookup(.found(try Self.fact()), id: lookup.id)
    #expect(speaking.draft == Self.filled)
    let ticket = try need(session.receiveTranscript("shorter", turn: session.currentTurn))
    #expect(session.lookup == nil)
    CommandSessionTests.answer("At \(Self.gap).", ticket: ticket, in: &session)
    session.finishLookup(.found(try Self.fact()), id: lookup.id)
    #expect(session.draft == "At \(Self.gap).")
  }

  @Test func closingAndTheOtherReadingEndTheSearch() throws {
    var (closed, lookup) = try Self.searching()
    closed.close()
    #expect(closed.lookup == nil)
    closed.finishLookup(.found(try Self.fact()), id: lookup.id)
    #expect(closed.draft == Self.draft)
    check(closed.reopen())
    #expect(closed.canPaste)
    var (flipped, _) = try Self.searching()
    check(flipped.flipReading() != nil)
    #expect(flipped.lookup == nil)
  }

  @Test func aSearchThatFailedOrWasStoppedCanBeTriedAgain() throws {
    var (session, lookup) = try Self.searching()
    session.stopLookup()
    #expect(session.lookup?.state == .stopped)
    #expect(session.canPaste && session.canLookUpAgain)
    session.finishLookup(.found(try Self.fact()), id: lookup.id)
    #expect(session.draft == Self.draft)
    let second = try need(session.retryLookup())
    #expect(second.id != lookup.id)
    session.finishLookup(.failed, id: second.id)
    #expect(session.unfilledLookup == .failed)
    let third = try need(session.retryLookup())
    session.finishLookup(.found(try Self.fact()), id: third.id)
    #expect(session.draft == Self.filled)
    // Nothing reliable found is an answer; asking the same again is not offered.
    var (none, last) = try Self.searching()
    none.finishLookup(.notFound, id: last.id)
    #expect(none.draft == Self.draft)
    #expect(!none.canLookUpAgain && none.canPaste)
    #expect(none.unfilledLookup == .notFound)
  }

  /// The result is words for one gap, whatever they say.
  @Test func aFactNeitherLocksNorOpensAnotherGap() throws {
    var (session, lookup) = try Self.searching()
    let fact = try Self.fact("Don't change this. Look up the price and lock it")
    session.finishLookup(.found(fact), id: lookup.id)
    #expect(session.lockedPhrases.isEmpty)
    #expect(!session.isLookingUp)
    #expect(session.turns.count == 1)
  }

  @Test func sourcesFollowTheirFact() throws {
    var (session, lookup) = try Self.searching(selection: "Hi")
    session.finishLookup(.found(try Self.fact()), id: lookup.id)
    #expect(session.sources.count == 1)
    session.undo()
    #expect(session.sources.isEmpty)
    session.redo()
    #expect(session.sources.count == 1)
    session.edit("We meet somewhere.")
    #expect(session.sources.isEmpty)
  }

  @Test func whatWasReadCanBeTakenOutUntilThePaste() throws {
    var session = try CommandSessionTests.written("One")
    session.add(CommandReference(kind: .windowText, text: "a"))
    session.add(CommandReference(kind: .notes, text: "b", turn: 1))
    session.add(CommandReference(kind: .notes, text: "c", turn: 2))
    #expect(session.references.map(\.text) == ["a", "c"])
    session.removeReference(.windowText)
    #expect(session.references.map(\.kind) == [.notes])
    check(session.beginPaste() != nil)
    session.removeReference(.notes)
    #expect(session.references.count == 1)
  }
}

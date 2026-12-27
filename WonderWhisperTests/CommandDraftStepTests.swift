import Foundation
import Testing
@testable import WonderWhisper

/// Moving between the drafts of a session. Nothing is lost by it, and looking changes nothing.
struct CommandDraftStepTests {
  private typealias Base = CommandSessionTests

  /// Drafts "One.", "Two." and "Three.", each made from the one before it.
  private static func three(selection: String? = nil) throws -> CommandSession {
    var session = try Base.written("One.", selection: selection)
    for draft in ["Two.", "Three."] {
      Base.answer(draft, ticket: try Base.say("say \(draft)", in: &session), in: &session)
    }
    return session
  }

  private static func content(_ session: CommandSession) -> CommandPanelContent {
    CommandPanelContent(session: session, liveText: "", shortcut: "Right ⌥")
  }

  private static func messages(_ session: CommandSession) -> [CommandPrompt.Message] {
    CommandPrompt.messages(
      context: CommandContext(), customRules: nil, exchanges: session.exchanges,
      characterLimit: .max
    )
  }

  // MARK: - The number

  @Test func numberAndEndsAreShownOnceThereAreTwoDrafts() throws {
    var session = try Base.written("One.")
    #expect(Self.content(session).badge == "Draft 1")
    #expect(Self.content(session).stepper == nil)
    session = try Self.three()
    var seen: [String?] = []
    var ends: [CommandPanelContent.Stepper?] = []
    for _ in 1...4 {
      seen.append(Self.content(session).badge)
      ends.append(Self.content(session).stepper)
      session.undo()
    }
    #expect(seen == ["Draft 3 of 3", "Draft 2 of 3", "Draft 1 of 3", "Draft 1 of 3"])
    let first = CommandPanelContent.Stepper(hasPrevious: false, hasNext: true)
    #expect(ends == [
      .init(hasPrevious: true, hasNext: false), .init(hasPrevious: true, hasNext: true), first, first
    ])
  }

  @Test func selectedTextIsTheStepBeforeDraftOne() throws {
    var untouched = CommandSession()
    untouched.setSelection("Old.")
    #expect(Self.content(untouched).badge == "Selected text")
    #expect(Self.content(untouched).stepper == nil)

    var one = try Base.written("One.", selection: "Old.")
    #expect(Self.content(one).badge == "Draft 1")
    #expect(Self.content(one).stepper == .init(
      hasPrevious: true, hasNext: false, previousTitle: "Show original"
    ))
    var talking = one
    check(talking.beginTurn())
    #expect(Self.content(talking).stepper?.previousTitle == "Show original")
    one.undo()
    let original = Self.content(one)
    #expect(original.badge == "Original")
    #expect(original.stepper == .init(hasPrevious: false, hasNext: true))
    #expect(original.text == .draft("Old.", changed: [], isEditable: true))
    #expect(original.button == .init(title: "Paste", isEnabled: true))
    one.redo()
    #expect(one.draft == "One.")

    // A change made from it is one more draft.
    var session = try Self.three(selection: "Old.")
    session.undo()
    #expect(Self.content(session).stepper?.previousTitle == "Previous draft")
    session.redo()
    for _ in 1...3 { session.undo() }
    #expect(session.draftNumber == nil && session.draftCount == 3)
    let ticket = try Base.say("shorter", in: &session)
    #expect(session.exchanges.last?.draftNumber == 0)
    #expect(Self.messages(session).last?.text.hasPrefix(
      "The user went back to the text they selected.\n<CURRENT_DRAFT draft=\"0\">"
    ) == true)
    Base.answer("O.", ticket: ticket, in: &session)
    #expect(Self.content(session).badge == "Draft 4 of 4")
    #expect(session.previousText == "Old.")
  }

  // MARK: - The draft on screen is the draft

  @Test func pasteEditAndTheNextTurnTakeTheDraftOnScreen() throws {
    var session = try Self.three()
    session.undo()
    #expect(Self.content(session).quote?.words == "say Two.")
    #expect(Self.content(session).text == .draft("Two.", changed: [0], isEditable: true))
    var pasted = session
    check(pasted.beginPaste() == CommandSession.Paste(text: "Two.", here: false))
    pasted.finishPaste(.refused(.otherWindow))
    #expect(pasted.draftNumber == 2)
    check(pasted.beginPaste() == CommandSession.Paste(text: "Two.", here: true))

    var typed = session
    typed.edit("Two!")
    typed.edit("Two!!")
    #expect(typed.versions.map(\.text) == ["One.", "Two.", "Three.", "Two!!"])
    #expect(typed.draftNumber == 4 && typed.previousText == "Two.")

    let ticket = try Base.say("longer", in: &session)
    #expect(session.exchanges.last?.start == "Two.")
    #expect(session.exchanges.last?.draftNumber == 2)
    Base.answer("Two and a half.", ticket: ticket, in: &session)
    #expect(session.versions.map(\.text) == ["One.", "Two.", "Three.", "Two and a half."])
    #expect(session.draftNumber == 4 && session.previousText == "Two.")
    // One step back is the draft before it in the row, not the one it was made from.
    session.undo()
    #expect(session.draft == "Three.")
  }

  @Test func typingInTheNewestDraftGoesOnInItsOwnDraft() throws {
    var session = try Self.three()
    session.edit("Three!")
    session.edit("Three!!")
    #expect(session.draftCount == 4)
    session.undo()
    session.redo()
    session.edit("Three!!!")
    #expect(session.versions.map(\.text).suffix(2) == ["Three!!", "Three!!!"])
  }

  @Test func otherReadingOfAnOlderDraftIsANewOne() throws {
    var session = try Self.three()
    session.undo()
    let ticket = try need(session.flipReading())
    #expect(session.exchanges.last?.start == "One.")
    #expect(session.exchanges.last?.spoken.map(\.transcript) == ["say Two."])
    #expect(session.draftNumber == 2)
    Base.answer("One. Say two.", ticket: ticket, in: &session)
    #expect(session.versions.map(\.text) == ["One.", "Two.", "Three.", "One. Say two."])
    #expect(session.previousText == "One.")
    #expect(session.currentReading?.reading == .content)
    for _ in 1...2 { session.undo() }
    #expect(session.draft == "Two." && session.currentReading?.reading == .instruction)
  }

  // MARK: - What the writer is told

  @Test func theWriterIsToldWhereTheUserWentBackTo() throws {
    var session = try Self.three()
    session.undo()
    _ = try Base.say("longer", in: &session)
    #expect(session.exchanges.last?.change == .wentBack)
    let request = try #require(Self.messages(session).last?.text)
    #expect(request.hasPrefix(
      "The user went back to an earlier draft.\n<CURRENT_DRAFT draft=\"2\">\n[b1] Two."
    ))
    #expect(!request.contains("undid"))

    session.stopWriting()
    session.edit("Two!")
    _ = try need(session.retry())
    #expect(session.exchanges.last?.change == .wentBackAndEdited)
    #expect(Self.messages(session).last?.text.hasPrefix(
      "The user went back to an earlier draft and edited it by hand.\n<CURRENT_DRAFT draft=\"4\">"
    ) == true)

    // Back at the newest answer there is nothing to tell, also after looking at the others.
    var looked = try Self.three()
    for _ in 1...3 { looked.undo() }
    for _ in 1...3 { looked.redo() }
    _ = try Base.say("longer", in: &looked)
    #expect(looked.exchanges.last?.change == CommandExchange.DraftChange.none)
  }

  @Test func whatWasSentBeforeStaysTheSameBytes() throws {
    var session = try Self.three(selection: "Old.")
    let ticket = try Base.say("longer", in: &session)
    let before = Self.messages(session)
    Base.answer("Three and more.", ticket: ticket, in: &session)
    for _ in 1...3 { session.undo() }
    session.edit("One!")
    _ = try Base.say("shorter", in: &session)
    #expect(Array(Self.messages(session).prefix(before.count)) == before)
  }

  // MARK: - States

  @Test func stepsWaitWhileSomethingIsUnderWay() throws {
    var ready = try Self.three()
    ready.undo()
    func stays(_ session: CommandSession, _ name: String) {
      let content = Self.content(session)
      #expect(content.badge == "Draft 2 of 3", "\(name)")
      #expect(content.stepper == .init(hasPrevious: false, hasNext: false), "\(name)")
      var moved = session
      moved.undo()
      moved.redo()
      moved.redo()
      #expect(moved == session, "\(name)")
    }
    var session = ready
    check(session.beginTurn())
    stays(session, "listening")
    session.endRecording(turn: session.currentTurn)
    stays(session, "transcribing")
    let ticket = try need(session.receiveTranscript("longer", turn: session.currentTurn))
    stays(session, "writing")
    session.receivePartial("Two and", ticket: ticket)
    stays(session, "arriving")
    session.writingFailed(ticket: ticket)
    #expect(Self.content(session).badge == "Draft 2 of 3")
    #expect(Self.content(session).stepper == .init(hasPrevious: true, hasNext: true))
    _ = ready.beginPaste()
    stays(ready, "pasting")
    ready.finishPaste(.unconfirmed)
    stays(ready, "pasted")
  }

  @Test func historyKeepsTheDraftOnScreenOrElseTheNewestWithText() throws {
    var session = try Self.three(selection: "Old.")
    session.undo()
    #expect(session.writtenDraft == "Two.")
    var emptied = session
    emptied.edit(" ")
    #expect(emptied.draftNumber == 4 && emptied.writtenDraft == "Three.")
    for _ in 1...2 { session.undo() }
    #expect(session.draft == "Old." && session.writtenDraft == "Three.")
    // Nothing was written: the selected text is not a draft, and neither is an empty one.
    var untouched = CommandSession()
    untouched.setSelection("Old.")
    #expect(untouched.writtenDraft == nil)
    #expect(try Base.written("", selection: "Old.").writtenDraft == nil)
  }

  @Test func reopenedSessionHasAllItsDraftsWhateverWasOnScreen() throws {
    var session = try Self.three(selection: "Old.")
    session.undo()
    var closed = session
    closed.close()
    check(closed.reopen())
    #expect(closed.versions == session.versions && closed.draftNumber == 2)
    _ = session.beginPaste()
    session.finishPaste(.confirmed)
    check(session.reopen())
    #expect(session.draftNumber == 2 && session.draftCount == 3)
    // Closed at the selected text, and at an emptied draft.
    for _ in 1...2 { session.undo() }
    session.close()
    check(session.reopen())
    #expect(session.draftNumber == nil && session.draftCount == 3)
    session.edit("")
    session.close()
    check(session.reopen())
    #expect(session.draftCount == 4)
  }

  /// The words of a failed change are not a text to paste, also not beside the selected text.
  @Test func failedChangeIsNotPastedAsSpokenAtTheOriginal() throws {
    var session = try Base.written("One.", selection: "Old.")
    let ticket = try Base.say("make it shorter", in: &session)
    session.writingFailed(ticket: ticket)
    session.undo()
    #expect(session.draft == "Old.")
    #expect(session.canRetry && !session.pastesAsSpoken)
    #expect(session.beginPaste()?.text == "Old.")
  }

  /// The way back to the old text once a draft has replaced it.
  @Test func theOriginalIsPastedAgainAfterADraftWas() throws {
    var session = try Base.written("One.", selection: "Old.")
    _ = session.beginPaste()
    session.finishPaste(.confirmed)
    check(session.reopen())
    session.undo()
    #expect(Self.content(session).button?.title == "Paste here")
    #expect(session.beginPaste() == .init(text: "Old.", here: true))
    session.finishPaste(.confirmed)
    check(session.reopen())
    #expect(session.draftNumber == nil && session.draftCount == 1)
    session.redo()
    #expect(session.beginPaste()?.text == "One.")
  }

  /// Nothing was heard, so there is no turn to come back for: the drafts are enough.
  @Test func theOriginalOfADraftMadeOnlyByHandIsPastedAndReopened() throws {
    var session = CommandSession()
    session.setSelection("Old.")
    check(session.receiveTranscript("", turn: session.currentTurn) == nil)
    session.edit("Typed.")
    session.undo()
    var cancelled = session
    check(cancelled.beginTurn())
    cancelled.cancelRecording()
    #expect(cancelled.state == .ready && cancelled.draftCount == 1)
    #expect(session.beginPaste()?.text == "Old.")
    session.finishPaste(.confirmed)
    check(session.reopen())
    #expect(session.draft == "Old." && session.canRedo)
  }

  @Test func theOriginalIsPastedAndReopenedWhenTheOnlyDraftWasEmptied() throws {
    var session = try Base.written("", selection: "Old.")
    session.undo()
    #expect(session.beginPaste()?.text == "Old.")
    session.finishPaste(.confirmed)
    check(session.reopen())
    #expect(session.draft == "Old.")
  }

  @Test func aRefusedAnswerIsOnlyMentionedFromTheDraftItWasFor() throws {
    var session = try Self.three()
    let ticket = try Base.say("shorter", in: &session)
    session.refuseAnswer(.unusable, ticket: ticket)
    var away = session
    away.undo()
    _ = try need(away.retry())
    #expect(away.exchanges.last?.start == "Two." && away.exchanges.last?.hint == nil)
    session.undo()
    session.redo()
    _ = try need(session.retry())
    #expect(session.exchanges.last?.hint == .wholeText)
  }

  @Test func aFailedOtherReadingWaitsAtItsOwnDraft() throws {
    var session = try Self.three()
    session.undo()
    let ticket = try need(session.flipReading())
    session.refuseAnswer(.brokenLock(["Two"], asked: []), ticket: ticket)
    let before = Self.content(session)
    session.redo()
    #expect(session.state == .ready && !session.canRetry)
    session.undo()
    #expect(Self.content(session) == before)
    _ = try need(session.retry())
    #expect(session.exchanges.last?.readAs == .content && session.exchanges.last?.start == "One.")
  }

  // MARK: - Kept words

  /// Each of two lines from one draft has its own lock turn; neither changes the other.
  @Test func aTurnThatOnlyLockedHoldsFromItsDraftOn() throws {
    func say(
      _ draft: String, locks: [String] = [], releases: [String] = [], in session: inout CommandSession
    ) throws {
      let ticket = try Base.say("words", in: &session)
      check(session.receiveAnswer(
        CommandAnswer(reading: .instruction, draft: draft, locks: locks, releases: releases),
        ticket: ticket
      ))
    }
    var session = try Base.written("One two.")
    try say("One two.", locks: ["two"], in: &session)
    try say("One, two.", in: &session)
    #expect(session.lockedPhrases == ["two"])
    for _ in 1...2 { session.undo() }
    #expect(session.lockedPhrases.isEmpty)
    // The same words locked once more, from the first draft.
    try say("One two.", locks: ["two"], in: &session)
    #expect(session.draftNumber == 4 && session.lockedPhrases == ["two"])
    // Let go again there only.
    try say("One two.", releases: ["two"], in: &session)
    #expect(session.lockedPhrases.isEmpty)
    var held: [[String]] = []
    for _ in 1...4 {
      session.undo()
      held.append(session.lockedPhrases)
    }
    #expect(held == [["two"], ["two"], ["two"], []])
    // × is for every draft.
    session.redo()
    session.unlock("two")
    for _ in 1...3 {
      session.redo()
      #expect(session.lockedPhrases.isEmpty)
    }
  }

  // MARK: - Anything in any order

  /// What must hold after every step, checked against notes kept beside the session.
  private struct Watch {
    var texts: [String] = []
    var bases: [Int?] = []
    var sent: [CommandPrompt.Message] = []

    mutating func look(at session: CommandSession, _ name: String) {
      // No draft lost or moved. Only the newest may still be typed in.
      #expect(session.versions.count >= texts.count, "\(name)")
      let isTyping = session.versions.count == texts.count
        && session.versions.last?.isHandEdit == true
      let fixed = isTyping ? texts.count - 1 : texts.count
      let kept = Array(texts.prefix(max(0, fixed)))
      #expect(session.versions.prefix(kept.count).map(\.text) == kept, "\(name)")
      #expect(session.versions.prefix(texts.count).map(\.base) == bases, "\(name)")
      #expect(session.versions.map(\.id) == Array(session.versions.indices), "\(name)")
      texts = session.versions.map(\.text)
      bases = session.versions.map(\.base)

      guard let version = session.currentVersion else { return }
      let number = version.id + (session.hasSelection ? 0 : 1)
      #expect((session.draftNumber ?? 0) == number, "\(name)")
      #expect(session.previousText == version.base.map { texts[$0] }, "\(name)")
      #expect(session.lockedPhrases.allSatisfy { version.text.contains($0) }, "\(name)")
      // What is pasted is what is shown. Only before the first draft can that be the words as
      // spoken, and the button says so.
      var pasting = session
      let asSpoken = session.pastesAsSpoken
      #expect(!asSpoken || session.draftCount == 0, "\(name)")
      if let paste = pasting.beginPaste() {
        #expect(paste.text == (asSpoken ? session.unansweredText : version.text), "\(name)")
      }
      lookAround(session, name)
    }

    /// To both ends and back.
    private func lookAround(_ session: CommandSession, _ name: String) {
      guard session.canUndo || session.canRedo, let place = session.currentVersion?.id else { return }
      var looked = session
      while looked.canUndo { looked.undo() }
      while looked.canRedo { looked.redo() }
      while let id = looked.currentVersion?.id, id > place { looked.undo() }
      #expect(content(looked) == content(session), "\(name)")
      #expect(looked.versions == session.versions, "\(name)")
      var now = session
      check(now.beginTurn())
      check(looked.beginTurn())
      _ = now.receiveTranscript("next", turn: now.currentTurn)
      _ = looked.receiveTranscript("next", turn: looked.currentTurn)
      #expect(messages(looked) == messages(now), "\(name)")
    }

    /// A request repeats the one before it and starts from the draft on screen.
    mutating func request(_ session: CommandSession, start: String?, _ name: String) {
      let messages = messages(session)
      #expect(Array(messages.prefix(sent.count)) == sent, "\(name)")
      #expect(session.exchanges.last?.start == start, "\(name)")
      // The last of them is written again when it fails.
      sent = messages.dropLast()
    }
  }

  @Test func noOrderOfStepsLosesADraft() throws {
    for seed in 0..<300 {
      var random = CommandFuzzGenerator(seed: UInt64(seed))
      var session = CommandSession()
      if random.chance(50) { session.setSelection("The old text\nin two lines") }
      var watch = Watch()
      var log: [String] = []
      let words = ["alpha", "beta", "gamma", "delta", "Émile", "👩‍💻"]
      func text() -> String {
        (0..<Int.random(in: 1...4, using: &random))
          .map { _ in words.randomElement(using: &random) ?? "" }
          .joined(separator: random.chance(40) ? "\n" : " ")
      }
      func answer(_ ticket: CommandTicket) {
        let start = session.exchanges.last?.start
        switch Int.random(in: 0..<10, using: &random) {
        case 0: session.writingFailed(ticket: ticket)
        case 1: session.refuseAnswer(.unusable, ticket: ticket)
        case 2: session.refuseAnswer(.brokenLock(["alpha"], asked: ["beta"]), ticket: ticket)
        case 3: session.stopWriting()
        default:
          let draft = random.chance(25) ? start ?? text() : text()
          let reading = random.chance(30) ? CommandReading.content : .instruction
          let word = words.randomElement(using: &random) ?? ""
          let asks = reading == .instruction && random.chance(50) && draft.contains(word)
          let held = session.exchanges.last?.locks ?? []
          check(session.receiveAnswer(
            CommandAnswer(
              reading: reading, draft: draft, locks: asks ? [word] : [],
              releases: reading == .instruction && random.chance(30) ? held : []
            ),
            ticket: ticket
          ))
        }
      }
      for _ in 0..<40 {
        let name: String
        switch Int.random(in: 0..<14, using: &random) {
        case 0...2: name = "back"; session.undo()
        case 3, 4: name = "forward"; session.redo()
        case 5...7:
          name = "speak"
          let shown = session.draft
          if session.state != .listening { check(session.beginTurn()) }
          if random.chance(10) {
            session.cancelRecording()
          } else if let ticket = session.receiveTranscript(text(), turn: session.currentTurn) {
            watch.request(session, start: shown, "seed \(seed), \(log)")
            answer(ticket)
          }
        case 8, 9: name = "type"; session.edit((session.draft ?? "") + text())
        case 10:
          name = "retry"
          if let ticket = session.retry() { answer(ticket) }
        case 11:
          name = "flip"
          if let ticket = session.flipReading() {
            #expect(session.exchanges.last?.start == session.previousText)
            answer(ticket)
          }
        case 12:
          name = "paste"
          let outcomes: [CommandSession.PasteOutcome] = [
            .confirmed, .unconfirmed, .refused(.otherWindow), .notSent("why")
          ]
          if session.beginPaste() != nil {
            session.finishPaste(outcomes.randomElement(using: &random) ?? .confirmed)
          }
          if session.isPasted { check(session.reopen()) }
        default:
          name = "close, unlock"
          if let phrase = session.lockedPhrases.first, random.chance(50) { session.unlock(phrase) }
          if session.draftCount > 0 {
            session.close()
            // An untouched or emptied session has nothing to come back for.
            if session.canReopen { check(session.reopen()) }
          }
        }
        log.append(name)
        watch.look(at: session, "seed \(seed), \(log)")
        if session.state == .closed { break }
      }
    }
  }
}

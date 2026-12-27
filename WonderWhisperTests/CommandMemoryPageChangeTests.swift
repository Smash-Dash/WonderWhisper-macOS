import AppKit
import Foundation
import SwiftUI
import Testing
@testable import WonderWhisper

/// Changes that meet each other on the Memory page: one that is still being saved, one made
/// elsewhere, and one that fails.
@MainActor
@Suite(.serialized, .usesTextFields)
struct CommandMemoryPageChangeTests {
  typealias ID = CommandMemoryPage.ControlID
  typealias Copy = CommandMemoryCopy
  typealias Fixture = CommandMemoryFixture

  private func until(_ what: String, _ isDone: () -> Bool) async {
    for _ in 0..<200 where !isDone() { try? await Task.sleep(for: .milliseconds(20)) }
    #expect(isDone(), "\(what)")
  }

  /// Another part of the app, or another copy of it, saves to the same file.
  private func elsewhere(_ fixture: Fixture, _ change: CommandMemory.Change) async throws {
    let other = await CommandMemoryStore(supportRoot: fixture.root)
    _ = try await other.submit(change).value
  }

  // MARK: - While something is being saved

  @Test func aDeletionWaitsForTheChangeBeforeIt() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.signOff, Fixture.mailDates])
    let stage = CommandMemoryStage(model)
    defer { stage.close() }
    await stage.settle()
    fixture.gate.isClosed = true
    try await stage.click(ID.row(.pin, Fixture.mailDates.id))
    await until("the pin is being saved") { fixture.gate.holdsASave }
    model.askToDelete(Fixture.signOff.id)
    await stage.settle()
    let red = try stage.image(of: ConfirmationCard.confirmID)
    #expect(try stage.image(of: ConfirmationCard.confirmID) == red)
    try await stage.click(ConfirmationCard.confirmID)
    #expect(model.isConfirming && model.confirmation != nil, "the question stays until it is done")
    #expect(try stage.image(of: ConfirmationCard.confirmID) != red, "and looks disabled")
    // Disabled: neither button nor key does anything more.
    try await stage.click(ConfirmationCard.cancelID)
    await stage.press(.escape)
    #expect(model.confirmation != nil && model.record(Fixture.signOff.id) != nil)
    fixture.gate.isClosed = false
    await stage.until("both are done") { model.confirmation == nil }
    #expect(model.memory.records.map(\.id) == [Fixture.mailDates.id])
    #expect(model.record(Fixture.mailDates.id)?.pinned == true)
    #expect(model.notice == .init(text: Copy.deleted) && !model.isConfirming)
  }

  @Test func everyActionWaitsItsTurn() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let suspended = try Fixture.suspended()
    let model = try await fixture.model([Fixture.signOff, Fixture.mailDates, suspended])
    fixture.gate.isClosed = true
    model.startAdding()
    model.draft.statement = "Use short words"
    let actions: [@MainActor () async -> Void] = [
      { await model.togglePin(Fixture.mailDates.id) },
      { await model.use(Fixture.mailDates.id, in: .everywhere) },
      { await model.useAsIs(suspended.id) },
      { await model.add() },
      // A second Return adds nothing twice.
      { await model.add() }
    ]
    let tasks = actions.map { action in Task { await action() } }
    await until("the first is being saved") { fixture.gate.holdsASave }
    fixture.gate.isClosed = false
    for task in tasks { await task.value }
    #expect(model.record(Fixture.mailDates.id)?.pinned == true)
    #expect(model.record(Fixture.mailDates.id)?.scope == .everywhere)
    #expect(model.record(suspended.id)?.status == .active)
    #expect(model.memory.records.count == 4 && model.editor == nil)

    fixture.gate.isClosed = true
    let pin = Task { await model.togglePin(Fixture.signOff.id) }
    await until("the pin is being saved") { fixture.gate.holdsASave }
    model.askToDeleteEverything()
    let confirm = Task { await model.confirm() }
    await until("asked") { model.isConfirming }
    #expect(model.confirmation == .everything && !model.memory.records.isEmpty)
    fixture.gate.isClosed = false
    await pin.value
    await confirm.value
    #expect(model.memory.records.isEmpty && model.confirmation == nil)
    #expect(model.notice?.text == Copy.deletedEverything)
  }

  @Test func anAddThatFinishesLeavesAnotherEditorAlone() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.signOff, Fixture.mailDates])
    fixture.gate.isClosed = true
    model.startAdding()
    model.draft.statement = "Use short words"
    let add = Task { await model.add() }
    await until("it is being saved") { fixture.gate.holdsASave }
    model.startEditing(Fixture.mailDates.id)
    model.editedText = "Write 14 Dec"
    let focus = model.focusRequest
    fixture.gate.isClosed = false
    await add.value
    #expect(model.memory.records.count == 3)
    #expect(model.editor == .edit(Fixture.mailDates.id) && model.editedText == "Write 14 Dec")
    #expect(model.changedMeanwhile == nil && model.focusRequest == focus)
    #expect(model.draft == CommandMemoryDraft() && !model.keepsDraft, "it is not added twice")
  }

  /// The other memory has its own wording, or the very words that are being saved.
  @Test(arguments: ["Use bullet points", "Write 14 Dec"])
  func anEditThatFinishesLeavesAnotherEditorAlone(wording: String) async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let other = Fixture.said(wording, .format, topic: "other", in: .app(Fixture.notes))
    let model = try await fixture.model([Fixture.mailDates, other])
    fixture.gate.isClosed = true
    model.startEditing(Fixture.mailDates.id)
    model.editedText = "Write 14 Dec"
    let save = Task { await model.saveEdit() }
    await until("it is being saved") { fixture.gate.holdsASave }
    model.closeEditor()
    model.startEditing(other.id)
    let focus = model.focusRequest
    fixture.gate.isClosed = false
    await save.value
    #expect(model.record(Fixture.mailDates.id)?.preference.statement == "Write 14 Dec")
    #expect(model.editor == .edit(other.id) && model.editedText == wording)
    #expect(model.changedMeanwhile == nil && model.focusRequest == focus)
    // Nor is it compared with the memory that was saved.
    model.editedText = "Use numbered lists"
    await model.saveEdit()
    #expect(model.record(other.id)?.preference.statement == "Use numbered lists")
    #expect(model.editor == nil)
  }

  @Test func tryAgainIsOffWhileItReads() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    // Saved as in use and unused for long, so that opening it has something to save.
    fixture.gate.failure = .fileWriteOutOfSpace
    let old = Fixture.said("Use short words", topic: "words", days: 200)
    let model = try await fixture.model([old])
    #expect(model.status == .unavailable && !model.memory.records.isEmpty)
    fixture.gate.failure = nil
    fixture.gate.isClosed = true
    let again = Task { await model.tryAgain() }
    await until("it is reading") { fixture.gate.holdsASave }
    #expect(model.isWorking)
    fixture.gate.isClosed = false
    await again.value
    #expect(!model.isWorking && model.status == .ready)
  }

  // MARK: - A store that can't be used

  @Test func nothingWorksUnderABannerThatSaysNothingIsUsed() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    fixture.gate.failure = .fileWriteOutOfSpace
    let old = Fixture.said("Use short words", topic: "words", days: 200)
    let model = try await fixture.model([old])
    model.startAdding()
    model.draft.statement = "Use long words"
    let stage = CommandMemoryStage(model)
    defer { stage.close() }
    await stage.settle()
    #expect(model.status == .unavailable && model.record(old.id) != nil)
    for control in [CommandMemoryPage.ControlID.Row.open, .pin, .menu, .use] {
      #expect(!stage.has(ID.row(control, old.id)))
    }
    #expect(!stage.has(ID.statement) && !stage.has(ID.save) && stage.has(ID.tryAgain))
    fixture.gate.failure = nil
    try await stage.click(ID.tryAgain)
    await stage.until("ready") { model.status == .ready }
    #expect(stage.has(ID.row(.open, old.id)) && stage.has(ID.statement))
    #expect(model.draft.statement == "Use long words", "what was typed is still there")
  }

  // MARK: - An open editor whose memory changes

  @Test func anEditorClosesWithItsMemory() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.signOff])
    model.startAdding()
    model.draft.statement = "Use short words"
    await model.add()
    let added = try #require(model.memory.records.last)
    model.startEditing(added.id)
    model.editedText = "Use very short words"
    await model.undo()
    #expect(model.record(added.id) == nil && model.editor == nil && model.editedText.isEmpty)
    #expect(model.notice?.text == Copy.missing)
  }

  @Test func anUntouchedEditorFollowsUndo() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.mailDates])
    let id = Fixture.mailDates.id
    model.startEditing(id)
    model.editedText = "Write 14 Dec"
    await model.saveEdit()
    model.startEditing(id)
    await model.undo()
    #expect(model.editor == .edit(id) && model.changedMeanwhile == nil)
    #expect(model.editedText == Fixture.mailDates.preference.statement)
  }

  @Test func aChangeFromElsewhereIsShownBeforeItIsOverwritten() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.mailDates])
    let id = Fixture.mailDates.id
    let stage = CommandMemoryStage(model)
    defer { stage.close() }
    model.startEditing(id)
    await stage.settle()
    try await stage.type("Write 14 Dec", into: ID.editField)
    try await elsewhere(fixture, .edit(id, statement: "Write 14/12", scope: .app(Fixture.mail)))
    try await stage.click(ID.save)
    await stage.until("read again") { model.status == .ready && model.changedMeanwhile != nil }
    #expect(model.record(id)?.preference.statement == "Write 14/12", "nothing is overwritten")
    #expect(model.editor == .edit(id) && model.editedText == "Write 14 Dec")
    try await stage.click(ID.save)
    await stage.until("saved by choice") {
      model.record(id)?.preference.statement == "Write 14 Dec"
    }
    #expect(model.editor == nil && model.changedMeanwhile == nil)
  }

  @Test func anEditorClosesWhenTheMemoriesComeBackEmpty() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.mailDates])
    let id = Fixture.mailDates.id
    let stage = CommandMemoryStage(model)
    defer { stage.close() }
    model.toggle(id)
    model.startEditing(id)
    await stage.settle()
    try await stage.type("Write 14 Dec", into: ID.editField)
    // A file that can't be read yet, so that the page is drawn with the store empty.
    try Data(#"{"version":2}"#.utf8).write(to: fixture.file)
    try await stage.click(ID.save)
    await stage.until("read again") { model.status == .unavailable }
    #expect(model.memory.records.isEmpty && model.editor == .edit(id))
    // The file is empty too, so now only the status changes.
    try fixture.save([])
    _ = try await #require(model.library.store).reload().value
    await stage.settle()
    #expect(model.status == .ready && model.openRow == nil)
    #expect(model.editor == nil && model.editedText.isEmpty)
    #expect(model.notice?.text == Copy.missing)
  }

  @Test func savingChecksAgainForAChangeNobodyHasSeen() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.mailDates])
    let id = Fixture.mailDates.id
    model.startEditing(id)
    model.editedText = "Write 14 Dec"
    // The Command panel uses the same store. There is no view here to notice.
    let store = try #require(model.library.store)
    _ = try await store.submit(.edit(id, statement: "Write 14/12", scope: .everywhere)).value
    await model.saveEdit()
    #expect(model.record(id)?.preference.statement == "Write 14/12")
    #expect(model.changedMeanwhile?.scope == .everywhere && model.editor == .edit(id))
    await model.saveEdit()
    #expect(model.record(id)?.preference.statement == "Write 14 Dec")
    #expect(model.record(id)?.scope == .everywhere)
  }

  @Test func typingOnWhileItReplacesEndsTheWarning() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.mailDates])
    let id = Fixture.mailDates.id
    model.startEditing(id)
    model.editedText = "Write 14 Dec"
    let store = try #require(model.library.store)
    _ = try await store.submit(
      .edit(id, statement: "Write 14/12", scope: .app(Fixture.mail))
    ).value
    model.reconcile()
    #expect(model.changedMeanwhile?.preference.statement == "Write 14/12")
    fixture.gate.isClosed = true
    let save = Task { await model.saveEdit() }
    await until("it is being saved") { fixture.gate.holdsASave }
    model.editedText = "Write 14 Dec 2026"
    fixture.gate.isClosed = false
    await save.value
    #expect(model.record(id)?.preference.statement == "Write 14 Dec")
    #expect(model.editor == .edit(id) && model.editedText == "Write 14 Dec 2026")
    #expect(model.changedMeanwhile == nil, "that text is gone")
  }

  @Test func aReplaceCardWithNothingLeftToReplaceSaysSo() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let record = try Fixture.suspended()
    let other = Fixture.said("Use numbered lists", .format, topic: "lists",
                             in: .app(Fixture.notes), days: 3)
    let model = try await fixture.model([record, other])
    let stage = CommandMemoryStage(model)
    defer { stage.close() }
    await stage.settle()
    try await stage.click(ID.row(.use, record.id))
    #expect(model.editor == .use(record.id) && model.effects(ofUsing: record).count == 1)
    let tall = try stage.frame(ID.save).minY
    let store = try #require(model.library.store)
    _ = try await store.submit(.delete(other.id)).value
    await stage.settle()
    #expect(model.effects(ofUsing: record).isEmpty && model.editor == .use(record.id))
    #expect(try stage.frame(ID.save).minY > tall, "the list of what goes is gone from the card")
    try await stage.click(ID.save)
    await stage.until("in use") { model.record(record.id)?.status == .active }

    try await stage.choose(Copy.edit, in: ID.row(.menu, record.id))
    _ = try await store.submit(.delete(record.id)).value
    await stage.until("closed") { model.editor == nil }
    #expect(model.notice?.text == Copy.missing)
  }

  @Test func aQuestionFollowsItsMemory() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.mailDates])
    let id = Fixture.mailDates.id
    let store = try #require(model.library.store)
    model.askToDelete(id)
    _ = try await store.submit(.edit(id, statement: "Write 14/12", scope: .everywhere)).value
    await model.confirm()
    let changed = try #require(model.record(id))
    #expect(model.confirmation == .delete(changed), "asks about the text it has now")
    _ = try await store.submit(.delete(id)).value
    model.reconcile()
    #expect(model.confirmation == nil && model.notice?.text == Copy.missing)
  }

  // MARK: - What is left behind

  @Test func nothingTypedStaysBehind() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.signOff, Fixture.mailDates])
    func isClear() -> Bool { model.editedText.isEmpty && model.draft == CommandMemoryDraft() }
    model.startEditing(Fixture.mailDates.id)
    model.closeEditor()
    #expect(isClear())
    model.startAdding()
    model.draft.statement = "Use short words"
    model.closeEditor()
    #expect(isClear())
    model.startEditing(Fixture.mailDates.id)
    model.askToDelete(Fixture.mailDates.id)
    await model.confirm()
    #expect(isClear() && model.editor == nil)
    model.startAdding()
    model.draft.statement = "Use short words"
    model.askToDeleteEverything()
    await model.confirm()
    #expect(isClear() && model.editor == nil && model.memory.records.isEmpty)
  }

  @Test func anUnfinishedEditStaysWhileOthersAreDeleted() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.signOff, Fixture.mailDates])
    let id = Fixture.mailDates.id
    model.startEditing(id)
    model.editedText = "Write 14 Dec"
    model.askToDelete(Fixture.signOff.id)
    await model.confirm()
    #expect(model.memory.records.map(\.id) == [id] && model.notice?.text == Copy.deleted)
    #expect(model.editor == .edit(id) && model.editedText == "Write 14 Dec")
    model.askToDeleteEverything()
    await model.confirm()
    #expect(model.memory.records.isEmpty && model.editor == nil && model.editedText.isEmpty)
  }

  /// Nobody loses a word to a save that fails after they went on.
  @Test func anEditThatIsBeingSavedStaysUntilItIsSaved() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.signOff, Fixture.mailDates])
    fixture.gate.isClosed = true
    model.startEditing(Fixture.mailDates.id)
    model.editedText = "Write 14 Dec"
    let save = Task { await model.saveEdit() }
    await until("it is being saved") { fixture.gate.holdsASave }
    model.startAdding()
    fixture.gate.failure = .fileWriteOutOfSpace
    fixture.gate.isClosed = false
    await save.value
    #expect(model.notice?.text == Copy.saveFailed)
    #expect(model.editor == .edit(Fixture.mailDates.id) && model.editedText == "Write 14 Dec")
  }

  @Test func aFailedUndoCanBeTriedAgain() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.mailDates])
    await model.use(Fixture.mailDates.id, in: .everywhere)
    let undo = model.notice?.action
    fixture.gate.failure = .fileWriteOutOfSpace
    await model.undo()
    #expect(model.notice == .init(text: Copy.saveFailed, action: undo, isProblem: true))
    fixture.gate.failure = nil
    await model.undo()
    #expect(model.record(Fixture.mailDates.id) == Fixture.mailDates)

    // After a change from elsewhere there is nothing left to undo.
    await model.use(Fixture.mailDates.id, in: .everywhere)
    try await elsewhere(fixture, .say(Fixture.signOff.preference, .everywhere))
    await model.undo()
    #expect(model.notice == .init(text: Copy.changedElsewhere, isProblem: true))
  }

  @Test func aMemoryThePageShowsAsUnusedCanBeAddedAgain() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.mailDates])
    model.startAdding()
    model.draft = CommandMemoryDraft(
      statement: Fixture.mailDates.preference.statement, kind: .format, topic: "dates",
      scope: .app(Fixture.mail)
    )
    #expect(model.draftProblem == .alreadyHere && !model.canAdd)
    fixture.daysAhead = 100
    #expect(model.status(of: Fixture.mailDates) == .dormant)
    #expect(model.draftProblem == nil && model.canAdd)
  }

  @Test func addShowsAMemoryThatBecomesADefault() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let greeting = try Fixture.greeting()
    let model = try await fixture.model([greeting])
    model.startAdding()
    model.draft = CommandMemoryDraft(
      statement: greeting.preference.statement, kind: .style, topic: "greeting",
      scope: .app(Fixture.notes)
    )
    let effect = try #require(model.draftEffects.first)
    #expect(effect.record == greeting && effect.kind == .usedEverywhere)
    #expect(Copy.detail(of: effect, appName: model.services.appName)
      == "Will be used everywhere, not only in Mail")
    await model.add()
    #expect(model.record(greeting.id)?.scope == .everywhere)
  }

  @Test func useNowShowsAMemoryThatBecomesADefault() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let greeting = try Fixture.greeting()
    let candidate = try Fixture.learnt(
      greeting.preference.statement, topic: "greeting", in: .app(Fixture.notes),
      status: .candidate, votes: [(2, Fixture.notes, "Start with “Hi”")]
    )
    let formal = Fixture.said("Start with “Dear”", topic: "greeting", in: .app(Fixture.notes))
    let model = try await fixture.model([greeting, candidate, formal])
    await model.useAsIs(candidate.id)
    #expect(model.editor == .use(candidate.id), "asks first")
    let effects = model.effects(ofUsing: candidate)
    #expect(effects.first { $0.id == formal.id }?.kind == .replaced)
    #expect(effects.first { $0.id == greeting.id }?.kind == .usedEverywhere)
    #expect(effects.count == 2)
    await model.useAsIs(candidate.id)
    #expect(model.record(greeting.id)?.scope == .everywhere && model.record(formal.id) == nil)
  }

  @Test func addNamesTheMemoryThatGoesWhenAllAreTaken() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let candidate = try Fixture.candidate()
    let rows = (0..<255).map { Fixture.said("Sample preference \($0)", topic: "sample \($0)") }
    let model = try await fixture.model(rows + [candidate])
    model.startAdding()
    model.draft.statement = "One more"
    let effect = try #require(model.draftEffects.first)
    #expect(effect.record == candidate && effect.kind == .makesRoom)
    #expect(model.draftEffects.count == 1)
    await model.add()
    #expect(model.record(candidate.id) == nil && model.memory.records.count == 256)
    // One that takes the place of another needs no room.
    model.startAdding()
    model.draft = CommandMemoryDraft(statement: "Another sample", topic: "sample 3")
    #expect(model.draftEffects.map(\.kind) == [.replaced])
  }

  @Test func theQuestionMentionsADamagedFileThatWasKept() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try Data("not JSON".utf8).write(to: fixture.file)
    let model = try await fixture.model()
    model.startAdding()
    model.draft.statement = "Use short words"
    await model.add()
    let id = try #require(model.memory.records.first?.id)
    model.askToDelete(id)
    #expect(model.keepsDamagedFile)
    #expect(Copy.deleteMessage("x", keepsDamagedFile: true).contains("may still be in it"))
    await model.confirm()
    #expect(model.record(id) == nil && model.library.store?.setAsideFiles.count == 1)
    model.askToDeleteEverything()
    #expect(model.keepsDamagedFile)
    await model.confirm()
    #expect(model.library.store?.setAsideFiles.isEmpty == true)
    model.askToDeleteEverything()
    #expect(!model.keepsDamagedFile)
  }
}

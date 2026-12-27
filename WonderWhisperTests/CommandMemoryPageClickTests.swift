import AppKit
import Foundation
import Testing
@testable import WonderWhisper

/// Every control of the Memory page, used off screen by mouse (see `CommandMemoryStage`).
/// Memories are made up and live in a scratch folder.
@MainActor
@Suite(.serialized, .usesTextFields)
struct CommandMemoryPageClickTests {
  typealias ID = CommandMemoryPage.ControlID
  typealias Copy = CommandMemoryCopy
  typealias Fixture = CommandMemoryFixture

  private func withStage(
    _ records: [CommandMemory.Record],
    _ body: (CommandMemoryStage, CommandMemoryPageModel, Fixture) async throws -> Void
  ) async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model(records)
    let stage = CommandMemoryStage(model)
    defer { stage.close() }
    await stage.settle()
    try await body(stage, model, fixture)
  }

  // MARK: - Header

  @Test func theSwitchAndItsHelpTakeClicks() async throws {
    try await withStage([]) { stage, model, fixture in
      #expect(model.learns)
      try await stage.click(ID.learn, at: 0.9)
      await stage.until("learning is off") { !model.learns }
      #expect(!CommandMemoryLearning.isOn(in: fixture.defaults))
      try await stage.click(ID.learn, at: 0.9)
      await stage.until("learning is on") { model.learns }
      #expect(CommandMemoryLearning.isOn(in: fixture.defaults))

      let shown = PopoverCatcher.count
      try await stage.click(ID.info)
      #expect(PopoverCatcher.count > shown, "the info button asks for its popover")
    }
  }

  @Test func thePageMenuExportsAndDeletesEverything() async throws {
    try await withStage([Fixture.signOff, Fixture.mailDates]) { stage, model, fixture in
      let pageTitles = try await stage.titles(ID.pageMenu)
      #expect(pageTitles == [Copy.export, "-", Copy.deleteEverythingMenu])
      try await stage.choose(Copy.export, in: ID.pageMenu)
      await stage.until("exported") { fixture.exports.count == 1 }
      #expect(fixture.exports == [model.memory.markdown()])
      #expect(model.notice?.text == Copy.exported)

      try await stage.choose(Copy.deleteEverythingMenu, in: ID.pageMenu)
      #expect(model.confirmation == .everything)
      try await stage.click(ConfirmationCard.cancelID)
      #expect(model.confirmation == nil && model.memory.records.count == 2)

      try await stage.choose(Copy.deleteEverythingMenu, in: ID.pageMenu)
      try await stage.click(ConfirmationCard.confirmID)
      await stage.until("everything is deleted") { model.memory.records.isEmpty }
      #expect(model.notice?.text == Copy.deletedEverything)
      #expect(!FileManager.default.fileExists(atPath: fixture.file.path))
      try await stage.click(ID.dismiss)
      #expect(model.notice == nil)
    }
  }

  @Test func exportIsOffWhileThereIsNothingToExport() async throws {
    try await withStage([]) { stage, _, _ in
      let isEnabled = try await stage.menu(ID.pageMenu) { menu in
        menu.items.filter { !$0.isSeparatorItem }.map(\.isEnabled)
      }
      #expect(isEnabled == [false, true])
    }
  }

  // MARK: - Rows

  @Test func aRowOpensAndClosesOneAtATime() async throws {
    let records = [Fixture.signOff, try Fixture.greeting()]
    try await withStage(records) { stage, model, _ in
      try await stage.click(ID.row(.open, records[0].id))
      #expect(model.openRow == records[0].id)
      let closed = try stage.frame(ID.row(.open, records[1].id))
      try await stage.click(ID.row(.open, records[1].id))
      #expect(model.openRow == records[1].id)
      #expect(try stage.frame(ID.row(.open, records[1].id)) != closed)
      try await stage.click(ID.row(.open, records[1].id))
      #expect(model.openRow == nil)
    }
  }

  @Test func thePinTakesClicks() async throws {
    let record = Fixture.mailDates
    try await withStage([record]) { stage, model, _ in
      try await stage.click(ID.row(.pin, record.id))
      await stage.until("pinned") { model.record(record.id)?.pinned == true }
      try await stage.click(ID.row(.pin, record.id))
      await stage.until("unpinned") { model.record(record.id)?.pinned == false }
      #expect(model.notice == nil)
    }
  }

  @Test func theRowMenuChangesWhereAMemoryIsUsed() async throws {
    let record = Fixture.mailDates
    try await withStage([record]) { stage, model, _ in
      let menu = ID.row(.menu, record.id)
      let titles = [Copy.edit, Copy.useEverywhere, "Only in Mail", Copy.onlyInAnother, "-",
                    Copy.deleteMenu]
      let shown = try await stage.titles(menu)
      #expect(shown == titles)
      let rightClicked = try await stage.titles(ID.row(.open, record.id), rightClick: true)
      #expect(rightClicked == titles)
      let ticked = try await stage.menu(menu) { $0.items.filter { $0.state == .on }.map(\.title) }
      #expect(ticked == ["Only in Mail"])

      // The place it already has is no change and says nothing.
      try await stage.choose("Only in Mail", in: menu)
      #expect(model.notice == nil && model.record(record.id) == record)

      try await stage.choose(Copy.useEverywhere, in: menu)
      await stage.until("used everywhere") { model.record(record.id)?.scope == .everywhere }
      #expect(model.notice?.text == Copy.changed)
      try await stage.choose(Copy.onlyInAnother, "Safari", in: menu)
      await stage.until("used in Safari") {
        model.record(record.id)?.scope == .app(Fixture.safari)
      }
      try await stage.click(ID.undo)
      await stage.until("undone") { model.record(record.id)?.scope == .everywhere }
      #expect(model.notice?.text == Copy.undone)
    }
  }

  @Test func deleteAsksFirstAndSaysWhatWillNotBeLearntAgain() async throws {
    let record = try Fixture.greeting()
    try await withStage([record, Fixture.signOff]) { stage, model, _ in
      try await stage.choose(Copy.deleteMenu, in: ID.row(.menu, record.id))
      #expect(model.confirmation == .delete(record))
      #expect(Copy.deleteMessage("x", keepsDamagedFile: false)
        .contains("won’t learn the same wording again"))

      // Nothing under the question takes a click while it is there.
      let row = try stage.frame(ID.row(.open, Fixture.signOff.id))
      await stage.click(CGPoint(x: row.minX + 20, y: row.midY))
      #expect(model.openRow == nil && model.confirmation != nil)

      try await stage.click(ConfirmationCard.cancelID)
      #expect(model.confirmation == nil && model.record(record.id) != nil)
      try await stage.choose(Copy.deleteMenu, in: ID.row(.menu, record.id))
      try await stage.click(ConfirmationCard.confirmID)
      await stage.until("deleted") { model.record(record.id) == nil }
      #expect(model.notice == .init(text: Copy.deleted))
    }
  }

  @Test func stillLearningOffersUseNowAndDelete() async throws {
    let (first, second) = (try Fixture.candidate(), try Fixture.fullStops())
    try await withStage([first, second]) { stage, model, _ in
      #expect(try await stage.titles(ID.row(.open, first.id), rightClick: true)
        == [Copy.useNow, "-", Copy.deleteMenu])
      try await stage.click(ID.row(.use, first.id))
      await stage.until("in use") { model.record(first.id)?.status == .active }
      #expect(model.notice?.text == Copy.usedAsIs(hadExamples: true))
      try await stage.click(ID.undo)
      await stage.until("learning again") { model.record(first.id) == first }

      try await stage.click(ID.row(.delete, second.id))
      #expect(model.confirmation == .delete(second))
      try await stage.click(ConfirmationCard.confirmID)
      await stage.until("deleted") { model.record(second.id) == nil }
    }
  }

  @Test func aSuspendedMemoryCanBeUsedAgain() async throws {
    let record = try Fixture.suspended()
    try await withStage([record]) { stage, model, _ in
      try await stage.click(ID.row(.use, record.id))
      await stage.until("in use") { model.record(record.id)?.status == .active }
      #expect(model.notice?.text == Copy.usedAsIs(hadExamples: true))
    }
  }

  @Test func usingAMemoryAgainShowsWhatItReplaces() async throws {
    let record = try Fixture.suspended()
    let other = Fixture.said("Use numbered lists", .format, topic: "lists",
                             in: .app(Fixture.notes), days: 3)
    try await withStage([record, other]) { stage, model, _ in
      try await stage.click(ID.row(.use, record.id))
      #expect(model.editor == .use(record.id))
      try await stage.click(ID.cancel)
      #expect(model.editor == nil && model.record(other.id) != nil)
      try await stage.click(ID.row(.use, record.id))
      try await stage.click(ID.save)
      await stage.until("replaced") { model.record(other.id) == nil }
      #expect(model.record(record.id)?.status == .active)
      #expect(model.editor == nil)
    }
  }

  // MARK: - Add and edit

  @Test func addFillsEveryFieldAndSaves() async throws {
    try await withStage([Fixture.signOff, Fixture.mailDates]) { stage, model, _ in
      try await stage.click(ID.add)
      #expect(model.editor == .add)
      #expect(!model.canAdd)
      try await stage.type("Write the month in full", into: ID.statement)
      #expect(model.draft.statement == "Write the month in full")

      let kinds = CommandMemoryFixture.kinds.map(Copy.name(of:))
      #expect(try await stage.titles(ID.kind) == kinds)
      try await stage.choose("Format", in: ID.kind)
      #expect(model.draft.kind == .format)

      let topics = try await stage.titles(ID.knownTopics)
      #expect(topics == ["dates"])
      try await stage.choose("dates", in: ID.knownTopics)
      #expect(model.draft.topic == "dates")
      try await stage.type("months", into: ID.topic)
      #expect(model.draft.topic == "months")
      let shown = PopoverCatcher.count
      try await stage.click(ID.topicInfo)
      #expect(PopoverCatcher.count > shown)

      #expect(try await stage.titles(ID.place) == ["Everywhere", "Only in Mail", "Only in Safari"])
      try await stage.choose("Only in Safari", in: ID.place)
      #expect(model.draft.scope == .app(Fixture.safari))

      try await stage.click(ID.save)
      await stage.until("added") { model.memory.records.count == 3 }
      #expect(model.editor == nil)
      #expect(model.notice?.text == Copy.added)
      let added = try #require(model.memory.records.last)
      #expect(added.preference
        == .init(.format, topic: "months", statement: "Write the month in full"))
      #expect(added.scope == .app(Fixture.safari))
    }
  }

  @Test func addShowsWhatItReplacesAndCancelKeepsIt() async throws {
    try await withStage([Fixture.signOff]) { stage, model, _ in
      try await stage.click(ID.add)
      try await stage.type("Always sign off with “Best”", into: ID.statement)
      #expect(model.draftEffects.isEmpty)
      try await stage.choose("sign-off", in: ID.knownTopics)
      #expect(model.draftEffects.map(\.id) == [Fixture.signOff.id])
      try await stage.click(ID.cancel)
      #expect(model.editor == nil && model.memory.records.map(\.id) == [Fixture.signOff.id])
    }
  }

  /// With every place taken, the card grows by the memory that goes, before anything is saved.
  @Test(arguments: [false, true])
  func addShowsTheMemoryThatGoesWhenAllAreTaken(isFull: Bool) async throws {
    let rows = (0..<(isFull ? 255 : 3)).map {
      Fixture.said("Sample preference \($0)", topic: "sample \($0)")
    }
    try await withStage(rows + [Fixture.candidate()]) { stage, model, _ in
      try await stage.click(ID.add)
      let before = try stage.frame(ID.save)
      try await stage.type("One more", into: ID.statement)
      #expect(model.draftEffects.map(\.kind) == (isFull ? [.makesRoom] : []))
      let moved = abs(try stage.frame(ID.save).midY - before.midY)
      #expect(isFull ? moved > 30 : moved < 1, "moved by \(moved)")
    }
  }

  @Test func aLongTopicKeepsTheKeyboard() async throws {
    try await withStage([Fixture.signOff]) { stage, model, _ in
      try await stage.click(ID.add)
      let short = try stage.frame(ID.topic)
      try await stage.type(String(repeating: "a", count: 97), into: ID.topic)
      #expect(model.draftProblem == nil || model.draftProblem == .topicTooLong)
      #expect(try stage.frame(ID.topic).minX == short.minX, "typing moves nothing")
      let editor = try #require(stage.window.firstResponder as? NSTextView)
      editor.selectAll(nil)
      editor.insertText("custom", replacementRange: editor.selectedRange())
      await stage.settle()
      #expect(model.draft.topic == "custom")
    }
  }

  @Test func anUnfinishedMemoryWaitsWhileAnotherIsEdited() async throws {
    let record = Fixture.mailDates
    try await withStage([record]) { stage, model, _ in
      try await stage.click(ID.add)
      try await stage.type("Use short words", into: ID.statement)
      try await stage.choose(Copy.edit, in: ID.row(.menu, record.id))
      #expect(model.editor == .edit(record.id) && !stage.has(ID.statement))
      try await stage.click(ID.cancel)
      #expect(model.keepsDraft)
      try await stage.click(ID.add)
      #expect(model.editor == .add && model.draft.statement == "Use short words")
      try await stage.click(ID.save)
      await stage.until("added") { model.memory.records.count == 2 }
      #expect(!model.keepsDraft && model.draft == CommandMemoryDraft())
    }
  }

  @Test func editSavesOnlyAChange() async throws {
    let record = Fixture.mailDates
    try await withStage([record]) { stage, model, _ in
      let menu = ID.row(.menu, record.id)
      try await stage.choose(Copy.edit, in: menu)
      #expect(model.editor == .edit(record.id))
      #expect(!model.canSave(record.id))
      try await stage.click(ID.save)
      #expect(model.editor == .edit(record.id), "Save is off while nothing has changed")
      try await stage.type("Write dates as 14 Dec", into: ID.editField)
      try await stage.click(ID.cancel)
      #expect(model.editor == nil && model.record(record.id) == record)

      try await stage.choose(Copy.edit, in: menu)
      try await stage.type("Write dates as 14 Dec", into: ID.editField)
      try await stage.click(ID.save)
      await stage.until("changed") {
        model.record(record.id)?.preference.statement == "Write dates as 14 Dec"
      }
      #expect(model.editor == nil && model.notice?.text == Copy.changed)
    }
  }

  // MARK: - An edit that isn’t finished

  enum Route: CaseIterable { case add, continueAdding, edit, use }

  @Test(arguments: Route.allCases)
  func anUnfinishedEditStaysOpen(whenLeavingBy route: Route) async throws {
    let edited = Fixture.mailDates
    let suspended = try Fixture.suspended()
    let lists = Fixture.said("Use numbered lists", .format, topic: "lists",
                             in: .app(Fixture.notes), days: 3)
    try await withStage([edited, suspended, lists]) { stage, model, _ in
      if route == .continueAdding {
        try await stage.click(ID.add)
        try await stage.type("Use short words", into: ID.statement)
      }
      try await stage.choose(Copy.edit, in: ID.row(.menu, edited.id))
      try await stage.type("Write 14 Dec", into: ID.editField)
      let draft = model.draft
      @MainActor func leave() async throws {
        switch route {
        case .add, .continueAdding: try await stage.click(ID.add)
        case .edit: try await stage.choose(Copy.edit, in: ID.row(.menu, lists.id))
        case .use: try await stage.click(ID.row(.use, suspended.id))
        }
      }
      stage.window.makeFirstResponder(nil)
      await stage.settle()
      try await leave()
      await stage.settle()
      #expect(model.editor == .edit(edited.id) && model.editedText == "Write 14 Dec")
      #expect(model.notice == .init(text: Copy.finishEdit, isProblem: true))
      #expect(model.draft == draft && model.openRow == nil)
      #expect(stage.window.firstResponder is NSTextView, "the field has the keyboard")

      // Cancel ends the notice with the edit. An edit without a change stops nobody.
      try await stage.click(ID.cancel)
      #expect(model.editor == nil && model.notice == nil && model.editedText.isEmpty)
      try await stage.choose(Copy.edit, in: ID.row(.menu, edited.id))
      try await leave()
      await stage.settle()
      switch route {
      case .add, .continueAdding: #expect(model.editor == .add && model.draft == draft)
      case .edit: #expect(model.editor == .edit(lists.id))
      case .use: #expect(model.editor == .use(suspended.id))
      }
      #expect(model.notice == nil)
    }
  }

  @Test func showLeavesAnUnfinishedEditOpen() async throws {
    let edited = try Fixture.suspended()
    let inTheWay = Fixture.said("Use numbered lists", .format, topic: "lists",
                                in: .app(Fixture.notes), days: 3)
    try await withStage([edited, inTheWay]) { stage, model, _ in
      try await stage.choose(Copy.edit, in: ID.row(.menu, edited.id))
      try await stage.type("Use dashes for lists", into: ID.editField)
      try await stage.click(ID.save)
      await stage.until("refused") { model.notice?.action == .show(inTheWay.id) }
      try await stage.click(ID.show)
      await stage.settle()
      #expect(model.openRow == inTheWay.id && model.notice == nil)
      #expect(model.editor == .edit(edited.id) && model.editedText == "Use dashes for lists")
      await stage.press(.delete)
      #expect(model.confirmation == .delete(inTheWay), "the row that is shown has the keyboard")
      try await stage.click(ConfirmationCard.confirmID)
      await stage.until("deleted") { model.confirmation == nil }
      #expect(model.editor == .edit(edited.id) && model.editedText == "Use dashes for lists")
      try await stage.click(ID.save)
      await stage.until("saved") { model.editor == nil }
      let saved = try #require(model.record(edited.id))
      #expect(saved.preference.statement == "Use dashes for lists" && saved.status == .active)

      // An edit without a change still closes.
      try await stage.choose(Copy.edit, in: ID.row(.menu, edited.id))
      model.show(edited.id)
      #expect(model.editor == nil && model.openRow == edited.id)
    }
  }

  // MARK: - Notices and store states

  @Test func showGoesToTheMemoryInTheWay() async throws {
    let everywhere = Fixture.said("Write dates as 2026-12-14", .format, topic: "dates")
    try await withStage([Fixture.mailDates, everywhere]) { stage, model, _ in
      try await stage.choose(Copy.useEverywhere, in: ID.row(.menu, Fixture.mailDates.id))
      await stage.until("refused") { model.notice != nil }
      #expect(model.notice?.action == .show(everywhere.id))
      #expect(model.notice?.text.contains(everywhere.preference.statement) == true)
      try await stage.click(ID.show)
      #expect(model.openRow == everywhere.id && model.notice == nil)
    }
  }

  @Test func aDamagedFileIsExplainedOnce() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try Data("not JSON".utf8).write(to: fixture.file)
    let model = try await fixture.model()
    let stage = CommandMemoryStage(model)
    defer { stage.close() }
    await stage.settle()
    #expect(model.status == .setAside)
    try await stage.click(ID.showInFinder)
    let kept = try #require(model.library.store?.setAsideFiles.first)
    #expect(fixture.revealed.map(\.lastPathComponent) == [kept.lastPathComponent])
    // Somebody has moved it since: the folder is shown.
    try FileManager.default.removeItem(at: kept)
    try await stage.click(ID.showInFinder)
    #expect(fixture.revealed.map(\.lastPathComponent) == ["CommandMemory"])
    try await stage.click(ID.statusOK)
    #expect(!stage.has(ID.statusOK) && !model.showsSetAside && model.isUsable)
  }

  @Test func tryAgainOpensAnUnavailableStore() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try Data(#"{"version":2}"#.utf8).write(to: fixture.file)
    let model = try await fixture.model()
    let stage = CommandMemoryStage(model)
    defer { stage.close() }
    await stage.settle()
    #expect(model.status == .unavailable)
    try await stage.click(ID.tryAgain)
    #expect(model.status == .unavailable)
    try fixture.save([Fixture.signOff])
    try await stage.click(ID.tryAgain)
    await stage.until("ready") { model.status == .ready }
    #expect(stage.has(ID.row(.open, Fixture.signOff.id)) && !stage.has(ID.tryAgain))
  }

  @Test func tryAgainFinishesAFailedErase() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.signOff])
    let moved = fixture.root.appendingPathComponent("moved")
    let files = FileManager.default
    try files.moveItem(at: fixture.directory, to: moved)
    try files.createSymbolicLink(at: fixture.directory, withDestinationURL: moved)
    let stage = CommandMemoryStage(model)
    defer { stage.close() }
    await stage.settle()
    try await stage.choose(Copy.deleteEverythingMenu, in: ID.pageMenu)
    try await stage.click(ConfirmationCard.confirmID)
    await stage.until("failed") { model.status == .eraseFailed }
    try files.removeItem(at: fixture.directory)
    try files.moveItem(at: moved, to: fixture.directory)
    try await stage.click(ID.tryAgain)
    await stage.until("erased") { model.status == .ready }
    #expect(!files.fileExists(atPath: fixture.directory.path))
  }
}

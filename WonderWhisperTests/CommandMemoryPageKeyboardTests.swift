import AppKit
import Foundation
import Testing
@testable import WonderWhisper

/// The Memory page without a mouse, off screen (see `CommandMemoryStage`).
@MainActor
@Suite(.serialized, .usesTextFields)
struct CommandMemoryPageKeyboardTests {
  typealias ID = CommandMemoryPage.ControlID
  typealias Copy = CommandMemoryCopy
  typealias Fixture = CommandMemoryFixture

  private func withStage(
    _ records: [CommandMemory.Record], size: CGSize = CGSize(width: 880, height: 1_100),
    _ body: (CommandMemoryStage, CommandMemoryPageModel) async throws -> Void
  ) async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model(records)
    let stage = CommandMemoryStage(model, size: size)
    defer { stage.close() }
    await stage.settle()
    try await body(stage, model)
  }

  @Test func arrowsAndLettersWorkOnTheFocusedRow() async throws {
    let greeting = try Fixture.greeting()
    try await withStage([Fixture.signOff, greeting, try Fixture.suspended()]) { stage, model in
      // Show puts the focus on a row, as Tab does.
      model.show(Fixture.signOff.id)
      await stage.settle()
      #expect(model.openRow == Fixture.signOff.id)
      await stage.press(.space)
      #expect(model.openRow == nil)
      await stage.press(.down)
      await stage.press(.returnKey)
      #expect(model.openRow == greeting.id)
      await stage.press(.escape)
      #expect(model.openRow == nil)

      await stage.press(.character("p"))
      await stage.until("pinned") { model.record(greeting.id)?.pinned == true }
      await stage.press(.character("e"))
      #expect(model.editor == .edit(greeting.id))
      await stage.press(.escape)
      #expect(model.editor == nil)
    }
  }

  @Test func deleteAsksAndReturnNeverConfirms() async throws {
    let record = Fixture.mailDates
    try await withStage([record]) { stage, model in
      model.show(record.id)
      await stage.settle()
      await stage.press(.delete)
      #expect(model.confirmation == .delete(record))
      for key in [CommandMemoryStage.Key.returnKey, .space, .down, .character("e")] {
        await stage.press(key)
      }
      #expect(model.confirmation == .delete(record) && model.record(record.id) != nil)
      #expect(model.openRow == record.id && model.editor == nil, "no key reaches the row behind")
      await stage.press(.escape)
      #expect(model.confirmation == nil)
      model.askToDelete(record.id)
      await stage.settle()
      await stage.press(.delete, .command)
      await stage.until("deleted") { model.record(record.id) == nil }
    }
  }

  @Test func noKeyWorksBehindAQuestion() async throws {
    let candidate = try Fixture.candidate()
    let records = [Fixture.signOff, candidate, try Fixture.fullStops()]
    try await withStage(records) { stage, model in
      let before = model.memory
      model.show(candidate.id)
      await stage.settle()
      await stage.press(.escape)
      for isEverything in [false, true] {
        if isEverything { model.askToDeleteEverything() } else { model.askToDelete(candidate.id) }
        await stage.settle()
        let question = model.confirmation
        // Not the window itself: from there the arrows go to the sidebar.
        #expect(stage.window.firstResponder !== stage.window, "the question has the keyboard")
        for key in [CommandMemoryStage.Key.character("u"), .character("p"), .character("e"),
                    .returnKey, .up, .down] {
          await stage.press(key)
        }
        #expect(model.memory == before && model.confirmation == question)
        #expect(model.openRow == nil && model.editor == nil)
        await stage.press(.escape)
        #expect(model.confirmation == nil, "the first Escape cancels")
      }
      #expect(model.memory == before)
    }
  }

  @Test func theKeyboardFollowsARowToItsNewGroup() async throws {
    let candidate = try Fixture.candidate()
    try await withStage([Fixture.signOff, Fixture.mailDates, candidate]) { stage, model in
      model.show(candidate.id)
      await stage.settle()
      await stage.press(.character("u"))
      await stage.until("in use") { model.record(candidate.id)?.status == .active }
      await stage.press(.up)
      await stage.press(.character("p"))
      await stage.until("pinned the row above") {
        model.record(Fixture.mailDates.id)?.pinned == true
      }
      // By mouse too, although the keyboard was on another row.
      try await stage.choose(Copy.useEverywhere, in: ID.row(.menu, candidate.id))
      await stage.until("everywhere") { model.record(candidate.id)?.scope == .everywhere }
      await stage.press(.character("p"))
      await stage.until("pinned") { model.record(candidate.id)?.pinned == true }
    }
  }

  @Test func useAgainAndUndoHaveKeys() async throws {
    let record = try Fixture.suspended()
    try await withStage([record]) { stage, model in
      model.show(record.id)
      await stage.settle()
      await stage.press(.character("u"))
      await stage.until("in use") { model.record(record.id)?.status == .active }
      await stage.press(.character("z"), .command)
      await stage.until("undone") { model.record(record.id) == record }
    }
  }

  @Test func addAndEditSaveWithReturnAndCloseWithEscape() async throws {
    try await withStage([Fixture.mailDates]) { stage, model in
      model.startAdding()
      await stage.settle()
      let editor = try #require(stage.window.firstResponder as? NSTextView)
      editor.insertText("Use short words", replacementRange: editor.selectedRange())
      await stage.settle()
      await stage.press(.returnKey)
      await stage.until("added") { model.memory.records.count == 2 }
      #expect(model.editor == nil)

      model.startEditing(Fixture.mailDates.id)
      await stage.settle()
      await stage.press(.escape)
      #expect(model.editor == nil)
      model.startEditing(Fixture.mailDates.id)
      await stage.settle()
      let field = try #require(stage.window.firstResponder as? NSTextView)
      field.selectAll(nil)
      field.insertText("Write 14 Dec", replacementRange: field.selectedRange())
      await stage.settle()
      await stage.press(.returnKey)
      await stage.until("changed") {
        model.record(Fixture.mailDates.id)?.preference.statement == "Write 14 Dec"
      }
    }
  }

  @Test func theEditorTakesTheFocusEveryTime() async throws {
    let record = Fixture.mailDates
    try await withStage([record, Fixture.signOff]) { stage, model in
      for round in 0..<8 {
        model.startEditing(round.isMultiple(of: 2) ? record.id : Fixture.signOff.id)
        await stage.settle()
        #expect(stage.window.firstResponder is NSTextView, "round \(round)")
        await stage.press(.escape)
        #expect(model.editor == nil)
      }
    }
  }

  @Test func anEditorKeepsTheFocusFromTheRowBeforeIt() async throws {
    let (first, second) = (Fixture.signOff, Fixture.mailDates)
    try await withStage([first, second]) { stage, model in
      // The row that was edited asks for the keyboard for a while. The next editor opens then.
      for wait in [0, 30, 60] {
        for isAdding in [true, false] {
          model.startEditing(first.id)
          await stage.settle()
          model.closeEditor()
          if wait > 0 { try await Task.sleep(for: .milliseconds(wait)) }
          if isAdding { model.startAdding() } else { model.startEditing(second.id) }
          await stage.settle(seconds: 0.6)
          #expect(stage.window.firstResponder is NSTextView, "\(wait) ms, adding: \(isAdding)")
          model.closeEditor()
          await stage.settle()
        }
      }
    }
  }

  @Test func showReachesARowFarAway() async throws {
    let height = CGSize(width: 880, height: 420)
    try await withStage(try Fixture.many(), size: height) { stage, model in
      let rows = model.groups.flatMap(\.records).map(\.id)
      for row in [rows[rows.count - 8], rows[0]] {
        #expect(!stage.has(ID.row(.open, row)))
        model.show(row)
        await stage.settle(seconds: 0.8)
        let frame = try stage.frame(ID.row(.open, row))
        #expect(frame.minY > 0 && frame.maxY < height.height, "\(frame)")
        await stage.press(.returnKey)
        #expect(model.openRow == nil, "the row has the keyboard")
      }
    }
  }

  /// A memory that can be used at once, without a card that shows what it replaces.
  @Test(arguments: [CommandMemory.Record.Status.candidate, .suspended], [false, true])
  func anUnfinishedEditKeepsTheKeyboardFromUse(
    of status: CommandMemory.Record.Status, isFar: Bool
  ) async throws {
    let used = try Fixture.learnt(
      "Use dashes for lists", .format, topic: "dashes", in: .app(Fixture.slack), status: status,
      votes: [(4, Fixture.slack, "Use dashes"), (2, Fixture.slack, "Dashes, please")]
    )
    let records = isFar ? try Fixture.many() + [used] : [Fixture.signOff, used]
    let size = CGSize(width: 880, height: isFar ? 420 : 720)
    try await withStage(records, size: size) { stage, model in
      let button = ID.row(.use, used.id)
      model.startEditing(Fixture.signOff.id)
      await stage.settle()
      try await stage.type("Always sign off with “Best”", into: ID.editField)
      if isFar {
        #expect(!stage.has(button))
        model.show(used.id)
        await stage.settle(seconds: 0.8)
        let scroll = try #require(stage.views(NSScrollView.self).first { $0.documentView != nil })
        #expect(scroll.contentView.bounds.minY > 400)
      }
      let before = model.memory
      try await stage.click(button)
      await stage.settle(seconds: 0.8)
      #expect(model.memory == before && model.editor == .edit(Fixture.signOff.id))
      #expect(model.notice == .init(text: Copy.finishEdit, isProblem: true))
      let field = try stage.frame(ID.editField)
      #expect(field.minY > 70 && field.maxY < size.height, "\(field)")
      let editor = try #require(stage.window.firstResponder as? NSTextView)
      #expect(editor.string == "Always sign off with “Best”")
      await stage.press(.character("p"))
      #expect(model.memory == before, "the letter pins nothing")

      model.closeEditor()
      await model.useAsIs(used.id)
      #expect(model.record(used.id)?.status == .active)
    }
  }

  @Test func anUnfinishedEditComesBackIntoView() async throws {
    let height = CGSize(width: 880, height: 420)
    try await withStage(try Fixture.many(), size: height) { stage, model in
      let rows = model.groups.flatMap(\.records).map(\.id)
      model.startEditing(rows[0])
      await stage.settle()
      try await stage.type("Always sign off with “Best”", into: ID.editField)
      let scroll = try #require(stage.views(NSScrollView.self).first { $0.documentView != nil })
      let end = try #require(scroll.documentView).frame.height - scroll.contentSize.height
      for step in 1...8 {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: end * CGFloat(step) / 8))
        scroll.reflectScrolledClipView(scroll.contentView)
        await stage.settle(seconds: 0.1)
      }
      #expect(scroll.contentView.bounds.minY > 400)
      let other = try #require(rows.last { stage.has(ID.row(.menu, $0)) })
      model.startEditing(other)
      await stage.settle(seconds: 0.8)
      #expect(model.editor == .edit(rows[0]))
      let field = try stage.frame(ID.editField)
      // Clear of the notice at the bottom.
      #expect(field.minY > 70 && field.maxY < height.height, "\(field)")
      let editor = try #require(stage.window.firstResponder as? NSTextView)
      #expect(editor.string == "Always sign off with “Best”")
    }
  }

  @Test func theKeyboardGoesBackToTheRowOrItsNeighbour() async throws {
    let (first, second) = (Fixture.signOff, Fixture.mailDates)
    let last = Fixture.said("Use short words", topic: "words", in: .app(Fixture.safari))
    try await withStage([first, second, last]) { stage, model in
      /// Return opens the row that has the keyboard, and closes it again.
      @MainActor func expectKeyboard(on id: UUID, _ after: String) async {
        await stage.press(.returnKey)
        #expect(model.openRow == id, "after \(after)")
        if model.openRow != nil { await stage.press(.returnKey) }
      }
      // By mouse, so no row has had the keyboard before.
      try await stage.choose(Copy.edit, in: ID.row(.menu, second.id))
      try await stage.click(ID.cancel)
      await expectKeyboard(on: second.id, "Cancel in an editor")
      try await stage.choose(Copy.edit, in: ID.row(.menu, first.id))
      try await stage.type("Always sign off with “Best”", into: ID.editField)
      try await stage.click(ID.save)
      await stage.until("saved") { model.editor == nil }
      await expectKeyboard(on: first.id, "Save")
      try await stage.choose(Copy.deleteMenu, in: ID.row(.menu, second.id))
      try await stage.click(ConfirmationCard.cancelID)
      await expectKeyboard(on: second.id, "Cancel in a question")

      model.askToDelete(second.id)
      await stage.settle()
      await stage.press(.delete, .command)
      await stage.until("deleted") { model.confirmation == nil }
      await expectKeyboard(on: last.id, "deleting the row before it")
      model.askToDelete(last.id)
      await stage.settle()
      try await stage.click(ConfirmationCard.confirmID)
      await stage.until("deleted") { model.confirmation == nil }
      await expectKeyboard(on: first.id, "deleting the last row")

      try await stage.click(ID.add)
      try await stage.click(ID.cancel)
      await expectKeyboard(on: first.id, "Cancel in the Add form")
    }
  }

  @Test func theArrowsGoOnPastTheEdgeOfTheWindow() async throws {
    let height = CGSize(width: 880, height: 420)
    try await withStage(try Fixture.many(), size: height) { stage, model in
      let rows = model.groups.flatMap(\.records).map(\.id)
      model.show(rows[0])
      await stage.settle()
      await stage.press(.returnKey)
      for step in 1...12 {
        await stage.press(.down)
        #expect(model.lastFocusedRow == rows[step], "step \(step)")
      }
      await stage.press(.returnKey)
      #expect(model.openRow == rows[12])
    }
  }

  @Test func theKeyViewLoopReachesTheRows() async throws {
    try await withStage([Fixture.signOff, Fixture.mailDates]) { stage, model in
      // Tab asks the window for the next key view. A window that is not key ignores the key itself.
      var opened = Set<UUID>()
      for _ in 0..<12 where opened.count < 2 {
        stage.window.selectNextKeyView(nil)
        await stage.settle(seconds: 0.2)
        // The switch and the buttons are in the loop too when the Mac is set to that.
        guard !(stage.window.firstResponder is NSControl) else { continue }
        await stage.press(.returnKey)
        if let row = model.openRow { opened.insert(row) }
      }
      #expect(opened.count == 2, "Return opens the row that has the focus")
    }
  }
}

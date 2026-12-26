import AppKit
import Foundation
import Testing
@testable import WonderWhisper

/// The Memory page without a mouse, off screen (see `CommandMemoryStage`).
@MainActor
@Suite(.serialized)
struct CommandMemoryPageKeyboardTests {
  typealias ID = CommandMemoryPage.ControlID
  typealias Copy = CommandMemoryCopy
  typealias Fixture = CommandMemoryFixture

  private func withStage(
    _ records: [CommandMemory.Record],
    _ body: (CommandMemoryStage, CommandMemoryPageModel) async throws -> Void
  ) async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model(records)
    let stage = CommandMemoryStage(model)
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
      await stage.press(.returnKey)
      #expect(model.confirmation == .delete(record) && model.record(record.id) != nil)
      await stage.press(.escape)
      #expect(model.confirmation == nil)
      model.askToDelete(record.id)
      await stage.settle()
      await stage.press(.delete, .command)
      await stage.until("deleted") { model.record(record.id) == nil }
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

import Foundation
import SwiftUI
import Testing
@testable import WonderWhisper

/// Captures of the Memory page in every state, in both appearances, with made-up memories:
/// `TEST_RUNNER_WW_RENDER_DIR=/path ...`
/// `-only-testing:WonderWhisperTests/CommandMemoryPageRenderTests`.
@MainActor
@Suite(.serialized, .usesTextFields)
struct CommandMemoryPageRenderTests {
  typealias Fixture = CommandMemoryFixture
  private static let directory = ProcessInfo.processInfo.environment["WW_RENDER_DIR"]
  private nonisolated static let window = CGSize(width: 880, height: 720)

  /// The gate of the page that is being drawn.
  private var gate: SaveGate? { Self.current?.gate }
  private static var current: Fixture?

  private func render(
    _ name: String, _ records: [CommandMemory.Record] = [], size: CGSize = window,
    file: String? = nil, looksActive: Bool = false,
    prepare: (CommandMemoryPageModel) async -> Void = { _ in }
  ) async throws {
    let directory = try #require(Self.directory)
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    for scheme in [ColorScheme.dark, .light] {
      let fixture = try Fixture()
      Self.current = fixture
      defer {
        fixture.gate.isClosed = false
        Self.current = nil
        fixture.remove()
      }
      if let file { try Data(file.utf8).write(to: fixture.file) }
      let model = try await fixture.model(records)
      let stage = CommandMemoryStage(
        model, size: size, scheme: scheme, looksActive: looksActive
      )
      defer { stage.close() }
      await stage.settle()
      await prepare(model)
      await stage.settle(seconds: 0.8)
      try stage.capture(to: directory, name: "\(name)-\(scheme == .dark ? "dark" : "light")")
    }
  }

  @Test(.enabled(if: directory != nil))
  func filledAndOpenRows() async throws {
    let records = try Fixture.filled()
    try await render("01-filled", records)
    try await render("02-row-open", records) { $0.toggle(records[2].id) }
    try await render("03-empty")
    try await render("04-empty-learning-off") { $0.learns = false }
    try await render("05-loose-ends", try Fixture.everyState())
    let states = try Fixture.everyState()
    for (index, name) in [(1, "06-excepted-open"), (3, "07-dormant-open"), (4, "08-suspended-open"),
                          (5, "09-learning-open")] {
      try await render(name, states, size: CGSize(width: 880, height: 860)) {
        $0.toggle(states[index].id)
      }
    }
  }

  /// The other captures show an inactive window, where macOS draws a switch that is on in grey.
  @Test(.enabled(if: directory != nil))
  func activeWindow() async throws {
    let records = try Fixture.filled()
    try await render("32-active", records, looksActive: true)
    try await render("33-active-learning-off", records, looksActive: true) { $0.learns = false }
  }

  @Test(.enabled(if: directory != nil))
  func addAndEdit() async throws {
    let records = try Fixture.filled()
    try await render("10-add", records) { $0.startAdding() }
    try await render("11-add-replaces", records) { model in
      model.startAdding()
      model.draft.statement = "Always sign off with “Best wishes”"
      model.draft.topic = "sign-off"
    }
    try await render("12-add-already-here", records) { model in
      model.startAdding()
      model.draft.statement = Fixture.signOff.preference.statement
      model.draft.topic = "sign-off"
    }
    try await render("13-edit", records) { $0.startEditing(records[2].id) }
    let suspended = try Fixture.suspended()
    let other = Fixture.said("Use numbered lists", .format, topic: "lists",
                             in: .app(Fixture.notes), days: 3)
    try await render("14-use-again-replaces", [suspended, other]) { await $0.useAsIs(suspended.id) }
  }

  @Test(.enabled(if: directory != nil))
  func confirmationsAndNotices() async throws {
    let records = try Fixture.filled()
    try await render("15-delete", records) { $0.askToDelete(records[2].id) }
    try await render("16-delete-everything", records) { $0.askToDeleteEverything() }
    try await render("17-notice-undo", records) {
      await $0.use(Fixture.mailDates.id, in: .everywhere)
    }
    let everywhere = Fixture.said("Write dates as 2026-12-14", .format, topic: "dates")
    try await render("18-notice-occupied", [Fixture.mailDates, everywhere]) {
      await $0.use(Fixture.mailDates.id, in: .everywhere)
    }
    try await render("19-damaged", file: "not JSON")
    try await render("20-unavailable", file: #"{"version":2}"#)
  }

  /// Changes that meet each other: one made elsewhere, one not finished and one that failed.
  @Test(.enabled(if: directory != nil))
  func changesThatMeet() async throws {
    let records = try Fixture.filled()
    try await render("35-changed-meanwhile", records) { model in
      let id = Fixture.mailDates.id
      model.startEditing(id)
      model.editedText = "Write dates as 14 Dec"
      _ = try? await model.library.store?.submit(
        .edit(id, statement: "Write dates as 14/12", scope: .everywhere)
      ).value
    }
    let formal = Fixture.said("Start with “Dear” and the surname", topic: "greeting",
                              in: .app(Fixture.notes), days: 3)
    try await render("36-add-changes-others", records + [formal]) { model in
      model.startAdding()
      model.draft = CommandMemoryDraft(
        statement: "Start with “Hi” and the first name", kind: .style, topic: "greeting",
        scope: .app(Fixture.notes)
      )
    }
    try await render("37-deleting", records, looksActive: true) { model in
      model.askToDelete(Fixture.mailDates.id)
      gate?.isClosed = true
      Task { await model.confirm() }
    }
    let suspended = try Fixture.suspended()
    let other = Fixture.said("Use numbered lists", .format, topic: "lists",
                             in: .app(Fixture.notes), days: 3)
    try await render("38-nothing-left-to-replace", [suspended, other]) { model in
      await model.useAsIs(suspended.id)
      _ = try? await model.library.store?.submit(.delete(other.id)).value
    }
    try await render("39-undo-failed", records) { model in
      await model.use(Fixture.mailDates.id, in: .everywhere)
      gate?.failure = .fileWriteOutOfSpace
      await model.undo()
    }
    try await render("40-saved-as-instruction", [suspended]) { await $0.useAsIs(suspended.id) }
  }

  @Test(.enabled(if: directory != nil))
  func whatGoesAndWhatStays() async throws {
    let records = try Fixture.filled()
    let rows = (0..<255).map {
      Fixture.said("Sample preference \($0 + 1)", topic: "sample \($0)", days: 20)
    }
    try await render("41-add-makes-room", rows + [try Fixture.candidate()]) { model in
      model.startAdding()
      model.draft.statement = "Use short words"
    }
    for (name, isEverything) in [("42-delete-damaged-file", false),
                                 ("43-delete-everything-damaged-file", true)] {
      try await render(name, file: "not JSON") { model in
        model.dismissSetAside()
        model.startAdding()
        model.draft.statement = "Use short words"
        await model.add()
        guard let id = model.memory.records.first?.id else { return }
        if isEverything { model.askToDeleteEverything() } else { model.askToDelete(id) }
      }
    }
    try await render("44-continue-adding", records) { model in
      model.startAdding()
      model.draft.statement = "Use short words"
      model.startEditing(records[2].id)
    }
    try await render("47-finish-edit-first", records) { model in
      model.startEditing(records[2].id)
      model.editedText = "Start with “Hello” and the first name"
      model.startAdding()
    }
    try await render("45-long-topic", records) { model in
      model.startAdding()
      model.draft.statement = "Use short words"
      model.draft.topic = String(repeating: "a long topic ", count: 9)
    }
    try await render("46-save-failed", records) { model in
      gate?.failure = .fileWriteNoPermission
      await model.togglePin(records[2].id)
    }
  }

  @Test(.enabled(if: directory != nil))
  func staleAndFailedErase() async throws {
    for (name, status) in [("21-stale", CommandMemoryStore.LoadStatus.stale),
                           ("22-erase-failed", .eraseFailed)] {
      for scheme in [ColorScheme.dark, .light] {
        let fixture = try Fixture()
        defer { fixture.remove() }
        // Nothing reads this store again by itself, so the stale state stays to be seen.
        let store = await CommandMemoryStore(supportRoot: fixture.root)
        let library = CommandMemoryLibrary(makeStore: { store }, pause: {})
        let model = CommandMemoryPageModel(
          library: library, services: fixture.services, defaults: fixture.defaults
        )
        if status == .stale {
          let other = await CommandMemoryStore(supportRoot: fixture.root)
          _ = try await other.submit(.say(Fixture.signOff.preference, .everywhere)).value
          _ = try? await store.submit(.say(Fixture.mailDates.preference, .everywhere)).value
        } else {
          let moved = fixture.root.appendingPathComponent("moved")
          try FileManager.default.moveItem(at: fixture.directory, to: moved)
          try FileManager.default.createSymbolicLink(
            at: fixture.directory, withDestinationURL: moved
          )
          _ = try? await store.deleteEverything().value
        }
        await model.open()
        #expect(model.status == status)
        let stage = CommandMemoryStage(model, size: Self.window, scheme: scheme)
        defer { stage.close() }
        await stage.settle(seconds: 0.8)
        try stage.capture(to: try #require(Self.directory),
                          name: "\(name)-\(scheme == .dark ? "dark" : "light")")
      }
    }
  }

  @Test(.enabled(if: directory != nil))
  func longTextsManyRowsAndNarrowWindows() async throws {
    let long = try Fixture.long()
    try await render("23-long", long)
    try await render("24-long-open", long, size: CGSize(width: 880, height: 1_000)) {
      $0.toggle(long[2].id)
    }
    try await render("25-long-edit", long) { $0.startEditing(long[0].id) }
    try await render("26-many", try Fixture.many())
    // The main window at its smallest, without the sidebar.
    let narrow = CGSize(width: 560, height: 500)
    let records = try Fixture.filled()
    try await render("27-narrow", records, size: narrow)
    try await render("28-narrow-add", records, size: narrow) { model in
      model.startAdding()
      model.draft.statement = "Always sign off with “Best wishes”"
      model.draft.topic = "sign-off"
    }
    try await render("29-narrow-delete-everything", records, size: narrow) {
      $0.askToDeleteEverything()
    }
    try await render("30-narrow-states", try Fixture.everyState(), size: narrow)
    try await render("31-keyboard-focus", records) { model in
      model.show(records[2].id)
      model.toggle(records[2].id)
    }
  }
}

import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import WonderWhisper

/// The clock with its list, and what the panel shows of memory: every control by click and by
/// key, on the real panel far off every display. See `CommandPanelClickTests`.
@MainActor
@Suite(.serialized)
struct CommandPanelMemoryClickTests {
  typealias Stage = CommandPanelClickTests.Stage

  /// Three earlier sessions, newest first "Three.", "Two.", "One.", and a draft on screen.
  private static func withRecent(
    clicks: CommandAppClicks? = nil
  ) async throws -> (CommandUseFixture, Stage) {
    let fixture = try await CommandUseFixture()
    let stage = Stage(fixture.command, clicks: clicks)
    for draft in ["One.", "Two.", "Three."] {
      await stage.ready(draft)
      fixture.controller.close()
    }
    await stage.ready("Now.")
    return (fixture, stage)
  }

  private static func rows(_ stage: Stage) async {
    await stage.fixture.wait("the list") { stage.fixture.controller.recent.rows != nil }
    await stage.settle()
  }

  @Test func theClockOpensAndClosesTheList() async throws {
    let (fixture, stage) = try await Self.withRecent()
    defer { stage.close(); fixture.remove() }
    let recent = fixture.controller.recent
    let height = stage.window.frame.height
    #expect(stage.size(of: .recent) == NSSize(width: 24, height: 24))
    try await stage.click(.recent)
    #expect(recent.isOpen)
    await Self.rows(stage)
    // The short panel makes room for it.
    #expect(stage.window.frame.height > height)
    #expect(stage.has(control: CommandRecentList.controlID(2)))
    #expect(!stage.has(control: CommandRecentList.controlID(3)))
    try await stage.click(.recent)
    #expect(!recent.isOpen)
    #expect(abs(stage.window.frame.height - height) < 1)
    stage.press(kVK_ANSI_Y, "y", .command)
    #expect(recent.isOpen)
    stage.press(kVK_ANSI_Y, "y", .command)
    #expect(!recent.isOpen)
  }

  @Test func aRowOpensByClickAndTheChevronsReachItsDrafts() async throws {
    let fixture = try await CommandUseFixture()
    let stage = Stage(fixture.command)
    defer { stage.close(); fixture.remove() }
    await stage.ready("One.", "Two.")
    fixture.controller.close()
    await stage.ready("Now.")
    try await stage.click(.recent)
    await Self.rows(stage)
    try await stage.click(control: CommandRecentList.controlID(0))
    await stage.fixture.wait("the session") { stage.session?.draft == "Two." }
    await stage.settle()
    #expect(stage.textView?.string == "Two." && stage.window.isVisible)
    try await stage.click(.undo)
    #expect(stage.session?.draft == "One.")
    try await stage.click(.copy)
    #expect(stage.fixture.clipboard == "One.")
    try await stage.click(.paste)
    await stage.fixture.reach(.pasted(confirmed: true))
    #expect(stage.fixture.world.inserted == ["One."])
  }

  @Test func theKeysMoveInTheListAndOpenARow() async throws {
    let (fixture, stage) = try await Self.withRecent()
    defer { stage.close(); fixture.remove() }
    let recent = fixture.controller.recent
    stage.press(kVK_ANSI_Y, "y", .command)
    await Self.rows(stage)
    #expect(recent.selection == 0)
    stage.press(kVK_UpArrow)
    #expect(recent.selection == 0)
    stage.press(kVK_DownArrow)
    #expect(recent.selection == 1)
    stage.press(kVK_End)
    stage.press(kVK_DownArrow)
    #expect(recent.selection == 2)
    stage.press(kVK_Home)
    stage.press(kVK_DownArrow)
    await stage.settle()
    #expect(stage.said.last?.hasPrefix("Two., Slack, 1 draft") == true)
    #expect(stage.said.last?.hasSuffix("2 of 3") == true)
    // Nothing is typed under the list, and Return does not paste.
    stage.press(kVK_ANSI_A, "a")
    #expect(stage.session?.draft == "Now.")
    stage.press(kVK_Return)
    await stage.fixture.wait("the session") { stage.session?.draft == "Two." }
    #expect(stage.fixture.world.inserted.isEmpty && !recent.isOpen)
    // It is the panel's own Return again.
    await stage.settle()
    stage.press(kVK_Return)
    await stage.fixture.reach(.pasted(confirmed: true))
    #expect(stage.fixture.world.inserted == ["Two."])
  }

  /// The keyboard is in another app, and the draft is under the list.
  @Test func returnAfterAClickElsewherePastesNoDraftThatIsUnderTheList() async throws {
    let desk = CommandAppClicksDesk()
    let (fixture, stage) = try await Self.withRecent(clicks: desk.clicks)
    defer { stage.close(); fixture.remove() }
    let recent = fixture.controller.recent
    stage.press(kVK_ANSI_Y, "y", .command)
    await Self.rows(stage)
    stage.press(kVK_Return)
    await stage.fixture.wait("the session") { stage.session?.draft == "Three." }
    await stage.settle()
    try #require(stage.session?.asksForPlace == true)
    stage.press(kVK_ANSI_Y, "y", .command)
    await Self.rows(stage)
    desk.click()
    #expect(desk.pressReturn())
    await stage.settle()
    #expect(!recent.isOpen && stage.fixture.world.inserted.isEmpty)
    #expect(stage.session?.state == .ready)
    #expect(desk.pressReturn())
    await stage.fixture.reach(.pasted(confirmed: true))
    #expect(stage.fixture.world.inserted == ["Three."])
  }

  @Test func escapeAndAClickBesideTheListCloseOnlyTheList() async throws {
    let (fixture, stage) = try await Self.withRecent()
    defer { stage.close(); fixture.remove() }
    let recent = fixture.controller.recent
    stage.press(kVK_ANSI_Y, "y", .command)
    await Self.rows(stage)
    stage.press(kVK_Escape)
    #expect(!recent.isOpen && stage.session?.state == .ready)
    stage.press(kVK_ANSI_Y, "y", .command)
    await Self.rows(stage)
    // Where Copy is drawn, which must not be pressed.
    try await stage.click(.copy)
    #expect(!recent.isOpen && stage.fixture.clipboard == nil)
    try await stage.click(.copy)
    #expect(stage.fixture.clipboard == "Now.")
    stage.press(kVK_Escape)
    #expect(stage.session?.state == .closed)
  }

  @Test func theClockDoesNothingWhileADraftIsWritten() async throws {
    let fixture = try await CommandUseFixture()
    let stage = Stage(fixture.command)
    defer { stage.close(); fixture.remove() }
    fixture.world.holdsWriter = true
    fixture.world.answer("One.")
    await fixture.command.say("one")
    try await stage.click(.recent)
    stage.press(kVK_ANSI_Y, "y", .command)
    #expect(!fixture.controller.recent.isOpen)
    fixture.world.holdsWriter = false
    await fixture.command.reach(.ready)
  }

  @Test func withoutEarlierSessionsTheListSaysSo() async throws {
    let fixture = try await CommandUseFixture()
    let stage = Stage(fixture.command)
    defer { stage.close(); fixture.remove() }
    await stage.ready("Now.")
    try await stage.click(.recent)
    await Self.rows(stage)
    #expect(stage.said.last == CommandPanelCopy.noRecent)
    stage.press(kVK_Return)
    #expect(stage.session?.draft == "Now." && stage.fixture.world.inserted.isEmpty)
  }

  @Test func theMemoriesAreListedAndTakenOut() async throws {
    let fixture = try await CommandUseFixture([
      CommandUseFixture.said("Use British spelling"), CommandUseFixture.said("Never use emojis")
    ])
    let stage = Stage(fixture.command)
    defer { stage.close(); fixture.remove() }
    await stage.ready("One.")
    let height = stage.window.frame.height
    try await stage.click(.memories)
    #expect(fixture.use.isListOpen && stage.window.frame.height > height)
    stage.press(kVK_ANSI_I, "i", .command)
    await stage.settle()
    #expect(!fixture.use.isListOpen && abs(stage.window.frame.height - height) < 1)
    try await stage.click(.stopMemories)
    #expect(fixture.use.inUse.isEmpty && !stage.has(.memories))
    fixture.controller.close()
    await stage.ready("Two.")
    #expect(stage.has(.memories))
    stage.press(kVK_ANSI_I, "i", [.command, .shift])
    #expect(fixture.use.inUse.isEmpty)
    await stage.ready("Three.")
    #expect(fixture.sentMemories == nil)
  }

  @Test func whatWasSavedIsSaidAndUndone() async throws {
    let fixture = try await CommandUseFixture()
    let stage = Stage(fixture.command)
    defer { stage.close(); fixture.remove() }
    for isClick in [true, false] {
      await fixture.turn("hi", "Hi.", reading: "content")
      await fixture.turn("always sign off with Sam", "Hi. Sam")
      await fixture.wait("the notice") { fixture.use.canUndo }
      await stage.settle()
      #expect(stage.said.last == "Saved for use everywhere: “Always sign off with Sam”")
      if isClick {
        try await stage.click(.undoMemory)
      } else {
        stage.press(kVK_ANSI_U, "u", .command)
      }
      await fixture.wait("the undo") { fixture.use.notice == .undone }
      await stage.settle()
      #expect(!stage.has(.undoMemory) && stage.said.last == "Removed from memory.")
      #expect(await fixture.onDisk().isEmpty)
      fixture.controller.close()
    }
  }

  @Test func withoutKeptSessionsThereIsNoClock() async {
    let stage = Stage()
    defer { stage.close() }
    await stage.ready("One.")
    #expect(!stage.has(.recent) && !stage.has(.memories) && !stage.has(.undoMemory))
  }
}

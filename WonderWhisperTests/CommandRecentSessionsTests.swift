import Foundation
import Testing
@testable import WonderWhisper

/// Going back to an earlier session: what comes back, and that it can be used like any other.
@MainActor
@Suite(.serialized)
struct CommandRecentSessionsTests {
  /// A session of two drafts, closed, and another one on screen.
  static func two(
    _ fixture: CommandUseFixture, first: [String] = ["Hi Ann.", "Hi Ann, thanks."]
  ) async throws {
    await fixture.turn("hi ann", first[0], reading: "content")
    for draft in first.dropFirst() { await fixture.turn("say thanks", draft) }
    fixture.controller.close()
    await fixture.turn("hi ben", "Hi Ben.", reading: "content")
  }

  static func open(_ fixture: CommandUseFixture) async throws {
    fixture.controller.toggleRecent()
    let recent = fixture.controller.recent
    await fixture.command.wait("the list") { recent.rows != nil }
    let row = try #require(recent.rows?.first)
    await fixture.controller.openRecent(row.id)
  }

  @Test func theListHasTheOthersAndOpensOneWithAllItsDrafts() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    try await Self.two(fixture)
    let controller = fixture.controller
    #expect(controller.canShowRecent)
    controller.toggleRecent()
    await fixture.command.wait("the list") { controller.recent.rows != nil }
    let row = try #require(controller.recent.rows?.first)
    #expect(controller.recent.rows?.count == 1)
    #expect(row.firstWords == "Hi Ann, thanks." && row.draftCount == 2 && row.appName == "Slack")
    await controller.openRecent(row.id)
    #expect(controller.session?.draft == "Hi Ann, thanks." && !controller.recent.isOpen)
    #expect(controller.session?.state == .ready && controller.isPresented)
    #expect(controller.session?.placeMismatch == .earlierSession)
    controller.undo()
    #expect(controller.session?.draft == "Hi Ann.")
    controller.redo()
    controller.copy()
    #expect(fixture.command.clipboard == "Hi Ann, thanks.")
    // The one that was on screen is kept like after Escape.
    #expect(fixture.command.saved.map(\.output) == ["Hi Ann, thanks.", "Hi Ben."])
    controller.toggleRecent()
    await fixture.command.wait("the list again") { controller.recent.rows != nil }
    #expect(controller.recent.rows?.map(\.firstWords) == ["Hi Ben."])
  }

  @Test func whatWasReadForTheSessionIsNotKept() async throws {
    let fixture = try await CommandUseFixture([CommandUseFixture.said("CANARY-memory rule")])
    defer { fixture.remove() }
    fixture.world.windowText = "CANARY-window"
    fixture.world.field.setText("CANARY-field", caret: 0)
    fixture.world.answer("Hi Ann.", reading: "content")
    guard fixture.controller.beginTurn() != nil else { return }
    fixture.controller.recordingStarted()
    await fixture.controller.readingSurroundings?.value
    fixture.controller.recordingStopped(keyUp: DictationClock.now())
    var result = CommandModeFixture.result("hi ann")
    result.clipboardText = "CANARY-clipboard"
    await fixture.controller.receive(result, turn: fixture.controller.currentTurn)
    await fixture.command.reach(.ready)
    fixture.controller.close()
    _ = await fixture.archive.list()
    let folder = fixture.archive.files.historyDirectory.appendingPathComponent("command-sessions")
    let files = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil
    )
    #expect(files.count == 1)
    for file in files { #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("CANARY")) }
  }

  @Test func itIsPastedOnlyWhereTheUserPutsTheCursorNow() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    try await Self.two(fixture)
    try await Self.open(fixture)
    // The same strict look at the place as for every "Paste here".
    fixture.world.duringFieldRead = { [world = fixture.world] in world.title = "elsewhere" }
    fixture.controller.paste()
    await fixture.command.wait("refusal") {
      fixture.controller.session?.placeMismatch == .otherTitle
    }
    #expect(fixture.world.inserted.isEmpty)
    await fixture.paste()
    #expect(fixture.world.inserted == ["Hi Ann, thanks."])
    // One session, whose file now goes with its newest entry.
    await fixture.wait("the file") {
      await fixture.archive.list().map(\.firstWords).sorted() == ["Hi Ann, thanks.", "Hi Ben."]
    }
  }

  @Test func itGoesOnByVoiceWithoutReadingTheAppInFront() async throws {
    let fixture = try await CommandUseFixture([CommandUseFixture.said("Use British spelling")])
    defer { fixture.remove() }
    try await Self.two(fixture)
    try await Self.open(fixture)
    let reads = fixture.world.windowReads
    fixture.world.windowText = "CANARY-window"
    await fixture.turn("make it one word", "Thanks.")
    let request = try #require(fixture.world.requests.last)
    #expect(fixture.world.windowReads == reads)
    #expect(!request.contains { $0.text.contains("CANARY") })
    #expect(request.last?.text.contains("[b1] Hi Ann, thanks.") == true)
    #expect(request.contains { $0.text.contains("say thanks") })
    #expect(fixture.sentMemories == "- Use British spelling")
    #expect(fixture.controller.session?.draftCount == 3)
    #expect(fixture.controller.session?.placeMismatch == .earlierSession)
    await fixture.paste()
    #expect(fixture.world.inserted == ["Thanks."])
    await fixture.wait("the third draft kept") {
      await fixture.archive.list().first { $0.draftCount == 3 } != nil
    }
  }

  @Test func lookingAtOneMakesNoEntryAndKeepsItsDate() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    try await Self.two(fixture)
    let before = try #require(await fixture.archive.list().first { $0.draftCount == 2 })
    try await Self.open(fixture)
    let entries = fixture.command.saved.count
    fixture.controller.close()
    // Time for a write that must not come.
    try await Task.sleep(for: .milliseconds(150))
    #expect(fixture.command.saved.count == entries)
    #expect(await fixture.archive.list().first { $0.draftCount == 2 } == before)
  }

  /// Only the new changes are learnt from, and nothing that was removed is told.
  @Test func learningGoesOnWhereItStopped() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    await fixture.turn("hi ann", "Hi Ann.", reading: "content")
    await fixture.turn("make it warmer", "Hi Ann, cheers.")
    await fixture.paste()
    await fixture.wait("the first request") { fixture.model.requests.count == 1 }
    await fixture.turn("hi ben", "Hi Ben.", reading: "content")
    try await Self.open(fixture)
    // The writer's own word, which a session of today would tell.
    fixture.controller.edit("Hi Ann, bye.")
    await fixture.paste()
    await fixture.wait("the second request") { fixture.model.requests.count == 2 }
    #expect(fixture.model.requests.last?.last?.text
      == "<CHANGE number=\"1\" type=\"typed\">Changed a word to “bye.”</CHANGE>")
  }

  @Test func oneThatIsGoneMeanwhileSaysSoAndTheListStays() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    try await Self.two(fixture)
    let controller = fixture.controller
    controller.toggleRecent()
    await fixture.command.wait("the list") { controller.recent.rows != nil }
    let row = try #require(controller.recent.rows?.first)
    try FileManager.default.removeItem(
      at: fixture.archive.files.historyDirectory.appendingPathComponent("entries")
    )
    await controller.openRecent(row.id)
    #expect(controller.session?.draft == "Hi Ben." && controller.recent.isOpen)
    #expect(controller.recent.hasFailed && controller.recent.rows?.isEmpty == true)
  }

  @Test func theListIsNotOpenedWhileSomethingIsUnderWay() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    fixture.world.holdsWriter = true
    fixture.world.answer("One.")
    await fixture.command.say("one")
    #expect(!fixture.controller.canShowRecent)
    fixture.controller.toggleRecent()
    #expect(!fixture.controller.recent.isOpen)
    fixture.world.holdsWriter = false
    await fixture.command.reach(.ready)
    fixture.controller.toggleRecent()
    #expect(fixture.controller.recent.isOpen)
    // The Command key goes on with the session on screen and closes the list.
    #expect(fixture.controller.beginTurn() == .next && !fixture.controller.recent.isOpen)
  }

  /// Without a word heard there is still the way back to earlier sessions.
  @Test func theListOpensAfterSilence() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    try await Self.two(fixture)
    fixture.controller.close()
    await fixture.command.say("")
    #expect(fixture.controller.session?.state == .failed(.noSpeech))
    try await Self.open(fixture)
    #expect(fixture.controller.session?.draft == "Hi Ben.")
  }
}

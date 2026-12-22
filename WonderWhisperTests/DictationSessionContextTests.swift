import Foundation
import Testing
@testable import WonderWhisper

/// The context a dictation sends belongs to the moment its recording started. Replayed through
/// the real `DictationController` with stand-ins.
@Suite(.serialized)
struct DictationSessionContextTests {
  private typealias Harness = DictationReplayHarness

  private static func wait(
    _ what: String, timeout: TimeInterval = 20, until condition: () -> Bool
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 2_000_000) }
    try #require(condition(), "timed out waiting for \(what)")
  }

  /// Copy, then press the hotkey at once: the look at the start of the recording is the first
  /// to see the copy.
  @Test func textCopiedJustBeforeTheHotkeyReachesThePromptCapped() async throws {
    let pasteboard = Harness.Pasteboard("from this morning")
    var script = Harness.Script()
    script.llmAnswer = "Hello world."
    script.pasteboard = pasteboard
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }
    // The monitor has seen what was there before; its next look is a second away.
    try await Self.wait("the first looks") { pasteboard.readCount >= 2 }

    pasteboard.copy(String(repeating: "c", count: 12_000) + "TAIL")
    await harness.dictate()

    let prompt = try #require(harness.chat.userMessages.first?.first)
    #expect(prompt.contains("<CLIPBOARD>\nccc"))
    #expect(prompt.contains("c\n[Clipboard text truncated to 12000 characters.]\n</CLIPBOARD>"))
    #expect(!prompt.contains("TAIL"))

    // The same copy is not attached to the next dictation.
    await harness.dictate()
    #expect(harness.chat.userMessages.last?.first?.contains("<CLIPBOARD>") == false)
  }

  /// Something is highlighted and the Selected Text setting is off: the model still gets the
  /// field, and never the selection as such.
  @Test func highlightedTextWithSelectedTextOffStillSendsTheField() async throws {
    var script = Harness.Script()
    script.llmAnswer = "Hello world."
    script.screen.selectedTextEnabled = false
    script.screen.selectedText = "the draft"
    script.screen.activeTextField = "Here is the draft for Tamsin"
    script.screen.activeTextFieldCursor = 8
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }

    await harness.controller.toggle(userPrompt: "")
    try await Self.wait("the field read") { harness.screen.textReads.field == 1 }
    await harness.controller.finish(userPrompt: "")

    #expect(harness.screen.textReads.selected == 0)
    let prompt = try #require(harness.chat.userMessages.first?.first)
    #expect(prompt.contains(
      "<ACTIVE_TEXT_FIELD>\nHere is <CURSOR/>the draft for Tamsin\n</ACTIVE_TEXT_FIELD>"
    ))
    #expect(!prompt.contains("<SELECTED_TEXT>"))
  }

  @Test func switchingAppsDuringTranscriptionKeepsTheAppDictatedInto() async throws {
    let asrGate = Harness.Gate()
    var script = Harness.Script()
    script.llmAnswer = "Hello world."
    script.screen.enabled = true
    script.screen.terms = ["Saturnix"]
    script.asrGate = asrGate
    script.keepsHistory = true
    let harness = try await Harness.make(script)
    defer {
      asrGate.open()
      harness.cleanUp()
    }

    let dictation = Task { await harness.dictate() }
    try await Self.wait("transcription to begin") { asrGate.arrivalCount == 1 }
    harness.screen.switchApp(name: "Other App", bundleId: "test.other")
    asrGate.open()
    _ = await dictation.value

    let prompt = try #require(harness.chat.userMessages.first?.first)
    #expect(prompt.contains("<ACTIVE_APPLICATION>Replay Notes</ACTIVE_APPLICATION>"))
    #expect(!prompt.contains("Other App"))
    let entry = try #require(await harness.newestHistoryEntry())
    #expect(entry.appName == "Replay Notes")
    #expect(entry.bundleID == "test.wonderwhisper.replay-notes")
    // Every read, the capture and the paste were about the one target frozen at key-down.
    let asked = harness.screen.askedTargets
    #expect(asked.count == 3)
    #expect(Set(asked.map(\.processIdentifier)) == [90_001])
    #expect(Set(asked.map(\.sessionEpoch)).count == 1)
    #expect(Set(asked.map { $0.window?.windowNumber }) == [90_002])
    #expect(harness.inserter.targets == [90_001])

    // The next dictation is for the app in front by then.
    await harness.dictate()
    #expect(harness.chat.userMessages.last?.first?.contains(
      "<ACTIVE_APPLICATION>Other App</ACTIVE_APPLICATION>"
    ) == true)
  }

  @Test func aCursorMarkerTheModelCopiedIsNeverPasted() async throws {
    var script = Harness.Script()
    script.llmAnswer = "Hello <CURSOR/>world."
    script.screen.activeTextField = "Hello "
    script.screen.activeTextFieldCursor = 6
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }

    let run = await harness.dictate()
    #expect(run.inserted == ["Hello world. "])
  }
}

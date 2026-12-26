import Foundation
import Testing
@testable import WonderWhisper

/// What Command Mode uses of the dictation path: the recording and its transcript, a failed
/// recording's place in History, and the insertion.
struct CommandDictationPathTests {
  private typealias Harness = DictationReplayHarness

  /// History once every save asked for so far is published. A save is queued before the
  /// recording's call returns, so this needs no waiting time to show that there was none.
  private func savedEntries(_ harness: Harness) async throws -> [HistoryEntry] {
    let saves = try #require(harness.historySaveQueue)
    let history = try #require(harness.history)
    return await withCheckedContinuation { done in
      saves.async {
        DispatchQueue.main.async { done.resume(returning: history.entries) }
      }
    }
  }

  @Test func commandTurnIsTranscribedWithoutCleanupPasteOrHistory() async throws {
    var script = Harness.Script()
    script.transcript = "ask for the total"
    script.llmAnswer = "Never asked for."
    script.keepsHistory = true
    script.pasteboard = Harness.Pasteboard("copied before")
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }
    await harness.startRecording()
    let result = try #require(
      try await harness.controller.finishTranscriptionOnly(savesFailedRecording: true)
    )
    #expect(result.transcript == "ask for the total")
    #expect(!result.isSilent)
    let recording = try #require(result.fileURL)
    #expect(FileManager.default.fileExists(atPath: recording.path))
    #expect(harness.inserter.inserted.isEmpty)
    #expect(try await savedEntries(harness).isEmpty)
    #expect(await harness.controller.currentState() == .idle)
  }

  @Test func failedCommandRecordingGoesToHistoryWhereItCanBeTranscribedAgain() async throws {
    var script = Harness.Script()
    script.keepsHistory = true
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }
    harness.transcriber.setReply(nil)
    await harness.startRecording()
    await #expect(throws: (any Error).self) {
      try await harness.controller.finishTranscriptionOnly(savesFailedRecording: true)
    }
    let entry = try #require(await harness.newestHistoryEntry())
    #expect(entry.captureOutcome == .transcriptionFailed)
    #expect(entry.audioFilename != nil)
    #expect(harness.inserter.inserted.isEmpty)
  }

  @Test func otherTranscriptionOnlyRecordingsStillSaveNothing() async throws {
    var script = Harness.Script()
    script.keepsHistory = true
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }
    harness.transcriber.setReply(nil)
    await harness.startRecording()
    await #expect(throws: (any Error).self) {
      try await harness.controller.finishTranscriptionOnly()
    }
    #expect(try await savedEntries(harness).isEmpty)
  }

  @Test func draftIsInsertedOnceIntoItsTargetExactlyAsWritten() async throws {
    let harness = try await Harness.make()
    defer { harness.cleanUp() }
    let method = await harness.controller.insertCommandDraft("One.\n\nTwo", target: 501)
    #expect(method == .axMenu)
    #expect(harness.inserter.inserted == ["One.\n\nTwo"])
    #expect(harness.inserter.targets == [501])
    #expect(await harness.controller.currentState() == .idle)
  }

  @Test func draftIsNotInsertedDuringARecording() async throws {
    let harness = try await Harness.make()
    defer { harness.cleanUp() }
    await harness.startRecording()
    #expect(await harness.controller.insertCommandDraft("One.", target: 501) == nil)
    #expect(await harness.controller.currentState() == .recording)
    #expect(harness.inserter.inserted.isEmpty)
    await harness.controller.cancel()
  }

  /// The session reads the selection and the field itself, for the paste guard.
  @Test func commandTurnReadsScreenAndClipboardOnlyAtTheStart() {
    let url = URL(fileURLWithPath: "/dev/null")
    let configuration = DictationConfiguration(
      transcriber: nil, transcriberSettings: TranscriptionSettings(endpoint: url, model: "test"),
      llm: OpenRouterLLMProvider(client: OpenRouterHTTPClient(apiKeyProvider: { nil })),
      llmSettings: LLMSettings(endpoint: url, model: "test"), llmEnabled: false,
      screenContextEnabled: true, screenContextCaptureMode: .text, clipboardContextEnabled: true,
      selectedTextEnabled: true, activeTextFieldEnabled: true, autoMuteEnabled: true
    )
    let first = configuration.forCommandTurn(.first)
    #expect(first.screenContextEnabled && first.clipboardContextEnabled)
    #expect(!first.selectedTextEnabled && !first.activeTextFieldEnabled)
    let next = configuration.forCommandTurn(.next)
    #expect(!next.screenContextEnabled && !next.clipboardContextEnabled)
    #expect(!next.selectedTextEnabled && !next.activeTextFieldEnabled)
    #expect(next.autoMuteEnabled)
  }
}

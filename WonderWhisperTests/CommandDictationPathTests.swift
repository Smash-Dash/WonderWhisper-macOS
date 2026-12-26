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
    let error = await #expect(throws: UntranscribedRecordingError.self) {
      try await harness.controller.finishTranscriptionOnly(savesFailedRecording: true)
    }
    let saved = try #require(error?.historyEntry)
    #expect(await harness.history?.hasRecording(ofSaved: saved) == true)
    let entry = try #require(await harness.newestHistoryEntry())
    #expect(entry.id == saved)
    #expect(entry.captureOutcome == .transcriptionFailed)
    #expect(entry.audioFilename != nil)
    #expect(harness.inserter.inserted.isEmpty)
  }

  /// The panel must not send anyone to History for a recording that is not there.
  @Test func recordingThatHistoryCannotKeepIsNotCalledSaved() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ww-command-history-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let recording = directory.appendingPathComponent("recording.wav")
    try Data([1]).write(to: recording)
    let defaults = try #require(UserDefaults(suiteName: "ww-command-\(UUID().uuidString)"))
    let history = await MainActor.run {
      HistoryStore(
        directory: directory.appendingPathComponent("History"), defaults: defaults,
        saveQueue: DispatchQueue(label: "ww-command-history")
      )
    }
    func isSaved(_ file: URL?) async -> Bool {
      let id = await history.append(
        fileURL: file, appName: nil, bundleID: nil, transcript: "", output: "",
        screenContext: nil, screenContextMethod: nil, screenImage: nil, selectedText: nil,
        activeTextField: nil, transcriptionModel: nil, llmModel: nil, transcriptionSeconds: nil,
        llmSeconds: nil, totalSeconds: nil
      )
      return await history.hasRecording(ofSaved: id)
    }
    #expect(await isSaved(nil) == false)
    #expect(await isSaved(directory.appendingPathComponent("missing.wav")) == false)
    #expect(await isSaved(recording))
    try FileManager.default.removeItem(at: directory.appendingPathComponent("History"))
    try Data([1]).write(to: recording)
    #expect(await isSaved(recording) == false)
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

  @Test func draftIsPreparedAheadButNeverDuringADictation() async throws {
    let harness = try await Harness.make()
    defer { harness.cleanUp() }
    await harness.controller.prepareCommandDraft(for: "test.app")
    _ = await harness.controller.insertCommandDraft("One.", target: 501)
    await harness.controller.discardCommandDraft()
    #expect(harness.inserter.calls == ["prepare", "insert", "discard", "discard"])
    await harness.startRecording()
    let calls = harness.inserter.calls
    await harness.controller.prepareCommandDraft(for: "test.app")
    await harness.controller.discardCommandDraft()
    // Its own preparation may have joined them, a discard can only be the draft's.
    #expect(harness.inserter.calls.filter { $0 == "discard" } == calls.filter { $0 == "discard" })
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
    let excluded = configuration.forCommandTurn(.first, mayReadContext: false)
    #expect(!excluded.screenContextEnabled && !excluded.clipboardContextEnabled)
  }
}

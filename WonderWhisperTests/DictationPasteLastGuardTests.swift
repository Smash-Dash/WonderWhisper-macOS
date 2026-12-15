import Foundation
import Testing
@testable import WonderWhisper

/// Paste Last (`DictationController.insert`) during a dictation must leave that dictation alone:
/// no paste, no state change and no event, so the recording still stops once and pastes once,
/// and Escape still cancels it. Idle, it pastes as before.
struct DictationPasteLastGuardTests {
  private typealias Harness = DictationReplayHarness

  /// The events of one plain dictation (no cleanup) from idle, as the UI sees them.
  private static let plainDictationEvents: [DictationController.Event] = [
    .state(.idle), .state(.recording), .state(.transcribing), .state(.inserting), .inserted,
    .state(.idle)
  ]

  @Test func pasteLastWhileRecordingIsIgnoredAndTheDictationFinishesOnce() async throws {
    var script = Harness.Script()
    script.transcript = "keep recording"
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let events = await Harness.EventLog.follow(harness.controller)

    await harness.startRecording()
    #expect(await harness.controller.insert("an older dictation") == false)
    #expect(await harness.controller.currentState() == .recording)
    #expect(harness.recorder.stopCount == 0)

    await harness.controller.finish(userPrompt: "")

    #expect(harness.inserter.inserted == ["keep recording "])
    #expect(harness.recorder.stopCount == 1)
    #expect(harness.recorder.recordedFiles.count == 1)
    #expect(await harness.controller.currentState() == .idle)
    await events.waitForCount(Self.plainDictationEvents.count)
    #expect(events.events == Self.plainDictationEvents)
  }

  @Test func pasteLastWhileRecordingStillLetsEscapeCancel() async throws {
    let harness = try await Harness.make(pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let events = await Harness.EventLog.follow(harness.controller)

    await harness.startRecording()
    #expect(await harness.controller.insert("an older dictation") == false)
    await harness.controller.cancel()

    #expect(await harness.controller.currentState() == .idle)
    #expect(harness.inserter.inserted.isEmpty)
    #expect(harness.recorder.stopCount == 1)
    #expect(harness.reports.stageTimings.last?.outcome == "cancelled")
    await events.waitForCount(3)
    #expect(events.events == [.state(.idle), .state(.recording), .state(.idle)])
  }

  /// During the release tail the state is still `.recording`; a Paste Last there used to move
  /// it to idle, so the stop returned early and left the recorder running.
  @Test func pasteLastDuringTheReleaseTailIsIgnored() async throws {
    var script = Harness.Script()
    script.transcript = "the last word"
    script.releaseTail = 0.4
    let clock = Harness.ScriptedClock()
    let harness = try await Harness.make(script, pace: .scripted(clock))
    defer { harness.cleanUp() }
    let controller = harness.controller
    let events = await Harness.EventLog.follow(controller)

    await harness.startRecording()
    let readsBeforeStop = clock.reads
    let stop = Task { await controller.finish(userPrompt: "") }
    // The stop reads the clock as it begins and first suspends inside the tail.
    let deadline = Date().addingTimeInterval(20)
    while clock.reads == readsBeforeStop, Date() < deadline {
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    try #require(clock.reads > readsBeforeStop, "the stop never began")

    #expect(await controller.insert("an older dictation") == false)
    #expect(await controller.currentState() == .recording)
    await stop.value

    #expect(harness.inserter.inserted == ["the last word "])
    #expect(harness.recorder.stopCount == 1)
    #expect(await controller.currentState() == .idle)
    await events.waitForCount(Self.plainDictationEvents.count)
    #expect(events.events == Self.plainDictationEvents)
  }

  @Test func pasteLastDuringTranscriptionIsIgnored() async throws {
    var script = Harness.Script()
    script.transcript = "still transcribing"
    let gate = Harness.Gate()
    script.asrGate = gate
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let controller = harness.controller
    let events = await Harness.EventLog.follow(controller)

    await harness.startRecording()
    let stop = Task { await controller.finish(userPrompt: "") }
    try #require(await harness.waitForState(.transcribing))

    #expect(await controller.insert("an older dictation") == false)
    #expect(await controller.currentState() == .transcribing)
    // Escape no longer applies once the capture has stopped.
    await controller.cancel()
    #expect(await controller.currentState() == .transcribing)
    gate.open()
    await stop.value

    #expect(harness.inserter.inserted == ["still transcribing "])
    #expect(harness.recorder.stopCount == 1)
    await events.waitForCount(Self.plainDictationEvents.count)
    #expect(events.events == Self.plainDictationEvents)
  }

  @Test func pasteLastDuringCleanupIsIgnored() async throws {
    var script = Harness.Script()
    script.transcript = "raw words"
    script.llmAnswer = "Clean words."
    let gate = Harness.BlockingGate()
    script.llmGate = gate
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let controller = harness.controller
    let events = await Harness.EventLog.follow(controller)

    await harness.startRecording()
    let stop = Task { await controller.finish(userPrompt: "") }
    try #require(await harness.waitForState(.processing))

    #expect(await controller.insert("an older dictation") == false)
    #expect(await controller.currentState() == .processing)
    gate.open()
    await stop.value

    #expect(harness.inserter.inserted == ["Clean words. "])
    #expect(harness.recorder.stopCount == 1)
    let expected: [DictationController.Event] = [
      .state(.idle), .state(.recording), .state(.transcribing), .state(.processing),
      .state(.inserting), .inserted, .state(.idle)
    ]
    await events.waitForCount(expected.count)
    #expect(events.events == expected)
  }

  /// Idle, Paste Last pastes into whatever is frontmost (no target), as it always has.
  @Test func pasteLastWhenIdlePastesWithoutATarget() async throws {
    let harness = try await Harness.make(pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let events = await Harness.EventLog.follow(harness.controller)

    #expect(await harness.controller.insert("  an older dictation  ") == true)

    #expect(harness.inserter.inserted == ["  an older dictation  "])
    #expect(harness.inserter.targets == [nil])
    #expect(await harness.controller.currentState() == .idle)
    #expect(harness.recorder.stopCount == 0)
    await events.waitForCount(3)
    #expect(events.events == [.state(.idle), .state(.inserting), .state(.idle)])

    // And the next dictation runs normally after it.
    await harness.dictate()
    #expect(harness.inserter.inserted.count == 2)
    #expect(harness.recorder.stopCount == 1)
  }

  /// "Target unavailable. Use Paste Last." arrives before History has saved the dictation.
  /// Paste Last right then pastes that dictation, not the entry before it, and a slow save
  /// never holds the session open.
  @Test(.timeLimit(.minutes(1)))
  func pasteLastAtTheNoticePastesTheNewDictationWhileHistoryIsStillSaving() async throws {
    var script = Harness.Script()
    script.transcript = "the new dictation"
    script.pasteMethod = .targetUnavailable
    script.keepsHistory = true
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let saves = try #require(harness.historySaveQueue)
    let history = try #require(harness.history)
    let controller = harness.controller
    let events = await Harness.EventLog.follow(controller)

    // The disk is "slow": nothing is saved until the queue resumes.
    saves.suspend()
    var resumed = false
    defer { if !resumed { saves.resume() } }
    await harness.dictate()
    await events.waitForCount(6)
    #expect(events.events.suffix(2) == [
      .pasteNotIssued(notice: "Target unavailable. Use Paste Last."), .state(.idle)
    ])
    #expect(await MainActor.run { history.entries.isEmpty })

    // History still holds the previous entry; it is not even read while text is pending.
    let historyRead = Harness.Flag()
    let pastedPending = await controller.pasteLast(savedText: {
      historyRead.set()
      return "the previous entry"
    })
    #expect(pastedPending)
    #expect(!historyRead.isSet)
    #expect(harness.inserter.inserted.last == "the new dictation ")
    #expect(harness.inserter.targets.last == .some(nil))

    saves.resume()
    resumed = true
    let saved = await harness.newestHistoryEntry { $0.output == "the new dictation " }
    #expect(saved != nil)
  }

  /// A reprocess waits on History (its audio and image lookups, its final replacement) with
  /// ownership reserved. A competing start, reprocess or paste cannot change its state.
  @Test(.timeLimit(.minutes(1)), arguments: [false, true])
  func pasteLastIsIgnoredWhileAReprocessWaitsOnHistory(cancel: Bool) async throws {
    var script = Harness.Script()
    script.transcript = "saved words"
    script.keepsHistory = true
    let gate = Harness.Gate()
    script.reprocessHistoryGate = gate
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    defer { gate.open() }
    let controller = harness.controller
    await harness.dictate()
    let entry = try #require(await harness.newestHistoryEntry())
    let pastesBefore = harness.inserter.inserted.count
    let events = await Harness.EventLog.follow(controller)
    await events.waitForCount(1)

    let reprocess = Task { await controller.reprocess(entry: entry, userPrompt: "") }
    let deadline = Date().addingTimeInterval(20)
    while gate.arrivalCount == 0, Date() < deadline {
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    try #require(gate.arrivalCount == 1, "the reprocess never reached History")
    #expect(await controller.hasActiveOperation())
    await events.waitForCount(2)
    #expect(await controller.currentState() == .processing)
    func configuration(_ model: String) -> DictationConfiguration {
      DictationConfiguration(
        transcriber: harness.transcriber,
        transcriberSettings: TranscriptionSettings(endpoint: harness.chat.url, model: model),
        llm: OpenRouterLLMProvider(client: OpenRouterHTTPClient(apiKeyProvider: { nil })),
        llmSettings: LLMSettings(endpoint: harness.chat.url, model: "test"),
        llmEnabled: false, screenContextEnabled: false, screenContextCaptureMode: .text,
        clipboardContextEnabled: false, selectedTextEnabled: false, activeTextFieldEnabled: false,
        autoMuteEnabled: false
      )
    }
    await controller.apply(configuration("deferred"))
    await controller.toggle(userPrompt: "", configuration: configuration("competing"))
    await controller.reprocess(entry: entry, userPrompt: "")
    #expect(gate.arrivalCount == 1)

    #expect(await controller.pasteLast(savedText: { "an older dictation" }) == false)
    #expect(await controller.insert("an older dictation") == false)
    #expect(harness.inserter.inserted.count == pastesBefore)
    #expect(events.events == [.state(.idle), .state(.processing)])

    if cancel { reprocess.cancel() }
    gate.open()
    await reprocess.value
    #expect(gate.arrivalCount == (cancel ? 1 : 3))
    var expected: [DictationController.Event] = [.state(.idle), .state(.processing)]
    if !cancel { expected.append(.state(.transcribing)) }
    expected.append(.state(.idle))
    await events.waitForCount(expected.count)
    #expect(events.events == expected)
    #expect(await controller.hasActiveOperation() == false)
    #expect(!events.events.contains(.state(.inserting)))
    #expect(harness.inserter.inserted.count == pastesBefore)
    // Once it has finished, Paste Last works again.
    #expect(await controller.pasteLast(savedText: { "an older dictation" }) == true)
    let run = await harness.dictate(waitForStartRead: false)
    #expect(run.timings?.engine == "deferred")
  }

  /// History could not save the dictation, so it never appears there: Paste Last keeps
  /// pasting it rather than falling back to the entry before it.
  @Test(.timeLimit(.minutes(1)))
  func pasteLastKeepsTheNewDictationWhenHistoryFailsToSaveIt() async throws {
    var script = Harness.Script()
    script.transcript = "the previous entry"
    script.pasteMethod = .targetUnavailable
    script.keepsHistory = true
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let controller = harness.controller
    await harness.dictate()
    let previous = try #require(await harness.newestHistoryEntry())
    #expect(previous.output == "the previous entry ")

    // Entries can no longer be written: the next save fails.
    let entries = harness.directory.appendingPathComponent("History/entries", isDirectory: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: entries.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entries.path)
    }
    harness.transcriber.setReply("the new dictation")
    let saves = try #require(harness.historySaveQueue)
    await harness.dictate()
    // The failed save has run, and anything it scheduled on the main thread has too.
    saves.sync {}
    await MainActor.run {}
    try await Task.sleep(nanoseconds: 50_000_000)

    #expect(await controller.hasUnpublishedOutput())
    #expect(await MainActor.run { harness.history?.entries.first?.output } == "the previous entry ")
    #expect(await controller.pasteLast(savedText: { "the previous entry " }) == true)
    #expect(harness.inserter.inserted.last == "the new dictation ")
  }

  /// History publishes the new dictation (clearing the pending text) between the key press and
  /// Paste Last running: History is read only then, so the new entry is pasted, not the old one.
  @Test(.timeLimit(.minutes(1)))
  func pasteLastReadsHistoryOnlyAfterAPublicationHasCleared() async throws {
    var script = Harness.Script()
    script.transcript = "entry a"
    script.keepsHistory = true
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let controller = harness.controller
    let history = try #require(harness.history)
    await harness.dictate()
    _ = try #require(await harness.newestHistoryEntry { $0.output == "entry a " })

    let saves = try #require(harness.historySaveQueue)
    saves.suspend()
    var resumed = false
    defer { if !resumed { saves.resume() } }
    harness.transcriber.setReply("entry b")
    await harness.dictate()
    #expect(await controller.hasUnpublishedOutput())
    // What the view model would have snapshot at the key press: still entry A.
    let snapshotAtPress = await MainActor.run { history.entries.first?.output }
    #expect(snapshotAtPress == "entry a ")

    // The publication and its clear land before Paste Last runs.
    saves.resume()
    resumed = true
    _ = try #require(await harness.newestHistoryEntry { $0.output == "entry b " })
    let deadline = Date().addingTimeInterval(20)
    while await controller.hasUnpublishedOutput(), Date() < deadline {
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    #expect(await controller.hasUnpublishedOutput() == false)

    let historyRead = Harness.Flag()
    let pasted = await controller.pasteLast(savedText: {
      historyRead.set()
      return await MainActor.run { history.entries.first?.output }
    })
    #expect(pasted)
    #expect(historyRead.isSet)
    #expect(harness.inserter.inserted.last == "entry b ")
  }

  @Test func lastUsableOutputIsReplayedVerbatim() async throws {
    let harness = try await Harness.make(pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let rules = "B -> C\nA -> B"
    let raw = HistoryEntry(id: UUID(), date: Date(), transcript: "A", output: "")
    #expect(HistoryEntry.lastPaste(in: [raw], rules: rules)?.text == "B ")
    let blank = HistoryEntry(id: UUID(), date: Date(), transcript: "", output: " \n")
    #expect(HistoryEntry.lastPaste(in: [blank], rules: rules) == nil)
    var saved = raw
    saved.output = "\nB\n\n"
    var failed = HistoryEntry(id: UUID(), date: Date(), transcript: "", output: "")
    failed.captureOutcome = .transcriptionFailed
    var silent = HistoryEntry(id: UUID(), date: Date(), transcript: "", output: "")
    silent.captureOutcome = .silent
    let last = try #require(HistoryEntry.lastPaste(in: [failed, silent, saved], rules: rules))
    #expect(last.skipped)
    #expect(await harness.controller.pasteLast { last.text })
    #expect(harness.inserter.inserted == ["\nB\n\n"])
    saved.output = "\n\n"
    #expect(HistoryEntry.lastPaste(in: [saved], rules: rules)?.text == "\n\n")
    saved.output = ""
    saved.transcript = "Delete this. Scratch that."
    #expect(HistoryEntry.lastPaste(in: [saved], rules: rules) == nil)
    saved.transcript = "Clear selection"
    saved.captureOutcome = .cleared
    #expect(HistoryEntry.lastPaste(in: [saved], rules: rules) == nil)
  }
}

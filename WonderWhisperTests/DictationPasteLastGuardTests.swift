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

    #expect(harness.inserter.inserted == ["an older dictation "])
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

  /// Holds the main thread, where History publishes its entries and answers its lookups,
  /// until `open` is called.
  private static func holdMainThread() -> Harness.BlockingGate {
    let gate = Harness.BlockingGate()
    DispatchQueue.main.async { gate.wait() }
    return gate
  }

  /// "Target unavailable. Use Paste Last." arrives before History has saved the dictation.
  /// Paste Last right then pastes that dictation, not the entry before it.
  @Test(.timeLimit(.minutes(1)))
  func pasteLastAtTheNoticePastesTheNewDictationWhileHistoryIsStillSaving() async throws {
    var script = Harness.Script()
    script.transcript = "the new dictation"
    script.pasteMethod = .targetUnavailable
    script.keepsHistory = true
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let history = try #require(harness.history)
    let controller = harness.controller
    let events = await Harness.EventLog.follow(controller)

    let mainHeld = Self.holdMainThread()
    defer { mainHeld.open() }
    let dictation = Task { await harness.dictate() }
    await events.waitForCount(6)
    #expect(events.events.suffix(2) == [
      .pasteNotIssued(notice: "Target unavailable. Use Paste Last."), .state(.idle)
    ])

    // What the view model reads from History at this moment: still the previous entry.
    #expect(await controller.pasteLast(savedText: "the previous entry") == true)
    #expect(harness.inserter.inserted.last == "the new dictation ")
    #expect(harness.inserter.targets.last == .some(nil))

    mainHeld.open()
    await dictation.value
    #expect(await MainActor.run { history.entries.first?.output } == "the new dictation ")
    // Once History has it, Paste Last goes back to reading History.
    #expect(await controller.pasteLast(savedText: "read from history") == true)
    #expect(harness.inserter.inserted.last == "read from history ")
  }

  /// A reprocess waits on History (its audio and image lookups, its final replacement) with
  /// the state still idle. Paste Last in any of those gaps is ignored, without an event.
  @Test(.timeLimit(.minutes(1)))
  func pasteLastIsIgnoredWhileAReprocessWaitsOnHistory() async throws {
    var script = Harness.Script()
    script.transcript = "saved words"
    script.keepsHistory = true
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let history = try #require(harness.history)
    let controller = harness.controller
    await harness.dictate()
    let entry = try #require(await MainActor.run { history.entries.first })
    let pastesBefore = harness.inserter.inserted.count
    let events = await Harness.EventLog.follow(controller)
    await events.waitForCount(1)

    let mainHeld = Self.holdMainThread()
    defer { mainHeld.open() }
    let reprocess = Task { await controller.reprocess(entry: entry, userPrompt: "") }
    let deadline = Date().addingTimeInterval(20)
    while !(await controller.hasActiveOperation()), Date() < deadline {
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    try #require(await controller.hasActiveOperation(), "the reprocess never began")
    #expect(await controller.currentState() == .idle)

    #expect(await controller.pasteLast(savedText: "an older dictation") == false)
    #expect(await controller.insert("an older dictation") == false)
    #expect(harness.inserter.inserted.count == pastesBefore)
    #expect(events.events == [.state(.idle)])

    mainHeld.open()
    await reprocess.value
    #expect(await controller.hasActiveOperation() == false)
    #expect(!events.events.contains(.state(.inserting)))
    #expect(harness.inserter.inserted.count == pastesBefore)
    // Once it has finished, Paste Last works again.
    #expect(await controller.pasteLast(savedText: "an older dictation") == true)
  }
}

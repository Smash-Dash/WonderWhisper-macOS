import Foundation
import os
import Testing
@testable import WonderWhisper

/// When the clean-up model is in memory, and how a request ends.
struct LocalCleanupRuntimeTests {
  private typealias Fixture = LocalCleanupFixture

  private static let prompt = LocalCleanupPromptText(
    conversation: "conversation", dictation: "hello world", maxTokens: 50)

  private static func untilStopped(_: LocalCleanupPromptText, _ shouldStop: () -> Bool) -> String {
    while !shouldStop() { Thread.sleep(forTimeInterval: 0.001) }
    return ""
  }

  private func eventually(_ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(300)
    while Date() < deadline {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
  }

  @Test func nothingIsLoadedUntilADictationNeedsIt() async throws {
    let loader = FakeCleanupLoader(FakeCleanupEngine())
    let runtime = Fixture.runtime(loader)
    #expect(await runtime.snapshot() == LocalCleanupRuntimeSnapshot())
    #expect(loader.loads == 0)
    _ = try await runtime.answer(Self.prompt, timeout: 600)
    #expect(await runtime.snapshot().loaded)
  }

  @Test func recordingStartAndAnswersShareOneLoadAndNeverOverlap() async throws {
    let loader = FakeCleanupLoader(FakeCleanupEngine { _, _ in
      Thread.sleep(forTimeInterval: 0.02)
      return "Text."
    })
    let runtime = Fixture.runtime(loader)
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { try await runtime.warmUp(reading: "start") }
      for _ in 0..<3 { group.addTask { _ = try await runtime.answer(Self.prompt, timeout: 600) } }
      try await group.waitForAll()
    }
    #expect(loader.loads == 1)
    #expect(!loader.engine.overlapped)
    #expect(loader.engine.starts == ["start"])
    #expect(loader.engine.answered.count == 3)
  }

  @Test func anAnswerThatDoesNotStartInTimeIsGivenUp() async {
    let runtime = Fixture.runtime(FakeCleanupEngine(Self.untilStopped))
    await #expect(throws: LocalCleanupError.timedOut) {
      try await runtime.answer(Self.prompt, timeout: 0.05)
    }
  }

  /// A 3 GB load can take longer than the timeout. The dictation does not wait for it, and the
  /// next one finds the model loaded.
  @Test(arguments: [true, false])
  func aSlowLoadIsNotWaitedForPastTheTimeoutOrACancel(isCancelled: Bool) async throws {
    let gate = DictationReplayHarness.BlockingGate()
    defer { gate.open() }
    let loader = FakeCleanupLoader(FakeCleanupEngine(), gate: gate)
    let runtime = Fixture.runtime(loader)
    let late = Task { try await runtime.answer(Self.prompt, timeout: isCancelled ? 600 : 0.05).text }
    #expect(await eventually { loader.loads == 1 })
    if isCancelled {
      late.cancel()
      await #expect(throws: CancellationError.self) { try await late.value }
    } else {
      await #expect(throws: LocalCleanupError.timedOut) { try await late.value }
    }
    #expect(await runtime.snapshot().loading)
    gate.open()
    #expect(try await runtime.answer(Self.prompt, timeout: 600).text == "Hello, world.")
    #expect(loader.loads == 1)
    // The dictation that was given up never reached the model.
    #expect(loader.engine.answered.count == 1)
  }

  /// The speech model shares the queue.
  @Test func otherWorkOnTheQueueIsNotWaitedForEither() async throws {
    let gate = DictationReplayHarness.BlockingGate()
    defer { gate.open() }
    let engine = FakeCleanupEngine()
    let queue = QwenInferenceQueue(label: "local-cleanup-busy-tests")
    let runtime = Fixture.runtime(FakeCleanupLoader(engine), queue: queue)
    try await runtime.warmUp(reading: "")
    let speech = Task { await queue.run { gate.wait() } }
    await #expect(throws: LocalCleanupError.timedOut) {
      try await runtime.answer(Self.prompt, timeout: 0.05)
    }
    gate.open()
    await speech.value
    _ = try await runtime.answer(Self.prompt, timeout: 600)
    #expect(engine.answered.count == 1)
  }

  @Test func aCancelledDictationStopsTheModel() async throws {
    let engine = FakeCleanupEngine(Self.untilStopped)
    let runtime = Fixture.runtime(engine)
    let task = Task { try await runtime.answer(Self.prompt, timeout: 600) }
    #expect(await eventually { engine.answered.count == 1 })
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
  }

  @Test func anIdleModelLeavesMemoryUnlessTheAppIsBusy() async throws {
    let loader = FakeCleanupLoader(FakeCleanupEngine())
    let runtime = Fixture.runtime(loader, idleSeconds: 0.02)
    let isBusy = OSAllocatedUnfairLock(initialState: true)
    let checks = OSAllocatedUnfairLock(initialState: 0)
    await runtime.setBusyCheck {
      checks.withLock { $0 += 1 }
      return isBusy.withLock { $0 }
    }
    try await runtime.warmUp(reading: "")
    #expect(await eventually { checks.withLock { $0 } >= 2 })
    #expect(await runtime.snapshot().loaded)
    isBusy.withLock { $0 = false }
    #expect(await eventually { await !runtime.snapshot().loaded })
    #expect(loader.engine.unloads == 1)
  }

  @Test func anotherModelChosenOrMemoryPressureFreesIt() async throws {
    let loader = FakeCleanupLoader(FakeCleanupEngine())
    let runtime = Fixture.runtime(loader)
    try await runtime.warmUp(reading: "")
    await runtime.unload()
    #expect(await !runtime.snapshot().loaded)
    try await runtime.warmUp(reading: "")
    await runtime.handleMemoryPressure()
    #expect(await !runtime.snapshot().loaded)
    #expect(loader.loads == 2 && loader.engine.unloads == 2)
  }

  @Test func anAnswerUnderWayIsFinishedBeforeTheModelGoes() async throws {
    let gate = DictationReplayHarness.BlockingGate()
    let engine = FakeCleanupEngine { _, _ in
      gate.wait()
      return "Text."
    }
    let runtime = Fixture.runtime(engine)
    let answer = Task { try await runtime.answer(Self.prompt, timeout: 600).text }
    #expect(await eventually { engine.answered.count == 1 })
    await runtime.unload()
    await runtime.handleMemoryPressure()
    #expect(engine.unloads == 0)
    gate.open()
    #expect(try await answer.value == "Text.")
    #expect(await eventually { engine.unloads == 1 })
    #expect(await !runtime.snapshot().loaded)
  }

  @Test func withoutADownloadOrOnASmallMacNothingLoads() async {
    let loader = FakeCleanupLoader(FakeCleanupEngine())
    await #expect(throws: LocalCleanupError.notDownloaded) {
      try await Fixture.runtime(loader, isDownloaded: false).answer(Self.prompt, timeout: 600)
    }
    for support in [LocalCleanupSupport.needsMemory, .needsAppleSilicon] {
      await #expect(throws: LocalCleanupError.unsupported) {
        try await Fixture.runtime(loader, support: support).answer(Self.prompt, timeout: 600)
      }
    }
    #expect(loader.loads == 0)
  }

  @Test func onlyMacsWithEnoughMemoryAreOfferedTheModel() {
    let gigabyte: UInt64 = 1 << 30
    #expect(LocalCleanupSupport.resolve(memory: 8 * gigabyte, isAppleSilicon: true) == .needsMemory)
    #expect(LocalCleanupSupport.resolve(memory: 16 * gigabyte, isAppleSilicon: true) == .supported)
    #expect(LocalCleanupSupport.resolve(memory: 64 * gigabyte, isAppleSilicon: false) == .needsAppleSilicon)
    #expect(LocalCleanupSupport.needsMemory.reason == "Needs a Mac with at least 16 GB of memory.")
  }
}

import Foundation
import os

/// What the clean-up model is doing, read by Settings.
struct LocalCleanupRuntimeSnapshot: Equatable, Sendable {
  var loaded = false
  var loading = false
  /// Why the last load failed, cleared by the next one that works.
  var failure: String?
}

/// Owns the loaded clean-up model: loads it when a recording starts, answers one dictation at a
/// time and unloads it when idle. Nothing is in memory until the model is chosen and used.
///
/// All MLX work runs on `QwenInferenceQueue.mlx`, shared with the Qwen speech model, so a load of
/// one never overlaps a decode of the other.
actor LocalCleanupRuntime {
  static let shared = LocalCleanupRuntime()

  private let model: LocalCleanupModel
  private let loader: LocalCleanupEngineLoader?
  private let queue: QwenInferenceQueue
  private let support: LocalCleanupSupport
  private let directory: @Sendable () -> URL?
  private let idleSeconds: @Sendable () -> TimeInterval?
  private let log = Logger(subsystem: AppConfig.bundleIdentifier, category: "LocalCleanup")

  private var engine: LocalCleanupEngine?
  private var loading: Task<LocalCleanupEngine, Error>?
  private var failure: String?
  /// Bumped by every unload, so a load that was under way is not kept once it ends.
  private var generation = 0
  private var inFlight = 0
  private var unloadsWhenDone = false
  private var idleTask: Task<Void, Never>?
  private var busyCheck: (@Sendable () async -> Bool)?

  init(
    model: LocalCleanupModel = .gemma,
    loader: LocalCleanupEngineLoader? = LocalCleanupRuntime.defaultLoader(),
    queue: QwenInferenceQueue = .mlx,
    support: LocalCleanupSupport = .resolve(),
    directory: @escaping @Sendable () -> URL? = { LocalCleanupStore.shared.installedDirectory },
    idleSeconds: @escaping @Sendable () -> TimeInterval? = {
      ParakeetKeepInMemory.current().idleSeconds
    }
  ) {
    self.model = model
    self.loader = loader
    self.queue = queue
    self.support = support
    self.directory = directory
    self.idleSeconds = idleSeconds
  }

  static func defaultLoader() -> LocalCleanupEngineLoader? {
    #if canImport(MLXLLM)
    return LocalCleanupMLXLoader()
    #else
    return nil
    #endif
  }

  func snapshot() -> LocalCleanupRuntimeSnapshot {
    LocalCleanupRuntimeSnapshot(loaded: engine != nil, loading: loading != nil, failure: failure)
  }

  func setBusyCheck(_ check: @escaping @Sendable () async -> Bool) { busyCheck = check }

  /// Recording started: loads the model and reads the part of the prompt every dictation shares.
  func warmUp(reading start: String) async throws {
    begin()
    defer { end() }
    let isFresh = engine == nil
    let engine = try await ready()
    try await queue.run {
      try engine.read(start)
      // The first answer after a load is about 0.6 s slower than the rest: have it now, unread.
      if isFresh {
        let words = "one two three four five six seven eight"
        _ = try? engine.generate(
          LocalCleanupPromptText(
            conversation: start + words + "\n</DICTATION><turn|>\n<|turn>model\n",
            dictation: words, maxTokens: 6),
          shouldStop: { _ in false })
      }
    }
  }

  /// The model's answer, or an error: the caller then keeps the raw transcript. `timeout` limits
  /// the wait for the first word: a slow load and other work on the queue count, and neither is
  /// waited for past it, nor after a cancel. The load goes on, for the next dictation. An answer
  /// that has begun may take its time, as one from the cloud may: `maxTokens` limits its length.
  func answer(_ prompt: LocalCleanupPromptText, timeout: TimeInterval) async throws -> LocalCleanupOutput {
    let wait = AnswerWait()
    begin()
    let work = Task {
      defer { end() }
      do { wait.finish(.success(try await write(prompt, for: wait))) } catch { wait.finish(.failure(error)) }
    }
    let deadline = Task.detached {
      try await Task.sleep(for: .seconds(timeout), tolerance: .zero)
      wait.expire()
    }
    defer { deadline.cancel() }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { wait.start($0) }
    } onCancel: {
      work.cancel()
      wait.finish(.failure(CancellationError()))
    }
  }

  private func write(
    _ prompt: LocalCleanupPromptText, for wait: AnswerWait
  ) async throws -> LocalCleanupOutput {
    let engine = try await ready()
    let output = try await queue.run {
      guard !wait.isOver(written: 0) else { throw CancellationError() }
      return try engine.generate(prompt, shouldStop: { wait.isOver(written: $0) })
    }
    let timings = output.timings
    log.log("""
      [LocalCleanup] prompt=\(timings.promptTokens) reused=\(timings.reusedTokens) \
      output=\(timings.outputTokens) steps=\(timings.steps) \
      guessed=\(timings.guessed) right=\(timings.accepted) \
      firstMs=\(Int(timings.firstTokenMilliseconds)) totalMs=\(Int(timings.totalMilliseconds))
      """)
    return output
  }

  // MARK: - Loading

  private func ready() async throws -> LocalCleanupEngine {
    unloadsWhenDone = false
    if let engine { return engine }
    if let loading { return try await loading.value }
    guard support == .supported else { throw LocalCleanupError.unsupported }
    guard let loader, let directory = directory() else { throw LocalCleanupError.notDownloaded }
    let started = ContinuousClock.now
    let current = generation
    let task = Task { [queue, model] in
      try await queue.run {
        _ = try QwenWeightIntegrity.verify(directory: directory)
        return try loader.load(directory: directory, model: model)
      }
    }
    loading = task
    do {
      let loaded = try await task.value
      guard current == generation else {
        await release(loaded)
        throw CancellationError()
      }
      loading = nil
      failure = nil
      engine = loaded
      let milliseconds = (ContinuousClock.now - started) / .milliseconds(1)
      log.log("[LocalCleanup] loaded in \(milliseconds, format: .fixed(precision: 0)) ms")
      return loaded
    } catch {
      if current == generation {
        loading = nil
        failure = (error as NSError).localizedDescription
        log.error("[LocalCleanup] load failed: \(SpeechEngineLog.describe(error), privacy: .public)")
      }
      throw error
    }
  }

  private func release(_ engine: LocalCleanupEngine) async {
    await queue.run { [loader] in
      engine.unload()
      loader?.clearCache()
    }
  }

  // MARK: - Unloading

  /// The model is no longer chosen, or its files are about to go. One that is answering finishes
  /// first.
  func unload() async {
    failure = nil
    guard inFlight == 0 else {
      unloadsWhenDone = true
      return
    }
    await unloadNow()
  }

  /// macOS is short of memory: an idle model goes at once.
  func handleMemoryPressure() async {
    guard inFlight == 0 else { return }
    await unloadNow()
  }

  private func unloadNow() async {
    idleTask?.cancel()
    unloadsWhenDone = false
    generation += 1
    loading = nil
    guard let engine else { return }
    self.engine = nil
    log.log("[LocalCleanup] unloaded")
    await release(engine)
  }

  private func begin() {
    inFlight += 1
    idleTask?.cancel()
  }

  private func end() {
    inFlight -= 1
    guard inFlight == 0 else { return }
    if unloadsWhenDone {
      Task { await unload() }
    } else {
      scheduleIdleUnload()
    }
  }

  /// Also called when "Keep model in memory" changes.
  func scheduleIdleUnload() {
    idleTask?.cancel()
    guard inFlight == 0, engine != nil, let delay = idleSeconds() else { return }
    idleTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }
      await self?.unloadIfIdle()
    }
  }

  private func unloadIfIdle() async {
    if let busyCheck, await busyCheck() {
      scheduleIdleUnload()
      return
    }
    guard inFlight == 0, !Task.isCancelled else { return }
    await unloadNow()
  }

  /// One caller waiting for an answer: it hears the first of the answer, an error, the deadline and
  /// a cancel, and nothing after that. The model stops once nobody waits.
  private final class AnswerWait: Sendable {
    private struct State {
      var continuation: CheckedContinuation<LocalCleanupOutput, Error>?
      var result: Result<LocalCleanupOutput, Error>?
      var hasBegun = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func start(_ continuation: CheckedContinuation<LocalCleanupOutput, Error>) {
      let result = state.withLock { state in
        if state.result == nil { state.continuation = continuation }
        return state.result
      }
      if let result { continuation.resume(with: result) }
    }

    func finish(_ result: Result<LocalCleanupOutput, Error>) { finish(result, unlessBegun: false) }

    /// The deadline: only the wait for the first word has one.
    func expire() { finish(.failure(LocalCleanupError.timedOut), unlessBegun: true) }

    private func finish(_ result: Result<LocalCleanupOutput, Error>, unlessBegun: Bool) {
      let waiting = state.withLock { state -> CheckedContinuation<LocalCleanupOutput, Error>? in
        guard state.result == nil, !(unlessBegun && state.hasBegun) else { return nil }
        state.result = result
        defer { state.continuation = nil }
        return state.continuation
      }
      waiting?.resume(with: result)
    }

    /// Asked by the model before each step, with the words it has written.
    func isOver(written: Int) -> Bool {
      state.withLock {
        guard $0.result == nil else { return true }
        if written > 0 { $0.hasBegun = true }
        return false
      }
    }
  }
}

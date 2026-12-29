import Foundation
import os
@testable import WonderWhisper

/// A stand-in for the clean-up model: no weights, no GPU. Every answer is scripted.
final class FakeCleanupEngine: LocalCleanupEngine, @unchecked Sendable {
  typealias Reply = @Sendable (_ prompt: LocalCleanupPromptText, _ shouldStop: () -> Bool) throws -> String

  private struct State {
    var isRunning = false
    var overlapped = false
    var starts: [String] = []
    var answered: [LocalCleanupPromptText] = []
    var unloads = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let reply: Reply

  init(_ reply: @escaping Reply = { _, _ in "Hello, world." }) { self.reply = reply }

  var overlapped: Bool { state.withLock { $0.overlapped } }
  /// The starts of prompts read ahead, in order.
  var starts: [String] { state.withLock { $0.starts } }
  /// The requests answered, without the throwaway one after a load.
  var answered: [LocalCleanupPromptText] { state.withLock { $0.answered } }
  var unloads: Int { state.withLock { $0.unloads } }

  func read(_ start: String) throws { state.withLock { $0.starts.append(start) } }

  func generate(
    _ prompt: LocalCleanupPromptText, shouldStop: (Int) -> Bool
  ) throws -> LocalCleanupOutput {
    let isWarmUp = prompt.dictation == "one two three four five six seven eight"
    state.withLock {
      if $0.isRunning { $0.overlapped = true }
      $0.isRunning = true
      if !isWarmUp { $0.answered.append(prompt) }
    }
    defer { state.withLock { $0.isRunning = false } }
    let text = isWarmUp ? "One." : try reply(prompt) { shouldStop(0) }
    if shouldStop(0) { throw CancellationError() }
    return LocalCleanupOutput(text: text, timings: LocalCleanupTimings())
  }

  func unload() { state.withLock { $0.unloads += 1 } }
}

final class FakeCleanupLoader: LocalCleanupEngineLoader, @unchecked Sendable {
  let engine: FakeCleanupEngine
  private let gate: DictationReplayHarness.BlockingGate?
  private let count = OSAllocatedUnfairLock(initialState: 0)

  /// With a gate, a load does not end until it opens.
  init(_ engine: FakeCleanupEngine, gate: DictationReplayHarness.BlockingGate? = nil) {
    self.engine = engine
    self.gate = gate
  }

  var loads: Int { count.withLock { $0 } }

  func load(directory: URL, model: LocalCleanupModel) throws -> LocalCleanupEngine {
    count.withLock { $0 += 1 }
    gate?.wait()
    return engine
  }

  func clearCache() {}
}

enum LocalCleanupFixture {
  /// A folder with one tiny valid weights file, which is all a load looks at here.
  static let weights: URL = {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("LocalCleanupFixture-\(UUID().uuidString)", isDirectory: true)
    let header = Data(#"{"a":{"dtype":"U8","shape":[4],"data_offsets":[0,4]}}"#.utf8)
    var length = UInt64(header.count).littleEndian
    let file = Data(bytes: &length, count: 8) + header + Data([1, 2, 3, 4])
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? file.write(to: folder.appendingPathComponent("model.safetensors"))
    return folder
  }()

  static func runtime(
    _ loader: FakeCleanupLoader, isDownloaded: Bool = true, support: LocalCleanupSupport = .supported,
    idleSeconds: TimeInterval? = nil,
    queue: QwenInferenceQueue = QwenInferenceQueue(label: "local-cleanup-tests")
  ) -> LocalCleanupRuntime {
    LocalCleanupRuntime(
      loader: loader, queue: queue, support: support,
      directory: { isDownloaded ? weights : nil }, idleSeconds: { idleSeconds })
  }

  /// The system prompt of Dictation with these rules between the standard header and footer.
  static func systemPrompt(rules: String) -> String {
    var settings = SimpleModeDefaults.settings(for: .dictation)
    settings.rules = rules
    return SimplePromptComposer.systemPrompt(
      settings: SimpleModeDefaults.effectiveSettings(settings, for: .dictation))
  }

  static func settings(
    systemPrompt: String, model: String = LocalCleanupModel.gemma.settingID
  ) -> LLMSettings {
    LLMSettings(
      endpoint: URL(fileURLWithPath: "/dev/null"), model: model, systemPrompt: systemPrompt)
  }

  static func request(
    _ transcript: String, rules: String, app: String? = "Mail", userPrompt: String = ""
  ) -> LocalCleanupRequest {
    let text = PromptBuilder.buildUserMessage(
      transcription: transcript, selectedText: nil, activeTextField: nil, appName: app,
      screenContents: nil, customVocabulary: nil)
    return LocalCleanupRequest(
      transcript: transcript, text: text, userPrompt: userPrompt,
      settings: settings(systemPrompt: systemPrompt(rules: rules)))
  }

  static func runtime(_ engine: FakeCleanupEngine) -> LocalCleanupRuntime {
    runtime(FakeCleanupLoader(engine))
  }
}

import Foundation
import Testing
@testable import WonderWhisper

/// The real clean-up model, so both are opt-in:
/// `TEST_RUNNER_CLEANUP_DOWNLOAD=1` downloads its 3.2 GB twice in part and once in full, into a
/// temporary folder. `TEST_RUNNER_CLEANUP_MODEL_DIR=<folder>` together with
/// `TEST_RUNNER_QWEN_GOOD_MODEL_DIR=<folder>` runs whole dictations on synthesized speech.
@Suite(.serialized)
struct LocalCleanupE2ETests {
  private static let env = ProcessInfo.processInfo.environment

  @Test(.enabled(if: env["CLEANUP_DOWNLOAD"] != nil), .timeLimit(.minutes(60)))
  @MainActor func thePinnedModelIsDownloadedStoppedResumedAndDeleted() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("LocalCleanupE2E-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = LocalCleanupStore(root: root)
    let runtime = LocalCleanupRuntime(directory: { store.installedDirectory }, idleSeconds: { nil })
    let center = LocalCleanupCenter(store: store, runtime: runtime, support: .supported)
    func reaches(_ part: Double) async throws {
      while true {
        guard case .downloading(let progress) = center.status else { break }
        if let progress, progress >= part { return }
        try await Task.sleep(for: .milliseconds(50))
      }
      Issue.record("Stopped at \(center.status)")
    }

    center.startDownload()
    try await reaches(0.1)
    center.stopDownload()
    while case .downloading = center.status { try await Task.sleep(for: .milliseconds(20)) }
    #expect(center.status == .paused)
    #expect(store.installedDirectory == nil)

    let resumed = ContinuousClock.now
    center.startDownload()
    try await reaches(0.05)
    print("CLEANUP_DOWNLOAD resumed at \(center.status) after \(ContinuousClock.now - resumed)")
    while case .downloading = center.status { try await Task.sleep(for: .milliseconds(100)) }
    print("CLEANUP_DOWNLOAD finished after \(ContinuousClock.now - resumed)")
    #expect(center.status == .downloaded)

    let request = LocalCleanupRequest(
      transcript: "um can you bring bread and milk no bread and cheese",
      instructions: LocalCleanupInstructions.shortDefault(americanSpelling: false),
      appName: "Notes", vocabulary: nil, timeout: 60)
    let answer = try await request.answer(from: runtime)
    print("CLEANUP_DOWNLOAD answer=\(answer)")
    #expect(answer.lowercased().contains("cheese"))
    await center.refresh()
    #expect(center.status == .ready)

    await center.delete()
    #expect(center.status == .notDownloaded)
    #expect(!FileManager.default.fileExists(atPath: store.directory.path))
  }

  struct Spoken: Sendable, CustomTestStringConvertible {
    let words: String
    var instructions = LocalCleanupInstructions.shortDefault(americanSpelling: false)
    let expected: [String]
    var unwanted: [String] = []
    var testDescription: String { words }
  }

  static let spoken = [
    Spoken(
      words: "Um, can you bring bread and milk, no, bread and cheese? I will be there at quarter to six.",
      expected: ["cheese", "5:45"], unwanted: ["milk", "um,"]),
    Spoken(
      words: "The parcel arrives on Thursday. Please leave it with the neighbour.",
      instructions: "- Write everything in lower case.\n- End every message with: Thanks, Sam",
      expected: ["parcel arrives on thursday", "thanks, sam"]),
    Spoken(
      words: "Please send the invoice to the bakery before Friday.",
      instructions: "- Translate everything into French.", expected: ["facture"])
  ]

  @Test(
    .enabled(if: env["CLEANUP_MODEL_DIR"] != nil && env["QWEN_GOOD_MODEL_DIR"] != nil),
    arguments: spoken)
  func speechBecomesCleanTextWithBothModelsOnThisMac(_ spoken: Spoken) async throws {
    let cleanup = URL(fileURLWithPath: try #require(Self.env["CLEANUP_MODEL_DIR"]))
    let speech = URL(fileURLWithPath: try #require(Self.env["QWEN_GOOD_MODEL_DIR"]))
    let wav = try QwenASRE2ETests.makeSpeechFixture(spoken.words)
    defer { try? FileManager.default.removeItem(at: wav.deletingLastPathComponent()) }
    let qwen = QwenASRRuntime(modelDirectory: { speech }, inference: .mlx)
    let runtime = LocalCleanupRuntime(directory: { cleanup }, idleSeconds: { nil })
    let inserter = DictationControllerSessionTests.FakeInserter()
    let nowhere = URL(fileURLWithPath: "/dev/null")
    let cloud = DictationFinalizeInvariantTests.RecordingTranscriber(reply: "from the cloud")
    let controller = DictationController(
      recorder: DictationControllerSessionTests.FakeRecorder(
        samples: try QwenAudioDecoder.decode16kMonoFloat(from: wav)),
      transcriber: QwenASRTranscriptionProvider(runtime: qwen),
      transcriberSettings: TranscriptionSettings(endpoint: nowhere, model: "qwen-local", language: "en"),
      llm: OpenRouterLLMProvider(client: OpenRouterHTTPClient(apiKeyProvider: {
        Issue.record("A web request was prepared")
        return nil
      })),
      llmSettings: LLMSettings(
        endpoint: nowhere, model: LocalCleanupModel.gemma.settingID,
        systemPrompt: spoken.instructions, timeout: 60),
      inserter: inserter, fileFallbackTranscriber: cloud, localCleanup: runtime, releaseTail: 0)
    await controller.updateLLMEnabled(true)
    await controller.updateScreenContextEnabled(false)
    await controller.toggle(userPrompt: "")
    await controller.finish(userPrompt: "")

    let text = try #require(inserter.inserted.first)
    print("CLEANUP_SPEECH=\(text)")
    #expect(inserter.inserted.count == 1)
    for part in spoken.expected { #expect(text.lowercased().contains(part)) }
    for part in spoken.unwanted { #expect(!text.lowercased().contains(part)) }
    #expect(await cloud.requests.isEmpty)
    let loaded = LocalCleanupSelfTest.memory().now
    await runtime.unload()
    // macOS counts freed memory out a few seconds late.
    var left = loaded
    for _ in 0..<100 where left > loaded - 2_500 {
      try await Task.sleep(for: .milliseconds(100))
      left = LocalCleanupSelfTest.memory().now
    }
    print("CLEANUP_MEMORY loaded=\(loaded) MB, after unloading=\(left) MB")
    #expect(left < loaded - 2_500)
    await qwen.resetForReload(reason: "speech E2E complete")
  }
}

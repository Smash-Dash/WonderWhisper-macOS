import Foundation
import Testing
@testable import WonderWhisper

/// A whole dictation with TinyASR: the live preview, what is pasted, the recording as a second
/// chance, and which screen terms the recognizer may see.
@Suite(.serialized)
struct TinyASRDictationTests {
  private typealias Box = ParakeetUnifiedLiveTests.Box
  private typealias Harness = DictationReplayHarness

  /// Dictates once and returns what was pasted.
  private func dictate(
    with provider: TinyASRTranscriptionProvider,
    screen: Harness.ScreenContext? = nil, screenContext: Bool = false, llm: Bool = false,
    onLiveChange: (@Sendable (Bool) -> Void)? = nil,
    whileRecording: (DictationController) async -> Void = { _ in }
  ) async -> [String] {
    let recorder = DictationControllerSessionTests.FakeRecorder(
      samples: DictationAudioFixtures.sine(seconds: 0.5, rmsDBFS: -25))
    let inserter = DictationControllerSessionTests.FakeInserter()
    let controller = DictationController(
      recorder: recorder, transcriber: provider,
      transcriberSettings: TinyASRFixture.settings(vocabulary: ["Priya"]),
      llm: OpenRouterLLMProvider(client: OpenRouterHTTPClient(apiKeyProvider: { nil })),
      llmSettings: LLMSettings(endpoint: AppConfig.openrouterChatCompletions, model: "test"),
      inserter: inserter,
      screenContext: screen ?? Self.screen([]), releaseTail: 0)
    await controller.updateLLMEnabled(llm)
    await controller.updateScreenContextEnabled(screenContext)
    await controller.updateClipboardContextEnabled(false)
    await controller.updateSelectedTextEnabled(false)
    await controller.updateActiveTextFieldEnabled(false)
    if let onLiveChange { await controller.setOnLocalLiveChange(onLiveChange) }
    await controller.toggle(userPrompt: "")
    await whileRecording(controller)
    await controller.finish(userPrompt: "")
    if let url = recorder.recordingURL { try? FileManager.default.removeItem(at: url) }
    return inserter.inserted
  }

  private static func screen(_ terms: [String]) -> Harness.ScreenContext {
    var screen = Harness.Screen()
    screen.enabled = true
    screen.terms = terms.isEmpty ? nil : terms
    return Harness.ScreenContext(screen: screen, pace: .real, delays: Harness.StageDelays())
  }

  private func withProvider(
    _ engine: FakeTinyASREngine, installed: Bool = true,
    _ body: (TinyASRTranscriptionProvider) async throws -> Void
  ) async throws {
    let store = TinyASRFixture.store()
    defer { try? FileManager.default.removeItem(at: store.directory) }
    if installed { try TinyASRFixture.fill(TinyASRPack.english.files, in: store) }
    try await body(TinyASRFixture.provider(engine, store: store))
  }

  private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<2_000 where !condition() { try? await Task.sleep(for: .milliseconds(2)) }
    return condition()
  }

  @Test func theLiveTextIsShownAndPastedWithNoSecondPass() async throws {
    let (engine, previews, flags) = (FakeTinyASREngine(), Box<String>(), Box<Bool>())
    try await withProvider(engine) { provider in
      await provider.setOnLivePreview { previews.add($0) }
      let pasted = await dictate(with: provider, onLiveChange: { flags.add($0) }) { _ in
        provider.enqueuePCM16(TinyASRFixture.pcm16(seconds: 0.1))
        _ = await eventually { previews.all.last == "partial 1" }
      }
      #expect(pasted == ["live text. "])
      #expect(previews.all == ["", "partial 1"])
      #expect(engine.fileCalls.isEmpty)
      #expect(flags.all.contains(true) && flags.all.last == false, "the overlay shows, then goes")
      #expect(engine.liveSessions.first?.usedBiases == [TinyASRBias(vocabulary: ["Priya"])])
    }
  }

  @Test func anEmptyOrFailedStreamIsRecoveredFromTheRecording() async throws {
    for fails in [false, true] {
      let engine = FakeTinyASREngine()
      engine.onFinish = {
        if fails { throw TinyASRError.badOutput }
        return []
      }
      try await withProvider(engine) { provider in
        #expect(await dictate(with: provider) == ["from file. "], "fails: \(fails)")
        #expect(engine.fileCalls.first?.bias == TinyASRBias(vocabulary: ["Priya"]))
      }
    }
  }

  @Test func withoutThePackNothingIsPasted() async throws {
    let engine = FakeTinyASREngine()
    try await withProvider(engine, installed: false) { provider in
      #expect(await dictate(with: provider).isEmpty)
      #expect(engine.liveSessions.isEmpty && engine.fileCalls.isEmpty)
    }
  }

  @Test func escapeDropsTheLiveSession() async throws {
    let engine = FakeTinyASREngine()
    try await withProvider(engine) { provider in
      let pasted = await dictate(with: provider) { controller in
        provider.enqueuePCM16(TinyASRFixture.pcm16(seconds: 0.1))
        _ = await eventually { engine.liveSessions.first?.pushedSamples.count == 1 }
        await controller.cancel()
      }
      #expect(pasted.isEmpty)
      #expect(engine.liveSessions.allSatisfy { !$0.finished })
    }
  }

  /// Screen terms reach the recognizer only while Screen Context is on and clean-up runs: the same
  /// rule as for the clean-up prompt.
  @Test(arguments: [(true, true), (false, true), (true, false)])
  func screenTermsFollowTheScreenContextSetting(screenContext: Bool, llm: Bool) async throws {
    let engine = FakeTinyASREngine()
    let screen = Self.screen(["Quarterly Roadmap", "Tamsin"])
    try await withProvider(engine) { provider in
      _ = await dictate(with: provider, screen: screen, screenContext: screenContext, llm: llm) { _ in
        provider.enqueuePCM16(TinyASRFixture.pcm16(seconds: 0.1))
        _ = await eventually { engine.liveSessions.first?.pushedSamples.count == 1 }
        if screenContext, llm {
          _ = await eventually { (engine.liveSessions.first?.usedBiases.count ?? 0) > 1 }
        } else {
          try? await Task.sleep(for: .milliseconds(100))
        }
      }
      let seen = engine.liveSessions.flatMap(\.usedBiases).flatMap(\.screenTerms)
      #expect(seen == (screenContext && llm ? ["Quarterly Roadmap", "Tamsin"] : []))
      #expect(screen.captureCount == (screenContext && llm ? 1 : 0))
    }
  }

  /// What is on screen is never put into the settings of an engine that sends them away.
  @Test func anotherEngineGetsNoScreenTerms() async throws {
    let seen = Box<[String]>()
    final class Cloud: TranscriptionProvider, @unchecked Sendable {
      let seen: ParakeetUnifiedLiveTests.Box<[String]>
      init(_ seen: ParakeetUnifiedLiveTests.Box<[String]>) { self.seen = seen }
      func transcribe(fileURL: URL, settings: TranscriptionSettings) async throws -> String {
        seen.add(settings.onDeviceScreenTerms + settings.vocabularyTerms)
        return "cloud"
      }
    }
    let controller = DictationController(
      recorder: DictationControllerSessionTests.FakeRecorder(
        samples: DictationAudioFixtures.sine(seconds: 0.5, rmsDBFS: -25)),
      transcriber: Cloud(seen),
      transcriberSettings: TranscriptionSettings(
        endpoint: AppConfig.groqAudioTranscriptions, model: "cloud", vocabularyTerms: ["Priya"]),
      llm: OpenRouterLLMProvider(client: OpenRouterHTTPClient(apiKeyProvider: { nil })),
      llmSettings: LLMSettings(endpoint: AppConfig.openrouterChatCompletions, model: "test"),
      inserter: DictationControllerSessionTests.FakeInserter(),
      screenContext: Self.screen(["Quarterly Roadmap"]), releaseTail: 0)
    await controller.updateLLMEnabled(true)
    await controller.updateScreenContextEnabled(true)
    await controller.toggle(userPrompt: "")
    try? await Task.sleep(for: .milliseconds(100))
    await controller.finish(userPrompt: "")
    #expect(seen.all == [["Priya"]])
  }
}

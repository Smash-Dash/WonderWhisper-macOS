import Foundation
import os
import Testing
@testable import WonderWhisper

/// Whole dictations with the built-in model chosen: the text never leaves the Mac, and whatever
/// goes wrong, the raw transcript is pasted. The chat endpoint is there and must stay unused.
struct LocalCleanupDictationTests {
  private typealias Harness = DictationReplayHarness
  private typealias Session = DictationSegmentSessionTests

  private func script(_ runtime: LocalCleanupRuntime) -> Harness.Script {
    var script = Harness.Script()
    script.llmAnswer = "From the cloud."
    script.localCleanup = runtime
    return script
  }

  @Test func theAnswerIsMadeOnThisMacWithTheUsersInstructions() async throws {
    let engine = FakeCleanupEngine()
    var script = script(LocalCleanupFixture.runtime(engine))
    script.keepsHistory = true
    script.screen.activeTextField = "Dear Sam, tomorrow"
    script.screen.activeTextFieldCursor = 9
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }
    let run = await harness.dictate()

    #expect(run.inserted == ["Hello, world. "])
    #expect(harness.chat.requestBodies.isEmpty)
    let prompt = try #require(engine.answered.first)
    #expect(engine.answered.count == 1)
    #expect(prompt.conversation.contains("<INSTRUCTIONS>\nClean the transcript.\n</INSTRUCTIONS>"))
    #expect(prompt.conversation.contains("<APP>Replay Notes</APP>"))
    #expect(prompt.conversation.contains(">Dear Sam,</ALREADY_IN_FIELD>"))
    #expect(prompt.conversation.contains("<DICTATION>\nhello world\n</DICTATION>"))
    // Loaded and read ahead when the recording began, once.
    #expect(engine.starts.count == 1)
    let start = try #require(engine.starts.first)
    #expect(prompt.conversation.hasPrefix(start.dropLast("<DICTATION>\n".count)))

    // History shows what this model was really sent.
    let entry = try #require(await harness.newestHistoryEntry())
    #expect(entry.llmModel == LocalCleanupModel.gemma.settingID)
    #expect(entry.llmSystemMessage == LocalCleanupPrompt.system)
    #expect(entry.output == "Hello, world. ")
    #expect(PromptDetailsSummary(entry: entry).facts.last?.title == "Gemma 4 E4B on this Mac")

    await harness.controller.reprocess(entry: entry, userPrompt: "")
    #expect(engine.answered.count == 2)
    #expect(harness.chat.requestBodies.isEmpty)
  }

  enum Failure: CaseIterable { case notDownloaded, tooLittleMemory, error, suspicious, empty }

  @Test(arguments: Failure.allCases)
  func whateverGoesWrongTheTranscriptIsPastedAndNothingIsSent(_ failure: Failure) async throws {
    let engine = FakeCleanupEngine { _, _ in
      switch failure {
      case .suspicious: return "Hello world, that is $500."
      case .empty: throw LocalCleanupError.emptyAnswer
      default: throw LocalCleanupError.unfinished
      }
    }
    let harness = try await Harness.make(script(LocalCleanupFixture.runtime(
      FakeCleanupLoader(engine), isDownloaded: failure != .notDownloaded,
      support: failure == .tooLittleMemory ? .needsMemory : .supported)))
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(run.inserted == ["hello world "])
    #expect(harness.chat.requestBodies.isEmpty)
  }

  /// The early answer of the release tail is used here too, and is still the only one.
  @Test func theWorkDuringTheReleaseTailIsUsed() async throws {
    let engine = FakeCleanupEngine()
    var script = script(LocalCleanupFixture.runtime(engine))
    script.transcript = "the whole file"
    script.releaseTail = 1
    script.segments = .init(
      spoken: Session.audio([(true, 2), (false, 0.3)]),
      duringTail: {
        $0.recorder.hear(Session.audio([(false, 0.1)], seed: 5))
        await $0.earlyWorkEnds()
      },
      tail: Session.audio([(false, 0.3)], seed: 9),
      reply: { _, _ in .init(text: "hello world") })
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(run.inserted == ["Hello, world. "])
    #expect(run.timings?.overlap.llm == .used)
    #expect(engine.answered.count == 1)
    #expect(harness.chat.requestBodies.isEmpty)
  }

  /// Qwen fails in a language no Parakeet model has. Its last resort is a cloud engine, which
  /// private clean-up rules out for the recording as well.
  @Test(arguments: [true, false])
  func aRecordingGoesToNoCloudEngineEither(isPrivate: Bool) async throws {
    struct FailingQwen: TranscriptionProvider {
      func transcribe(fileURL: URL, settings: TranscriptionSettings) async throws -> String {
        throw QwenASRError.unhealthy("test")
      }
    }
    let endpoint = try #require(URL(string: "https://localhost"))
    let cloud = DictationFinalizeInvariantTests.RecordingTranscriber(reply: "from the cloud")
    let inserter = DictationControllerSessionTests.FakeInserter()
    let controller = DictationController(
      recorder: DictationControllerSessionTests.FakeRecorder(
        samples: DictationAudioFixtures.sine(seconds: 0.5, rmsDBFS: -25)),
      transcriber: FailingQwen(),
      transcriberSettings: TranscriptionSettings(endpoint: endpoint, model: "qwen-local", language: "ja"),
      llm: OpenRouterLLMProvider(client: OpenRouterHTTPClient(apiKeyProvider: { nil })),
      llmSettings: LLMSettings(
        endpoint: AppConfig.openrouterChatCompletions,
        model: isPrivate ? LocalCleanupModel.gemma.settingID : "test"),
      inserter: inserter, fileFallbackTranscriber: cloud,
      localCleanup: LocalCleanupFixture.runtime(FakeCleanupEngine()), releaseTail: 0)
    await controller.updateLLMEnabled(isPrivate)
    await controller.updateScreenContextEnabled(false)
    await controller.toggle(userPrompt: "")
    await controller.finish(userPrompt: "")
    #expect(await cloud.requests.count == (isPrivate ? 0 : 1))
    if isPrivate {
      #expect(inserter.inserted.isEmpty)
      #expect(await controller.currentState()
        == .error(QwenFallbackError.keptOnThisMac.localizedDescription))
    }
  }

  /// Anything else in the app that is handed this model has nowhere to send its text.
  @Test func noOtherRequestCanCarryTheModel() async throws {
    let model = LocalCleanupModel.gemma.settingID
    #expect(AppConfig.llmRoute(for: model).endpoint.isFileURL)
    #expect(AppConfig.llmRoute(for: model).keyAlias == LocalLLMServer.keyAlias)
    let requests = OSAllocatedUnfairLock(initialState: 0)
    let provider = OpenRouterLLMProvider(client: OpenRouterHTTPClient(apiKeyProvider: {
      requests.withLock { $0 += 1 }
      return "placeholder"
    }))
    let settings = LLMSettings(endpoint: AppConfig.openrouterChatCompletions, model: model)
    await #expect(throws: LocalCleanupError.dictationOnly) {
      try await provider.process(text: "hello", userPrompt: "", settings: settings)
    }
    let streamed = await provider.processStreamed(text: "hello", userPrompt: "", settings: settings)
    #expect(throws: LocalCleanupError.dictationOnly) { try streamed.result.get() }
    #expect(requests.withLock { $0 } == 0)
  }

  // MARK: - Settings

  @Test @MainActor func choosingItForDictationChangesNothingForCommandMode() {
    let before = CommandLLMSettingsTests.viewModel().commandLLMSettings
    let vm = CommandLLMSettingsTests.viewModel(dictationModel: LocalCleanupModel.gemma.settingID)
    #expect(vm.usesLocalCleanup)
    #expect(vm.commandLLMSettings == before)
    #expect(vm.commandLLMSettings.model == CommandLLMSettings.defaultModel)
    #expect(!vm.commandLLMSettings.followsDictation)

    let dictation = vm.prompts.prompt(withID: SimplePromptKind.dictation.promptID)
    let sent = vm.makeConfiguration(using: dictation).llmSettings
    #expect(sent.model == LocalCleanupModel.gemma.settingID)
    #expect([false, true].contains {
      sent.systemPrompt == LocalCleanupInstructions.shortDefault(americanSpelling: $0)
    })
  }

  /// Used to fall back to the cloud default as soon as the favourites were empty.
  @Test @MainActor func removingFavouritesNeverMovesPrivateDictationsToTheCloud() {
    let vm = CommandLLMSettingsTests.viewModel(dictationModel: LocalCleanupModel.gemma.settingID)
    let favourites = vm.favoriteOpenRouterModels
    defer { vm.favoriteOpenRouterModels = favourites }
    for favourite in favourites { vm.removeFavoriteOpenRouterModel(id: favourite.id) }
    #expect(vm.favoriteOpenRouterModels.isEmpty)
    #expect(vm.simpleSelectedModel == LocalCleanupModel.gemma.settingID)
  }
}

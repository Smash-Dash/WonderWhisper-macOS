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

  @Test func theAnswerIsMadeOnThisMacFromTheRequestAnotherModelGets() async throws {
    let engine = FakeCleanupEngine { _, _ in "<OUTPUT>Hello, world.</OUTPUT>" }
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
    // Loaded and read ahead when the recording began, once.
    #expect(engine.starts.count == 1)
    let start = try #require(engine.starts.first)
    #expect(prompt.conversation.hasPrefix(start + "hello world"))

    // The same dictation with another model.
    script.localCleanup = nil
    let other = try await Harness.make(script)
    defer { other.cleanUp() }
    await other.dictate()
    let body = try #require(other.chat.requestBodies.first)
    struct Body: Decodable {
      struct Message: Decodable { let role: String, content: String }
      let messages: [Message]
    }
    let sent = try JSONDecoder().decode(Body.self, from: body).messages
    #expect(sent.map(\.role) == ["system", "user"])
    #expect(sent.last?.content.contains("Dear Sam,<CURSOR/> tomorrow") == true)
    #expect(prompt.conversation == LocalCleanupChatTemplate.conversation(
      sent.map { .init(role: $0.role, text: $0.content, attachment: nil) }))

    // History shows what this model was really sent.
    let entry = try #require(await harness.newestHistoryEntry())
    #expect(entry.llmModel == LocalCleanupModel.gemma.settingID)
    #expect(entry.llmSystemMessage == sent.first?.content)
    #expect(entry.llmUserMessage == sent.last?.content)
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

  /// Reprocess of a recording that had no text yet keeps the transcript when the clean-up fails.
  /// An entry that has a text keeps that one.
  @Test(arguments: [true, false])
  func aFailedReprocessLosesNoText(hadNoText: Bool) async throws {
    let isBroken = OSAllocatedUnfairLock(initialState: false)
    let engine = FakeCleanupEngine { _, _ in
      if isBroken.withLock({ $0 }) { throw LocalCleanupError.unfinished }
      return "Hello, world."
    }
    var script = script(LocalCleanupFixture.runtime(engine))
    script.keepsHistory = true
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }
    await harness.dictate()
    var entry = try #require(await harness.newestHistoryEntry())
    if hadNoText {
      entry.captureOutcome = .transcriptionFailed
      (entry.transcript, entry.output) = ("", "")
    }
    isBroken.withLock { $0 = true }
    await harness.controller.reprocess(entry: entry, userPrompt: "")
    let kept = try #require(await harness.newestHistoryEntry())
    #expect(kept.transcript == "hello world")
    #expect(kept.output == (hadNoText ? "hello world " : "Hello, world. "))
    #expect(kept.captureOutcome == nil)
    #expect(await harness.controller.currentState()
      == .error(LocalCleanupError.unfinished.localizedDescription))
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

  /// The view model must be let go of on the main actor too.
  @MainActor private static func beeperConfiguration(
    isPrivate: Bool, isCleanupOn: Bool = true
  ) -> DictationConfiguration {
    let vm = CommandLLMSettingsTests.viewModel(
      dictationModel: isPrivate ? LocalCleanupModel.gemma.settingID : AppConfig.defaultLLMModel)
    vm.llmEnabled = isCleanupOn
    return vm.beeperConfiguration(using: nil)
  }

  /// Qwen fails in a language no Parakeet model has. Its last resort is a cloud engine, which
  /// private clean-up rules out for the recording as well.
  /// With clean-up switched off nothing is private, whichever model is still selected.
  /// Beeper records with clean-up off and cleans up later: its recordings are private too.
  /// The message sends nobody to History for a recording that is not there.
  @Test(
    arguments: [(true, true), (true, false), (false, false)],
    [(false, false), (true, false), (false, true)])
  func aRecordingGoesToNoCloudEngineEither(
    settings: (isChosen: Bool, isCleanupOn: Bool), use: (isBeeper: Bool, keepsHistory: Bool)
  ) async throws {
    let (isChosen, isCleanupOn) = settings
    let (isBeeper, keepsHistory) = use
    let isPrivate = isChosen && isCleanupOn
    struct FailingQwen: TranscriptionProvider {
      func transcribe(fileURL: URL, settings: TranscriptionSettings) async throws -> String {
        throw QwenASRError.unhealthy("test")
      }
    }
    let endpoint = try #require(URL(string: "https://localhost"))
    let cloud = DictationFinalizeInvariantTests.RecordingTranscriber(reply: "from the cloud")
    let inserter = DictationControllerSessionTests.FakeInserter()
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("ww-private-history-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let defaults = try #require(UserDefaults(suiteName: "ww-private-\(UUID().uuidString)"))
    let history = await MainActor.run {
      keepsHistory ? HistoryStore(
        directory: folder, defaults: defaults, saveQueue: DispatchQueue(label: "ww-private-history")
      ) : nil
    }
    let controller = DictationController(
      recorder: DictationControllerSessionTests.FakeRecorder(
        samples: DictationAudioFixtures.sine(seconds: 0.5, rmsDBFS: -25)),
      transcriber: FailingQwen(),
      transcriberSettings: TranscriptionSettings(endpoint: endpoint, model: "qwen-local", language: "ja"),
      llm: OpenRouterLLMProvider(client: OpenRouterHTTPClient(apiKeyProvider: { nil })),
      llmSettings: LLMSettings(
        endpoint: AppConfig.openrouterChatCompletions,
        model: isChosen ? LocalCleanupModel.gemma.settingID : "test"),
      inserter: inserter, history: history, fileFallbackTranscriber: cloud,
      localCleanup: LocalCleanupFixture.runtime(FakeCleanupEngine()), releaseTail: 0)
    await controller.updateLLMEnabled(isCleanupOn)
    await controller.updateScreenContextEnabled(false)
    var beeper: DictationConfiguration?
    if isBeeper {
      let made = await Self.beeperConfiguration(isPrivate: isChosen, isCleanupOn: isCleanupOn)
      #expect(!made.llmEnabled && made.isTranscriptionOnly)
      beeper = made
      beeper?.transcriber = FailingQwen()
      beeper?.transcriberSettings = TranscriptionSettings(
        endpoint: endpoint, model: "qwen-local", language: "ja")
    }
    await controller.toggle(userPrompt: "", configuration: beeper)
    await controller.finish(userPrompt: "")
    #expect(await cloud.requests.count == (isPrivate ? 0 : 1))
    if isPrivate {
      #expect(inserter.inserted.isEmpty)
      #expect(await controller.currentState()
        == .error(QwenFallbackError.keptOnThisMac.localizedDescription
          + (keepsHistory ? " Use Reprocess in History to try again." : "")))
    }
  }

  /// With no cloud engine to help, a private Beeper recording must not be lost with its transcript.
  @Test(arguments: [true, false])
  func aPrivateBeeperRecordingThatFailsIsInHistory(isPrivate: Bool) async throws {
    var script = Harness.Script()
    script.keepsHistory = true
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }
    harness.transcriber.setReply(nil)
    var beeper = await Self.beeperConfiguration(isPrivate: isPrivate)
    beeper.transcriber = harness.transcriber
    await harness.controller.toggle(userPrompt: "", configuration: beeper)
    let error = await #expect(throws: (any Error).self) {
      try await harness.controller.finishTranscriptionOnly()
    }
    guard isPrivate else {
      #expect(!(error is UntranscribedRecordingError))
      return
    }
    let untranscribed = try #require(error as? UntranscribedRecordingError)
    let saved = try #require(untranscribed.historyEntry)
    #expect(await harness.history?.hasRecording(ofSaved: saved) == true)
    #expect(await harness.newestHistoryEntry()?.captureOutcome == .transcriptionFailed)
    #expect(!untranscribed.reason.isEmpty)
    #expect(untranscribed.beeperStatus(isInHistory: true).contains("Reprocess in History"))
    #expect(!untranscribed.beeperStatus(isInHistory: false).contains("Reprocess"))
  }

  /// The view model's cloud settings, as Settings hands them on when the choice changes.
  @MainActor private static func cloudConfiguration(_ harness: DictationReplayHarness) -> DictationConfiguration {
    let vm = CommandLLMSettingsTests.viewModel()
    var configuration = vm.makeConfiguration(
      using: vm.prompts.prompt(withID: SimplePromptKind.dictation.promptID))
    configuration.transcriber = harness.transcriber
    return configuration
  }

  /// Another model chosen while a dictation is recorded is for the next one.
  @Test func aDictationKeepsTheModelItWasStartedWith() async throws {
    let engine = FakeCleanupEngine()
    let harness = try await Harness.make(script(LocalCleanupFixture.runtime(engine)))
    defer { harness.cleanUp() }
    await harness.controller.toggle(userPrompt: "")
    await harness.controller.apply(Self.cloudConfiguration(harness))
    await harness.controller.finish(userPrompt: "")
    #expect(harness.inserter.inserted == ["Hello, world. "])
    #expect(engine.answered.count == 1 && harness.chat.requestBodies.isEmpty)
  }

  /// Beeper cleans up after the recording, when another model can have been chosen.
  @Test(arguments: [true, false])
  func aBeeperMessageKeepsTheModelItWasRecordedFor(isPrivate: Bool) async throws {
    let harness = try await Harness.make()
    defer { harness.cleanUp() }
    var beeper = await Self.beeperConfiguration(isPrivate: isPrivate)
    beeper.transcriber = harness.transcriber
    await harness.controller.toggle(userPrompt: "", configuration: beeper)
    await harness.controller.apply(Self.cloudConfiguration(harness))
    let result = try #require(try await harness.controller.finishTranscriptionOnly())
    #expect(result.isPrivate == isPrivate)
    let model = await Self.modelNow(for: result)
    #expect(model == (isPrivate ? LocalCleanupModel.gemma.settingID : AppConfig.defaultLLMModel))
  }

  @MainActor private static func modelNow(
    for result: DictationController.TranscriptionOnlyResult
  ) -> String {
    CommandLLMSettingsTests.viewModel().beeperModel(for: result)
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

  }

  /// What the user edits in Settings is what the model gets, as with a model of LM Studio.
  @Test @MainActor func theHeaderAndFooterOfSettingsAreSentAsTheyAre() throws {
    let key = SimpleDefaultsKey.dictationSettings
    let saved = AppConfig.defaults.object(forKey: key)
    defer { AppConfig.defaults.set(saved, forKey: key) }
    func systemPrompt(of model: String, _ settings: SimplePromptSettings) throws -> String {
      AppConfig.defaults.set(try JSONEncoder().encode(settings), forKey: key)
      let vm = CommandLLMSettingsTests.viewModel(dictationModel: model)
      let dictation = vm.prompts.prompt(withID: SimplePromptKind.dictation.promptID)
      let sent = vm.makeConfiguration(
        using: dictation, systemPromptOverride: dictation?.systemPrompt
      ).llmSettings
      #expect(sent.model == model)
      return try #require(sent.systemPrompt)
    }
    let model = LocalCleanupModel.gemma.settingID
    var edited = SimpleModeDefaults.settings(for: .dictation)
    let unedited = try systemPrompt(of: model, edited)
    #expect(unedited == LocalCleanupFixture.systemPrompt(rules: DefaultInstructions.text()))
    #expect(try systemPrompt(of: "local:gemma-4-e2b", edited) == unedited)
    edited.header = "You tidy up what Sam says."
    edited.rules = "Lower case only."
    edited.footer = "Never write “delve”."
    #expect(try systemPrompt(of: model, edited)
      == "You tidy up what Sam says.\n\nLower case only.\n\nNever write “delve”.")
  }

  /// Commands that followed dictation's own server must not end up in the cloud.
  @Test @MainActor func commandsThatFollowedAServerStayOnIt() {
    let model = "local:qwen3.5:4b"
    let vm = CommandLLMSettingsTests.viewModel(dictationModel: model, timeout: 25)
    let before = vm.commandLLMSettings
    #expect(before.followsDictation && before.model == model)
    vm.simpleSelectedModel = LocalCleanupModel.gemma.settingID
    #expect(vm.commandLLMSettings.model == model && vm.commandLLMSettings.timeout == before.timeout)
    #expect(!vm.commandLLMSettings.followsDictation)

    // Nothing is written down for commands that did not follow it.
    let settingID = LocalCleanupModel.gemma.settingID
    let unset = CommandLLMPreferences()
    #expect(unset.keepingModel(whenDictationMovesFrom: "openai/gpt-5.5", to: settingID, timeout: 25) == unset)
    #expect(unset.keepingModel(whenDictationMovesFrom: model, to: "openai/gpt-5.5", timeout: 25) == unset)
    let own = CommandLLMPreferences(model: "openai/gpt-5.5")
    #expect(own.keepingModel(whenDictationMovesFrom: model, to: settingID, timeout: 25) == own)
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

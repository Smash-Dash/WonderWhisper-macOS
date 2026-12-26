import Foundation
import Testing
@testable import WonderWhisper

/// Command Mode's own model settings (issue #223): the defaults, the fallback to dictation's
/// model, what is stored, and that neither kind's settings can change the other's request. The
/// requests are the ones `DictationViewModel` really builds, encoded and not sent, plus one sent
/// to a loopback server.
@Suite(.serialized)
@MainActor
struct CommandLLMSettingsTests {
  private typealias Key = CommandLLMPreferences.Key

  private func resolve(
    _ preferences: CommandLLMPreferences = CommandLLMPreferences(),
    dictation: String = "vendor/dictation",
    dictationTimeout: TimeInterval = 45
  ) -> CommandLLMSettings {
    CommandLLMSettings.resolve(
      preferences, dictationModel: dictation, dictationTimeout: dictationTimeout
    )
  }

  // MARK: - Defaults, and following a dictation model that is not on OpenRouter

  @Test func nothingChosenMeansKimiFlashOnLowReasoning() {
    let settings = resolve()
    #expect(settings.model == "moonshotai/kimi-k3.2-flash")
    #expect(settings.reasoning == .low)
    #expect(settings.routing == "latency")
    #expect(settings.timeout == 10)
    #expect(settings.gateway == .openRouter)
    #expect(!settings.followsDictation)
  }

  @Test(arguments: [
    ("vercel:vendor/model", CommandLLMSettings.Gateway.vercel),
    ("local:qwen3:8b", .localServer)
  ])
  func itFollowsAVercelOrLocalDictationModelUntilOneIsChosen(
    model: String, gateway: CommandLLMSettings.Gateway
  ) {
    let settings = resolve(dictation: " \(model) ")
    #expect(settings.model == model)
    #expect(settings.gateway == gateway)
    #expect(settings.followsDictation)
    // A slow local model keeps the patience it has for dictation, until Command has its own.
    #expect(settings.timeout == 45)
    #expect(resolve(.init(timeout: 20), dictation: model).timeout == 20)

    let chosen = resolve(.init(model: "vercel:other/model"), dictation: model)
    #expect(chosen.model == "vercel:other/model")
    #expect(!chosen.followsDictation)
  }

  /// The configuration a command is sent with, as dictation's model changes. Whether an
  /// OpenRouter key is saved plays no part: the resolver is not told.
  @Test func commandsStayOffOpenRouterWhileDictationDoes() {
    let vm = Self.freshViewModel()
    let original = vm.simpleSelectedModel
    defer { vm.simpleSelectedModel = original }
    for model in ["local:test-model", "vercel:vendor/model"] {
      vm.simpleSelectedModel = model
      let command = vm.prompts.prompt(withID: SimplePromptKind.command.promptID)
      #expect(vm.makeConfiguration(using: command).llmSettings.model == model)
    }
    vm.simpleSelectedModel = "vendor/model"
    #expect(vm.commandLLMSettings.model == CommandLLMSettings.defaultModel)
  }

  @Test func storedOddValuesResolveToUsableOnes() {
    #expect(resolve(.init(model: "  ", routing: " ")).model == CommandLLMSettings.defaultModel)
    #expect(resolve(.init(routing: " ")).routing == "latency")
    #expect(resolve(.init(timeout: 0)).timeout == 5)
    #expect(resolve(.init(timeout: 900)).timeout == 120)
  }

  // MARK: - Kimi K3.2 Flash always reasons

  @Test(arguments: OpenRouterReasoningMode.allCases)
  func kimiFlashIsNeverAskedForLessThanLow(stored: OpenRouterReasoningMode) {
    let expected: OpenRouterReasoningMode = stored == .medium ? .medium : .low
    #expect(resolve(.init(reasoning: stored)).reasoning == expected)
    #expect(resolve(.init(model: "Moonshotai/Kimi-K3.2-Flash:nitro", reasoning: stored)).reasoning == expected)
    // Any other model is sent the level as it is stored.
    #expect(resolve(.init(model: "vendor/model", reasoning: stored)).reasoning == stored)
  }

  /// The default settings through the real request code to a loopback server: `effort: low` and
  /// the fastest provider, in one request.
  @Test func theDefaultReachesTheWireAsEffortLow() async throws {
    let server = try ChatStreamStubServer([.stream([
      .send(ChatStreamStubServer.delta("<OUTPUT>Done.</OUTPUT>")),
      .send(ChatStreamStubServer.finish() + ChatStreamStubServer.usage + ChatStreamStubServer.done),
      .end
    ])])
    let url = try await server.start()
    defer { server.stop() }
    let settings = resolve()
    let provider = OpenRouterLLMProvider(
      client: OpenRouterHTTPClient(
        apiKeyProvider: { "command-settings-placeholder" },
        session: URLSession(configuration: .ephemeral)
      ),
      routingPrefProvider: { settings.routing }
    )
    let answer = await provider.processStreamed(
      text: "a letter to the bank", userPrompt: "",
      settings: LLMSettings(
        endpoint: url, model: settings.model, systemPrompt: "Write.", timeout: settings.timeout,
        openRouterReasoning: settings.reasoning
      )
    )
    #expect(try answer.result.get() == "Done.")
    #expect(server.requests.count == 1)
    let request = try #require(server.requests.first)
    let body = try #require(
      try JSONSerialization.jsonObject(with: request.body) as? [String: Any]
    )
    #expect(body["model"] as? String == "moonshotai/kimi-k3.2-flash")
    #expect((body["reasoning"] as? [String: Any])?["effort"] as? String == "low")
    #expect((body["provider"] as? [String: Any])?["sort"] as? String == "latency")
  }

  /// Auto asks for speed, as the request the view model builds is encoded; a choice is kept.
  @Test func autoRoutingAsksForLatency() throws {
    defer { clearCommandKeys() }
    let vm = Self.freshViewModel()
    for (stored, sent) in [
      (nil, "latency"), ("auto", "latency"), ("latency", "latency"), ("throughput", "throughput")
    ] as [(String?, String)] {
      vm.commandLLMPreferences.routing = stored
      #expect(try request(vm, .command).body.contains(#""provider":{"sort":"\#(sent)"}"#))
    }
  }

  // MARK: - Storage and sync

  @Test func eachChoiceWritesOnlyItsOwnKeyAndClearingRemovesIt() throws {
    let suite = "CommandLLMSettingsTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    func stored() -> Set<String> { Set((defaults.persistentDomain(forName: suite) ?? [:]).keys) }

    #expect(CommandLLMPreferences(defaults: defaults) == CommandLLMPreferences())
    var saved = CommandLLMPreferences()
    func save(_ edit: (inout CommandLLMPreferences) -> Void) {
      let old = saved
      edit(&saved)
      saved.save(to: defaults, changedFrom: old)
      #expect(CommandLLMPreferences(defaults: defaults) == saved)
    }
    save { $0.model = "vendor/chosen" }
    #expect(stored() == [Key.model])
    save { $0.reasoning = .medium }
    #expect(stored() == [Key.model, Key.reasoning])
    save { $0.routing = "latency" }
    save { $0.timeout = 30 }
    #expect(stored() == Key.all)
    save { $0.model = nil }
    #expect(stored() == Key.all.subtracting([Key.model]))
  }

  @Test func theModelStaysOnThisMacAndItsOptionsSyncLikeDictations() {
    #expect(SettingsSyncRegistry.excluded[Key.model] == SettingsSyncRegistry.excluded["llm.model"])
    #expect(!SettingsSyncRegistry.isSynced(Key.model))
    for key in [Key.routing, Key.reasoning, Key.timeout] { #expect(SettingsSyncRegistry.isSynced(key)) }
    #expect(SettingsSyncRegistry.isValid(.string("low"), for: Key.reasoning))
    #expect(!SettingsSyncRegistry.isValid(.string("lots"), for: Key.reasoning))
    #expect(!SettingsSyncRegistry.isValid(.double(3_000), for: Key.timeout))
  }

  @Test func receivedOptionsReachTheViewModelAndKeepThisMacsModel() {
    let defaults = AppConfig.defaults
    defer { clearCommandKeys() }
    let vm = Self.freshViewModel()
    vm.commandLLMPreferences.model = "vendor/this-mac"
    defaults.set("throughput", forKey: Key.routing)
    defaults.set("medium", forKey: Key.reasoning)
    defaults.set(25.0, forKey: Key.timeout)
    vm.applySyncedSettings(changedKeys: [Key.routing, Key.reasoning, Key.timeout])
    #expect(vm.commandLLMSettings == CommandLLMSettings(
      model: "vendor/this-mac", reasoning: .medium, routing: "throughput", timeout: 25,
      followsDictation: false
    ))
    #expect(defaults.string(forKey: Key.model) == "vendor/this-mac")
  }

  // MARK: - The two kinds never change each other's request

  @Test func noCommandSettingChangesADictationRequest() throws {
    defer { clearCommandKeys() }
    let vm = Self.freshViewModel()
    let before = try dictationRequests(vm)
    let command = try request(vm, .command)
    let edits: [(inout CommandLLMPreferences) -> Void] = [
      { $0.model = "vercel:vendor/command" }, { $0.model = "local:command" },
      { $0.model = "vendor/command" }, { $0.reasoning = .off }, { $0.reasoning = .medium },
      { $0.routing = "throughput" }, { $0.timeout = 90 }
    ]
    for edit in edits {
      edit(&vm.commandLLMPreferences)
      #expect(try dictationRequests(vm) == before)
    }
    let changed = try request(vm, .command)
    #expect(changed != command)
    #expect(changed.timeout == 90)
    #expect(changed.body.contains(#""model":"vendor/command""#))
    #expect(changed.body.contains(#""effort":"medium""#))
    #expect(changed.body.contains(#""sort":"throughput""#))
  }

  @Test func noDictationSettingChangesACommandRequest() async throws {
    let vm = Self.freshViewModel()
    let original = (vm.simpleSelectedModel, vm.openrouterReasoning, vm.openrouterRouting,
                    vm.transcriptionTimeoutSeconds)
    let before = try request(vm, .command)
    let dictation = try request(vm, .dictation)
    let edits: [(DictationViewModel) -> Void] = [
      { $0.simpleSelectedModel = "vendor/dictation" }, { $0.openrouterReasoning = .medium },
      { $0.openrouterRouting = "throughput" }, { $0.transcriptionTimeoutSeconds = 70 }
    ]
    for edit in edits {
      edit(vm)
      await settle(vm)
      #expect(try request(vm, .command) == before)
    }
    let changed = try request(vm, .dictation)
    #expect(changed != dictation)
    #expect(changed.timeout == 70)
    #expect(changed.body.contains(#""model":"vendor/dictation""#))

    vm.simpleSelectedModel = original.0
    vm.openrouterReasoning = original.1
    vm.openrouterRouting = original.2
    vm.transcriptionTimeoutSeconds = original.3
    await settle(vm)
  }

  /// The dictation request as it was before Command Mode had its own settings, field by field.
  /// The system prompt is swapped for a placeholder, so editing the default rules needs no change
  /// here; the whole body was compared with `main` when this was written (issue #223).
  @Test func theDictationRequestIsPinned() async throws {
    let vm = Self.freshViewModel()
    let original = (vm.simpleSelectedModel, vm.openrouterReasoning, vm.openrouterRouting)
    let messages = #""messages":[{"content":"SYSTEM","role":"system"},{"content":"book the court","role":"user"}]"#
    let expected: [(String, OpenRouterReasoningMode, String, String)] = [
      ("vendor/model", .omit, "auto",
       #"{\#(messages),"model":"vendor/model","provider":{"sort":"latency"},"reasoning":{"effort":"none","exclude":true},"temperature":0.2}"#),
      ("vendor/model", .low, "throughput",
       #"{\#(messages),"model":"vendor/model","provider":{"sort":"throughput"},"reasoning":{"effort":"low","exclude":true},"temperature":0.2}"#),
      ("vercel:vendor/model", .low, "latency",
       #"{\#(messages),"model":"vendor/model","temperature":0.2}"#),
      ("local:model", .omit, "auto", #"{\#(messages),"model":"model","temperature":0.2}"#)
    ]
    for (model, reasoning, routing, body) in expected {
      vm.simpleSelectedModel = model
      vm.openrouterReasoning = reasoning
      vm.openrouterRouting = routing
      await settle(vm)
      let request = try request(vm, .dictation, systemPlaceholder: true)
      #expect(request.body == body)
      // The local server's address is a default that `LocalLLMServerTests` changes.
      if !model.hasPrefix(LocalLLMServer.modelPrefix) {
        #expect(request.endpoint == AppConfig.llmRoute(for: model).endpoint)
      }
      #expect(request.timeout == 10)
    }
    vm.simpleSelectedModel = original.0
    vm.openrouterReasoning = original.1
    vm.openrouterRouting = original.2
    await settle(vm)
  }

  // MARK: - Reprocess and Compare Models

  @Test func reprocessUsesTheSettingsOfTheEntrysKind() throws {
    defer { clearCommandKeys() }
    let vm = Self.freshViewModel()
    vm.commandLLMPreferences.model = "vendor/command"
    for selected in SimplePromptKind.allCases {
      vm.selectedPromptID = selected.promptID
      let command = vm.reprocessPrompt(for: Self.entry(.command))
      #expect(command?.id == SimplePromptKind.command.promptID)
      #expect(command?.systemPrompt.isEmpty == false)
      #expect(vm.makeConfiguration(using: command).llmSettings.model == "vendor/command")
      for entry in [Self.entry(.dictation), Self.entry(nil)] {
        let dictation = vm.reprocessPrompt(for: entry)
        #expect(dictation?.id == SimplePromptKind.dictation.promptID)
        #expect(vm.makeConfiguration(using: dictation).llmSettings.model == vm.simpleSelectedModel)
      }
    }
  }

  /// The controller runs the entry with the configuration it is handed, not the one it holds.
  @Test func theControllerReprocessesWithTheGivenConfiguration() async throws {
    var script = DictationReplayHarness.Script()
    script.keepsHistory = true
    let harness = try await DictationReplayHarness.make(script)
    defer { harness.cleanUp() }
    await harness.dictate()
    let saved = try #require(await harness.newestHistoryEntry())
    let sent = harness.chat.requestBodies.count
    let configuration = DictationConfiguration(
      transcriber: harness.transcriber,
      transcriberSettings: TranscriptionSettings(endpoint: harness.chat.url, model: "replay-file-engine"),
      llm: OpenRouterLLMProvider(
        client: OpenRouterHTTPClient(
          apiKeyProvider: { DictationReplayHarness.apiKey },
          session: DictationReplayHarness.ChatStubProtocol.session(for: harness.chat)
        ),
        routingPrefProvider: { "throughput" }
      ),
      llmSettings: LLMSettings(
        endpoint: harness.chat.url, model: "vendor/command", systemPrompt: "Command.",
        openRouterReasoning: .low
      ),
      llmEnabled: true, screenContextEnabled: false, screenContextCaptureMode: .text,
      clipboardContextEnabled: false, selectedTextEnabled: false, activeTextFieldEnabled: false,
      autoMuteEnabled: false
    )
    await harness.controller.reprocess(entry: saved, userPrompt: "", configuration: configuration)

    let bodies = harness.chat.requestBodies.dropFirst(sent)
    #expect(bodies.count == 1)
    let body = try #require(bodies.first.map { String(decoding: $0, as: UTF8.self) })
    #expect(body.contains(#""effort":"low""#) && body.contains(#""sort":"throughput""#))
    let updated = try #require(await harness.newestHistoryEntry())
    #expect(updated.id == saved.id)
    #expect(updated.llmModel == "vendor/command")
    #expect(updated.llmSystemMessage == "Command.")
  }

  @Test func compareStartsFromTheEntrysKind() {
    #expect(ModelComparisonSource(entry: Self.entry(.command)).kind == .command)
    #expect(ModelComparisonSource(entry: Self.entry(.dictation)).kind == .dictation)
    #expect(ModelComparisonSource(entry: Self.entry(nil)).kind == .dictation)
  }

  // MARK: - Helpers

  /// A view model with no Command choices and an OpenRouter dictation model. Suites run in
  /// parallel and share the test defaults, so what those hold at this moment is not relied on;
  /// from here on the view model uses its own values.
  static func freshViewModel() -> DictationViewModel {
    let vm = DictationViewModel()
    vm.commandLLMPreferences = CommandLLMPreferences()
    vm.simpleSelectedModel = AppConfig.defaultLLMModel
    vm.openrouterReasoning = .omit
    vm.openrouterRouting = "auto"
    vm.transcriptionTimeoutSeconds = 10
    return vm
  }

  struct BuiltRequest: Equatable {
    let endpoint: URL
    let timeout: TimeInterval
    /// Canonical JSON: sorted keys, so equal requests are equal bytes.
    let body: String
  }

  /// The request a live session of `kind` would send now, from the view model's own
  /// configuration.
  private func request(
    _ vm: DictationViewModel, _ kind: SimplePromptKind, words: Int = 3, systemPlaceholder: Bool = false
  ) throws -> BuiltRequest {
    let configuration = vm.makeConfiguration(using: vm.prompts.prompt(withID: kind.promptID))
    let prepared = configuration.llm.prepare(
      text: words == 3 ? "book the court" : Array(repeating: "word", count: words).joined(separator: " "),
      userPrompt: "",
      settings: configuration.llmSettings,
      imageAttachment: nil,
      stripsThinkBlocks: kind == .dictation,
      dictation: kind == .dictation ? DictationCleanupRequest(transcriptWords: words) : nil
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var body = String(decoding: try encoder.encode(prepared.body), as: UTF8.self)
    if systemPlaceholder {
      let system = String(decoding: try encoder.encode(configuration.llmSettings.systemPrompt), as: UTF8.self)
      body = body.replacingOccurrences(of: system, with: #""SYSTEM""#)
    }
    return BuiltRequest(endpoint: prepared.endpoint, timeout: prepared.timeout, body: body)
  }

  /// A short and a long dictation: the length picks the automatic routing.
  private func dictationRequests(_ vm: DictationViewModel) throws -> [BuiltRequest] {
    [try request(vm, .dictation), try request(vm, .dictation, words: 200)]
  }

  /// The view model applies a new dictation model on a later main-actor turn.
  private func settle(_ vm: DictationViewModel) async {
    for _ in 0..<200 {
      let prompt = vm.prompts.prompt(withID: SimplePromptKind.dictation.promptID)
      if prompt?.llmModelOverride == vm.simpleSelectedModel { return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    Issue.record("The view model did not apply its dictation model")
  }

  private func clearCommandKeys() {
    Key.all.forEach { AppConfig.defaults.removeObject(forKey: $0) }
  }

  static func entry(_ kind: SimplePromptKind?, transcript: String = "book the court") -> HistoryEntry {
    HistoryEntry(
      id: UUID(), date: Date(), appName: "Notes", bundleID: "com.apple.Notes",
      transcript: transcript, output: "", audioFilename: nil, screenContext: nil,
      screenContextMethod: nil, screenImageFilename: nil, screenImageMimeType: nil,
      screenImageWidth: nil, screenImageHeight: nil, selectedText: nil, activeTextField: nil,
      llmSystemMessage: nil, llmUserMessage: nil, transcriptionModel: nil, llmModel: nil,
      transcriptionSeconds: nil, llmSeconds: nil, totalSeconds: nil, promptID: kind?.promptID
    )
  }
}

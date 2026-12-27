import Foundation
import Testing
@testable import WonderWhisper

/// The providers of a model as OpenRouter lists them, and the user's choice among them.
struct OpenRouterModelProviderTests {
  private static func endpoint(
    _ tag: String, _ name: String, tier: String? = nil, status: Int = 0,
    prompt: String = "0.00000024", completion: String = "0.00000096"
  ) -> [String: Any] {
    [
      "tag": tag, "provider_name": name, "service_tier": tier ?? NSNull(), "status": status,
      "pricing": ["prompt": prompt, "completion": completion]
    ]
  }

  private static func body(_ endpoints: [[String: Any]]?) throws -> Data {
    var model: [String: Any] = ["id": "vendor/model"]
    model["endpoints"] = endpoints
    return try JSONSerialization.data(withJSONObject: ["data": model])
  }

  /// By name, each once, with a price; without those that are down or make a request wait.
  @Test func theProvidersThatAreUpAreListedByNameWithTheirPrice() throws {
    let providers = try OpenRouterProviderCatalog.decode(Self.body([
      Self.endpoint("together", "Together"),
      Self.endpoint("together", "Together"),
      Self.endpoint("particle-ai/us/fast", "Particle AI", tier: "priority",
                    prompt: "0.0000007", completion: "0.0000028"),
      Self.endpoint("alpha/fp4", "Alpha", prompt: "0.000000036", completion: "0"),
      Self.endpoint("alpha/flex", "Alpha", tier: "flex"),
      Self.endpoint("down", "Down", status: -2)
    ]))
    #expect(providers.map(\.tag) == ["alpha/fp4", "particle-ai/us/fast", "together"])
    #expect(providers.map(\.title) == ["Alpha (fp4)", "Particle AI (US, fast)", "Together"])
    #expect(providers.map(\.price) == ["$0.036 / $0.00", "$0.70 / $2.80", "$0.24 / $0.96"])
  }

  /// An alias is looked up as the model it stands for.
  @Test func anAliasHasTheProvidersOfItsModel() async throws {
    var asked: [String] = []
    let providers = try await OpenRouterProviderCatalog.providers(of: "~vendor/model-latest") { url in
      asked.append(url.absoluteString)
      switch asked.count {
      case 1: return try Self.body(nil)
      case 2: return Data(#"{"data":{"alias_target":{"slug":"vendor/model-0102"}}}"#.utf8)
      default: return try Self.body([Self.endpoint("together", "Together")])
      }
    }
    #expect(providers.map(\.tag) == ["together"])
    let base = "https://openrouter.ai/api/v1"
    #expect(asked == [
      "\(base)/models/~vendor/model-latest/endpoints", "\(base)/model/~vendor/model-latest",
      "\(base)/models/vendor/model-0102/endpoints"
    ])
  }

  @Test func aModelWithoutProvidersIsAskedForOnce() async throws {
    var asked = 0
    let providers = try await OpenRouterProviderCatalog.providers(of: "vendor/model") { _ in
      asked += 1
      return try Self.body([])
    }
    #expect(providers.isEmpty && asked == 1)
  }

  // MARK: - The choice

  @Test func aChoiceIsKeptPerModelAndRemovedWithTheLastOne() throws {
    let suite = "provider-choices-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var choices = DictationProviderChoices(defaults: defaults)
    #expect(choices["vendor/one"] == nil)

    choices["vendor/one"] = .init(tag: "together", name: "Together")
    choices.save(to: defaults)
    choices = DictationProviderChoices(defaults: defaults)
    #expect(choices[" Vendor/One "]?.tag == "together")
    #expect(choices["vendor/two"] == nil)

    choices["vendor/one"] = nil
    choices.save(to: defaults)
    #expect(defaults.object(forKey: DictationProviderChoices.defaultsKey) == nil)
  }

  /// Dictation requests take the choice. Command Mode's never do.
  @Test @MainActor func theChoiceIsForDictationOnly() throws {
    let vm = CommandLLMSettingsTests.viewModel()
    defer { AppConfig.defaults.removeObject(forKey: DictationProviderChoices.defaultsKey) }
    vm.dictationProviders[vm.simpleSelectedModel] = .init(tag: "together", name: "Together")
    let dictation = vm.prompts.prompt(withID: SimplePromptKind.dictation.promptID)
    let command = vm.prompts.prompt(withID: SimplePromptKind.command.promptID)
    try #require(dictation != nil && command != nil)
    #expect(vm.providerChoice(for: dictation)(vm.simpleSelectedModel) == "together")
    #expect(vm.providerChoice(for: dictation)("vendor/other") == nil)
    #expect(vm.providerChoice(for: command)(vm.simpleSelectedModel) == nil)
    #expect(DictationProviderChoices(defaults: AppConfig.defaults) == vm.dictationProviders)
  }
}

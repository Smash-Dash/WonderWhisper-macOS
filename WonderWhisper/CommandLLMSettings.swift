import Foundation

/// The LLM settings Command Mode sends its requests with, fully resolved: no field is optional
/// and none needs another lookup. A plain value, so a session can take it once at its start and
/// keep it while the user changes Settings.
///
/// Read it from `DictationViewModel.commandLLMSettings`. `model` goes into `LLMSettings.model` as
/// it is (the prefix picks endpoint and key through `AppConfig.llmRoute(for:)`), `reasoning` into
/// `LLMSettings.openRouterReasoning`, `timeout` into `LLMSettings.timeout`, and `routing` into
/// `OpenRouterLLMProvider`'s `routingPrefProvider`.
struct CommandLLMSettings: Equatable, Sendable {
  /// Where the model is served. Routing and reasoning are sent to OpenRouter only.
  enum Gateway: Equatable, Sendable {
    case openRouter
    case vercel
    case localServer

    init(model: String) {
      if model.hasPrefix(LocalLLMServer.modelPrefix) {
        self = .localServer
      } else if model.hasPrefix(AppConfig.vercelModelPrefix) {
        self = .vercel
      } else {
        self = .openRouter
      }
    }
  }

  static let defaultModel = "moonshotai/kimi-k3.2-flash"
  static let defaultModelName = "Kimi K3.2 Flash"
  static let defaultReasoning = OpenRouterReasoningMode.low
  static let defaultRouting = "auto"
  static let defaultTimeout: TimeInterval = 10
  static let timeoutRange: ClosedRange<TimeInterval> = 5...120

  /// The stored model ID, with its `vercel:` or `local:` prefix if it has one.
  let model: String
  let reasoning: OpenRouterReasoningMode
  /// "auto" (OpenRouter decides), "latency" or "throughput".
  let routing: String
  /// Seconds, within `timeoutRange`. For a streamed request, the longest silence allowed.
  let timeout: TimeInterval
  /// No model was chosen and the default cannot be reached, so `model` is dictation's.
  let followsDictation: Bool

  var gateway: Gateway { Gateway(model: model) }

  /// A chosen value always wins. Without a chosen model it is `defaultModel`, unless there is no
  /// OpenRouter key and dictation runs on Vercel or a local server: then the model is dictation's,
  /// and so is an unchosen timeout (a local model can need longer to load).
  ///
  /// `hasOpenRouterKey` reads the Keychain, so it is asked only when the answer matters.
  static func resolve(
    _ preferences: CommandLLMPreferences,
    dictationModel: String,
    dictationTimeout: TimeInterval,
    hasOpenRouterKey: () -> Bool
  ) -> CommandLLMSettings {
    let chosen = trimmed(preferences.model)
    let dictation = trimmed(dictationModel)
    let follows = chosen.isEmpty && Gateway(model: dictation) != .openRouter && !hasOpenRouterKey()
    let model = follows ? dictation : (chosen.isEmpty ? defaultModel : chosen)
    let routing = trimmed(preferences.routing)
    let timeout = preferences.timeout ?? (follows ? dictationTimeout : defaultTimeout)
    return CommandLLMSettings(
      model: model,
      reasoning: supported(preferences.reasoning ?? defaultReasoning, by: model),
      routing: routing.isEmpty ? defaultRouting : routing,
      timeout: min(max(timeout, timeoutRange.lowerBound), timeoutRange.upperBound),
      followsDictation: follows
    )
  }

  /// The reasoning levels that can be sent to `model`. Kimi K3.2 Flash always reasons and its
  /// lowest level is low. Asked for less (or for nothing, which means its maximum) it would
  /// refuse the request or think for much longer, so those levels are left out.
  static func reasoningLevels(for model: String) -> [OpenRouterReasoningMode] {
    guard Gateway(model: model) == .openRouter else { return OpenRouterReasoningMode.allCases }
    // A variant such as ":nitro" is the same model.
    let base = model.split(separator: ":").first.map { $0.lowercased() }
    return base == defaultModel ? [.low, .medium] : OpenRouterReasoningMode.allCases
  }

  /// `reasoning` if `model` takes it, else the default level.
  static func supported(
    _ reasoning: OpenRouterReasoningMode, by model: String
  ) -> OpenRouterReasoningMode {
    reasoningLevels(for: model).contains(reasoning) ? reasoning : defaultReasoning
  }

  private static func trimmed(_ text: String?) -> String {
    (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

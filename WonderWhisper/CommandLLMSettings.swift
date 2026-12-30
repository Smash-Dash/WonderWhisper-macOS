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
    /// The model inside the app. Nothing of the request leaves it.
    case thisMac

    init(model: String) {
      if LocalCleanupModel.isBuiltIn(model) {
        self = .thisMac
      } else if model.hasPrefix(LocalLLMServer.modelPrefix) {
        self = .localServer
      } else if model.hasPrefix(AppConfig.vercelModelPrefix) {
        self = .vercel
      } else {
        self = .openRouter
      }
    }
  }

  static let defaultModel = "openai/gpt-6.2-sol"
  static let defaultModelName = "GPT-6.2 Sol"
  static let defaultReasoning = OpenRouterReasoningMode.low
  static let defaultTimeout: TimeInterval = 10
  static let timeoutRange: ClosedRange<TimeInterval> = 5...120

  /// The stored model ID, with its `vercel:` or `local:` prefix if it has one.
  let model: String
  let reasoning: OpenRouterReasoningMode
  /// The provider sort to send: "latency" or "throughput", never "auto". Auto asks for latency,
  /// because a command waits on its first words.
  let routing: String
  /// Seconds, within `timeoutRange`. For a streamed request, the longest silence allowed.
  let timeout: TimeInterval
  /// No model was chosen and dictation does not run on OpenRouter, so `model` is dictation's.
  let followsDictation: Bool

  var gateway: Gateway { Gateway(model: model) }

  /// The same with the model inside the app, for what must not leave this Mac.
  var onThisMac: CommandLLMSettings {
    CommandLLMSettings(
      model: LocalCleanupModel.gemma.settingID, reasoning: reasoning, routing: routing,
      timeout: timeout, followsDictation: false
    )
  }

  /// A chosen value always wins. Without a chosen model it is `defaultModel`, unless dictation
  /// runs on Vercel or a local server: then the model is dictation's, saved OpenRouter key or
  /// not, so commands never move to another provider unasked. An unchosen timeout is then
  /// dictation's too (a local model can need longer to load). The model built into the app is
  /// chosen for dictation alone, so it is never followed.
  static func resolve(
    _ preferences: CommandLLMPreferences,
    dictationModel: String,
    dictationTimeout: TimeInterval
  ) -> CommandLLMSettings {
    let chosen = trimmed(preferences.model)
    let dictation = trimmed(dictationModel)
    let follows = chosen.isEmpty && Gateway(model: dictation) != .openRouter
      && !LocalCleanupModel.isBuiltIn(dictation)
    let model = follows ? dictation : (chosen.isEmpty ? defaultModel : chosen)
    let timeout = preferences.timeout ?? (follows ? dictationTimeout : defaultTimeout)
    return CommandLLMSettings(
      model: model,
      reasoning: supported(preferences.reasoning ?? defaultReasoning, by: model),
      // The length is not known yet, so this is dictation's rule for a short text.
      routing: OpenRouterLLMProvider.dictationRouting(
        preference: trimmed(preferences.routing), transcriptWords: 0
      ),
      timeout: min(max(timeout, timeoutRange.lowerBound), timeoutRange.upperBound),
      followsDictation: follows
    )
  }

  /// Models that always reason, with low as their lowest level.
  private static let alwaysReasoning: Set<String> = [defaultModel, "moonshotai/kimi-k3.2-flash"]

  /// The reasoning levels that can be sent to `model`. One that always reasons would refuse the
  /// request when asked for less than low, and think for longer when asked for nothing: that is
  /// medium for GPT-6.2 Sol and the maximum for Kimi K3.2 Flash. Those levels are left out.
  static func reasoningLevels(for model: String) -> [OpenRouterReasoningMode] {
    guard Gateway(model: model) == .openRouter else { return OpenRouterReasoningMode.allCases }
    // A variant such as ":nitro" is the same model.
    let base = model.split(separator: ":").first.map { $0.lowercased() }
    return base.map(alwaysReasoning.contains) == true
      ? [.low, .medium] : OpenRouterReasoningMode.allCases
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

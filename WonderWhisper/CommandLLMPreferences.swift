import Foundation

/// What the user has chosen for Command Mode's model, exactly as stored. Nil means "not chosen":
/// `CommandLLMSettings.resolve` then supplies the default. These keys belong to Command Mode
/// alone; dictation never reads them.
struct CommandLLMPreferences: Equatable, Sendable {
  enum Key {
    static let model = "command.llm.model"
    static let reasoning = "command.llm.reasoning"
    static let routing = "command.llm.routing"
    static let timeout = "command.llm.timeout"
    static let all: Set<String> = [model, reasoning, routing, timeout]
  }

  /// A favourite's ID, with its `vercel:` or `local:` prefix if it has one.
  var model: String?
  var reasoning: OpenRouterReasoningMode?
  /// "auto", "latency" or "throughput".
  var routing: String?
  /// Seconds.
  var timeout: TimeInterval?

  init(
    model: String? = nil,
    reasoning: OpenRouterReasoningMode? = nil,
    routing: String? = nil,
    timeout: TimeInterval? = nil
  ) {
    self.model = model
    self.reasoning = reasoning
    self.routing = routing
    self.timeout = timeout
  }

  /// Commands that ran on dictation's server stay there when dictation moves to the model inside
  /// the app, which is for dictation alone. Without this they would go to the cloud default.
  func keepingModel(
    whenDictationMovesFrom old: String, to new: String, timeout dictationTimeout: TimeInterval
  ) -> CommandLLMPreferences {
    let before = CommandLLMSettings.resolve(
      self, dictationModel: old, dictationTimeout: dictationTimeout)
    guard LocalCleanupModel.isBuiltIn(new), before.followsDictation else { return self }
    var kept = self
    kept.model = before.model
    if before.timeout != CommandLLMSettings.defaultTimeout { kept.timeout = before.timeout }
    return kept
  }

  init(defaults: UserDefaults) {
    self.init(
      model: defaults.string(forKey: Key.model),
      reasoning: defaults.string(forKey: Key.reasoning).flatMap(OpenRouterReasoningMode.init(rawValue:)),
      routing: defaults.string(forKey: Key.routing),
      timeout: defaults.object(forKey: Key.timeout) as? Double
    )
  }

  /// Writes only what differs from `old`; a value back to nil removes its key.
  func save(to defaults: UserDefaults, changedFrom old: CommandLLMPreferences) {
    func write(_ value: Any?, _ key: String) {
      if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
    if model != old.model { write(model, Key.model) }
    if reasoning != old.reasoning { write(reasoning?.rawValue, Key.reasoning) }
    if routing != old.routing { write(routing, Key.routing) }
    if timeout != old.timeout { write(timeout, Key.timeout) }
  }
}

import Foundation

/// The provider the user chose for the cleanup of dictations, per model: providers differ from
/// model to model, so a choice comes back with its model. A model without one is automatic.
struct DictationProviderChoices: Codable, Equatable, Sendable {
  struct Choice: Codable, Equatable, Sendable {
    /// OpenRouter's slug for it, such as `together` or `fireworks/ultrafast`.
    let tag: String
    /// How Settings showed it, for when OpenRouter cannot be asked.
    let name: String
  }

  static let defaultsKey = "llm.dictation.providers"

  private var choices: [String: Choice] = [:]

  init() {}

  init(defaults: UserDefaults) {
    guard let data = defaults.data(forKey: Self.defaultsKey),
          let stored = try? JSONDecoder().decode(Self.self, from: data) else { return }
    self = stored
  }

  func save(to defaults: UserDefaults) {
    guard !choices.isEmpty else { return defaults.removeObject(forKey: Self.defaultsKey) }
    if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
  }

  subscript(model: String) -> Choice? {
    get { choices[Self.key(model)] }
    set { choices[Self.key(model)] = newValue }
  }

  private static func key(_ model: String) -> String {
    model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

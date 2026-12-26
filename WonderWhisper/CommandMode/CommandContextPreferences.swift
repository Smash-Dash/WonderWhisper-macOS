import Foundation

/// What Command Mode may read and look up besides what the switches of its prompt say, as saved
/// under `UserDefaults`.
struct CommandContextPreferences: Equatable, Sendable {
  enum Key {
    static let looksUpFacts = "command.lookup.enabled"
    static let excludedApps = "command.context.excludedApps"
    static let all: Set<String> = [looksUpFacts, excludedApps]
  }

  /// On unless the user turned it off.
  var looksUpFacts = true
  /// Bundle IDs, in the order they were added.
  private(set) var excludedApps: [String] = []

  init() {}

  init(defaults: UserDefaults) {
    looksUpFacts = defaults.object(forKey: Key.looksUpFacts) as? Bool ?? true
    for bundleID in defaults.stringArray(forKey: Key.excludedApps) ?? [] { exclude(bundleID) }
  }

  mutating func exclude(_ bundleID: String) {
    let bundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !bundleID.isEmpty, !excludedApps.contains(where: {
      $0.caseInsensitiveCompare(bundleID) == .orderedSame
    }) else { return }
    excludedApps.append(bundleID)
  }

  mutating func include(_ bundleID: String) { excludedApps.removeAll { $0 == bundleID } }

  /// Writes only what differs from `old`.
  func save(to defaults: UserDefaults, changedFrom old: CommandContextPreferences) {
    if looksUpFacts != old.looksUpFacts { defaults.set(looksUpFacts, forKey: Key.looksUpFacts) }
    if excludedApps != old.excludedApps { defaults.set(excludedApps, forKey: Key.excludedApps) }
  }
}

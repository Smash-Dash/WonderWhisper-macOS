import Foundation

/// The "Learn from my changes" switch. The learning step reads it before each request, so turning
/// it off stops the next one. On until the user turns it off, and kept on this Mac.
enum CommandMemoryLearning {
  static let defaultsKey = "command.memory.learning"

  static func isOn(in defaults: UserDefaults = AppConfig.defaults) -> Bool {
    defaults.object(forKey: defaultsKey) as? Bool ?? true
  }

  static func set(_ isOn: Bool, in defaults: UserDefaults = AppConfig.defaults) {
    if !isOn { defaults.set(timesTurnedOff(in: defaults) + 1, forKey: timesTurnedOffKey) }
    defaults.set(isOn, forKey: defaultsKey)
  }

  static let timesTurnedOffKey = "command.memory.learning.timesTurnedOff"

  /// Tells an answer that was asked for before the switch was turned off, also when it is on again.
  static func timesTurnedOff(in defaults: UserDefaults = AppConfig.defaults) -> Int {
    defaults.integer(forKey: timesTurnedOffKey)
  }
}

import Foundation

/// The "Learn from my changes" switch. The learning step reads it before each request, so turning
/// it off stops the next one. On until the user turns it off, and kept on this Mac.
enum CommandMemoryLearning {
  static let defaultsKey = "command.memory.learning"

  static func isOn(in defaults: UserDefaults = AppConfig.defaults) -> Bool {
    defaults.object(forKey: defaultsKey) as? Bool ?? true
  }

  static func set(_ isOn: Bool, in defaults: UserDefaults = AppConfig.defaults) {
    defaults.set(isOn, forKey: defaultsKey)
  }
}

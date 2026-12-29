import Foundation

/// Whether this process may listen to or send system-wide input: event taps, system shortcuts,
/// global event monitors, synthetic keys, another app's menu items and pastes.
///
/// A test host, a headless launch and a self-test all run beside the user's own copy of the app.
/// If one of them heard the dictation shortcut it would record, transcribe and paste too, so none
/// may use any of it, whatever permissions macOS has given it. Every file that makes such a call
/// asks here first (`GlobalInputTests`).
enum GlobalInput {
  static let isAllowed: Bool = isAllowed(
    runsHeadless: AppConfig.runsHeadless, arguments: CommandLine.arguments
  )

  static func isAllowed(runsHeadless: Bool, arguments: [String]) -> Bool {
    !runsHeadless
      && !arguments.contains(QwenSelfTest.argument)
      && !arguments.contains(LocalCleanupSelfTest.argument)
  }
}

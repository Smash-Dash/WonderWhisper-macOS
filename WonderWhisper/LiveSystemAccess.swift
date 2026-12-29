import Foundation

/// Whether this process may work with the user's live Mac: listen to its keys (event taps, system
/// shortcuts, global event monitors), open a microphone, send keys, press another app's menu items
/// or insert text.
///
/// A test host, a headless launch and a self-test all run beside the user's own copy of the app.
/// One that heard the dictation shortcut recorded, transcribed and pasted a second text, so none
/// may do any of it, whatever permissions macOS has given it. Every file that makes such a call
/// asks here first (`LiveSystemAccessTests`).
enum LiveSystemAccess {
  /// Thrown instead of opening a microphone.
  struct Refused: LocalizedError {
    var errorDescription: String? { "Recording is off in test, headless and self-test runs." }
  }

  static let isAllowed: Bool = isAllowed(
    runsHeadless: AppConfig.runsHeadless, arguments: CommandLine.arguments
  )

  static func isAllowed(runsHeadless: Bool, arguments: [String]) -> Bool {
    !runsHeadless
      && !arguments.contains(QwenSelfTest.argument)
      && !arguments.contains(LocalCleanupSelfTest.argument)
  }

  static func requireRecording() throws {
    guard isAllowed else { throw Refused() }
  }
}

import CoreGraphics
import Foundation

/// What a dictation is about: the app and window in front when its recording started. Frozen
/// once at key-down; the paste and every context read (selection, focused field, screen
/// capture, term cache) use this one value, whatever comes to the front afterwards.
struct ContextTarget: Equatable, Sendable {
  let processIdentifier: pid_t
  let appName: String?
  let bundleID: String?
  /// The app's front window; nil when it had no ordinary window on screen, in which case
  /// nothing is read from the app and the screen is not captured.
  let window: ScreenContextWindowKey?
  /// The recording session this target belongs to.
  let sessionEpoch: Int

  var isOwnApp: Bool {
    if processIdentifier == ProcessInfo.processInfo.processIdentifier { return true }
    guard let bundleID else { return false }
    return bundleID == Bundle.main.bundleIdentifier
  }

  /// The process a paste must reach; nil when dictating into WonderWhisper itself.
  var pasteProcessIdentifier: pid_t? { isOwnApp ? nil : processIdentifier }
}

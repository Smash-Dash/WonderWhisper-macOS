import CoreGraphics
import Foundation

/// One window as the window server lists it. Two captures with equal keys saw the same window,
/// with the same title, in the same place.
struct ScreenContextWindowKey: Hashable, Sendable {
  /// Smaller windows are tooltips, status bubbles and other helpers an app keeps in front of the
  /// window being typed in.
  static let minimumSize = CGSize(width: 100, height: 60)

  var processIdentifier: pid_t
  var windowNumber: Int
  var title: String?
  var bounds: CGRect

  /// The front window of `processIdentifier`, read from the window server (no Accessibility
  /// call, so the app itself is never waited on). Nil when it has no ordinary window on screen.
  static func front(of processIdentifier: pid_t) -> ScreenContextWindowKey? {
    front(in: onScreenWindows(), processIdentifier: processIdentifier)
  }

  /// The first (frontmost) ordinary window of `processIdentifier` in a window-server listing.
  static func front(
    in windows: [[String: Any]], processIdentifier: pid_t
  ) -> ScreenContextWindowKey? {
    for window in windows {
      guard (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
            (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
            let key = ScreenContextWindowKey(listed: window),
            key.processIdentifier == processIdentifier,
            key.bounds.width >= minimumSize.width,
            key.bounds.height >= minimumSize.height else { continue }
      return key
    }
    return nil
  }

  /// Whether this window is still on screen with the same owner, title and place.
  func isUnchanged() -> Bool { Self.onScreenWindows().contains { Self(listed: $0) == self } }

  private static func onScreenWindows() -> [[String: Any]] {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    return CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
  }
}

private extension ScreenContextWindowKey {
  init?(listed window: [String: Any]) {
    guard let owner = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
          let number = (window[kCGWindowNumber as String] as? NSNumber)?.intValue else { return nil }
    var bounds = CGRect.zero
    if let dictionary = window[kCGWindowBounds as String] as? NSDictionary,
       let rect = CGRect(dictionaryRepresentation: dictionary) {
      bounds = rect
    }
    self.init(
      processIdentifier: owner,
      windowNumber: number,
      title: window[kCGWindowName as String] as? String,
      bounds: bounds
    )
  }
}

/// The screen terms of the last capture, kept for a few seconds. A second dictation into the
/// same window moments later (a reply sent in two parts, a retry) reuses them instead of
/// capturing and reading the screen again. Any change of window, title, position or size, or
/// `lifetime` passing, makes the next dictation capture afresh.
final class ScreenContextTermsCache: @unchecked Sendable {
  static let defaultLifetime: TimeInterval = 15

  private let lock = NSLock()
  private var entry: (key: ScreenContextWindowKey, result: ScreenContextPreprocessingResult, storedAt: TimeInterval)?
  private let lifetime: TimeInterval
  private let now: @Sendable () -> TimeInterval

  init(
    lifetime: TimeInterval = ScreenContextTermsCache.defaultLifetime,
    clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  ) {
    self.lifetime = lifetime
    self.now = clock
  }

  func result(for key: ScreenContextWindowKey) -> ScreenContextPreprocessingResult? {
    let time = now()
    return lock.withLock {
      guard let current = entry, current.key == key, time - current.storedAt < lifetime else {
        entry = nil
        return nil
      }
      return current.result
    }
  }

  func store(_ result: ScreenContextPreprocessingResult, for key: ScreenContextWindowKey) {
    let time = now()
    lock.withLock { entry = (key, result, time) }
  }
}

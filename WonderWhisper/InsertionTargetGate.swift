import Foundation
import AppKit

/// Decides whether a dictation may be pasted, given the app that was frontmost when recording
/// started. With a target, the paste goes ahead only while that exact process is frontmost,
/// checked before delivery and again after any activation settle wait, so a target that quit,
/// refused activation or lost focus never sends the text into whatever window is in front.
/// Without a target (Paste Last, or a recording started from WonderWhisper itself) it always
/// goes ahead, as before.
///
/// The frontmost lookup, the activation and the settle wait are injected so tests can script
/// each of them; `live` uses `NSWorkspace` and the running application.
struct InsertionTargetGate {
  enum Verdict: Equatable {
    /// Paste now: there is no target, or the target is frontmost.
    case deliver
    /// A target was given but is not frontmost: paste nothing.
    case targetUnavailable
  }

  /// The process identifier of the frontmost application, if any.
  var frontmostProcessIdentifier: () -> pid_t?
  /// Brings the process to the front and waits for it; false when it is no longer running,
  /// is WonderWhisper itself, refused, or did not become frontmost in time.
  var activate: (pid_t) -> Bool
  /// Lets a freshly activated app settle before the paste.
  var settle: () -> Void

  func resolve(target: pid_t?) -> Verdict {
    guard let target else { return .deliver }
    // A target that was already frontmost needs no activation and no settle wait.
    if frontmostProcessIdentifier() != target {
      guard activate(target) else { return .targetUnavailable }
      settle()
    }
    // Checked after the settle too: focus can move to another app during the wait.
    guard frontmostProcessIdentifier() == target else { return .targetUnavailable }
    return .deliver
  }

  static var live: InsertionTargetGate {
    InsertionTargetGate(
      frontmostProcessIdentifier: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
      activate: activateLive,
      settle: { Thread.sleep(forTimeInterval: 0.08) }
    )
  }

  private static func activateLive(_ processIdentifier: pid_t) -> Bool {
    guard let app = NSRunningApplication(processIdentifier: processIdentifier),
          !app.isTerminated else {
      AppLog.insertion.warning(
        "Insertion: target app no longer running pid=\(processIdentifier, privacy: .public)"
      )
      return false
    }
    if let bundleID = Bundle.main.bundleIdentifier, app.bundleIdentifier == bundleID { return false }
    let activate = { _ = app.activate(options: []) }
    if Thread.isMainThread {
      activate()
    } else {
      DispatchQueue.main.sync { activate() }
    }
    let deadline = Date().addingTimeInterval(0.6)
    while Date() < deadline {
      if NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier {
        AppLog.insertion.log(
          "Insertion: reactivated target app \(app.bundleIdentifier ?? "?", privacy: .public) pid=\(processIdentifier, privacy: .public)"
        )
        return true
      }
      usleep(20_000)
    }
    AppLog.insertion.warning(
      "Insertion: target app did not become frontmost \(app.bundleIdentifier ?? "?", privacy: .public) pid=\(processIdentifier, privacy: .public)"
    )
    return false
  }
}

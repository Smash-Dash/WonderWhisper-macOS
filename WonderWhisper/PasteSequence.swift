import Foundation

/// The clipboard part of a paste: read the user's clipboard, put the text on it, then try each
/// paste method in order, with Command-V last. Every side effect is injected so tests can move
/// focus between any two steps.
///
/// `isOnTarget` is asked before the clipboard is read, again before it is changed, and before
/// every paste method. When it answers false the paste stops with `.targetUnavailable`: nothing
/// is sent anywhere, and a clipboard already changed is put back at once.
///
/// At most one paste is sent: the next method runs only when the one before certainly sent nothing.
struct PasteSequence {
  struct Step {
    var method: DictationPasteMethod
    /// Sends the paste.
    var run: () -> PasteAttempt
  }

  /// Whether the paste's target is still frontmost; always true without a target.
  var isOnTarget: () -> Bool
  /// Reads the user's clipboard to put back after the paste. May be slow.
  var snapshotClipboard: () -> Void
  /// Replaces the clipboard with the text to paste.
  var writeClipboard: () -> Void
  /// Puts the user's clipboard back now, after a paste that was abandoned.
  var restoreClipboard: () -> Void
  /// The paste methods to try in order, before Command-V.
  var steps: [Step]
  /// Sends Command-V; false when it could not be sent (Accessibility not trusted).
  var commandV: () -> Bool

  /// How the text was handed over, and whether the clipboard holds it (so it must be put back
  /// later). The clipboard has already been put back for `.targetUnavailable`.
  func run() -> (method: DictationPasteMethod, clipboardWritten: Bool) {
    guard isOnTarget() else { return (.targetUnavailable, false) }
    snapshotClipboard()
    // Reading the clipboard can take a while; focus may have moved meanwhile.
    guard isOnTarget() else { return (.targetUnavailable, false) }
    writeClipboard()
    for step in steps {
      guard isOnTarget() else { return abandoned() }
      switch step.run() {
      case .sent: return (step.method, true)
      case .unconfirmed: return (.unconfirmed, true)
      case .notSent: continue
      }
    }
    guard isOnTarget() else { return abandoned() }
    return (commandV() ? .cgEvent : .notTrusted, true)
  }

  private func abandoned() -> (method: DictationPasteMethod, clipboardWritten: Bool) {
    restoreClipboard()
    return (.targetUnavailable, false)
  }
}

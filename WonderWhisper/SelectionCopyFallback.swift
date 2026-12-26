import Foundation
import AppKit

/// Reads the selection of an app that does not expose it to Accessibility, by copying it to the
/// pasteboard and then putting the previous contents back.
///
/// It borrows the user's clipboard and sends keys to the frontmost app, so it keeps three rules:
/// - Once `isCancelled` answers true (the dictation it reads for is over) or `isAllowed` answers
///   false (the focus left the window, or is in a protected field) it starts nothing more: no
///   clear, no copy, no retry. It asks after the slow steps (searching the menu, reading the
///   clipboard) and right before each copy. A read stopped before its clear touches nothing;
///   one stopped after it puts the clipboard back.
/// - It clears the pasteboard only when the pasteboard is still as this read left it. A change it
///   did not make is somebody else's copy.
/// - It puts the old contents back only while the change count is still the one its own clear or
///   copy left. A later change is the user's (or another app's) and is never overwritten.
struct SelectionCopyFallback {
  var pasteboard: NSPasteboard = .general
  /// Finds the app's Copy menu item and returns what presses it (false when that failed); nil
  /// when there is none. Finding it changes nothing.
  var findCopyItem: () -> (() -> Bool)?
  var sendCommandC: () -> Void
  /// Cheap: also asked every few milliseconds while waiting.
  var isCancelled: () -> Bool
  /// Whether the target window may still be copied from. Asks the app, so only before a copy.
  var isAllowed: () -> Bool
  /// Waits for the change count to pass `base` and returns the new count, or nil when nothing
  /// changed in time. Tests replace it; the default polls (see `pollForChange`).
  var waitForChange: ((_ pasteboard: NSPasteboard, _ base: Int, _ timeout: TimeInterval) -> Int?)?

  static let firstCopyTimeout: TimeInterval = 0.35
  static let retryTimeout: TimeInterval = 0.25
  private static let pollInterval: useconds_t = 10_000

  /// The selected text, or nil when the app copied none (or the read was over first).
  func run() -> String? {
    guard !isCancelled() else { return nil }
    // Everything slow comes before the clear, so that nothing but the clear itself is between
    // the last check and the copy.
    let pressCopy = findCopyItem()
    let before = pasteboard.changeCount
    let snapshot = PasteboardSnapshot(from: pasteboard)
    guard mayCopy(), pasteboard.changeCount == before else { return nil }

    // The change count after the last change this read made or caused.
    var ours = clear()
    if let pressCopy {
      if !pressCopy(), mayCopy() { sendCommandC() }
    } else {
      sendCommandC()
    }
    var text = copiedText(ours: &ours, timeout: Self.firstCopyTimeout)

    // Some apps ignore the menu path now and then: once more with the keys.
    if text == nil, mayCopy(), pasteboard.changeCount == ours {
      ours = clear()
      sendCommandC()
      text = copiedText(ours: &ours, timeout: Self.retryTimeout)
    }

    if pasteboard.changeCount == ours { snapshot.restore(to: pasteboard) }
    return text
  }

  /// What pressing the app's Copy menu item says about its selection.
  enum Answer: Sendable {
    case something
    case nothing
    /// There is no such item, it could not be pressed, or this was not the moment to do it.
    case unknown
  }

  /// Whether anything is selected, of whatever kind, without a look at what it is. No keys are
  /// sent for this.
  func probe() -> Answer {
    guard !isCancelled(), let pressCopy = findCopyItem() else { return .unknown }
    let before = pasteboard.changeCount
    let snapshot = PasteboardSnapshot(from: pasteboard)
    guard mayCopy(), pasteboard.changeCount == before else { return .unknown }
    let cleared = clear()
    let isPressed = pressCopy()
    let wait = waitForChange ?? pollForChange
    let copied = isPressed ? wait(pasteboard, cleared, Self.firstCopyTimeout) : nil
    if pasteboard.changeCount == copied ?? cleared { snapshot.restore(to: pasteboard) }
    if copied != nil { return .something }
    return isPressed && !isCancelled() ? .nothing : .unknown
  }

  /// The cancellation is asked again last, because `isAllowed` can wait on a slow app.
  private func mayCopy() -> Bool { !isCancelled() && isAllowed() && !isCancelled() }

  private func clear() -> Int {
    pasteboard.clearContents()
    return pasteboard.changeCount
  }

  /// The text the copy put on the pasteboard. `ours` moves to the copy's change count when one
  /// arrived. Text is only trusted when the pasteboard did not change again while it was read.
  private func copiedText(ours: inout Int, timeout: TimeInterval) -> String? {
    let wait = waitForChange ?? pollForChange
    guard let copied = wait(pasteboard, ours, timeout) else { return nil }
    ours = copied
    guard let text = Self.readString(from: pasteboard),
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          pasteboard.changeCount == copied else { return nil }
    return text
  }

  /// Polls every 10 ms, stopping early once cancelled. After the first change it looks once
  /// more a poll later, so an app that writes its copy in two steps is read whole.
  private func pollForChange(_ pasteboard: NSPasteboard, since base: Int, timeout: TimeInterval) -> Int? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline, !isCancelled() {
      if pasteboard.changeCount > base {
        usleep(Self.pollInterval)
        return pasteboard.changeCount
      }
      usleep(Self.pollInterval)
    }
    return nil
  }

  /// Plain text first, then the text of rich text.
  static func readString(from pasteboard: NSPasteboard) -> String? {
    guard pasteboard.pasteboardItems?.isEmpty == false else { return nil }
    if let string = pasteboard.string(forType: .string), !string.isEmpty { return string }
    if let rtfData = pasteboard.data(forType: .rtf),
       let attributed = try? NSAttributedString(
        data: rtfData,
        options: [.documentType: NSAttributedString.DocumentType.rtf],
        documentAttributes: nil
       ) {
      let text = attributed.string
      if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
    }
    return nil
  }
}

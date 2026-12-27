import AppKit
@testable import WonderWhisper

/// Another app's window, a mouse, a keyboard and a clock moved by hand. Nothing is posted and no
/// key is claimed.
@MainActor
final class CommandAppClicksDesk {
  private(set) var clicks: CommandAppClicks!
  private(set) var returns = 0
  private(set) var now: TimeInterval = 0
  var isSecureInputOn = false
  var canClaimReturn = true
  private var isButtonDown = false
  private var due: (time: TimeInterval, act: @MainActor () -> Void, id: Int)?
  private var timers = 0
  private var claimed: (@MainActor () -> Void)?
  /// Of this desk only, so that no window of another test counts.
  private let windows = NotificationCenter()
  private let apps = NotificationCenter()

  var isReturnClaimed: Bool { claimed != nil }

  init() {
    clicks = CommandAppClicks(
      isButtonDown: { [unowned self] in isButtonDown },
      isSecureInputOn: { [unowned self] in isSecureInputOn },
      timer: { [unowned self] time, act in
        timers += 1
        let id = timers
        due = (now + time, act, id)
        return { [weak self] in if self?.due?.id == id { self?.due = nil } }
      },
      returnKey: { [unowned self] press in
        guard canClaimReturn else { return nil }
        claimed = press
        return { [weak self] in self?.claimed = nil }
      },
      windows: windows, apps: apps
    )
  }

  func start() { clicks.start { [unowned self] in returns += 1 } }
  /// Nobody keeps the clicks any more, and nobody has stopped them.
  func letGo() { clicks = nil }

  func pass(_ time: TimeInterval) {
    let end = now + time
    while let next = due, next.time <= end + 1e-9 {
      now = max(now, next.time)
      due = nil
      next.act()
    }
    now = end
  }

  func press() {
    isButtonDown = true
    clicks.receive(.mouseDown)
  }
  func release() { isButtonDown = false }
  /// Clicks that begin `every` seconds apart. Ends with the last release.
  func click(times: Int = 1, every: TimeInterval = 0.2) {
    for time in 1...times {
      press()
      pass(0.06)
      release()
      if time < times { pass(every - 0.06) }
    }
  }
  /// The panel, or another window of WonderWhisper, gets the keyboard.
  func ownWindowGetsTheKeyboard() {
    windows.post(name: NSWindow.didBecomeKeyNotification, object: nil)
  }
  func quit() { windows.post(name: NSApplication.willTerminateNotification, object: nil) }
  func appComesToTheFront() {
    apps.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
  }
  /// The app gets the key when it is not claimed.
  @discardableResult func pressReturn() -> Bool {
    guard let claimed else {
      clicks.receive(.otherKey)
      return false
    }
    claimed()
    return true
  }
}

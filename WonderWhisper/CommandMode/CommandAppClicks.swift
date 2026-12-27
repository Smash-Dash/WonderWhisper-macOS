import AppKit
import Carbon.HIToolbox

/// While the panel asks for a place, a click into another app is the answer: from then on Return
/// belongs to the panel and pastes there. The keyboard itself stays with the app, whatever is
/// typed, and the panel never takes it back because of a click.
///
/// The claim on Return ends as soon as it could be meant for something else: a key that is no part
/// of selecting, a password, a window of WonderWhisper, a dictation, or another app in front. The
/// next click elsewhere makes a new one.
@MainActor
final class CommandAppClicks {
  enum Event: Equatable {
    /// The left mouse button went down in another app.
    case mouseDown
    /// A key that moves or widens a selection.
    case selectingKey
    case otherKey
    /// A window of WonderWhisper got the keyboard, a click or a key.
    case ownWindow
    /// Another app came to the front.
    case otherApp

    init(key event: NSEvent) {
      let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
      let isSelectAll = modifiers == [.command]
        && event.charactersIgnoringModifiers?.lowercased() == "a"
      self = isSelectAll || Self.moving.contains(Int(event.keyCode)) ? .selectingKey : .otherKey
    }

    private static let moving: Set<Int> = [
      kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
      kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown
    ]
  }

  /// Calls back after a time, unless what it returns is called before.
  typealias Timer = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
  /// Catches Return in every app until what it returns is called or let go. Nil when it cannot.
  typealias ReturnKey = @MainActor (@escaping @MainActor () -> Void) -> (() -> Void)?

  /// A click takes effect a moment later: only then the app is in front, and a password field has
  /// turned secure input on. So it is looked at this often after each one.
  static let looks = 5
  static let lookInterval: TimeInterval = 0.1

  private let isButtonDown: () -> Bool
  /// On while a password is typed. The system then tells nobody of the keys.
  private let isSecureInputOn: () -> Bool
  private let timer: Timer
  private let returnKey: ReturnKey
  /// Tells which window got the keyboard, and that the app quits.
  private let windows: NotificationCenter
  /// Tells which app came to the front.
  private let apps: NotificationCenter

  private var monitors: [Any] = []
  private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
  private var onReturn: (() -> Void)?
  private var releaseReturn: (() -> Void)?
  private var cancelLook: (() -> Void)?

  init(
    isButtonDown: @escaping () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 },
    isSecureInputOn: @escaping () -> Bool = { IsSecureEventInputEnabled() },
    timer: @escaping Timer = CommandAppClicks.wait,
    returnKey: @escaping ReturnKey = CommandReturnKey.claim,
    windows: NotificationCenter = .default,
    apps: NotificationCenter = NSWorkspace.shared.notificationCenter
  ) {
    self.isButtonDown = isButtonDown
    self.isSecureInputOn = isSecureInputOn
    self.timer = timer
    self.returnKey = returnKey
    self.windows = windows
    self.apps = apps
  }

  deinit {
    monitors.forEach(NSEvent.removeMonitor)
    for (center, token) in observers { center.removeObserver(token) }
    cancelLook?()
    releaseReturn?()
  }

  /// Follows the clicks until `stop`. `onReturn`: Return was pressed after one.
  func start(onReturn: @escaping () -> Void) {
    guard self.onReturn == nil else { return }
    self.onReturn = onReturn
    observe(NSWindow.didBecomeKeyNotification, in: windows) { $0.receive(.ownWindow) }
    observe(NSApplication.willTerminateNotification, in: windows) { $0.stop() }
    observe(NSWorkspace.didActivateApplicationNotification, in: apps) { $0.receive(.otherApp) }
    guard !AppConfig.runsHeadless else { return }
    // The first two only tell of events that went to other apps, and cannot hold any back.
    monitors = [
      NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
        MainActor.assumeIsolated { self?.receive(.mouseDown) }
      },
      NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
        MainActor.assumeIsolated { self?.receive(Event(key: event)) }
      },
      NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
        MainActor.assumeIsolated { self?.receive(.ownWindow) }
        return event
      }
    ].compactMap { $0 }
  }

  func stop() {
    monitors.forEach(NSEvent.removeMonitor)
    monitors = []
    for (center, token) in observers { center.removeObserver(token) }
    observers = []
    onReturn = nil
    release()
  }

  /// Gives Return back until the next click.
  func release() {
    cancelLook?()
    cancelLook = nil
    releaseReturn?()
    releaseReturn = nil
  }

  func receive(_ event: Event) {
    guard onReturn != nil else { return }
    switch event {
    case .mouseDown:
      guard !isSecureInputOn() else { return release() }
      if releaseReturn == nil { releaseReturn = returnKey { [weak self] in self?.returnPressed() } }
      if releaseReturn != nil { look(times: Self.looks) }
    case .selectingKey: break
    case .otherKey, .ownWindow: release()
    case .otherApp:
      // While it is looked at, this is the app that was clicked.
      if cancelLook == nil { release() }
    }
  }

  private func look(times: Int) {
    cancelLook?()
    cancelLook = timer(Self.lookInterval) { [weak self] in
      guard let self else { return }
      cancelLook = nil
      if isSecureInputOn() {
        release()
      } else if times > 1 {
        look(times: times - 1)
      }
    }
  }

  private func returnPressed() {
    guard releaseReturn != nil else { return }
    guard !isSecureInputOn() else { return release() }
    // In the middle of a drag nobody knows yet what will be selected.
    if !isButtonDown() { onReturn?() }
  }

  private func observe(
    _ name: Notification.Name, in center: NotificationCenter,
    _ act: @escaping @MainActor (CommandAppClicks) -> Void
  ) {
    let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
      MainActor.assumeIsolated { if let self { act(self) } }
    }
    observers.append((center, token))
  }

  private static func wait(
    _ time: TimeInterval, then act: @escaping @MainActor () -> Void
  ) -> () -> Void {
    let task = Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(time * 1_000_000_000))
      if !Task.isCancelled { act() }
    }
    return { task.cancel() }
  }
}

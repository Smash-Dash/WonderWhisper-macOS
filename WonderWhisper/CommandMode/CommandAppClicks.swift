import AppKit
import Carbon.HIToolbox

/// While the panel asks for a place, a click into another app is the answer: from then on Return
/// belongs to the panel and pastes there. The keyboard itself stays with the app, whatever is
/// typed, and the panel never takes it back because of a click.
///
/// The claim on Return ends as soon as it could be meant for something else: a key that is no part
/// of selecting, a password, a window of WonderWhisper, a dictation, or another app in front. It
/// also ends by itself some time after the last sign of selecting, because not everything shows:
/// another Space, or the same app after the Mac was locked. The next click elsewhere makes a new
/// one.
@MainActor
final class CommandAppClicks {
  enum Event: Equatable {
    /// The left mouse button went down in another app: the one that owns the window, if known.
    case mouseDown(pid_t?)
    /// A key that moves or widens a selection.
    case selectingKey
    case otherKey
    /// A window of WonderWhisper got the keyboard, a click or a key.
    case ownWindow
    /// An app came to the front.
    case otherApp(pid_t?)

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

  /// How long Return is claimed after the last click or key that selects.
  static let claimTime: TimeInterval = 30
  /// How often it is looked at whether the claim still holds: nobody tells of secure input.
  static let lookInterval: TimeInterval = 0.1
  /// A click brings its app to the front a moment later, within this many looks.
  static let looksUntilInFront = 5

  private let isButtonDown: () -> Bool
  /// On while a password is typed. The system then tells nobody of the keys.
  private let isSecureInputOn: () -> Bool
  /// The app in front. The lock screen is one too.
  private let front: () -> pid_t?
  /// Goes on while the Mac sleeps.
  private let now: () -> TimeInterval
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
  /// A Return that was taken from the app and is about to be acted on.
  private var cancelPress: (() -> Void)?
  private var expires: TimeInterval = 0
  /// The app that Return is claimed in. Nil while it is not known.
  private var app: pid_t?
  private var looksLeft = 0
  private var hasComeToFront = false

  init(
    isButtonDown: @escaping () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 },
    isSecureInputOn: @escaping () -> Bool = { IsSecureEventInputEnabled() },
    front: @escaping () -> pid_t? = {
      NSWorkspace.shared.frontmostApplication?.processIdentifier
    },
    now: @escaping () -> TimeInterval = CommandAppClicks.uptimeWithSleep,
    timer: @escaping Timer = CommandAppClicks.wait,
    returnKey: @escaping ReturnKey = CommandReturnKey.claim,
    windows: NotificationCenter = .default,
    apps: NotificationCenter = NSWorkspace.shared.notificationCenter
  ) {
    self.isButtonDown = isButtonDown
    self.isSecureInputOn = isSecureInputOn
    self.front = front
    self.now = now
    self.timer = timer
    self.returnKey = returnKey
    self.windows = windows
    self.apps = apps
  }

  deinit {
    monitors.forEach(NSEvent.removeMonitor)
    for (center, token) in observers { center.removeObserver(token) }
    cancelLook?()
    cancelPress?()
    releaseReturn?()
  }

  /// Follows the clicks until `stop`. `onReturn`: Return was pressed after one.
  func start(onReturn: @escaping () -> Void) {
    guard self.onReturn == nil else { return }
    self.onReturn = onReturn
    observe(NSWindow.didBecomeKeyNotification, in: windows) { clicks, _ in
      clicks.receive(.ownWindow)
    }
    observe(NSApplication.willTerminateNotification, in: windows) { clicks, _ in clicks.stop() }
    observe(NSWorkspace.didActivateApplicationNotification, in: apps) { clicks, app in
      clicks.receive(.otherApp(app ?? clicks.front()))
    }
    guard !AppConfig.runsHeadless else { return }
    // The first two only tell of events that went to other apps, and cannot hold any back.
    monitors = [
      NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
        MainActor.assumeIsolated { self?.receive(.mouseDown(Self.owner(of: event))) }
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
    cancelPress?()
    cancelPress = nil
    giveBack()
  }

  /// A Return that was taken before still counts.
  private func giveBack() {
    cancelLook?()
    cancelLook = nil
    releaseReturn?()
    releaseReturn = nil
  }

  func receive(_ event: Event) {
    guard onReturn != nil else { return }
    switch event {
    case .mouseDown(let owner):
      guard !isSecureInputOn() else { return release() }
      if releaseReturn == nil { releaseReturn = returnKey { [weak self] in self?.returnPressed() } }
      guard releaseReturn != nil else { return }
      expires = now() + Self.claimTime
      app = owner
      looksLeft = Self.looksUntilInFront
      hasComeToFront = false
      look()
    case .selectingKey: if now() < expires { expires = now() + Self.claimTime }
    case .otherKey: giveBack()
    case .ownWindow: release()
    case .otherApp(let front):
      // The click itself brings one app to the front: its own, if that is known.
      if app == nil, looksLeft > 0, !hasComeToFront {
        hasComeToFront = true
      } else if app == nil || front != app {
        release()
      }
    }
  }

  private func look() {
    cancelLook?()
    cancelLook = timer(Self.lookInterval) { [weak self] in
      guard let self else { return }
      cancelLook = nil
      if looksLeft > 0 {
        looksLeft -= 1
        // From now on it is the one that is there. A click on a palette brings none forward.
        if looksLeft == 0 { app = front() }
      }
      if isClaimOver || (looksLeft == 0 && front() != app) { release() } else { look() }
    }
  }

  private var isClaimOver: Bool { now() >= expires || isSecureInputOn() }

  /// The system calls this while it handles the key, so the claim must not be given back in here.
  private func returnPressed() {
    guard releaseReturn != nil, cancelPress == nil else { return }
    let isForPanel = !isClaimOver && (app == nil || front() == app)
    // In the middle of a drag nobody knows yet what will be selected.
    if isForPanel, isButtonDown() { return }
    cancelPress = timer(0) { [weak self] in
      guard let self else { return }
      cancelPress = nil
      if isForPanel { onReturn?() } else { release() }
    }
  }

  private func observe(
    _ name: Notification.Name, in center: NotificationCenter,
    _ act: @escaping @MainActor (CommandAppClicks, _ app: pid_t?) -> Void
  ) {
    let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      let pid = app?.processIdentifier
      MainActor.assumeIsolated { if let self { act(self, pid) } }
    }
    observers.append((center, token))
  }

  /// The app whose window was clicked. The system has written the window into the event.
  private static func owner(of event: NSEvent) -> pid_t? {
    let window = event.cgEvent?.getIntegerValueField(
      .mouseEventWindowUnderMousePointerThatCanHandleThisEvent
    )
    guard let window, let number = CGWindowID(exactly: window), number > 0 else { return nil }
    let found = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[CFString: Any]]
    return found?.first?[kCGWindowOwnerPID] as? pid_t
  }

  nonisolated private static let started = ContinuousClock.now
  nonisolated private static func uptimeWithSleep() -> TimeInterval {
    (ContinuousClock.now - started) / .seconds(1)
  }

  private static func wait(
    _ time: TimeInterval, then act: @escaping @MainActor () -> Void
  ) -> () -> Void {
    let task = Task { @MainActor in
      try? await Task.sleep(for: .seconds(time), clock: .continuous)
      if !Task.isCancelled { act() }
    }
    return { task.cancel() }
  }
}

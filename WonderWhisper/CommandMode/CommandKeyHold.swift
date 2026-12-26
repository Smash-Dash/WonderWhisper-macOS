import AppKit
import CoreGraphics
import Foundation

/// Keeps the keyboard from every app for the moment a Command paste needs, so that a Tab typed
/// right after Return cannot move the focus before the text is in. An event tap like the one the
/// shortcuts use, so it needs no other permission; it exists only for these milliseconds. The
/// keys go on when the paste says so and at the latest after `limit`, whatever the paste and the
/// main thread are doing by then.
final class CommandKeyHold: @unchecked Sendable {
  private static let limit: TimeInterval = 1.5
  /// How long the marker may take to come round before the keys are sent on without it.
  private static let markerLimit: TimeInterval = 0.25
  /// A tap that is switched off can still hold events in its queue.
  private static let afterlife: TimeInterval = 0.5
  @MainActor private static var current: CommandKeyHold?

  private let keys = CommandHeldKeys()
  private let started = DictationClock.now()
  private let lock = NSLock()
  private var releasedAt: TimeInterval?
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var isDone = false
  private var tap: CFMachPort?
  /// Only on the tap's thread: whether an event from this process belongs to the paste.
  private var paste: [Int64: Bool] = [Int64(getpid()): true]

  /// Holds from now on. What it returns lets go and waits until every key has been sent on.
  /// Without the Accessibility permission nothing is held, and there is no paste either.
  @MainActor static func begin() -> @Sendable () async -> Void {
    guard !AppConfig.runsHeadless, AXIsProcessTrusted() else { return {} }
    let hold = CommandKeyHold()
    guard hold.install() else { return {} }
    current = hold
    let monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.keyDown, .keyUp, .flagsChanged]
    ) { hold.takeFromQueue($0) }
    Task {
      await hold.ended()
      if let monitor { NSEvent.removeMonitor(monitor) }
      if current === hold { current = nil }
    }
    return {
      hold.release()
      await hold.ended()
    }
  }

  /// Sends on what is held right away.
  @MainActor static func endForQuit() {
    current?.sendOn()
  }

  private static let send: (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }

  private func install() -> Bool {
    let mask = [CGEventType.keyDown, .keyUp, .flagsChanged]
      .reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
    let callback: CGEventTapCallBack = { proxy, type, event, info in
      guard let info else { return Unmanaged.passUnretained(event) }
      let hold = Unmanaged<CommandKeyHold>.fromOpaque(info).takeUnretainedValue()
      return hold.takes(type, event, proxy) ? nil : Unmanaged.passUnretained(event)
    }
    guard let tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
      eventsOfInterest: mask, callback: callback,
      userInfo: Unmanaged.passUnretained(self).toOpaque()
    ) else {
      AppLog.insertion.error("Command paste: keys cannot be held")
      return false
    }
    guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
      CFMachPortInvalidate(tap)
      return false
    }
    lock.withLock { self.tap = tap }
    // The thread keeps this alive for as long as the tap points at it.
    let thread = Thread { self.follow(tap, source) }
    thread.name = "Command key hold"
    thread.qualityOfService = .userInteractive
    thread.start()
    return true
  }

  private func takes(_ type: CGEventType, _ event: CGEvent, _ proxy: CGEventTapProxy) -> Bool {
    guard type != .tapDisabledByTimeout, type != .tapDisabledByUserInput else {
      // Nothing more comes through here, so nothing may wait here either.
      keys.finish(Self.send)
      return false
    }
    let source = event.getIntegerValueField(.eventSourceUnixProcessID)
    return keys.take(type, event, isOurs: isPaste(source)) { $0.tapPostEvent(proxy) }
  }

  /// Command-V comes from WonderWhisper itself or from System Events.
  private func isPaste(_ process: Int64) -> Bool {
    guard process > 0 else { return false }
    if let known = paste[process] { return known }
    let app = NSRunningApplication(processIdentifier: pid_t(process))
    let isSystemEvents = app?.bundleIdentifier == "com.apple.systemevents"
    paste[process] = isSystemEvents
    return isSystemEvents
  }

  /// A key that WonderWhisper had already been given when the hold began.
  private func takeFromQueue(_ event: NSEvent) -> NSEvent? {
    guard let copy = event.cgEvent else { return event }
    return keys.insert(copy.type, copy) ? nil : event
  }

  private func release() {
    let isFirst = lock.withLock { () -> Bool in
      guard releasedAt == nil else { return false }
      releasedAt = DictationClock.now()
      return true
    }
    if isFirst { CommandHeldKeys.makeMarker().map(Self.send) }
  }

  /// Sends the keys on from outside the tap. It is switched off first: a key that waits in it
  /// while the ones after it pass by would arrive last.
  private func sendOn() {
    if let tap = lock.withLock({ tap }) { CGEvent.tapEnable(tap: tap, enable: false) }
    keys.finish(Self.send)
  }

  /// Runs the tap on its own thread until the keys are out.
  private func follow(_ tap: CFMachPort, _ source: CFRunLoopSource) {
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
    while !keys.isOver {
      CFRunLoopRunInMode(.defaultMode, 0.01, true)
      let now = DictationClock.now()
      if now > started + Self.limit { release() }
      if let releasedAt = lock.withLock({ releasedAt }), now > releasedAt + Self.markerLimit {
        AppLog.insertion.error("Command paste: the held keys were sent on without the marker")
        sendOn()
      }
    }
    CGEvent.tapEnable(tap: tap, enable: false)
    let ms = Int((DictationClock.now() - started) * 1000)
    let events = keys.total
    AppLog.insertion.log(
      "Command paste held keys ms=\(ms, privacy: .public) events=\(events, privacy: .public)"
    )
    let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      isDone = true
      defer { waiting = [] }
      return waiting
    }
    all.forEach { $0.resume() }
    let end = DictationClock.now() + Self.afterlife
    while DictationClock.now() < end { CFRunLoopRunInMode(.defaultMode, 0.1, false) }
    CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .defaultMode)
    CFMachPortInvalidate(tap)
  }

  private func ended() async {
    await withCheckedContinuation { continuation in
      let isDone = lock.withLock { () -> Bool in
        if !self.isDone { waiting.append(continuation) }
        return self.isDone
      }
      if isDone { continuation.resume() }
    }
  }
}

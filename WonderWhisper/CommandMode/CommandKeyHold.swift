import AppKit
import CoreGraphics
import Foundation

/// The keys kept from every app while a paste is under way.
struct CommandKeysHeld: Sendable {
  /// False once they are no longer sure to stay until the text is in: a paste must not start.
  var mayPaste: @Sendable () -> Bool
  /// Hands them over in order and returns once that is done.
  var handOver: @Sendable () async -> Void

  /// Without the Accessibility permission nothing is held, and nothing can be pasted either.
  static let none = CommandKeysHeld(mayPaste: { true }, handOver: {})
}

/// Keeps the keyboard from every app for the moment a Command paste needs, so that a Tab typed
/// right after Return cannot move the focus before the text is in. An event tap like the one the
/// shortcuts use, so it needs no other permission; it exists only for these milliseconds. It
/// comes after the taps of the shortcuts: they see every key once and when it is typed, and a
/// key that still waits in one of them cannot get past this. The keys go on when the paste says
/// so and at the latest after `limit`, whatever the paste and the main thread are doing by then.
final class CommandKeyHold: @unchecked Sendable {
  static let limit: TimeInterval = 1.5
  /// A paste that has not started by then could end after the keys have gone on. What is left
  /// until the marker is sent has to be enough for the paste and for seeing it in the field.
  static let pasteLimit: TimeInterval = 0.75
  /// How long the marker may take to come round before the keys are sent on without it.
  static let markerLimit: TimeInterval = 0.25
  /// How long a key may be on its way from the taps to WonderWhisper's own queue.
  private static let transit: TimeInterval = 0.004
  /// A tap that is switched off can still hold events in its queue.
  private static let afterlife: TimeInterval = 0.5
  /// After the shortcuts, whose taps are at the head.
  static let place = CGEventTapPlacement.tailAppendEventTap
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

  /// Holds from now on, until the keys are handed over.
  @MainActor static func begin() -> CommandKeysHeld {
    guard LiveSystemAccess.isAllowed, AXIsProcessTrusted() else { return .none }
    let hold = CommandKeyHold()
    guard let thread = hold.install() else { return .none }
    // From here on new events wait in the tap. The ones WonderWhisper had already been given are
    // older than all of those, so they are taken first, with those still on their way to it.
    Thread.sleep(forTimeInterval: transit)
    hold.takeQueue()
    thread.start()
    current = hold
    Task {
      await hold.ended()
      if current === hold { current = nil }
    }
    return CommandKeysHeld(
      mayPaste: { hold.mayPaste },
      handOver: {
        hold.release()
        await hold.ended()
      }
    )
  }

  /// Sends on what is held right away.
  @MainActor static func endForQuit() {
    current?.sendOn()
  }

  private static let send: (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }

  private var mayPaste: Bool {
    !keys.isOver && DictationClock.now() < started + Self.pasteLimit
  }

  /// The thread that will run the tap, not yet started.
  private func install() -> Thread? {
    let mask = [CGEventType.keyDown, .keyUp].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
    let callback: CGEventTapCallBack = { proxy, type, event, info in
      guard let info else { return Unmanaged.passUnretained(event) }
      let hold = Unmanaged<CommandKeyHold>.fromOpaque(info).takeUnretainedValue()
      return hold.takes(type, event, proxy) ? nil : Unmanaged.passUnretained(event)
    }
    guard let tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: Self.place, options: .defaultTap,
      eventsOfInterest: mask, callback: callback,
      userInfo: Unmanaged.passUnretained(self).toOpaque()
    ) else {
      AppLog.insertion.error("Command paste: keys cannot be held")
      return nil
    }
    guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
      CFMachPortInvalidate(tap)
      return nil
    }
    lock.withLock { self.tap = tap }
    // The thread keeps this alive for as long as the tap points at it.
    let thread = Thread { self.follow(tap, source) }
    thread.name = "Command key hold"
    thread.qualityOfService = .userInteractive
    return thread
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

  @MainActor private func takeQueue() {
    while let event = NSApp.nextEvent(
      matching: [.keyDown, .keyUp], until: .distantPast, inMode: .eventTracking, dequeue: true
    ) {
      guard let event = event.cgEvent else { continue }
      // What is not taken is the release of a key that was pressed in the panel: it ends there.
      _ = keys.take(event.type, event, isOurs: false, forward: Self.send)
    }
  }

  private func release() {
    let isFirst = lock.withLock { () -> Bool in
      guard releasedAt == nil, !keys.isOver else { return false }
      releasedAt = DictationClock.now()
      return true
    }
    if isFirst { keys.makeMarker().map(Self.send) }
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
      if now > started + Self.limit - Self.markerLimit { release() }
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

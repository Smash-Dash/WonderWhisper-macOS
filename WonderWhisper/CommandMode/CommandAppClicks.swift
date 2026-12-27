import AppKit
import Carbon.HIToolbox

/// Follows the clicks into other apps while the panel asks for a place, and says when the
/// keyboard can come back to the panel: once the person has stopped clicking and selecting.
/// Earlier it would come between two clicks, or take letters typed right after one.
///
/// Return belongs to the panel from the first click on. Every other key goes to the app, and one
/// that is no part of selecting means that the person works there: the keyboard then stays with
/// the app until the next click.
@MainActor
final class CommandAppClicks {
  enum Event: Equatable {
    /// The left mouse button went down or up in another app.
    case mouse
    /// A key that moves or widens a selection.
    case selectingKey
    case otherKey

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
  /// Catches Return in every app until what it returns is called.
  typealias ReturnKey = @MainActor (@escaping @MainActor () -> Void) -> () -> Void

  /// How soon to look again while the button or Shift is held.
  private static let recheck: TimeInterval = 0.05

  /// The time in which another click still belongs to the one before, as set in System Settings.
  private let interval: () -> TimeInterval
  private let isButtonDown: () -> Bool
  /// Shift is held between the two clicks that select what is between them.
  private let isShiftDown: () -> Bool
  private let timer: Timer
  private let returnKey: ReturnKey

  private var monitors: [Any] = []
  private var cancelTimer: (() -> Void)?
  private var releaseReturn: (() -> Void)?
  private var onSettled: (() -> Void)?
  private var onReturn: (() -> Void)?

  init(
    interval: @escaping () -> TimeInterval = { NSEvent.doubleClickInterval },
    isButtonDown: @escaping () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 },
    isShiftDown: @escaping () -> Bool = { NSEvent.modifierFlags.contains(.shift) },
    timer: @escaping Timer = CommandAppClicks.wait,
    returnKey: @escaping ReturnKey = CommandReturnKey.claim
  ) {
    self.interval = interval
    self.isButtonDown = isButtonDown
    self.isShiftDown = isShiftDown
    self.timer = timer
    self.returnKey = returnKey
  }

  /// `onSettled`: the keyboard can come back. `onReturn`: Return was pressed before it did.
  func start(onSettled: @escaping () -> Void, onReturn: @escaping () -> Void) {
    guard self.onSettled == nil else { return }
    self.onSettled = onSettled
    self.onReturn = onReturn
    guard !AppConfig.runsHeadless else { return }
    // Both only tell of events that went to other apps, and cannot hold any back.
    monitors = [
      NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] _ in
        MainActor.assumeIsolated { self?.receive(.mouse) }
      },
      NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
        MainActor.assumeIsolated { self?.receive(Event(key: event)) }
      }
    ].compactMap { $0 }
  }

  func stop() {
    monitors.forEach(NSEvent.removeMonitor)
    monitors = []
    onSettled = nil
    onReturn = nil
    finish()
  }

  func receive(_ event: Event) {
    guard onSettled != nil else { return }
    switch event {
    case .mouse:
      if releaseReturn == nil { releaseReturn = returnKey { [weak self] in self?.returnPressed() } }
      wait(interval())
    case .selectingKey:
      // Without a click before it the panel has the keyboard, or the person works in the app.
      if cancelTimer != nil { wait(interval()) }
    case .otherKey: finish()
    }
  }

  private func wait(_ time: TimeInterval) {
    cancelTimer?()
    cancelTimer = timer(time) { [weak self] in self?.timePassed() }
  }

  private func timePassed() {
    guard !isButtonDown(), !isShiftDown() else { return wait(Self.recheck) }
    finish()
    onSettled?()
  }

  private func returnPressed() {
    // In the middle of a drag nobody knows yet what will be selected.
    // One pressed just as the keyboard came back still counts: no app was given it.
    guard !isButtonDown() else { return }
    finish()
    onReturn?()
  }

  private func finish() {
    cancelTimer?()
    cancelTimer = nil
    releaseReturn?()
    releaseReturn = nil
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

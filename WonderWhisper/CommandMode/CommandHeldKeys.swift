import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// The keys typed between Return in the Command panel and the moment the text is in the app:
/// which are kept, and that each is handed over once, in the order it was typed. Knows nothing
/// of where events come from; `CommandKeyHold` connects it to the keyboard.
final class CommandHeldKeys: @unchecked Sendable {
  /// Marks the event that says "everything typed before this is in". Its place among the other
  /// events is what keeps the order: what comes before it is still kept, what comes after it
  /// finds nothing left to wait for.
  private static let marker: Int64 = 0x5757_4B48
  private static let returnKeys = [Int64(kVK_Return), Int64(kVK_ANSI_KeypadEnter)]

  private let lock = NSLock()
  private var kept: [CGEvent] = []
  /// Keys whose press is kept, so that their release is too.
  private var pressed: Set<Int64> = []
  private var droppedReturn = false
  private var over = false
  private var count = 0

  var isOver: Bool { lock.withLock { over } }
  /// How many events were kept in all.
  var total: Int { lock.withLock { count } }

  /// The event to send once the keys may go on. It has no key and never reaches an app.
  static func makeMarker() -> CGEvent? {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 0x7F, keyDown: false)
    event?.setIntegerValueField(.eventSourceUserData, value: marker)
    return event
  }

  /// True when the event must not go on to the app. `forward` sends an event on from here, ahead
  /// of everything that has not arrived yet. `isOurs`: it belongs to the paste itself.
  func take(
    _ type: CGEventType, _ event: CGEvent, isOurs: Bool, forward: (CGEvent) -> Void
  ) -> Bool {
    if event.getIntegerValueField(.eventSourceUserData) == Self.marker {
      finish(forward)
      return true
    }
    return lock.withLock { !over && !isOurs && keep(type, event) }
  }

  /// An event that reached WonderWhisper just before the keys were held. False when it is too
  /// late to keep it.
  func insert(_ type: CGEventType, _ event: CGEvent) -> Bool {
    lock.withLock { !over && keep(type, event) }
  }

  /// Sends everything on and keeps nothing more.
  func finish(_ forward: (CGEvent) -> Void) {
    let events = lock.withLock { () -> [CGEvent] in
      over = true
      defer { kept = [] }
      return kept
    }
    events.forEach(forward)
  }

  /// Only with the lock held.
  private func keep(_ type: CGEventType, _ event: CGEvent) -> Bool {
    let key = event.getIntegerValueField(.keyboardEventKeycode)
    let isReturn = Self.returnKeys.contains(key)
    switch type {
    case .keyDown:
      if isReturn, pressed.isEmpty, Self.isPlain(event) {
        // The Return that pasted, pressed twice or held. In a chat it would send the message.
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { droppedReturn = true }
        return true
      }
      pressed.insert(key)
    case .keyUp:
      if isReturn, droppedReturn {
        droppedReturn = false
        return true
      }
      // Pressed before this began, so whoever got the press gets this.
      guard pressed.contains(key) else { return false }
    case .flagsChanged: break
    default: return false
    }
    // Copied: the event itself ends when it is taken out of the stream.
    guard let copy = event.copy() else { return false }
    let place = kept.lastIndex { $0.timestamp <= copy.timestamp }.map { $0 + 1 } ?? 0
    kept.insert(copy, at: place)
    count += 1
    return true
  }

  private static func isPlain(_ event: CGEvent) -> Bool {
    event.flags.isDisjoint(with: [.maskCommand, .maskShift, .maskAlternate, .maskControl])
  }
}

import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// The keys typed between Return in the Command panel and the moment the text is in the app.
/// Knows nothing of where events come from; `CommandKeyHold` connects it to the keyboard.
///
/// What it guarantees, and `CommandHeldKeysTests` checks:
/// - A key pressed while this lasts comes out once, press and release, in the order typed, and
///   not before the end.
/// - A release whose press came before goes on at once. So do modifiers: each key carries its own.
/// - Only another plain Return is left out, with its repeats and its release, as long as nothing
///   else was typed. In a chat it would send the message.
final class CommandHeldKeys: @unchecked Sendable {
  /// Marks the event that says "everything typed before this is in". Its place among the other
  /// events is what keeps the order: what comes before it is still kept, what comes after it
  /// finds nothing left to wait for.
  private static let marker: Int64 = 0x5757_4B48
  private static let returnKeys = [Int64(kVK_Return), Int64(kVK_ANSI_KeypadEnter)]

  private let lock = NSLock()
  private var kept: [CGEvent] = []
  /// Keys whose press is kept and whose release has not come yet.
  private var pressed: Set<Int64> = []
  private var leftOut: Set<Int64> = []
  private var over = false
  private var count = 0

  var isOver: Bool { lock.withLock { over } }
  /// How many events were kept in all.
  var total: Int { lock.withLock { count } }

  /// The event to send once the keys may go on: the release of a key that keyboards no longer
  /// have, so that it means nothing if it ever reaches an app. macOS drops made-up key codes.
  static func makeMarker() -> CGEvent? {
    let event = CGEvent(
      keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_F20), keyDown: false
    )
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
    switch type {
    case .keyDown:
      if Self.returnKeys.contains(key), !pressed.contains(key) {
        // Held since before this began, or one that is left out.
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }
        if count == 0, Self.isPlain(event) {
          leftOut.insert(key)
          return true
        }
      }
      guard let copy = Self.copy(event) else { return false }
      pressed.insert(key)
      kept.append(copy)
    case .keyUp:
      if leftOut.remove(key) != nil { return true }
      // Pressed before this began, so whoever got the press gets this.
      guard pressed.contains(key), let copy = Self.copy(event) else { return false }
      pressed.remove(key)
      kept.append(copy)
    default: return false
    }
    count += 1
    return true
  }

  /// The event itself ends when it is taken out of the stream. One that was already addressed to
  /// WonderWhisper would only come back here, so it is made anew and goes to the app in front.
  private static func copy(_ event: CGEvent) -> CGEvent? {
    guard event.getIntegerValueField(.eventTargetUnixProcessID) == Int64(getpid()) else {
      return event.copy()
    }
    let key = event.getIntegerValueField(.keyboardEventKeycode)
    guard let copy = CGEvent(
      keyboardEventSource: CGEventSource(event: event), virtualKey: CGKeyCode(key),
      keyDown: event.type == .keyDown
    ) else { return nil }
    copy.flags = event.flags
    copy.timestamp = event.timestamp
    for field in [
      CGEventField.keyboardEventAutorepeat, .keyboardEventKeyboardType, .eventSourceUserData
    ] {
      copy.setIntegerValueField(field, value: event.getIntegerValueField(field))
    }
    // Text that another program sent without a key says so with key 0, which is also the letter
    // A. Everywhere else the key says it, and accents are only put together from keys.
    let text = Self.text(of: event)
    if key == 0, isPlain(event), !event.flags.contains(.maskAlphaShift), !text.isEmpty,
       text != Self.text(of: copy) {
      copy.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text)
    }
    return copy
  }

  private static func text(of event: CGEvent) -> [UniChar] {
    var length = 0
    var text = [UniChar](repeating: 0, count: 64)
    event.keyboardGetUnicodeString(
      maxStringLength: text.count, actualStringLength: &length, unicodeString: &text
    )
    return Array(text.prefix(length))
  }

  private static func isPlain(_ event: CGEvent) -> Bool {
    event.flags.isDisjoint(with: [.maskCommand, .maskShift, .maskAlternate, .maskControl])
  }
}

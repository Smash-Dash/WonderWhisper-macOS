import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import WonderWhisper

/// Keys typed while a Command draft is being pasted: none is lost, doubled or left pressed.
struct CommandHeldKeysTests {
  /// A keyboard in front of `CommandHeldKeys`, and what gets past it. Nothing is posted.
  private final class Desk {
    let keys = CommandHeldKeys()
    private(set) var delivered: [String] = []
    private var time: CGEventTimestamp = 1_000

    func event(
      _ key: Int, down: Bool, flags: CGEventFlags = [], isRepeat: Bool = false
    ) -> CGEvent? {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: down)
      event?.flags = flags
      event?.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
      time += 1_000
      event?.timestamp = time
      return event
    }

    func send(_ event: CGEvent?, isOurs: Bool = false) {
      guard let event else {
        Issue.record("No event")
        return
      }
      let isTaken = keys.take(event.type, event, isOurs: isOurs) { deliver($0) }
      if !isTaken { deliver(event) }
    }
    func type(_ codes: Int...) {
      for code in codes {
        send(event(code, down: true))
        send(event(code, down: false))
      }
    }
    func deliver(_ event: CGEvent) {
      let key = event.getIntegerValueField(.keyboardEventKeycode)
      delivered.append("\(key)\(event.type == .keyDown ? "↓" : "↑")")
    }
    func release() { send(CommandHeldKeys.makeMarker()) }
  }

  private static func strokes(_ codes: Int...) -> [String] {
    codes.flatMap { ["\($0)↓", "\($0)↑"] }
  }

  @Test func keysComeAfterThePasteInOrderAndOnce() {
    let desk = Desk()
    desk.type(kVK_Tab, kVK_ANSI_A)
    desk.send(desk.event(kVK_ANSI_V, down: true, flags: .maskCommand), isOurs: true)
    desk.send(desk.event(kVK_ANSI_V, down: false, flags: .maskCommand), isOurs: true)
    #expect(desk.delivered == Self.strokes(kVK_ANSI_V))
    // Typed after the paste said it was done, but ahead of the marker.
    desk.type(kVK_ANSI_B)
    #expect(desk.delivered.count == 2)
    desk.release()
    desk.type(kVK_ANSI_C)
    #expect(desk.keys.isOver)
    #expect(desk.keys.total == 6)
    #expect(desk.delivered == Self.strokes(
      kVK_ANSI_V, kVK_Tab, kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C
    ))
    // The marker of a paste that had been given up on in the meantime.
    desk.release()
    #expect(desk.delivered.count == 10)
  }

  @Test func theEventsAreHandedOverUnchanged() throws {
    let desk = Desk()
    let event = try #require(desk.event(kVK_ANSI_A, down: true, flags: [.maskShift, .maskCommand]))
    event.setIntegerValueField(.eventSourceUserData, value: 7)
    desk.send(event)
    var handed: [CGEvent] = []
    desk.keys.finish { handed.append($0) }
    let copy = try #require(handed.first)
    #expect(copy.flags == event.flags)
    #expect(copy.timestamp == event.timestamp)
    #expect(copy.getIntegerValueField(.eventSourceUserData) == 7)
    #expect(handed.count == 1)
  }

  /// A key the panel was given goes to the app in front, not back to the panel.
  @Test func keysAddressedToWonderWhisperAreAddressedAnew() throws {
    let desk = Desk()
    let own = Int64(getpid())
    let key = try #require(desk.event(kVK_Tab, down: true, flags: .maskShift, isRepeat: true))
    let text = try #require(desk.event(0, down: true))
    text.keyboardSetUnicodeString(stringLength: 1, unicodeString: [0x00DF])
    let modifier = try #require(desk.event(kVK_Shift, down: true, flags: .maskShift))
    modifier.type = .flagsChanged
    for event in [key, text, modifier] {
      event.setIntegerValueField(.eventTargetUnixProcessID, value: own)
      try #require(event.getIntegerValueField(.eventTargetUnixProcessID) == own)
      #expect(desk.keys.insert(event.type, event))
    }
    var handed: [CGEvent] = []
    desk.keys.finish { handed.append($0) }
    try #require(handed.count == 3)
    #expect(handed.allSatisfy { $0.getIntegerValueField(.eventTargetUnixProcessID) != own })
    #expect(handed.map(\.type) == [.keyDown, .keyDown, .flagsChanged])
    #expect(handed[0].getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Tab))
    #expect(handed[0].getIntegerValueField(.keyboardEventAutorepeat) == 1)
    #expect(handed[0].flags.contains(.maskShift))
    #expect(handed[2].flags.contains(.maskShift))
    #expect(handed.map(\.timestamp) == [key, text, modifier].map(\.timestamp))
    var length = 0
    var letters = [UniChar](repeating: 0, count: 4)
    handed[1].keyboardGetUnicodeString(
      maxStringLength: 4, actualStringLength: &length, unicodeString: &letters
    )
    #expect(letters.prefix(length) == [0x00DF])
  }

  /// macOS drops an event with a key code no keyboard has, and the hold would wait in vain.
  @Test func theMarkerIsAKeyThatMacOSPassesOn() throws {
    let marker = try #require(CommandHeldKeys.makeMarker())
    #expect(marker.type == .keyUp)
    #expect(marker.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_F20))
  }

  @Test func secondReturnIsNotTypedIntoTheApp() {
    let desk = Desk()
    // Released, pressed again, and held for a moment.
    desk.send(desk.event(kVK_Return, down: false))
    desk.send(desk.event(kVK_Return, down: true))
    desk.send(desk.event(kVK_Return, down: true, isRepeat: true))
    desk.send(desk.event(kVK_Return, down: false))
    desk.type(kVK_ANSI_KeypadEnter)
    desk.release()
    #expect(desk.delivered == ["\(kVK_Return)↑"])
  }

  @Test func returnThatFollowsAnotherKeyOrHasAModifierIsTyped() {
    let desk = Desk()
    desk.type(kVK_ANSI_A, kVK_Return)
    desk.release()
    #expect(desk.delivered == Self.strokes(kVK_ANSI_A, kVK_Return))

    let command = Desk()
    command.send(command.event(kVK_Return, down: true, flags: .maskCommand))
    command.send(command.event(kVK_Return, down: false, flags: .maskCommand))
    command.release()
    #expect(command.delivered == Self.strokes(kVK_Return))
  }

  @Test func keyPressedBeforehandIsLetGoAtOnce() {
    let desk = Desk()
    desk.send(desk.event(kVK_ANSI_Z, down: false))
    #expect(desk.delivered == ["\(kVK_ANSI_Z)↑"])
    // One pressed meanwhile is let go after its press, whenever that is.
    desk.send(desk.event(kVK_Tab, down: true))
    desk.release()
    desk.send(desk.event(kVK_Tab, down: false))
    #expect(desk.delivered == ["\(kVK_ANSI_Z)↑"] + Self.strokes(kVK_Tab))
  }

  @Test func keysThatHadReachedWonderWhisperComeFirst() throws {
    let desk = Desk()
    let early = [true, false].compactMap { desk.event(kVK_Tab, down: $0) }
    desk.type(kVK_ANSI_A)
    for event in early { #expect(desk.keys.insert(event.type, event)) }
    desk.release()
    #expect(desk.delivered == Self.strokes(kVK_Tab, kVK_ANSI_A))
    for event in early { #expect(!desk.keys.insert(event.type, event)) }
  }

  @Test func givingUpHandsOverEverythingAndKeepsNothingMore() {
    let desk = Desk()
    desk.type(kVK_Tab)
    desk.keys.finish { desk.deliver($0) }
    desk.type(kVK_ANSI_A)
    #expect(desk.delivered == Self.strokes(kVK_Tab, kVK_ANSI_A))
  }
}

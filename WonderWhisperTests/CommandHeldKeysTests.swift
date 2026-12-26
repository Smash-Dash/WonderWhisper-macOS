import AppKit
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
    func release() { send(keys.makeMarker()) }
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

  /// macOS drops the release of a key that was put together anew. So a key the panel was given is the same event in everything but its address.
  @MainActor
  @Test(arguments: [kVK_Tab, kVK_ANSI_A], [true, false])
  func aKeyThePanelWasGivenOnlyLosesItsAddress(key: Int, hasText: Bool) throws {
    let desk = Desk()
    let keyboard = try #require(CGEventSource(stateID: .hidSystemState))
    let typed = try [true, false].map { isDown in
      let event = try #require(
        CGEvent(keyboardEventSource: keyboard, virtualKey: CGKeyCode(key), keyDown: isDown)
      )
      event.timestamp = 7_000
      if hasText { event.keyboardSetUnicodeString(stringLength: 1, unicodeString: [0x00DF]) }
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(getpid()))
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 1)
      return event
    }
    typed.forEach { desk.send($0) }
    var handed: [CGEvent] = []
    desk.keys.finish { handed.append($0) }
    try #require(handed.map(\.type) == [.keyDown, .keyUp])
    let address: [CGEventField] = [.eventTargetUnixProcessID, .eventTargetProcessSerialNumber]
    for (event, copy) in zip(typed, handed) {
      #expect(address.map { copy.getIntegerValueField($0) } == [0, 0])
      #expect(copy.timestamp == event.timestamp)
      #expect(copy.flags == event.flags)
      #expect(Self.text(of: copy) == Self.text(of: event))
      for field in [
        CGEventField.keyboardEventKeycode, .keyboardEventAutorepeat, .keyboardEventKeyboardType,
        .eventSourceUnixProcessID, .eventSourceUserData, .eventSourceUserID,
        .eventSourceGroupID, .eventSourceStateID
      ] {
        #expect(
          copy.getIntegerValueField(field) == event.getIntegerValueField(field),
          "field \(field.rawValue)"
        )
      }
    }
  }

  /// A key the panel was given goes to the app in front, not back to the panel.
  @MainActor
  @Test func keysAddressedToWonderWhisperAreAddressedAnew() throws {
    let desk = Desk()
    let own = Int64(getpid())
    let key = try #require(desk.event(kVK_Tab, down: true, flags: .maskShift, isRepeat: true))
    let text = try #require(desk.event(0, down: true))
    text.keyboardSetUnicodeString(stringLength: 1, unicodeString: [0x00DF])
    for event in [key, text] {
      event.setIntegerValueField(.eventTargetUnixProcessID, value: own)
      try #require(event.getIntegerValueField(.eventTargetUnixProcessID) == own)
      desk.send(event)
    }
    var handed: [CGEvent] = []
    desk.keys.finish { handed.append($0) }
    try #require(handed.count == 2)
    #expect(desk.delivered.isEmpty)
    #expect(handed.allSatisfy { $0.getIntegerValueField(.eventTargetUnixProcessID) != own })
    #expect(handed.map(\.type) == [.keyDown, .keyDown])
    #expect(handed[0].getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Tab))
    #expect(handed[0].getIntegerValueField(.keyboardEventAutorepeat) == 1)
    #expect(handed[0].flags.contains(.maskShift))
    #expect(handed.map(\.timestamp) == [key, text].map(\.timestamp))
    #expect(Self.text(of: handed[1]) == [0x00DF])
  }

  /// Key 0 is the letter A as well. Text fixed on it would keep an accent or an input method
  /// from being put together with it.
  @MainActor
  @Test(arguments: [[], .maskAlternate, .maskControl, .maskShift, .maskAlphaShift] as [CGEventFlags])
  func theLetterAStaysAKey(flags: CGEventFlags) throws {
    let desk = Desk()
    let event = try #require(desk.event(kVK_ANSI_A, down: true, flags: flags))
    event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(getpid()))
    desk.send(event)
    var handed: [CGEvent] = []
    desk.keys.finish { handed.append($0) }
    let copy = try #require(handed.first)
    // Only a key without fixed text says something else once it is another key.
    copy.flags = []
    copy.setIntegerValueField(.keyboardEventKeycode, value: Int64(kVK_ANSI_B))
    let other = try #require(desk.event(kVK_ANSI_B, down: true))
    #expect(NSEvent(cgEvent: copy)?.characters == NSEvent(cgEvent: other)?.characters)
  }

  /// On the main thread: macOS ends a process that looks up a key's text from two at once.
  @MainActor
  private static func text(of event: CGEvent) -> [UniChar] {
    var length = 0
    var letters = [UniChar](repeating: 0, count: 4)
    event.keyboardGetUnicodeString(
      maxStringLength: 4, actualStringLength: &length, unicodeString: &letters
    )
    return Array(letters.prefix(length))
  }

  /// macOS drops an event with a key code no keyboard has, and the hold would wait in vain.
  @Test func theMarkerIsAKeyThatMacOSPassesOn() throws {
    let marker = try #require(CommandHeldKeys().makeMarker())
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

  /// Held while another key is tapped, so that it repeats after something was typed.
  @Test func aLeftOutReturnStaysLeftOutWhileItRepeats() {
    let desk = Desk()
    desk.send(desk.event(kVK_Return, down: true))
    desk.type(kVK_ANSI_A)
    desk.send(desk.event(kVK_Return, down: true, isRepeat: true))
    desk.send(desk.event(kVK_Return, down: false))
    desk.release()
    #expect(desk.delivered == Self.strokes(kVK_ANSI_A))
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

  @Test func givingUpHandsOverEverythingAndKeepsNothingMore() {
    let desk = Desk()
    desk.type(kVK_Tab)
    desk.keys.finish { desk.deliver($0) }
    desk.type(kVK_ANSI_A)
    #expect(desk.delivered == Self.strokes(kVK_Tab, kVK_ANSI_A))
  }

  /// The marker of one paste can come round when the next one is already holding keys.
  @Test func aLateMarkerDoesNotEndTheNextHold() {
    let earlier = Desk()
    let desk = Desk()
    desk.type(kVK_Tab)
    desk.send(earlier.keys.makeMarker())
    #expect(!desk.keys.isOver)
    desk.type(kVK_ANSI_A)
    #expect(desk.keys.total == 4)
    desk.release()
    #expect(desk.keys.isOver)
    #expect(desk.delivered.suffix(4) == Self.strokes(kVK_Tab, kVK_ANSI_A)[...])
  }

  /// A paste that starts at the last moment still has time to be seen before the keys go on.
  @Test func theLatestPasteIsInBeforeTheKeysGoOn() {
    let left = CommandKeyHold.limit - CommandKeyHold.markerLimit - CommandKeyHold.pasteLimit
    #expect(left >= 0.5)
    #expect(left > CommandModeController.keyWait)
    #expect(CommandModeController.keyWait >= CommandModeController.blindKeyWait)
  }

  // MARK: - With the shortcuts

  /// The app's own shortcuts and the hold, in the order in which their taps get a key.
  @MainActor
  private final class Keyboard {
    let desk = Desk()
    let shortcuts = PromptHotkeyManager(isSuppressed: { false }, installsEventTap: false)
    var started: [Date] = []
    var isHolding = false

    init(_ selection: HotkeyManager.Selection) {
      shortcuts.onPromptEvent = { [unowned self] _, phase, _ in
        MainActor.assumeIsolated { if phase == .down { started.append(Date()) } }
      }
      shortcuts.register(selection: selection, for: UUID())
    }

    func send(_ event: CGEvent?) {
      guard let event else { return }
      let isBehind = CommandKeyHold.place == .tailAppendEventTap
      if isBehind, shortcuts.handle(event.type, event: event) { return }
      if isHolding {
        let before = desk.delivered.count
        desk.send(event)
        // In front of the shortcuts, they would only get what goes on.
        if !isBehind, desk.delivered.count > before {
          _ = shortcuts.handle(event.type, event: event)
        }
      }
    }

    func modifier(_ key: Int, _ flags: CGEventFlags) {
      let event = desk.event(key, down: !flags.isEmpty, flags: flags)
      event?.type = .flagsChanged
      send(event)
    }
  }

  /// Return while a shortcut's modifier is down, which is let go while the keys are held.
  @MainActor
  @Test(arguments: [
    (HotkeyManager.Selection.fnGlobe, kVK_Function, CGEventFlags.maskSecondaryFn),
    (.rightOption, kVK_RightOption, .maskAlternate)
  ])
  func aModifierLetGoDuringTheHoldStartsNoRecording(
    selection: HotkeyManager.Selection, key: Int, flag: CGEventFlags
  ) async throws {
    let keyboard = Keyboard(selection)
    keyboard.modifier(key, flag)
    keyboard.send(keyboard.desk.event(kVK_Return, down: true, flags: flag))
    keyboard.isHolding = true
    keyboard.modifier(key, [])
    // Pressed anew, with a letter: that is a character, not the shortcut.
    keyboard.modifier(key, flag)
    keyboard.send(keyboard.desk.event(kVK_ANSI_E, down: true, flags: flag))
    keyboard.send(keyboard.desk.event(kVK_ANSI_E, down: false, flags: flag))
    try await Task.sleep(for: .milliseconds(250))
    #expect(keyboard.started.isEmpty)
    keyboard.modifier(key, [])
    keyboard.desk.release()
    #expect(keyboard.started.isEmpty)
    #expect(keyboard.desk.delivered.suffix(2) == Self.strokes(kVK_ANSI_E)[...])
  }

  // MARK: - Any order

  /// One event of a random piece of typing.
  private struct Typed {
    enum Phase: Comparable { case before, queued, held, after }
    let id: Int
    let key: Int
    let isDown: Bool
    let isRepeat: Bool
    let flags: CGEventFlags
    let phase: Phase
    var isModifier: Bool { key == kVK_Shift }
    var isReturn: Bool { key == kVK_Return || key == kVK_ANSI_KeypadEnter }
  }

  private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  /// Keys go down and up in any order, and the last one pressed repeats, as on a keyboard. The
  /// Return that pastes is the last event of `before`.
  private static func typing(_ random: inout Random) -> [Typed] {
    let keys = [
      kVK_ANSI_A, kVK_ANSI_B, kVK_Tab, kVK_Return, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Shift
    ]
    var typed: [Typed] = []
    var down: Set<Int> = []
    var last: Int?
    func add(_ key: Int, _ isDown: Bool, _ isRepeat: Bool, _ phase: Typed.Phase) {
      typed.append(Typed(
        id: typed.count + 1, key: key, isDown: isDown, isRepeat: isRepeat,
        flags: down.contains(kVK_Shift) ? .maskShift : [], phase: phase
      ))
    }
    func step(_ phase: Typed.Phase) {
      if let last, down.contains(last), last != kVK_Shift, Int.random(in: 0..<4, using: &random) == 0 {
        return add(last, true, true, phase)
      }
      guard let key = keys.randomElement(using: &random) else { return }
      if down.remove(key) != nil {
        add(key, false, false, phase)
      } else {
        down.insert(key)
        last = key
        add(key, true, false, phase)
      }
    }
    for _ in 0..<Int.random(in: 0...3, using: &random) { step(.before) }
    if down.remove(kVK_Return) != nil { add(kVK_Return, false, false, .before) }
    down.insert(kVK_Return)
    last = kVK_Return
    add(kVK_Return, true, false, .before)
    for _ in 0..<Int.random(in: 0...3, using: &random) { step(.queued) }
    for _ in 0..<Int.random(in: 0...12, using: &random) { step(.held) }
    for _ in 0..<Int.random(in: 0...4, using: &random) { step(.after) }
    return typed
  }

  /// What must become of each event, told key by key from whole strokes.
  private static func expected(_ typed: [Typed]) -> (atOnce: [Int], kept: [Int], leftOut: [Int]) {
    let during = typed.filter { $0.phase == .queued || $0.phase == .held }
    var leftOut: Set<Int> = []
    var kept: Set<Int> = []
    var firstKept = Int.max
    for event in during where event.isDown && !event.isModifier {
      let end = typed.first { $0.id > event.id && $0.key == event.key && !$0.isDown }?.id ?? .max
      let stroke = during.filter { $0.key == event.key && $0.id >= event.id && $0.id <= end }
      if leftOut.contains(event.id) || kept.contains(event.id) { continue }
      if event.isReturn, event.isRepeat {
        // Of the Return that pasted: its release is nobody's concern here.
        leftOut.formUnion(stroke.filter(\.isDown).map(\.id))
      } else if event.isReturn, event.flags.isEmpty, event.id < firstKept {
        leftOut.formUnion(stroke.map(\.id))
      } else {
        kept.formUnion(stroke.map(\.id))
        firstKept = min(firstKept, event.id)
      }
    }
    let others = typed.filter { $0.phase != .before }.map(\.id)
      .filter { !leftOut.contains($0) && !kept.contains($0) }
    return (others, kept.sorted(), leftOut.sorted())
  }

  /// However keys are typed around a paste, and whichever way the hold ends: each press and each
  /// release comes out once and in order, or belongs to the Return that is left out.
  @Test func anyTypingComesOutOnceAndInOrder() throws {
    for seed in 1...3_000 as ClosedRange<UInt64> {
      var random = Random(state: seed)
      let typed = Self.typing(&random)
      let endsByItself = Bool.random(using: &random)
      let keys = CommandHeldKeys()
      var out: [(id: Int, at: Int)] = []
      var now = 0
      func deliver(_ event: CGEvent) {
        out.append((Int(event.getIntegerValueField(.eventSourceUserData)), now))
      }
      func end() throws {
        now = Int.max
        if endsByItself {
          keys.finish(deliver)
        } else {
          let marker = try #require(keys.makeMarker())
          #expect(keys.take(.keyUp, marker, isOurs: false, forward: deliver))
        }
      }
      for item in typed where item.phase != .before {
        if item.phase == .after, !keys.isOver { try end() }
        let event = try #require(CGEvent(
          keyboardEventSource: nil, virtualKey: CGKeyCode(item.key), keyDown: item.isDown
        ))
        if item.isModifier { event.type = .flagsChanged }
        event.flags = item.flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: item.isRepeat ? 1 : 0)
        event.setIntegerValueField(.eventSourceUserData, value: Int64(item.id))
        if item.phase == .queued {
          event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(getpid()))
        }
        now = item.id
        if !keys.take(event.type, event, isOurs: false, forward: deliver) { deliver(event) }
      }
      if !keys.isOver { try end() }

      let (atOnce, kept, leftOut) = Self.expected(typed)
      let story: Comment = "seed \(seed): \(typed)"
      try #require(out.filter { $0.at == .max }.map(\.id) == kept, story)
      try #require(out.filter { $0.at != .max }.map(\.id) == atOnce, story)
      try #require(out.allSatisfy { $0.at == .max || $0.at == $0.id }, story)
      try #require(kept.count + atOnce.count + leftOut.count == typed.count { $0.phase != .before })
      // Nothing is left pressed that was let go.
      for key in Set(typed.map(\.key)) where key != kVK_Shift {
        let last = typed.last { $0.key == key }
        guard last?.isDown == false else { continue }
        let sent = out.last { item in typed.contains { $0.id == item.id && $0.key == key } }
        try #require(sent.map { item in typed[item.id - 1].isDown } != true, story)
      }
    }
  }
}

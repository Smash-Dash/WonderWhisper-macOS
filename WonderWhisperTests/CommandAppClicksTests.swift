import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import WonderWhisper

/// Another app's window, a mouse, a keyboard and a clock moved by hand. Nothing is posted and no
/// key is claimed.
@MainActor
final class CommandAppClicksDesk {
  /// The double-click time of this Mac.
  static let interval: TimeInterval = 0.8

  private(set) var clicks: CommandAppClicks!
  private(set) var settled: [TimeInterval] = []
  private(set) var returns = 0
  private(set) var now: TimeInterval = 0
  var isShiftDown = false
  private var isButtonDown = false
  private var due: (time: TimeInterval, act: @MainActor () -> Void, id: Int)?
  private var timers = 0
  private var claimed: (@MainActor () -> Void)?

  var isReturnClaimed: Bool { claimed != nil }

  init() {
    clicks = CommandAppClicks(
      interval: { Self.interval },
      isButtonDown: { [unowned self] in isButtonDown },
      isShiftDown: { [unowned self] in isShiftDown },
      timer: { [unowned self] time, act in
        timers += 1
        let id = timers
        due = (now + time, act, id)
        return { [weak self] in if self?.due?.id == id { self?.due = nil } }
      },
      returnKey: { [unowned self] press in
        claimed = press
        return { [weak self] in self?.claimed = nil }
      }
    )
  }

  func start() {
    clicks.start(
      onSettled: { [unowned self] in settled.append(now) },
      onReturn: { [unowned self] in returns += 1 }
    )
  }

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
    clicks.receive(.mouse)
  }
  func release() {
    isButtonDown = false
    clicks.receive(.mouse)
  }
  /// Clicks that begin `every` seconds apart. Ends with the last release.
  func click(times: Int = 1, every: TimeInterval = 0.2) {
    for time in 1...times {
      press()
      pass(0.06)
      release()
      if time < times { pass(every - 0.06) }
    }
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

@MainActor
struct CommandAppClicksTests {
  private typealias Desk = CommandAppClicksDesk

  private static func desk() -> Desk {
    let desk = Desk()
    desk.start()
    return desk
  }

  /// `act` is one way to select; the keyboard comes back once, a double-click time after it.
  private static func expectOneReturn(
    _ name: String, sourceLocation: SourceLocation = #_sourceLocation, _ act: (Desk) -> Void
  ) {
    let desk = desk()
    act(desk)
    #expect(desk.settled.isEmpty, "\(name): too early", sourceLocation: sourceLocation)
    let end = desk.now
    desk.pass(10)
    #expect(desk.settled.count == 1, "\(name)", sourceLocation: sourceLocation)
    #expect(
      desk.settled.allSatisfy { $0 >= end && $0 <= end + Desk.interval + 0.06 }, "\(name)",
      sourceLocation: sourceLocation
    )
    #expect(!desk.isReturnClaimed, "\(name)", sourceLocation: sourceLocation)
  }

  @Test func theKeyboardComesBackOnceTheClickingIsOver() {
    Self.expectOneReturn("click") { $0.click() }
    Self.expectOneReturn("double click") { $0.click(times: 2) }
    Self.expectOneReturn("triple click") { $0.click(times: 3) }
    Self.expectOneReturn("as slow as a double click can be") {
      $0.click(times: 3, every: Desk.interval)
    }
    Self.expectOneReturn("long drag") { desk in
      desk.press()
      desk.pass(5)
      desk.release()
    }
    Self.expectOneReturn("double click held and dragged") { desk in
      desk.click()
      desk.pass(0.1)
      desk.press()
      desk.pass(3)
      desk.release()
    }
    Self.expectOneReturn("Shift held from one click to the next") { desk in
      desk.isShiftDown = true
      desk.click()
      desk.pass(4)
      desk.click()
      desk.isShiftDown = false
    }
    Self.expectOneReturn("click, then Command-A or Shift and an arrow") { desk in
      desk.click()
      desk.pass(0.5)
      desk.clicks.receive(.selectingKey)
      desk.pass(0.5)
      desk.clicks.receive(.selectingKey)
    }
  }

  @Test func returnRightAfterAClickReachesThePanel() {
    for times in 1...3 {
      let desk = Self.desk()
      #expect(!desk.isReturnClaimed)
      desk.click(times: times)
      desk.pass(0.02)
      #expect(desk.pressReturn() && desk.returns == 1)
      // It is given back at once, and the keyboard has come with it.
      #expect(!desk.isReturnClaimed)
      desk.pass(10)
      #expect(desk.settled.isEmpty && desk.returns == 1)
    }
  }

  @Test func returnDoesNothingWhileTheButtonIsHeld() {
    let desk = Self.desk()
    desk.press()
    desk.pass(1)
    #expect(desk.pressReturn() && desk.returns == 0)
    desk.release()
    #expect(desk.pressReturn() && desk.returns == 1)
  }

  @Test func whoTypesInTheAppKeepsTheKeyboardThere() {
    let desk = Self.desk()
    desk.click()
    desk.pass(0.3)
    desk.clicks.receive(.otherKey)
    #expect(!desk.isReturnClaimed)
    desk.pass(10)
    #expect(!desk.pressReturn())
    desk.clicks.receive(.selectingKey)
    desk.pass(10)
    #expect(desk.settled.isEmpty && desk.returns == 0)
    // The next click asks for the place again.
    desk.click()
    desk.pass(Desk.interval)
    #expect(desk.settled.count == 1)
  }

  @Test func nothingIsLeftClaimedWhenThePanelStopsAsking() {
    let desk = Self.desk()
    desk.click()
    desk.clicks.stop()
    #expect(!desk.isReturnClaimed)
    desk.pass(10)
    desk.click()
    #expect(!desk.isReturnClaimed && desk.settled.isEmpty)
  }

  @Test func onlyKeysThatSelectCountAsSelecting() throws {
    func event(
      _ code: Int, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = []
    ) throws -> CommandAppClicks.Event {
      CommandAppClicks.Event(key: try #require(
        CommandPanelEvents.key(code, characters, modifiers, window: 0)
      ))
    }
    #expect(try event(kVK_ANSI_A, "a", .command) == .selectingKey)
    #expect(try event(kVK_ANSI_Q, "a", .command) == .selectingKey, "AZERTY")
    let combinations: [NSEvent.ModifierFlags] = [[], .shift, [.shift, .command], [.shift, .option]]
    for modifiers in combinations {
      for code in [kVK_LeftArrow, kVK_DownArrow, kVK_End] {
        #expect(try event(code, "", modifiers) == .selectingKey)
      }
    }
    #expect(try event(kVK_ANSI_A, "a") == .otherKey)
    #expect(try event(kVK_ANSI_C, "c", .command) == .otherKey)
    #expect(try event(kVK_Tab, "\t") == .otherKey)
    #expect(try event(kVK_Delete) == .otherKey)
  }
}

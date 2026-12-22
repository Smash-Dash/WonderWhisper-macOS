import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import WonderWhisper

/// The 160 ms chord guard on modifier hotkeys, on a hand-moved clock with timers fired by hand.
/// Events go straight to `handle`, so no event tap is installed and no key is posted.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct PromptHotkeyGuardTests {
  private final class FakeTimer: PromptHotkeyGuardTimer {
    private let onFire: () -> Void
    private(set) var schedules: [TimeInterval] = []
    private(set) var isCancelled = false

    init(onFire: @escaping () -> Void) { self.onFire = onFire }
    func schedule(after seconds: TimeInterval) { schedules.append(seconds) }
    func cancel() { isCancelled = true }
    /// Fires even when cancelled, like an event that was already on the main queue.
    func fire() { onFire() }
  }

  private struct Report: Equatable {
    var id: UUID
    var phase: PromptHotkeyManager.TriggerPhase
    var milliseconds: Int
  }

  @MainActor
  private final class Rig {
    static let start: TimeInterval = 1_000
    var now = Rig.start
    var suppressed = false
    var timers: [FakeTimer] = []
    var reports: [Report] = []
    var manager: PromptHotkeyManager?

    init() {
      let manager = PromptHotkeyManager(
        clock: { [unowned self] in MainActor.assumeIsolated { self.now } },
        makeTimer: { [unowned self] onFire in
          MainActor.assumeIsolated {
            let timer = FakeTimer(onFire: onFire)
            self.timers.append(timer)
            return timer
          }
        },
        isSuppressed: { [unowned self] in MainActor.assumeIsolated { self.suppressed } },
        installsEventTap: false
      )
      manager.onPromptEvent = { [unowned self] id, phase, time in
        MainActor.assumeIsolated {
          self.reports.append(
            Report(id: id, phase: phase, milliseconds: Int(((time - Rig.start) * 1_000).rounded()))
          )
        }
      }
      self.manager = manager
    }

    /// Moves the clock to `milliseconds` after the start.
    func at(_ milliseconds: Double) { now = Rig.start + milliseconds / 1_000 }

    /// A modifier change handled now that physically happened `ago` ms earlier.
    func modifiers(_ key: Int, _ flags: CGEventFlags, ago: Double = 0) throws {
      try send(.flagsChanged, key, flags, ago: ago)
    }

    func keyDown(_ key: Int, _ flags: CGEventFlags = []) throws { try send(.keyDown, key, flags) }

    private func send(_ type: CGEventType, _ key: Int, _ flags: CGEventFlags, ago: Double = 0) throws {
      let event = try #require(
        CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true)
      )
      event.type = type
      event.flags = flags
      event.timestamp = CGEventTimestamp((now - ago / 1_000) * 1_000_000_000)
      _ = manager?.handle(type, event: event)
    }
  }

  private static func rig(_ selection: HotkeyManager.Selection = .rightCommand) -> (Rig, UUID) {
    let rig = Rig()
    let id = UUID()
    rig.manager?.register(selection: selection, for: id)
    return (rig, id)
  }

  /// 159 ms is too early and rearms for what is left; 160 ms fires once, at the physical press
  /// time. The guard counts from when the press was handled, so a late event is never cut short.
  @Test func theGuardHoldsAt159AndFiresAt160Milliseconds() throws {
    let (rig, id) = Self.rig()
    try rig.modifiers(kVK_RightCommand, .maskCommand, ago: 10)
    let timer = try #require(rig.timers.first)
    #expect(timer.schedules == [0.16])

    rig.at(159)
    timer.fire()
    #expect(rig.reports.isEmpty)
    #expect(timer.schedules.count == 2)
    #expect(abs(timer.schedules[1] - 0.001) < 0.000_001)
    #expect(!timer.isCancelled)

    rig.now = Rig.start + 0.16
    timer.fire()
    #expect(rig.reports == [Report(id: id, phase: .down, milliseconds: -10)])
    #expect(timer.isCancelled)
    #expect(rig.timers.count == 1)

    // A repeated event does nothing, and the release reports its own time.
    timer.fire()
    rig.at(400)
    try rig.modifiers(kVK_RightCommand, [], ago: 5)
    #expect(rig.reports == [
      Report(id: id, phase: .down, milliseconds: -10), Report(id: id, phase: .up, milliseconds: 395)
    ])
  }

  @Test func aQuickReleaseReportsBothPhysicalTimes() throws {
    let (rig, id) = Self.rig()
    try rig.modifiers(kVK_RightCommand, .maskCommand, ago: 4)
    rig.at(90)
    try rig.modifiers(kVK_RightCommand, [], ago: 2)
    #expect(rig.reports == [
      Report(id: id, phase: .down, milliseconds: -4), Report(id: id, phase: .up, milliseconds: 88)
    ])
    #expect(rig.timers.allSatisfy { $0.isCancelled })
  }

  /// The guard ran out but the release is handled first: one press and one release, and the
  /// timer event still on the queue adds nothing.
  @Test func aReleaseRacingTheExpiryReportsOnce() throws {
    let (rig, id) = Self.rig()
    try rig.modifiers(kVK_RightCommand, .maskCommand)
    rig.at(165)
    try rig.modifiers(kVK_RightCommand, [])
    rig.timers[0].fire()
    #expect(rig.reports == [
      Report(id: id, phase: .down, milliseconds: 0), Report(id: id, phase: .up, milliseconds: 165)
    ])
  }

  /// The first press's timer event arrives late, when even the second press's guard is over:
  /// only the second press's own timer may fire it.
  @Test func anOldTimerEventNeverActsOnARapidRepress() throws {
    let (rig, id) = Self.rig()
    try rig.modifiers(kVK_RightCommand, .maskCommand)
    rig.at(50)
    try rig.modifiers(kVK_RightCommand, [])
    rig.at(80)
    try rig.modifiers(kVK_RightCommand, .maskCommand)
    rig.reports.removeAll()
    #expect(rig.timers.count == 2)

    rig.at(300)
    rig.timers[0].fire()
    #expect(rig.reports.isEmpty)
    #expect(!rig.timers[1].isCancelled)
    rig.timers[1].fire()
    #expect(rig.reports == [Report(id: id, phase: .down, milliseconds: 80)])
  }

  @Test func aKeyOrModifierChordCancelsThePress() throws {
    let (keyChord, _) = Self.rig()
    try keyChord.modifiers(kVK_RightCommand, .maskCommand)
    keyChord.at(40)
    try keyChord.keyDown(kVK_ANSI_C, .maskCommand)
    #expect(keyChord.timers[0].isCancelled)
    keyChord.at(200)
    keyChord.timers[0].fire()
    try keyChord.modifiers(kVK_RightCommand, [])
    #expect(keyChord.reports.isEmpty)

    let (modifierChord, _) = Self.rig()
    try modifierChord.modifiers(kVK_RightCommand, .maskCommand)
    modifierChord.at(40)
    try modifierChord.modifiers(kVK_Shift, [.maskCommand, .maskShift])
    #expect(modifierChord.timers[0].isCancelled)
    modifierChord.at(200)
    modifierChord.timers[0].fire()
    #expect(modifierChord.reports.isEmpty)
  }

  /// A press whose guard ends during a synthetic paste is dropped for good: it does not stay
  /// pending, so the later release reports nothing and the next press works.
  @Test func suppressionAtExpiryDropsThePressAndLeavesNothingPending() throws {
    let (rig, id) = Self.rig()
    try rig.modifiers(kVK_RightCommand, .maskCommand)
    rig.at(160.001)
    rig.suppressed = true
    rig.timers[0].fire()
    #expect(rig.timers[0].isCancelled)
    rig.suppressed = false
    rig.at(300)
    try rig.modifiers(kVK_RightCommand, [])
    #expect(rig.reports.isEmpty)

    rig.at(500)
    try rig.modifiers(kVK_RightCommand, .maskCommand)
    rig.at(700)
    rig.timers[1].fire()
    #expect(rig.reports == [Report(id: id, phase: .down, milliseconds: 500)])
  }

  @Test func anEventDuringSuppressionCancelsThePress() throws {
    let (rig, _) = Self.rig()
    try rig.modifiers(kVK_RightCommand, .maskCommand)
    rig.suppressed = true
    try rig.modifiers(kVK_RightCommand, [])
    #expect(rig.timers[0].isCancelled)
    rig.suppressed = false
    rig.at(200)
    rig.timers[0].fire()
    #expect(rig.reports.isEmpty)
  }

  /// Every prompt on the key gets the press, and a second selection has its own record: Command
  /// alone is dropped when it grows into Command and right Shift, which then fires itself.
  @Test func eachSelectionHasItsOwnRecordAndEveryPromptIsTold() throws {
    let (rig, first) = Self.rig()
    let second = UUID()
    let combined = UUID()
    rig.manager?.register(selection: .rightCommand, for: second)
    rig.manager?.register(selection: .commandRightShift, for: combined)

    try rig.modifiers(kVK_RightCommand, .maskCommand)
    rig.at(160.001)
    rig.timers[0].fire()
    #expect(Set(rig.reports.map(\.id)) == [first, second])
    #expect(rig.reports.allSatisfy { $0.phase == .down && $0.milliseconds == 0 })
    try rig.modifiers(kVK_RightCommand, [])
    rig.reports.removeAll()

    rig.at(1_000)
    try rig.modifiers(kVK_RightCommand, .maskCommand)
    rig.at(1_050)
    try rig.modifiers(kVK_RightShift, [.maskCommand, .maskShift])
    #expect(rig.timers.count == 3)
    #expect(rig.timers[1].isCancelled && !rig.timers[2].isCancelled)
    rig.at(1_300)
    rig.timers[1].fire()
    #expect(rig.reports.isEmpty)
    rig.timers[2].fire()
    #expect(rig.reports == [Report(id: combined, phase: .down, milliseconds: 1_050)])
  }

  /// Changing what a waiting key is bound to, or tearing everything down, cancels the press.
  @Test func rebindingAndTeardownCancelThePress() throws {
    let changes: [(PromptHotkeyManager, UUID) -> Void] = [
      { manager, _ in manager.register(selection: .rightCommand, for: UUID()) },
      { manager, id in manager.register(selection: .rightOption, for: id) },
      { manager, id in manager.unregister(promptID: id) },
      { manager, _ in manager.unregisterAll() }
    ]
    for (index, change) in changes.enumerated() {
      let (rig, id) = Self.rig()
      rig.manager?.register(selection: .leftOption, for: UUID())
      try rig.modifiers(kVK_RightCommand, .maskCommand)
      change(try #require(rig.manager), id)
      #expect(rig.timers[0].isCancelled, "change \(index)")
      rig.at(200)
      rig.timers[0].fire()
      #expect(rig.reports.isEmpty, "change \(index)")
    }
  }

  /// The timer holds the manager weakly: letting go of it mid-press frees it and cancels.
  @Test func theManagerIsFreedWhileAPressIsWaiting() throws {
    let (rig, _) = Self.rig()
    try rig.modifiers(kVK_RightCommand, .maskCommand)
    let survivor = { [weak manager = rig.manager] in manager }
    rig.manager = nil
    #expect(survivor() == nil)
    #expect(rig.timers[0].isCancelled)
    rig.at(200)
    rig.timers[0].fire()
    #expect(rig.reports.isEmpty)
  }

  // MARK: - The real strict timer

  /// On the real clock and main queue: once, and never before 160 ms.
  @Test func theRealTimerFiresOnceAndNeverEarly() async throws {
    let manager = PromptHotkeyManager(isSuppressed: { false }, installsEventTap: false)
    var fired: [TimeInterval] = []
    manager.onPromptEvent = { _, phase, _ in
      if phase == .down { MainActor.assumeIsolated { fired.append(DictationClock.now()) } }
    }
    manager.register(selection: .rightCommand, for: UUID())
    let event = try #require(
      CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightCommand), keyDown: true)
    )
    event.type = .flagsChanged
    event.flags = .maskCommand
    let pressed = DictationClock.now()
    _ = manager.handle(.flagsChanged, event: event)

    while fired.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
    #expect(fired[0] - pressed >= 0.16)
    try await Task.sleep(nanoseconds: 250_000_000)
    #expect(fired.count == 1)
  }

  @Test func theRealTimerCanBeRearmedAndACancelledOneNeverFires() async throws {
    var rearmedFires = 0
    var rearmed: StrictPromptHotkeyGuardTimer?
    rearmed = StrictPromptHotkeyGuardTimer {
      MainActor.assumeIsolated {
        rearmedFires += 1
        if rearmedFires == 1 { rearmed?.schedule(after: 0.01) }
      }
    }
    rearmed?.schedule(after: 0.01)
    var cancelledFires = 0
    let cancelled = StrictPromptHotkeyGuardTimer { MainActor.assumeIsolated { cancelledFires += 1 } }
    cancelled.schedule(after: 0.01)
    cancelled.cancel()

    while rearmedFires < 2 { try await Task.sleep(nanoseconds: 5_000_000) }
    try await Task.sleep(nanoseconds: 60_000_000)
    #expect(rearmedFires == 2)
    #expect(cancelledFires == 0)
    rearmed?.cancel()
  }
}

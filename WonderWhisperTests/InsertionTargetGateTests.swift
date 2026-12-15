import Foundation
import Testing
@testable import WonderWhisper

/// The paste goes only to the app that was frontmost when recording started, or nowhere.
struct InsertionTargetGateTests {
  /// A scripted desktop: which process is in front, what activation does, what happens during
  /// the settle wait, and the calls the gate made.
  private final class Desktop {
    var frontmost: pid_t?
    /// What activating a process does; nil brings it to the front.
    var onActivate: ((pid_t) -> Bool)?
    /// What happens while the gate waits for the activated app to settle.
    var duringSettle: () -> Void = {}
    private(set) var calls: [String] = []

    init(frontmost: pid_t?) {
      self.frontmost = frontmost
    }

    var gate: InsertionTargetGate {
      InsertionTargetGate(
        frontmostProcessIdentifier: { [unowned self] in self.frontmost },
        activate: { [unowned self] pid in
          self.calls.append("activate \(pid)")
          guard let onActivate = self.onActivate else {
            self.frontmost = pid
            return true
          }
          return onActivate(pid)
        },
        settle: { [unowned self] in
          self.calls.append("settle")
          self.duringSettle()
        }
      )
    }
  }

  private let target: pid_t = 4_242
  private let other: pid_t = 777

  @Test func targetAlreadyFrontmostPastesWithoutActivationOrSettle() {
    let desktop = Desktop(frontmost: target)
    #expect(desktop.gate.resolve(target: target) == .deliver)
    #expect(desktop.calls.isEmpty)
  }

  @Test func targetBroughtBackToFrontPastesAfterTheSettleWait() {
    let desktop = Desktop(frontmost: other)
    #expect(desktop.gate.resolve(target: target) == .deliver)
    #expect(desktop.calls == ["activate \(target)", "settle"])
  }

  /// The target quit: activation finds no running app, and the paste must not go to the
  /// window that is in front instead.
  @Test func closedTargetAppIsUnavailable() {
    let desktop = Desktop(frontmost: other)
    desktop.onActivate = { _ in false }
    #expect(desktop.gate.resolve(target: target) == .targetUnavailable)
    #expect(desktop.calls == ["activate \(target)"])
  }

  /// The target is running but refused activation or did not come forward in time.
  @Test func refusedOrTimedOutActivationIsUnavailable() {
    let desktop = Desktop(frontmost: other)
    // Reports success but nothing changed in front: still not delivered.
    desktop.onActivate = { _ in true }
    #expect(desktop.gate.resolve(target: target) == .targetUnavailable)
    #expect(desktop.calls == ["activate \(target)", "settle"])
  }

  @Test func focusMovingAwayDuringTheSettleWaitIsUnavailable() {
    let desktop = Desktop(frontmost: other)
    desktop.duringSettle = { [unowned desktop] in desktop.frontmost = 999 }
    #expect(desktop.gate.resolve(target: target) == .targetUnavailable)
    #expect(desktop.calls == ["activate \(target)", "settle"])
  }

  @Test func noFrontmostAppIsUnavailableForATarget() {
    let desktop = Desktop(frontmost: nil)
    desktop.onActivate = { _ in false }
    #expect(desktop.gate.resolve(target: target) == .targetUnavailable)
  }

  /// Without a target (Paste Last, or a recording started from WonderWhisper) the paste goes
  /// to whatever is in front, as before, and nothing is activated.
  @Test func noTargetPastesIntoTheFrontmostApp() {
    let desktop = Desktop(frontmost: other)
    #expect(desktop.gate.resolve(target: nil) == .deliver)
    let empty = Desktop(frontmost: nil)
    #expect(empty.gate.resolve(target: nil) == .deliver)
    #expect(desktop.calls.isEmpty && empty.calls.isEmpty)
  }

  /// The live gate never activates anything for a target that does not exist.
  @Test func liveGateTreatsAMissingProcessAsUnavailable() {
    // pid_t.max is never a running process.
    #expect(InsertionTargetGate.live.resolve(target: pid_t.max) == .targetUnavailable)
  }
}

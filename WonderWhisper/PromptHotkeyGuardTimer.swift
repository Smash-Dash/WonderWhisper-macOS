import Foundation

/// The one-shot timer behind a chord-guarded key press. `PromptHotkeyManager` makes one per press
/// and always cancels it before letting go of it; tests substitute one they fire by hand.
protocol PromptHotkeyGuardTimer: AnyObject {
    /// Fires once, `seconds` from now. Called again to rearm after an early wake.
    func schedule(after seconds: TimeInterval)
    func cancel()
}

/// Fires on the main queue with no leeway, so the system does not coalesce a key press with
/// other timers. It can still run late when the main queue is busy.
final class StrictPromptHotkeyGuardTimer: PromptHotkeyGuardTimer {
    private let source: DispatchSourceTimer
    private var isActivated = false

    init(onFire: @escaping () -> Void) {
        source = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        source.setEventHandler(handler: onFire)
    }

    func schedule(after seconds: TimeInterval) {
        // Rounded up, so it is never asked to fire before the deadline.
        let nanoseconds = Int((max(0, seconds) * 1_000_000_000).rounded(.up))
        source.schedule(deadline: .now() + .nanoseconds(nanoseconds), leeway: .nanoseconds(0))
        guard !isActivated else { return }
        isActivated = true
        source.activate()
    }

    func cancel() { source.cancel() }
}

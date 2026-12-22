import Foundation
import Testing
@testable import WonderWhisper

/// The release tail's wait is woken by what can end it (the 200 ms floor, the 600 ms cap, a new
/// frame) instead of polling, and it still never ends before the floor.
/// "Speech" is -20 dBFS, the room -70 dBFS, frames are 20 ms.
///
/// No test here has an upper bound on real time: a loaded runner can stall any of them for
/// seconds. Where "it has not ended yet" matters, the tail runs on a clock the test moves by
/// hand, so only the thing under test can end it. A wait that never ends fails on the time limit.
@Suite(.timeLimit(.minutes(2)))
struct DictationReleaseTailWaitTests {
  private typealias Tail = DictationReleaseTail
  private static let speech: Float = -20
  private static let room: Float = -70

  /// `count` frames at `level`, the first starting at `start`.
  private static func frames(_ level: Float, _ count: Int, from start: TimeInterval) -> [Tail.Frame] {
    (0..<count).map { Tail.Frame(start: start + Double($0) * Tail.frameSeconds, levelDBFS: level) }
  }

  private static func store(_ frames: [Tail.Frame]) -> DictationReleaseTailFrames {
    let store = DictationReleaseTailFrames()
    frames.forEach(store.append)
    return store
  }

  /// A second of room, then speech from 1 s before `release` to 200 ms after it: still talking
  /// at the floor, so the tail extends.
  private static func talkingPastTheFloor(_ release: TimeInterval) -> DictationReleaseTailFrames {
    store(frames(room, 50, from: release - 2.0) + frames(speech, 60, from: release - 1.0))
  }

  /// A clock that only moves when the test says so.
  private final class HandClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval

    init(_ value: TimeInterval) { self.value = value }

    var now: TimeInterval { lock.withLock { value } }
    func set(_ newValue: TimeInterval) { lock.withLock { value = newValue } }
  }

  private typealias Flag = DictationReplayHarness.Flag

  /// Runs the tail on `clock` and marks `ended` when it returns.
  private static func runTail(
    _ store: DictationReleaseTailFrames, releasedAt release: TimeInterval, clock: HandClock, ended: Flag
  ) -> Task<Void, Error> {
    Task {
      try await Tail.waitUntilFinished(frames: store, releasedAt: release, clock: { clock.now })
      ended.set()
    }
  }

  /// Real time for the tail to go round its loop a few times.
  private static func letTheTailRun() async {
    try? await Task.sleep(nanoseconds: 150_000_000)
  }

  @Test func theNextDeadlineIsTheFloorThenTheCap() {
    #expect(Tail.nanosecondsUntilNextDeadline(releasedAt: 10, now: 10) == 200_000_000)
    #expect(Tail.nanosecondsUntilNextDeadline(releasedAt: 10, now: 10.125) == 75_000_000)
    #expect(Tail.nanosecondsUntilNextDeadline(releasedAt: 10, now: 10.25) == 350_000_000)
    // Never zero, so a wait always makes progress.
    #expect(Tail.nanosecondsUntilNextDeadline(releasedAt: 10, now: 10.75) == 1)
  }

  /// A quiet room, on the real clock: nothing extends the tail, and it never ends before the
  /// 200 ms floor (the invariant).
  @Test func aQuietTailNeverEndsBeforeTheTwoHundredMillisecondFloor() async throws {
    let release = DictationClock.now()
    let store = Self.store(Self.frames(Self.room, 50, from: release - 1.0))
    try await Tail.waitUntilFinished(frames: store, releasedAt: release)
    #expect(DictationClock.now() - release >= Tail.standardTail)
  }

  /// The floor is held on the tail's own clock: until that clock reaches 200 ms the tail runs
  /// on, however much real time passes and however quiet the frames that arrive. It ends once
  /// the clock is past it.
  @Test func quietFramesBeforeTheFloorNeverEndTheTail() async throws {
    let release: TimeInterval = 100
    let clock = HandClock(release + 0.1)
    let store = Self.store(Self.frames(Self.room, 50, from: release - 1.0))
    let ended = Flag()
    let tail = Self.runTail(store, releasedAt: release, clock: clock, ended: ended)

    Self.frames(Self.room, 8, from: release).forEach(store.append)
    await Self.letTheTailRun()
    #expect(!ended.isSet)

    // Clear of the floor: 100.2 - 100 is not exactly 0.2 in floating point.
    clock.set(release + 0.25)
    try await tail.value
    #expect(ended.isSet)
  }

  /// Still talking at the 200 ms mark, so the tail extends. Past the floor and short of the
  /// cap, the only thing that ends it is the frame that completes 160 ms of quiet.
  @Test func anExtendedTailEndsWhenTheQuietFramesArrive() async throws {
    let release: TimeInterval = 100
    let clock = HandClock(release + 0.3)
    let store = Self.talkingPastTheFloor(release)
    let ended = Flag()
    let tail = Self.runTail(store, releasedAt: release, clock: clock, ended: ended)

    await Self.letTheTailRun()
    #expect(!ended.isSet)

    // Seven quiet frames are 140 ms: not enough yet.
    Self.frames(Self.room, 7, from: release + 0.2).forEach(store.append)
    await Self.letTheTailRun()
    #expect(!ended.isSet)

    // The eighth completes 160 ms of quiet. The clock has not moved, so the frame ended it.
    store.append(Tail.Frame(start: release + 0.2 + 7 * Tail.frameSeconds, levelDBFS: Self.room))
    try await tail.value
    #expect(ended.isSet)
  }

  /// Talking straight through: no frame ends the tail, the 600 ms cap does.
  @Test func talkingThroughEndsAtTheCap() async throws {
    let release: TimeInterval = 100
    let clock = HandClock(release + 0.3)
    let store = Self.talkingPastTheFloor(release)
    let ended = Flag()
    let tail = Self.runTail(store, releasedAt: release, clock: clock, ended: ended)

    Self.frames(Self.speech, 15, from: release + 0.2).forEach(store.append)
    clock.set(release + 0.55)
    await Self.letTheTailRun()
    #expect(!ended.isSet)

    clock.set(release + 0.65)
    try await tail.value
    #expect(ended.isSet)
  }

  /// The cap on the real clock: a tail nothing ends early runs for at least 600 ms.
  @Test func anExtendedTailLeftAloneRunsToTheCap() async throws {
    let release = DictationClock.now()
    let store = Self.talkingPastTheFloor(release)
    try await Tail.waitUntilFinished(frames: store, releasedAt: release)
    #expect(DictationClock.now() - release >= 0.6)
  }

  /// Escape during the tail cancels the wait, before the floor (0.05) or after it (0.3). The
  /// clock stands still, so this tail cannot run out: only the cancel can end it, and it ends
  /// by throwing (a tail that ran out returns normally).
  @Test(arguments: [0.05, 0.3])
  func cancellingEndsTheWait(_ elapsed: TimeInterval) async {
    let release: TimeInterval = 100
    let clock = HandClock(release + elapsed)
    let store = Self.talkingPastTheFloor(release)
    let ended = Flag()
    let tail = Self.runTail(store, releasedAt: release, clock: clock, ended: ended)

    await Self.letTheTailRun()
    #expect(!ended.isSet)
    tail.cancel()
    let result = await tail.result

    #expect(throws: CancellationError.self) { try result.get() }
    #expect(!ended.isSet)
  }

  /// Records what the tail asks to sleep and moves the clock by a scripted amount instead, in
  /// nanoseconds: less than asked is an early wake, more is a late one.
  private final class ScriptedSleep: @unchecked Sendable {
    private let lock = NSLock()
    private var elapsed: UInt64 = 0
    private var wakes: [UInt64]
    private var asked: [UInt64] = []

    /// After the scripted wakes, every sleep lasts exactly as long as asked.
    init(wakes: [UInt64] = []) { self.wakes = wakes }

    var requests: [UInt64] { lock.withLock { asked } }
    var now: TimeInterval { lock.withLock { TimeInterval(elapsed) / 1_000_000_000 } }
    func sleep(_ nanoseconds: UInt64) {
      lock.withLock {
        asked.append(nanoseconds)
        elapsed += wakes.isEmpty ? nanoseconds : wakes.removeFirst()
      }
    }
  }

  /// A sleep that wakes 1 ns early goes back to sleep for that 1 ns, on both tails.
  @Test func anEarlyWakeSleepsForWhatIsLeft() async throws {
    let adaptive = ScriptedSleep(wakes: [199_999_999])
    try await Tail.waitUntilFinished(
      frames: DictationReleaseTailFrames(), releasedAt: 0,
      clock: { adaptive.now }, sleep: { adaptive.sleep($0) }
    )
    #expect(adaptive.requests == [200_000_000, 1])
    #expect(adaptive.now == 0.2)

    let fixed = ScriptedSleep(wakes: [50_000_000, 149_999_999])
    try await Tail.waitForFixedTail(
      Tail.standardTail, releasedAt: 0, clock: { fixed.now }, sleep: { fixed.sleep($0) }
    )
    #expect(fixed.requests == [200_000_000, 150_000_000, 1])
    #expect(fixed.now == 0.2)
  }

  /// The fixed tail keeps the length it was given: a custom one in full, a late start only for
  /// what is left, and none at all for zero.
  @Test func theFixedTailKeepsItsOwnLength() async throws {
    let custom = ScriptedSleep()
    try await Tail.waitForFixedTail(0.35, releasedAt: 0, clock: { custom.now }, sleep: { custom.sleep($0) })
    #expect(custom.requests == [350_000_000])

    let late = ScriptedSleep()
    late.sleep(120_000_000)
    try await Tail.waitForFixedTail(0.2, releasedAt: 0, clock: { late.now }, sleep: { late.sleep($0) })
    #expect(late.requests == [120_000_000, 80_000_000])

    let none = ScriptedSleep()
    try await Tail.waitForFixedTail(0, releasedAt: 0, clock: { none.now }, sleep: { none.sleep($0) })
    #expect(none.requests.isEmpty)
  }

  /// On the real clock the fixed tail never ends early, and a cancel ends it by throwing.
  @Test func theRealFixedTailHoldsItsFloorAndCanBeCancelled() async throws {
    let release = DictationClock.now()
    try await Tail.waitForFixedTail(Tail.standardTail, releasedAt: release)
    #expect(DictationClock.now() - release >= Tail.standardTail)

    let long = Task { try await Tail.waitForFixedTail(3_600, releasedAt: DictationClock.now()) }
    try await Task.sleep(nanoseconds: 20_000_000)
    long.cancel()
    let result = await long.result
    #expect(throws: CancellationError.self) { try result.get() }
  }

  /// The frame store's wait: an append, a timeout and a cancel each end it, and an append that
  /// landed before the wait began is never missed. The waits that must be woken have an hour's
  /// timeout, so returning at all is the proof that the event woke them.
  @Test func waitingForAFrameEndsOnAppendTimeoutOrCancel() async {
    let anHour: UInt64 = 3_600_000_000_000
    let store = DictationReleaseTailFrames()
    store.append(Tail.Frame(start: 0, levelDBFS: Self.room))
    #expect(store.snapshotAndCount().appended == 1)

    // Already appended since `seen`: returns without waiting.
    await store.waitForAppend(after: 0, timeoutNanoseconds: anHour)

    // Nothing arrives: the timeout ends it, and not early.
    let started = DictationClock.now()
    await store.waitForAppend(after: 1, timeoutNanoseconds: 50_000_000)
    #expect(DictationClock.now() - started >= 0.045)
    #expect(store.snapshotAndCount().appended == 1)

    // A frame arrives: woken by it.
    let appender = Task {
      try? await Task.sleep(nanoseconds: 30_000_000)
      store.append(Tail.Frame(start: 0.02, levelDBFS: Self.room))
    }
    await store.waitForAppend(after: 1, timeoutNanoseconds: anHour)
    #expect(store.snapshotAndCount().appended == 2)
    await appender.value

    // Cancelled: returns with nothing appended.
    let waiter = Task { await store.waitForAppend(after: 2, timeoutNanoseconds: anHour) }
    try? await Task.sleep(nanoseconds: 20_000_000)
    waiter.cancel()
    await waiter.value
    #expect(store.snapshotAndCount().appended == 2)
  }
}

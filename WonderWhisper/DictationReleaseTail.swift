import Foundation

/// How long to keep recording after the user releases the hotkey, decided from 20 ms frame levels.
///
/// The tail is never shorter than the fixed 200 ms. It only extends, when the user is still
/// talking at the 200 ms mark (5+ speech frames, gaps of up to 2 frames): it then stops after
/// 160 ms of contiguous quiet audio, or at 600 ms. "Quiet" and "speech" are relative to the
/// clip's noise floor with a dead band between them, so a soft trailing sound is neither.
enum DictationReleaseTail {
  struct Frame: Equatable {
    /// Uptime (`DictationClock`) at which the frame's audio was captured.
    var start: TimeInterval
    var levelDBFS: Float
  }

  enum Decision: Equatable {
    case keepRecording
    case finish
  }

  static let frameSeconds: TimeInterval = 0.02
  static let standardTail: TimeInterval = 0.2
  static let standardTailNanoseconds: Int64 = 200_000_000
  static let maximumTailNanoseconds: Int64 = 600_000_000
  static let extensionSpeechFrames = 5
  static let extensionGapFrames = 2
  /// Audio time of contiguous quiet that ends an extension.
  static let extensionEndQuiet: TimeInterval = 0.16
  /// Frames starting further apart than this skipped audio, which could have held speech, so
  /// quiet cannot be proven across them (a skipped buffer remainder is under 5 ms).
  static let maximumFrameSpacing: TimeInterval = 0.025
  /// Host-time rounding allowed when comparing frame timestamps; far below any real overlap.
  static let timestampTolerance: TimeInterval = 0.000_001
  /// How far behind the clock delivered audio may be when the extension is decided.
  static let deliveryDelay: TimeInterval = 0.06
  /// Frames needed before the noise floor is trusted.
  static let floorFrames = 10

  /// Adjoining frames the noise floor is averaged over (100 ms).
  static let floorAverageFrames = 5

  /// Classifies frame levels against the clip's noise floor: its quietest 100 ms with signal.
  /// A percentile would rise onto soft speech in a clip with little room noise. The quietest
  /// single frame follows one stray dip far below the room, and ordinary room noise then counts
  /// as speech until the tail reaches its cap.
  struct Classifier {
    let floorDBFS: Float

    init?(_ frames: [Frame]) {
      guard frames.count >= DictationReleaseTail.floorFrames,
            let floor = Self.quietestAverage(frames) ?? Self.quietestFrame(frames) else { return nil }
      floorDBFS = floor
    }

    /// Exact-zero frames (a device's first buffer) carry no room level.
    private static func hasSignal(_ frame: Frame) -> Bool {
      frame.levelDBFS.isFinite && frame.levelDBFS > -150
    }

    /// The lowest mean power of 5 frames with signal that follow each other without a gap.
    private static func quietestAverage(_ frames: [Frame]) -> Float? {
      let length = DictationReleaseTail.floorAverageFrames
      let powers = frames.map { hasSignal($0) ? pow(10, $0.levelDBFS / 10) : 0 }
      var lowest: Float?
      var run = 0
      for index in frames.indices {
        guard hasSignal(frames[index]) else {
          run = 0
          continue
        }
        let spacing = index > 0 ? frames[index].start - frames[index - 1].start : 0
        let adjoins = spacing >= frameSeconds - timestampTolerance && spacing <= maximumFrameSpacing
        run = run > 0 && adjoins ? run + 1 : 1
        guard run >= length else { continue }
        let mean = powers[(index - length + 1)...index].reduce(0, +) / Float(length)
        lowest = min(lowest ?? mean, mean)
      }
      return lowest.map { 10 * log10($0) }
    }

    /// For a device whose buffers never leave 5 frames without a gap between them.
    private static func quietestFrame(_ frames: [Frame]) -> Float? {
      frames.lazy.filter(hasSignal).map(\.levelDBFS).min()
    }

    func isSpeech(_ frame: Frame) -> Bool {
      frame.levelDBFS.isFinite && frame.levelDBFS >= max(floorDBFS + 10, -66)
    }

    /// Never NaN or infinite, never louder than -40 dBFS.
    func isQuiet(_ frame: Frame) -> Bool {
      frame.levelDBFS.isFinite && frame.levelDBFS < min(floorDBFS + 6, -40)
    }
  }

  /// Why a release tail ended, for the `[Timing]` line.
  enum EndReason: String, Sendable {
    /// At 200 ms: nobody was talking there.
    case standard
    /// Extended, then 160 ms of quiet.
    case quiet
    /// Extended to 600 ms.
    case cap
    /// A fixed tail: no frame levels, or a custom length.
    case fixed
  }

  struct Ending: Equatable, Sendable {
    var reason: EndReason
    /// The noise floor the last decision used; nil when there was none.
    var floorDBFS: Float?
  }

  /// Why `decide` finished on these frames at `now`.
  private static func ending(frames: [Frame], releasedAt release: TimeInterval, now: TimeInterval) -> Ending {
    let classifier = Classifier(frames)
    let extended = classifier.map { stillTalking(frames, at: release + standardTail, classifier: $0) } ?? false
    let capped = elapsedNanoseconds(since: release, now: now) >= maximumTailNanoseconds
    return Ending(
      reason: !extended ? .standard : capped ? .cap : .quiet, floorDBFS: classifier?.floorDBFS
    )
  }

  /// Whole nanoseconds, rounded down: the tail can never end before exactly 200 ms.
  private static func elapsedNanoseconds(since release: TimeInterval, now: TimeInterval) -> Int64 {
    Int64(((now - release) * 1e9).rounded(.down))
  }

  /// Sleeps with no tolerance, so the system does not add its usual timer slack, and throws when
  /// cancelled. It counts on the clock `DictationClock` reads (both pause while the Mac sleeps).
  /// It can still wake late, and every caller checks the clock again in case it wakes early.
  static func strictSleep(nanoseconds: UInt64) async throws {
    try await Task.sleep(for: .nanoseconds(nanoseconds), tolerance: .zero, clock: .suspending)
  }

  static func decide(frames: [Frame], releasedAt release: TimeInterval, now: TimeInterval) -> Decision {
    let elapsed = elapsedNanoseconds(since: release, now: now)
    if elapsed >= maximumTailNanoseconds { return .finish }
    guard elapsed >= standardTailNanoseconds else { return .keepRecording }
    guard let classifier = Classifier(frames),
          stillTalking(frames, at: release + standardTail, classifier: classifier) else { return .finish }
    let quietSince = release + standardTail - frameSeconds
    return endsInQuiet(frames, notBefore: quietSince, classifier: classifier) ? .finish : .keepRecording
  }

  /// The last 160 ms of delivered audio time is covered by quiet frames, all after `start`,
  /// with strictly increasing timestamps. A gap over 25 ms, or an equal, backwards or
  /// overlapping timestamp, means quiet is not proven, so the tail runs on (to the cap at most).
  private static func endsInQuiet(_ frames: [Frame], notBefore start: TimeInterval, classifier: Classifier) -> Bool {
    guard let last = frames.last, classifier.isQuiet(last) else { return false }
    let windowStart = last.start + frameSeconds - extensionEndQuiet
    guard windowStart >= start - timestampTolerance else { return false }
    var earliest = last
    for frame in frames.dropLast().reversed() {
      if earliest.start <= windowStart + timestampTolerance { return true }
      let spacing = earliest.start - frame.start
      guard spacing >= frameSeconds - timestampTolerance, spacing <= maximumFrameSpacing,
            classifier.isQuiet(frame) else { return false }
      earliest = frame
    }
    return earliest.start <= windowStart + timestampTolerance
  }

  /// Sustained speech running up to `mark`: counted back from the last frame before it, allowing
  /// short gaps between syllables.
  private static func stillTalking(_ frames: [Frame], at mark: TimeInterval, classifier: Classifier) -> Bool {
    let upToMark = frames.filter { $0.start < mark }
    // Audio arrives a tap or two late; the run only has to reach the mark within that delay.
    guard let last = upToMark.last, last.start + frameSeconds >= mark - deliveryDelay else { return false }
    var speech = 0
    var gap = 0
    for frame in upToMark.reversed() {
      if classifier.isSpeech(frame) {
        speech += 1
        gap = 0
        if speech >= extensionSpeechFrames { return true }
      } else {
        // The run must reach the mark: leading non-speech counts as a gap too.
        gap += 1
        if gap > extensionGapFrames { return false }
      }
    }
    return false
  }

  /// The whole nanoseconds left until the decision can next change without a new frame: the
  /// 200 ms floor first, then the 600 ms cap. At least 1, so a wait always makes progress.
  static func nanosecondsUntilNextDeadline(releasedAt release: TimeInterval, now: TimeInterval) -> UInt64 {
    let elapsed = elapsedNanoseconds(since: release, now: now)
    let deadline = elapsed < standardTailNanoseconds ? standardTailNanoseconds : maximumTailNanoseconds
    return UInt64(max(1, deadline - elapsed))
  }

  /// Waits out a fixed tail of `seconds`, for a recorder without frame levels or a custom tail.
  /// It never ends before all of it has passed on `clock`; zero or less returns at once.
  /// Throws `CancellationError` when the task is cancelled.
  static func waitForFixedTail(
    _ seconds: TimeInterval,
    releasedAt release: TimeInterval,
    clock: @Sendable () -> TimeInterval = { DictationClock.now() },
    sleep: @Sendable (UInt64) async throws -> Void = { try await strictSleep(nanoseconds: $0) }
  ) async throws {
    let tail = Int64((max(0, seconds) * 1e9).rounded(.up))
    while true {
      try Task.checkCancellation()
      let remaining = tail - elapsedNanoseconds(since: release, now: clock())
      guard remaining > 0 else { return }
      try await sleep(UInt64(remaining))
    }
  }

  /// Waits out the tail and returns when `decide` says finish. Between decisions it sleeps until
  /// the only things that can change one: the 200 ms floor, the 600 ms cap, or a new frame. So
  /// the tail ends the moment it may, with no polling interval added on top, and it never ends
  /// before the floor because the wait before it is that full remaining time.
  /// Returns why it ended. Throws `CancellationError` when cancelled (Escape during the tail).
  @discardableResult
  static func waitUntilFinished(
    frames: DictationReleaseTailFrames,
    releasedAt release: TimeInterval,
    clock: @Sendable () -> TimeInterval = { DictationClock.now() },
    sleep: @Sendable (UInt64) async throws -> Void = { try await strictSleep(nanoseconds: $0) }
  ) async throws -> Ending {
    while true {
      try Task.checkCancellation()
      // Read before deciding: a frame that lands after this snapshot ends the wait below.
      let (snapshot, seen) = frames.snapshotAndCount()
      let now = clock()
      if decide(frames: snapshot, releasedAt: release, now: now) == .finish {
        return ending(frames: snapshot, releasedAt: release, now: now)
      }
      let timeout = nanosecondsUntilNextDeadline(releasedAt: release, now: now)
      if elapsedNanoseconds(since: release, now: now) < standardTailNanoseconds {
        // Before the floor no frame can end the tail, so only the clock is waited for.
        try await sleep(timeout)
      } else {
        await frames.waitForAppend(after: seen, timeoutNanoseconds: timeout)
      }
    }
  }
}

/// Frame levels of the recording in progress: appended on the audio queue, read by the controller.
final class DictationReleaseTailFrames: @unchecked Sendable {
  /// One `waitForAppend` call, from its start to its return.
  private enum Wait {
    /// Started, not yet suspended.
    case starting
    case suspended(CheckedContinuation<Void, Never>)
    /// Timed out or cancelled before it suspended, so it must not suspend at all.
    case ended
  }

  private let lock = NSLock()
  private var frames = Array(
    repeating: DictationReleaseTail.Frame(start: 0, levelDBFS: 0), count: capacity
  )
  /// 30 s of frames; the floor only needs the recent past.
  private static let capacity = 1_500
  /// Frames appended since the last reset, including any the capacity has dropped.
  private var appended = 0
  private var waits: [UUID: Wait] = [:]

  func reset() {
    wake {
      appended = 0
    }
  }

  func append(_ frame: DictationReleaseTail.Frame) {
    wake {
      frames[appended % Self.capacity] = frame
      appended += 1
    }
  }

  /// The frames and how many have been appended so far, read together.
  func snapshotAndCount() -> (frames: [DictationReleaseTail.Frame], appended: Int) {
    lock.withLock {
      let count = min(appended, Self.capacity)
      let start = (appended - count) % Self.capacity
      // Copy even before wraparound so a reader never shares storage with the audio queue.
      var ordered: [DictationReleaseTail.Frame] = []
      ordered.reserveCapacity(count)
      ordered.append(contentsOf: frames[start..<count])
      ordered.append(contentsOf: frames[..<start])
      return (ordered, appended)
    }
  }

  /// Returns when a frame has been appended after the `seen`th, when `timeoutNanoseconds`
  /// have passed, or when the task is cancelled, whichever comes first.
  func waitForAppend(after seen: Int, timeoutNanoseconds: UInt64) async {
    let id = UUID()
    lock.withLock { waits[id] = .starting }
    defer { lock.withLock { waits[id] = nil } }
    let timeout = Task { [weak self] in
      do { try await DictationReleaseTail.strictSleep(nanoseconds: timeoutNanoseconds) } catch { return }
      self?.endWait(id)
    }
    defer { timeout.cancel() }
    await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumeNow = lock.withLock { () -> Bool in
          if case .ended = waits[id] { return true }
          if appended != seen { return true }
          waits[id] = .suspended(continuation)
          return false
        }
        if resumeNow { continuation.resume() }
      }
    } onCancel: {
      endWait(id)
    }
  }

  /// Ends one wait: resumes it if it is suspended, or stops it from suspending.
  private func endWait(_ id: UUID) {
    let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
      switch waits[id] {
      case .suspended(let continuation):
        waits[id] = .ended
        return continuation
      case .starting:
        waits[id] = .ended
        return nil
      case .ended, nil:
        return nil
      }
    }
    waiter?.resume()
  }

  /// Applies `change` to the frames, then resumes every suspended wait.
  private func wake(after change: () -> Void) {
    let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      change()
      var resumed: [CheckedContinuation<Void, Never>] = []
      for (id, wait) in waits {
        guard case .suspended(let continuation) = wait else { continue }
        waits[id] = .ended
        resumed.append(continuation)
      }
      return resumed
    }
    waiting.forEach { $0.resume() }
  }
}

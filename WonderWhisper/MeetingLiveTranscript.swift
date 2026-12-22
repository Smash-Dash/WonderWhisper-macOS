import Foundation
import Observation

/// The live meeting's transcript as every surface shows it. The companion and the meeting page
/// read this one model, so the speaker directory and blocks are computed once, off the main
/// actor, however many of them are on screen.
///
/// Work happens only while something subscribes: at once for the first subscriber, then at most
/// once per `interval`, with one computation running and the newest state waiting behind it.
///
/// `MeetingCoordinator` reports every change to the followed meeting. A proven append keeps the
/// generation, so a sample overtaken by newer tokens may still publish and fast speech can never
/// hold the display back. Any other change (a correction, a late insert, a rename, a merge)
/// starts a new generation, and a computation from an older one is dropped.
@MainActor
@Observable
final class MeetingLiveTranscript {
  typealias Worker = @Sendable (MeetingTranscriptSnapshot) async -> MeetingTranscriptDisplay?

  private struct Job {
    let task: Task<MeetingTranscriptDisplay?, Never>
    let generation: Int
    let revision: Int
  }

  /// The meeting being recorded or finalized; nil when none is followed.
  private(set) var sessionID: UUID?
  private(set) var display: MeetingTranscriptDisplay?

  @ObservationIgnored private let interval: Duration
  @ObservationIgnored private let worker: Worker
  @ObservationIgnored private let readSession: @MainActor (UUID) -> MeetingSession?

  @ObservationIgnored private var subscribers: Set<UUID> = []
  @ObservationIgnored private var generation = 0
  /// Counts every change and never restarts, so it orders samples across generations.
  @ObservationIgnored private var revision = 0
  @ObservationIgnored private var publishedRevision = 0
  /// Occupied until the computation returns, even after a cancel, so two never overlap.
  @ObservationIgnored private var job: Job?
  @ObservationIgnored private var timer: Task<Void, Never>?
  @ObservationIgnored private var lastDispatch: ContinuousClock.Instant?
  @ObservationIgnored private var skipsInterval = false
  @ObservationIgnored private var hasEnded = false
  /// How many computations were dispatched; tests read it.
  @ObservationIgnored private(set) var computations = 0

  init(
    interval: Duration = .seconds(1),
    worker: @escaping Worker = { MeetingTranscriptDisplay($0) },
    readSession: @escaping @MainActor (UUID) -> MeetingSession?
  ) {
    self.interval = interval
    self.worker = worker
    self.readSession = readSession
  }

  /// The published display if it belongs to `id`. It can be older than the meeting's tokens.
  func display(for id: UUID) -> MeetingTranscriptDisplay? {
    display?.key.sessionID == id ? display : nil
  }

  // MARK: - Subscribers

  func subscribe(_ subscriber: UUID) {
    let isFirst = subscribers.isEmpty
    guard subscribers.insert(subscriber).inserted, isFirst else { return }
    lastDispatch = nil
    advance()
  }

  /// The last one leaving stops all work. The display stays for a quick return to the tab.
  func unsubscribe(_ subscriber: UUID) {
    guard subscribers.remove(subscriber) != nil, subscribers.isEmpty else { return }
    if hasEnded { unfollow() } else { invalidate() }
  }

  // MARK: - The followed meeting

  /// A recording run started. A resumed meeting is followed afresh.
  func follow(_ id: UUID) {
    unfollow()
    sessionID = id
    advance()
  }

  /// The meeting was discarded or replaced: nothing of it is shown or computed any more.
  func unfollow() {
    invalidate()
    hasEnded = false
    lastDispatch = nil
    if sessionID != nil { sessionID = nil }
    if display != nil { display = nil }
  }

  /// `isAppend` only when every earlier token kept its place and content.
  func tokensReceived(for id: UUID, isAppend: Bool) {
    guard id == sessionID else { return }
    if isAppend { revision += 1 } else { invalidate() }
    advance()
  }

  /// A whole-session write. Only the inputs of the display count, so typing notes costs nothing.
  func sessionReplaced(_ old: MeetingSession, with new: MeetingSession) {
    guard new.id == sessionID else { return }
    let isSame = MeetingTranscriptKey(session: old, userName: nil)
      == MeetingTranscriptKey(session: new, userName: nil)
    if !isSame { inputsChanged() }
    if new.status.isTerminal, !hasEnded { end() }
  }

  /// The user's own name, or any other input that is not an append, changed.
  func inputsChanged() {
    guard sessionID != nil else { return }
    invalidate()
    advance()
  }

  /// The recording stopped: show the exact current state without waiting for the interval.
  func refreshNow() {
    guard publishedRevision < revision else { return }
    skipsInterval = true
    advance()
  }

  /// Finalization finished. A reader still here gets the exact final state; the meeting is let
  /// go when the last one leaves.
  private func end() {
    guard !subscribers.isEmpty else { return unfollow() }
    hasEnded = true
    refreshNow()
  }

  // MARK: - Work

  private func invalidate() {
    generation += 1
    revision += 1
    job?.task.cancel()
    timer?.cancel()
    timer = nil
  }

  /// Starts the next computation if one is wanted and allowed now, or arms the timer for it.
  private func advance() {
    guard !subscribers.isEmpty, let sessionID, job == nil, publishedRevision < revision else {
      return
    }
    if !skipsInterval, let lastDispatch {
      let wait = interval - lastDispatch.duration(to: .now)
      if wait > .zero { return startTimer(wait) }
    }
    dispatch(sessionID)
  }

  private func startTimer(_ wait: Duration) {
    guard timer == nil else { return }
    timer = Task { [weak self] in
      try? await Task.sleep(for: wait)
      guard !Task.isCancelled, let self else { return }
      timer = nil
      advance()
    }
  }

  /// The only place that reads the tokens. The detached task alone holds the sample, and lets it
  /// go when it ends, before `finish` runs, so the recorder's next append stays in place.
  private func dispatch(_ id: UUID) {
    guard let snapshot = readSession(id).map(MeetingTranscriptSnapshot.init(session:)) else {
      return
    }
    timer?.cancel()
    timer = nil
    skipsInterval = false
    lastDispatch = .now
    computations += 1
    let task = Task.detached(priority: .userInitiated) { [worker] in await worker(snapshot) }
    let job = Job(task: task, generation: generation, revision: revision)
    self.job = job
    Task { [weak self] in
      let result = await job.task.value
      self?.finish(job, result)
    }
  }

  private func finish(_ job: Job, _ result: MeetingTranscriptDisplay?) {
    self.job = nil
    if job.generation == generation, job.revision > publishedRevision, let result {
      publishedRevision = job.revision
      display = result
    }
    if publishedRevision == revision { skipsInterval = false }
    advance()
  }
}

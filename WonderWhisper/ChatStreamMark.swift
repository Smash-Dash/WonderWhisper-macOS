import Foundation

/// What the reader of a streamed answer saw, in durations, counts and the provider's name.
/// Every duration is measured from handing the request to the session.
struct ChatStreamFacts: Sendable, Equatable {
  /// Whether this was the second request of a cleanup; nil for anything but a cleanup.
  var isHedge: Bool?
  /// The first piece of the answer's text.
  var firstToken: TimeInterval?
  /// The first stream event of any kind, which can come before the first text.
  var firstData: TimeInterval?
  /// The longest silence between two stream events, up to the end of the answer.
  var longestGap: TimeInterval?
  /// The end of the answer: its `finish_reason`, or `[DONE]` when only that said so.
  var finish: TimeInterval?
  /// How long the first text, and the end of the answer, had been on this Mac when they were
  /// read (`StreamDelivery`): our own delay, not the provider's.
  var firstTokenDelay: TimeInterval?
  var finishDelay: TimeInterval?
  /// The provider the gateway says answered, with anything but a plain name left out.
  var provider: String?
  var reasoningTokens: Int?
  var cachedTokens: Int?
}

/// Follows one streamed request on the monotonic clock. The reader of the stream notes what it
/// sees; the request's metrics read it afterwards.
///
/// The metrics can arrive before the reader has got through the last lines, where the usage
/// is. The reader of a cleanup, which notes more than the first token, therefore closes the mark
/// when it stops reading; the facts are handed over only then.
final class ChatStreamMark: @unchecked Sendable {
  private let lock = NSLock()
  private let startedAt: TimeInterval
  private let clock: @Sendable () -> TimeInterval
  private var facts = ChatStreamFacts()
  private var lastDataAt: TimeInterval?
  private var isOpen: Bool
  private var waiting: (() -> Void)?
  private var delivery = StreamDelivery()
  private var firstTokenEnd: Int?
  private var finishEnd: Int?
  private var observations: [NSKeyValueObservation] = []
  private var hasStoppedFollowing = false

  /// `isHedge` is given for a cleanup only, whose reader closes the mark.
  init(isHedge: Bool? = nil, clock: @escaping @Sendable () -> TimeInterval = { DictationClock.now() }) {
    self.clock = clock
    isOpen = isHedge != nil
    facts.isHedge = isHedge
    startedAt = clock()
  }

  /// Notes the first content token. Later calls change nothing.
  func noteFirstToken() {
    lock.withLock {
      guard facts.firstToken == nil else { return }
      facts.firstToken = clock() - startedAt
      firstTokenEnd = delivery.reads.last?.bytes
    }
  }

  /// Notes one stream event. Those after the end of the answer are not part of it.
  func noteData() {
    lock.withLock {
      guard facts.finish == nil else { return }
      let now = clock()
      if facts.firstData == nil { facts.firstData = now - startedAt }
      if let lastDataAt { facts.longestGap = max(facts.longestGap ?? 0, now - lastDataAt) }
      lastDataAt = now
    }
  }

  func noteFinish() {
    lock.withLock {
      guard facts.finish == nil else { return }
      facts.finish = clock() - startedAt
      finishEnd = delivery.reads.last?.bytes
    }
  }

  func note(_ details: OpenRouterStreamParser.Details) {
    lock.withLock {
      if let provider = details.provider { facts.provider = provider }
      if let tokens = details.reasoningTokens { facts.reasoningTokens = tokens }
      if let tokens = details.cachedTokens { facts.cachedTokens = tokens }
    }
  }

  /// What the reader has seen so far.
  var factsSoFar: ChatStreamFacts { read(bodyEnd: nil) }

  // MARK: - Arrival

  /// Follows what reaches `task`. URLSession reports it on threads of its own, so the times hold
  /// while ours are busy. For a cleanup only, and never once the mark is closed or the task has
  /// ended: a request cancelled while it opens can be closed before its task is made.
  func follow(_ task: URLSessionTask) {
    guard lock.withLock({ facts.isHedge != nil && mayFollow }) else { return }
    let seen = [
      task.observe(\.response, options: [.new]) { [weak self] task, _ in
        if task.response != nil { self?.noteOpened() }
      },
      task.observe(\.countOfBytesReceived, options: [.new]) { [weak self] task, _ in
        self?.noteArrival(of: Int(task.countOfBytesReceived))
      }
    ]
    let isTooLate = lock.withLock { () -> Bool in
      if mayFollow { observations = seen }
      return !mayFollow
    }
    if isTooLate { seen.forEach { $0.invalidate() } }
  }

  /// Call with the lock held.
  private var mayFollow: Bool { isOpen && !hasStoppedFollowing }

  var isFollowing: Bool { lock.withLock { !observations.isEmpty } }

  /// The task has ended, or nobody wants to know any more.
  func stopFollowing() {
    let ended = lock.withLock { () -> [NSKeyValueObservation] in
      hasStoppedFollowing = true
      defer { observations = [] }
      return observations
    }
    // Outside the lock, which a report under way may be waiting for.
    ended.forEach { $0.invalidate() }
  }

  func noteOpened() {
    lock.withLock { if delivery.opened == nil { delivery.opened = clock() } }
  }

  func noteArrival(of bytes: Int) {
    lock.withLock { delivery.arrivals.append(.init(bytes: bytes, at: clock())) }
  }

  /// The reader went on with the answer's head.
  func noteOpenedRead() {
    lock.withLock { delivery.openedRead = clock() }
  }

  /// The reader has a line that ended after `bytes` of the body.
  func noteLine(endingAt bytes: Int) {
    lock.withLock {
      if facts.finish == nil { delivery.reads.append(.init(bytes: bytes, at: clock())) }
    }
  }

  // MARK: - Reading the facts

  /// The reader has stopped: nothing more will be noted.
  func close() {
    let ready = lock.withLock { () -> (() -> Void)? in
      isOpen = false
      defer { waiting = nil }
      return waiting
    }
    stopFollowing()
    ready?()
  }

  /// Hands over the facts once nothing more will be noted: at once for a mark nobody closes.
  /// `bodyEnd` is when the whole answer had arrived, by the request's metrics.
  func whenRead(bodyEnd: Date? = nil, _ handler: @escaping @Sendable (ChatStreamFacts) -> Void) {
    let end = bodyEnd.map { clock() + $0.timeIntervalSinceNow }
    let isReady = lock.withLock { () -> Bool in
      if isOpen { waiting = { [self] in handler(read(bodyEnd: end)) } }
      return !isOpen
    }
    if isReady { handler(read(bodyEnd: end)) }
  }

  private func read(bodyEnd: TimeInterval?) -> ChatStreamFacts {
    lock.withLock {
      var facts = facts
      facts.firstTokenDelay = firstTokenEnd.flatMap { delivery.wait(forLineEndingAt: $0) }
      facts.finishDelay = finishEnd.flatMap { delivery.wait(forLineEndingAt: $0, bodyEnd: bodyEnd) }
      return facts
    }
  }
}

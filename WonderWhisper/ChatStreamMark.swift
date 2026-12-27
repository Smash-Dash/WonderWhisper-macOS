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
  private var waiting: (@Sendable (ChatStreamFacts) -> Void)?

  /// `isHedge` is given for a cleanup only, whose reader closes the mark.
  init(isHedge: Bool? = nil, clock: @escaping @Sendable () -> TimeInterval = { DictationClock.now() }) {
    self.clock = clock
    isOpen = isHedge != nil
    facts.isHedge = isHedge
    startedAt = clock()
  }

  /// Notes the first content token. Later calls change nothing.
  func noteFirstToken() {
    lock.withLock { if facts.firstToken == nil { facts.firstToken = clock() - startedAt } }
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
    lock.withLock { if facts.finish == nil { facts.finish = clock() - startedAt } }
  }

  func note(_ details: OpenRouterStreamParser.Details) {
    lock.withLock {
      if let provider = details.provider { facts.provider = provider }
      if let tokens = details.reasoningTokens { facts.reasoningTokens = tokens }
      if let tokens = details.cachedTokens { facts.cachedTokens = tokens }
    }
  }

  /// The provider the gateway has named so far.
  var provider: String? { lock.withLock { facts.provider } }

  /// The reader has stopped: nothing more will be noted.
  func close() {
    let ready = lock.withLock { () -> (() -> Void)? in
      isOpen = false
      guard let waiting else { return nil }
      self.waiting = nil
      let facts = facts
      return { waiting(facts) }
    }
    ready?()
  }

  /// Hands over the facts once nothing more will be noted: at once for a mark nobody closes.
  func whenRead(_ handler: @escaping @Sendable (ChatStreamFacts) -> Void) {
    let now = lock.withLock { () -> ChatStreamFacts? in
      if isOpen { waiting = handler }
      return isOpen ? nil : facts
    }
    if let now { handler(now) }
  }
}

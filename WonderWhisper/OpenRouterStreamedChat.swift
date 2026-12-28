import Foundation

/// How long a streamed chat request may stay silent before it has failed. Nothing limits the
/// whole answer: a long one keeps going for as long as it keeps arriving.
struct ChatStreamDeadlines: Sendable, Equatable {
  /// No content token from any request this long after the first one was sent: failed.
  var firstToken: TimeInterval
  /// The longest gap between two stream events once the answer has started.
  var idle: TimeInterval
  /// No content token this long after the first request was sent: a second request starts (the
  /// hedge) and the first of the two to produce content is kept. Nil never hedges.
  var hedgeAfter: TimeInterval?
  /// The hedge's usual time, when `hedgeAfter` was put off beyond it. A first request that fails
  /// in between for a passing reason, without any text, starts the hedge there and then: without
  /// the longer wait it would have been under way. Nil when nothing was put off.
  var hedgeOnFailureAfter: TimeInterval?

  /// How long a finished answer's stream is still read, for its usage chunk and `[DONE]`.
  static let drainLimit: TimeInterval = 5
}

/// What a streamed chat request did, in durations and flags only.
struct ChatStreamReport: Sendable, Equatable {
  /// First request sent to the kept answer's first content token. Nil when no token was
  /// streamed, which includes an answer that came as one JSON body.
  var firstToken: TimeInterval?
  /// When the second request started, from the first one; nil when there was none.
  var hedgeStartedAfter: TimeInterval?
  /// Whether the kept answer came from the second request.
  var hedgeWon = false
  /// First request sent to the end of the kept answer; nil when there is none.
  var finish: TimeInterval?
  /// First request sent to the end of the whole race, whichever way it went.
  var waited: TimeInterval?
  /// How long the kept answer's first text and end had been here when they were read. The first
  /// is there for an answer that broke off, too.
  var firstTokenDelay: TimeInterval?
  var finishDelay: TimeInterval?
  /// The provider the gateway named for the kept answer.
  var provider: String?
  /// The request left with a key that OpenRouter had not seen for a minute, so part of the wait
  /// was not the provider's (`OpenRouterKeyWarmth`).
  var keyWasCold = false

  var hedged: Bool { hedgeStartedAfter != nil }

  /// The kept request's own time to first token, measured from when that request was sent.
  var requestFirstToken: TimeInterval? {
    guard let firstToken else { return nil }
    return hedgeWon ? firstToken - (hedgeStartedAfter ?? 0) : firstToken
  }
}

/// Why a streamed answer was given up. Its text, if any arrived, is never used.
enum ChatStreamError: Error, LocalizedError, Equatable {
  /// No content token arrived before the first-token deadline.
  case noFirstToken
  /// The answer started and then nothing arrived for the idle timeout.
  case stalled
  /// The model stopped before the answer was complete (`finish_reason` such as `length`).
  case truncated(reason: String)

  var errorDescription: String? {
    switch self {
    case .noFirstToken: return "The AI provider did not start answering in time."
    case .stalled: return "The AI provider stopped sending the answer part-way."
    case .truncated(let reason): return "The AI provider cut the answer short (\(reason))."
    }
  }
}

/// A streamed chat request's whole answer, or why there is none, with what the request did.
struct StreamedChat {
  let result: Result<String, Error>
  var report: ChatStreamReport
  /// Why the first request failed before any text. The second one can fail later for a reason
  /// of its own, which is then the `result`.
  var firstRequestFailure: Error?
}

/// The newest stream data of one request, on the monotonic clock.
private final class ChatStreamActivity: @unchecked Sendable {
  private let lock = NSLock()
  private var lastAt: TimeInterval

  init(at time: TimeInterval) { lastAt = time }

  var last: TimeInterval { lock.withLock { lastAt } }
  func touch(at time: TimeInterval) { lock.withLock { lastAt = time } }
}

/// The request tasks of one streamed chat. Cancelling it stops the running ones there and then
/// and lets no other start, so nothing leaves the Mac after the moment it was called off.
private final class ChatStreamLaunches: @unchecked Sendable {
  private let lock = NSLock()
  private var isCancelled = false
  private var tasks: [Task<Void, Never>] = []

  /// Nil once cancelled.
  func start(_ request: @escaping @Sendable () async -> Void) -> Task<Void, Never>? {
    lock.withLock {
      guard !isCancelled else { return nil }
      let task = Task { await request() }
      tasks.append(task)
      return task
    }
  }

  func cancel() {
    let running = lock.withLock { () -> [Task<Void, Never>] in
      isCancelled = true
      defer { tasks = [] }
      return tasks
    }
    running.forEach { $0.cancel() }
  }
}

private enum ChatStreamEvent {
  /// The request's first content token.
  /// `delay`: how long the first text had been here (`StreamDelivery`).
  case token(request: Int, at: TimeInterval, delay: TimeInterval?)
  /// The answer ended: `reason` is its `finish_reason`, nil when only `[DONE]` said so.
  case finished(request: Int, text: String, reason: String?, facts: ChatStreamFacts)
  case failed(request: Int, error: Error, at: TimeInterval)
  case hedgeDue
  case firstTokenDeadline
  case idleDeadline
  case cancelled
}

extension OpenRouterHTTPClient {
  /// Streams `body` and returns the whole answer once the model has finished it.
  ///
  /// - The answer is complete only at a `finish_reason` or `[DONE]`. A stream that closes
  ///   before either, an error event, or a `finish_reason` of `length` is a failure: partial
  ///   text is never returned.
  /// - The text is returned at the `finish_reason`, and the stream is then read to its end
  ///   (the usage chunk and `[DONE]`), so the connection is left reusable and the gateway sees
  ///   a completed request. Nothing stops reading early, at `</OUTPUT>` or anywhere else.
  /// - `deadlines` limit silence, never the whole answer. When no content token has arrived by
  ///   `hedgeAfter`, one more request starts: `hedgeBody`, or the same one again without it.
  ///   The first of the two to produce content is kept and the other is cancelled; there is
  ///   never a third.
  func completeStreamedChat(
    to url: URL,
    body: ChatRequest,
    hedgeBody: ChatRequest? = nil,
    deadlines: ChatStreamDeadlines,
    clock: @escaping @Sendable () -> TimeInterval = DictationClock.now
  ) async -> StreamedChat {
    let (events, sink) = AsyncStream<ChatStreamEvent>.makeStream()
    let launches = ChatStreamLaunches()
    return await withTaskCancellationHandler {
      await raceStreamedChat(
        to: url, body: body, hedgeBody: hedgeBody ?? body, deadlines: deadlines, clock: clock,
        events: events, sink: sink, launches: launches
      )
    } onCancel: {
      launches.cancel()
      sink.yield(.cancelled)
    }
  }

  private func raceStreamedChat(
    to url: URL,
    body: ChatRequest,
    hedgeBody: ChatRequest,
    deadlines: ChatStreamDeadlines,
    clock: @escaping @Sendable () -> TimeInterval,
    events: AsyncStream<ChatStreamEvent>,
    sink: AsyncStream<ChatStreamEvent>.Continuation,
    launches: ChatStreamLaunches
  ) async -> StreamedChat {
    let startedAt = clock()
    // The session's own timer counts any byte, keep-alive comments included, so it is only a
    // backstop behind the deadlines here.
    let requestTimeout = max(deadlines.firstToken, deadlines.idle) + 5
    var report = ChatStreamReport()
    var requests: [(task: Task<Void, Never>, activity: ChatStreamActivity)] = []
    var failures = 0
    var firstRequestFailure: Error?
    var kept: Int?
    var idleWatch: Task<Void, Never>?

    func startRequest() {
      let index = requests.count
      let activity = ChatStreamActivity(at: clock())
      let task = launches.start {
        await self.runStreamedRequest(
          index, to: url, body: index == 0 ? body : hedgeBody, timeout: requestTimeout, activity: activity,
          clock: clock, sink: sink
        )
      }
      guard let task else { return }
      requests.append((task, activity))
      if index > 0 { report.hedgeStartedAfter = clock() - startedAt }
    }

    startRequest()
    let hedgeTimer = deadlines.hedgeAfter.map { delay in
      Self.streamTimer(after: delay) { sink.yield(.hedgeDue) }
    }
    let firstTokenTimer = Self.streamTimer(after: deadlines.firstToken) {
      sink.yield(.firstTokenDeadline)
    }

    var result: Result<String, Error> = .failure(CancellationError())
    loop: for await event in events {
      switch event {
      case .hedgeDue:
        // The first request is still waiting for its first token (a failed one ended the
        // race already): the one hedge starts.
        if kept == nil, requests.count == 1 { startRequest() }

      case .token(let index, let at, let delay):
        guard kept == nil else { continue }
        kept = index
        report.firstToken = at - startedAt
        report.firstTokenDelay = delay
        report.hedgeWon = index > 0
        // The slower request ends here: its answer is not needed.
        for (other, request) in requests.enumerated() where other != index { request.task.cancel() }
        let activity = requests[index].activity
        let idle = deadlines.idle
        idleWatch = Task {
          while !Task.isCancelled {
            let remaining = activity.last + idle - clock()
            if remaining <= 0 {
              sink.yield(.idleDeadline)
              return
            }
            do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) } catch { return }
          }
        }

      case .finished(let index, let text, let reason, let facts):
        guard kept == nil || kept == index else { continue }
        // A finish before any usable content must not beat an outstanding sibling.
        // A non-streaming endpoint can also finish without a token but supply a whole answer.
        if kept == nil, requests.count > failures + 1,
           !OpenRouterLLMProvider.hasAnswerPrefix(text) {
          failures += 1
          continue
        }
        if kept == nil {
          kept = index
          report.hedgeWon = index > 0
        }
        if let reason, OpenRouterStreamParser.isTruncation(reason) {
          result = .failure(ChatStreamError.truncated(reason: reason))
        } else {
          result = .success(text)
          report.finish = clock() - startedAt
          report.provider = facts.provider
          report.finishDelay = facts.finishDelay
        }
        break loop

      case .failed(let index, let error, let at):
        if let kept {
          guard index == kept else { continue }
          result = .failure(error)
          break loop
        }
        // A request that fails before any text is not sent again. With a hedge already in
        // flight, the other request can still answer.
        failures += 1
        result = .failure(error)
        if index == 0 { firstRequestFailure = error }
        if requests.count == 1, deadlines.hedgeAfter != nil,
           let usual = deadlines.hedgeOnFailureAfter, at - startedAt >= usual,
           Self.isPassing(error) {
          startRequest()
        }
        if failures == requests.count { break loop }

      case .firstTokenDeadline:
        guard kept == nil else { continue }
        result = .failure(ChatStreamError.noFirstToken)
        break loop

      case .idleDeadline:
        result = .failure(ChatStreamError.stalled)
        break loop

      case .cancelled:
        result = .failure(CancellationError())
        break loop
      }
    }

    report.waited = clock() - startedAt
    hedgeTimer?.cancel()
    firstTokenTimer.cancel()
    idleWatch?.cancel()
    sink.finish()
    var finishing: Task<Void, Never>?
    if case .success = result, let kept { finishing = requests[kept].task }
    for request in requests where request.task != finishing { request.task.cancel() }
    if let finishing {
      // The finished answer's stream is read to its end, but not forever.
      Task.detached(priority: .utility) {
        try? await Task.sleep(nanoseconds: UInt64(ChatStreamDeadlines.drainLimit * 1_000_000_000))
        finishing.cancel()
      }
    }
    return StreamedChat(result: result, report: report, firstRequestFailure: firstRequestFailure)
  }

  /// One streaming request. It reports its first content token, then its end or its failure,
  /// and keeps reading until the server closes the stream.
  private func runStreamedRequest(
    _ index: Int,
    to url: URL,
    body: ChatRequest,
    timeout: TimeInterval,
    activity: ChatStreamActivity,
    clock: @escaping @Sendable () -> TimeInterval,
    sink: AsyncStream<ChatStreamEvent>.Continuation
  ) async {
    var ended = false
    do {
      let stream = try await openStream(to: url, body: body, timeout: timeout, isHedge: index > 0)
      let mark = stream.mark
      // The request is logged once its last lines, where the usage is, have been read.
      defer { mark.close() }
      var text = ""
      var sawToken = false
      func add(_ piece: String) {
        guard !piece.isEmpty else { return }
        text += piece
        guard !sawToken else { return }
        mark.noteFirstToken()
        guard OpenRouterLLMProvider.hasAnswerPrefix(text) else { return }
        sawToken = true
        sink.yield(.token(request: index, at: clock(), delay: mark.factsSoFar.firstTokenDelay))
      }
      func end(reason: String?) {
        guard !ended else { return }
        ended = true
        mark.noteFinish()
        // Remembered only once the answer without the refused field has finished.
        if reason.map(OpenRouterStreamParser.isTruncation) != true { stream.remember() }
        sink.yield(.finished(request: index, text: text, reason: reason, facts: mark.factsSoFar))
      }
      // The body of an endpoint that ignored `stream` and answered in one piece.
      var plainBody = ""
      var isEventStream = false
      let bytes = CountedBytes(stream.bytes)
      for try await line in bytes.lines {
        mark.noteLine(endingAt: bytes.count.bytes)
        guard OpenRouterStreamParser.isDataLine(line) else {
          if !isEventStream, plainBody.utf8.count < Self.plainAnswerByteLimit {
            plainBody += line + "\n"
          }
          continue
        }
        isEventStream = true
        activity.touch(at: clock())
        mark.noteData()
        if let details = OpenRouterStreamParser.details(in: line) { mark.note(details) }
        // Past the end only the rest of the stream is read: usage, then `[DONE]`.
        guard !ended else { continue }
        switch OpenRouterStreamParser.event(for: line) {
        case .delta(let piece):
          add(piece)
        case .finished(let piece, let reason):
          add(piece)
          end(reason: reason)
        case .done:
          end(reason: nil)
        case .failure(let status, let message):
          throw ProviderError.http(status: status, body: message)
        case .ignore:
          continue
        }
      }
      if !ended, !isEventStream, let answer = try OpenRouterStreamParser.plainAnswer(in: plainBody) {
        // Whole or not at all: this only decodes when the body arrived complete. Nothing was
        // streamed, so there is no first token: the answer's arrival is not noted as one.
        text = answer.text
        end(reason: answer.finishReason)
      }
      if !ended { throw OpenRouterStreamParser.StreamError.endedEarly }
    } catch {
      if !ended { sink.yield(.failed(request: index, error: error, at: clock())) }
    }
  }

  /// Whether another provider may well answer where this request failed: a busy or broken
  /// server, or a lost connection. A refusal is not one.
  private static func isPassing(_ error: Error) -> Bool {
    if case ProviderError.http(let status, _) = error {
      return status >= 500 || CloudHTTPRetry.retryableStatusCodes.contains(status)
    }
    return error is URLError || error is OpenRouterStreamParser.StreamError
  }

  /// The most of a body that is not an event stream that is kept to decode as one answer.
  private static let plainAnswerByteLimit = 4_000_000

  private static func streamTimer(
    after delay: TimeInterval, fire: @escaping @Sendable () -> Void
  ) -> Task<Void, Never> {
    Task {
      do { try await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000)) } catch { return }
      fire()
    }
  }
}

/// How long dictation cleanup waits for a first content token before it sends the second
/// request to the same provider or wherever the routing leads: measured, per gateway host,
/// model and provider route, from the last answers' own first-token times. A model that is
/// normally slow is not hedged on every dictation, and a fast one is hedged as soon as it is
/// clearly late. Kept in memory only.
enum ChatFirstTokenBudget {
  /// Used until `minimumSamples` answers have been timed.
  static let fallback: TimeInterval = 2.5
  static let minimumSamples = 8
  static let capacity = 20
  /// Never hedge sooner than this, however fast the model usually is.
  static let floor: TimeInterval = 1.0
  /// Room above the measured 95th percentile.
  static let margin = 1.25
  private static let lock = NSLock()
  nonisolated(unsafe) private static var samples: [String: [TimeInterval]] = [:]

  /// `route` keeps the times of requests that ask for different providers apart
  /// (`CleanupProviderRoute.budgetKey`).
  static func hedgeDelay(url: URL, model: String, route: String = "") -> TimeInterval {
    hedgeDelay(for: lock.withLock { samples[key(url: url, model: model, route: route)] ?? [] })
  }

  /// The 95th percentile (nearest rank) of `samples` with `margin`, never under `floor`.
  static func hedgeDelay(for samples: [TimeInterval]) -> TimeInterval {
    guard samples.count >= minimumSamples else { return fallback }
    let sorted = samples.sorted()
    let rank = Int((Double(sorted.count) * 0.95).rounded(.up))
    return max(floor, sorted[min(sorted.count, max(1, rank)) - 1] * margin)
  }

  static func record(_ firstToken: TimeInterval, url: URL, model: String, route: String = "") {
    guard firstToken >= 0 else { return }
    let key = key(url: url, model: model, route: route)
    lock.withLock {
      var recent = samples[key] ?? []
      recent.append(firstToken)
      if recent.count > capacity { recent.removeFirst(recent.count - capacity) }
      samples[key] = recent
    }
  }

  private static func key(url: URL, model: String, route: String) -> String {
    "\(url.host ?? "")|\(model.lowercased())|\(route)"
  }
}

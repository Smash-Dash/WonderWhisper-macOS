import Foundation

/// How long ago OpenRouter last answered a request with the user's key, and the early use of
/// that key which keeps a dictation's cleanup from waiting for it.
///
/// After a minute without a request, OpenRouter takes about 0.3 s longer to start an answer, on
/// a connection that is open and reused. One `GET` for the key itself, sent while the user is
/// still talking, takes that delay away; `ConnectionPrewarmer`'s request without a key does not.
/// The key is the only thing sent, and only to OpenRouter. What comes back is not read.
final class OpenRouterKeyWarmth: @unchecked Sendable {
  /// What a request finds as it leaves.
  struct State: Sendable, Equatable {
    /// Since the key was last answered; nil when it never was since the app was opened.
    var idle: TimeInterval?
    /// The last answer was the early use's, not another request's.
    var wasWarmed = false

    var isCold: Bool { (idle ?? .infinity) >= OpenRouterKeyWarmth.coldAfter }
  }

  /// 24 of 24 requests after this long waited, and nearly none sooner. Each answer starts it anew.
  static let coldAfter: TimeInterval = 60
  /// The early use is due a little before that, so the cleanup still falls inside the minute.
  static let refreshAfter: TimeInterval = 50
  /// Off under the test runner, where no request may leave the process.
  static let shared = OpenRouterKeyWarmth(isEnabled: !AppConfig.isTestRun)

  private let isEnabled: Bool
  private let chatEndpoint: URL
  private let clock: @Sendable () -> TimeInterval
  private let lock = NSLock()
  /// `key` is a hash that means nothing outside this run of the app.
  private var answered: (key: Int, at: TimeInterval, isWarmUp: Bool)?
  private var warming: (id: UUID, task: Task<Void, Never>)?

  /// The default clock goes on while the Mac sleeps and does not follow changes to the time.
  init(
    isEnabled: Bool = true,
    chatEndpoint: URL = AppConfig.openrouterChatCompletions,
    clock: @escaping @Sendable () -> TimeInterval = {
      TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }
  ) {
    self.isEnabled = isEnabled
    self.chatEndpoint = chatEndpoint
    self.clock = clock
  }

  /// Nil for a request that does not go to OpenRouter, or that has no key. The key is read for
  /// OpenRouter only.
  func state(for url: URL, key: @autoclosure () -> String?) -> State? {
    guard isOpenRouter(url), let key = key(), !key.isEmpty else { return nil }
    let now = clock()
    return lock.withLock {
      guard let answered, answered.key == key.hashValue else { return State() }
      return State(idle: max(0, now - answered.at), wasWarmed: answered.isWarmUp)
    }
  }

  func noteAnswer(from url: URL, key: @autoclosure () -> String?, isWarmUp: Bool = false) {
    guard isOpenRouter(url), let key = key(), !key.isEmpty else { return }
    let now = clock()
    lock.withLock { answered = (key.hashValue, now, isWarmUp) }
  }

  /// Uses the key once for a request to `url` that is about to come, unless it was answered
  /// lately. Returns at once, and nothing waits for it or hears of a failure. The task is for a
  /// test to wait for; nil when `url` is not OpenRouter's.
  @discardableResult
  func warm(
    for url: URL, key: @escaping @Sendable () -> String?,
    session: @escaping @Sendable () -> URLSession
  ) -> Task<Void, Never>? {
    guard isOpenRouter(url) else { return nil }
    let id = UUID()
    return lock.withLock {
      if let warming { return warming.task }
      let task = Task.detached(priority: .userInitiated) {
        await self.useKey(for: url, key: key(), session: session)
        self.ended(id)
      }
      warming = (id, task)
      return task
    }
  }

  /// The dictation was called off.
  func cancel() {
    let running = lock.withLock { () -> Task<Void, Never>? in
      defer { warming = nil }
      return warming?.task
    }
    running?.cancel()
  }

  private func ended(_ id: UUID) {
    lock.withLock { if warming?.id == id { warming = nil } }
  }

  private func useKey(for url: URL, key: String?, session: @Sendable () -> URLSession) async {
    guard let key, let state = state(for: url, key: key),
          (state.idle ?? .infinity) > Self.refreshAfter, !Task.isCancelled else { return }
    // A redirect would take the key to another address.
    guard let (_, response) = try? await session().data(
      for: request(key: key), delegate: LocalLLMServer.refuseRedirects
    ), let status = (response as? HTTPURLResponse)?.statusCode, (200...299).contains(status)
    else { return }
    noteAnswer(from: url, key: key, isWarmUp: true)
  }

  private func request(key: String) -> URLRequest {
    let base = chatEndpoint.deletingLastPathComponent().deletingLastPathComponent()
    var request = URLRequest(
      url: base.appending(path: "key"), cachePolicy: .reloadIgnoringLocalCacheData,
      timeoutInterval: 5
    )
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    return request
  }

  private func isOpenRouter(_ url: URL) -> Bool {
    isEnabled && url.scheme?.lowercased() == chatEndpoint.scheme
      && url.host?.lowercased() == chatEndpoint.host && url.port == chatEndpoint.port
  }
}

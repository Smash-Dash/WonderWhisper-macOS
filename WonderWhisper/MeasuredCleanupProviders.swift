import Foundation

/// The providers that cleaned up dictations quickest in our own measurements, per model, and how
/// they have done on this Mac since the app was opened (`ProviderRanking`). Each list is for one
/// exact revision of a model: another revision runs on other machines.
///
/// A list only orders the providers. One that has gone is passed over and the gateway goes on
/// to the next, then to any other provider of the model.
final class MeasuredCleanupProviders: @unchecked Sendable {
  typealias Lists = [(models: [String], providers: [ProviderRanking.Candidate])]

  static let shared = MeasuredCleanupProviders()

  static let measured: Lists = [
    (
      // 28 December 2026, 120 answers each, no reasoning in any of them. The tier has to be
      // named: the bare name of a provider is its slower standard offer. The alias follows new
      // revisions; the list then still works, but should be measured again.
      ["deepseek/deepseek-v4.1-flash-1214", "~deepseek/deepseek-flash-latest"],
      [
        .init(slug: "morph/fast", usual: 0.449),
        .init(slug: "particle-ai/us/fast", usual: 0.486),
        .init(slug: "wafer/fast", usual: 0.512)
      ]
    )
  ]

  private let lists: Lists
  /// The time of day: unlike the uptime clock it goes on while the Mac sleeps.
  private let clock: @Sendable () -> TimeInterval
  private let lock = NSLock()
  private var rankings: [String: ProviderRanking] = [:]
  private var refused: Set<String> = []

  init(
    lists: Lists = MeasuredCleanupProviders.measured,
    clock: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSinceReferenceDate }
  ) {
    self.lists = lists
    self.clock = clock
  }

  /// The providers to ask for now, in order. Empty for a model that was not measured, and for
  /// one whose list was refused.
  func order(for model: String) -> [String] {
    let now = clock()
    return lock.withLock {
      refused.contains(model.lowercased()) ? [] : ranking(for: model)?.order(at: now) ?? []
    }
  }

  // MARK: - Results

  /// Takes in what a cleanup that asked for `asked` showed about its providers.
  func record(_ report: ChatStreamReport, failure: Error?, characters: Int, asked: [String], model: String) {
    let now = clock()
    let signals = Self.signals(report, failure: failure, characters: characters, asked: asked, at: now)
    guard !signals.isEmpty else { return }
    lock.withLock {
      guard var ranking = ranking(for: model) else { return }
      signals.forEach { ranking.add($0) }
      rankings[model.lowercased()] = ranking
    }
  }

  static func signals(
    _ report: ChatStreamReport, failure: Error?, characters: Int, asked: [String], at now: TimeInterval
  ) -> [ProviderRanking.Signal] {
    guard let first = asked.first else { return [] }
    var signals: [ProviderRanking.Signal] = []
    let second = CleanupProviderRoute.others(in: asked).first
    let hedgedAfter = report.hedgeStartedAfter ?? 0
    // The first provider had not answered when the second one's answer arrived. What this Mac
    // took to read that answer is not the first one's doing.
    // Nor is what OpenRouter took over a key it had not seen for a minute.
    let keyDelay = report.keyWasCold ? CleanupProviderRoute.coldKeyDelay : 0
    if report.hedgeWon, let read = report.firstToken ?? report.finish {
      let arrived = max(hedgedAfter, read - (report.firstTokenDelay ?? 0)) - keyDelay
      signals.append(.init(slug: first, seconds: arrived, at: now))
    }
    // Silence counts against whoever was silent: the one whose answer broke off, or everyone
    // that was asked when no answer began.
    if let waited = report.waited {
      let isSilent = failure as? ChatStreamError == .noFirstToken
      let brokeOff = failure as? ChatStreamError == .stalled
      if isSilent || (brokeOff && !report.hedgeWon) {
        signals.append(.init(slug: first, seconds: waited, at: now))
      }
      if let second, (isSilent && report.hedged) || (brokeOff && report.hedgeWon) {
        signals.append(.init(slug: second, seconds: max(0, waited - hedgedAfter), at: now))
      }
    }
    guard failure == nil, let finish = report.finish, let firstToken = report.firstToken else {
      return signals
    }
    let start = report.hedgeWon ? hedgedAfter : 0
    guard let expected = report.hedgeWon ? second : first else { return signals }
    var answered: String? = expected
    if let name = report.provider, !isProvider(expected, named: name) {
      // The gateway passed over the provider it was asked for: that one could not answer.
      signals.append(.init(slug: expected, seconds: unavailableSeconds, at: now))
      answered = asked.first { isProvider($0, named: name) }
    }
    // How much of an answer's time was the key's is not known, so a cold one has no time at all.
    if let answered, !report.keyWasCold {
      // What this Mac took to read an answer that was already here is not the provider's doing.
      let first = max(0, firstToken - start - (report.firstTokenDelay ?? 0))
      signals.append(.init(
        slug: answered, firstToken: first,
        finish: max(first, finish - start - (report.finishDelay ?? 0)),
        characters: characters, at: now
      ))
    }
    return signals
  }

  /// What being passed over counts as: slower than any provider in a list is when it is well.
  static let unavailableSeconds: TimeInterval = 2

  /// Whether the name a gateway answers with ("Particle AI") is that of a slug
  /// (`particle-ai/us/fast`).
  static func isProvider(_ slug: String, named name: String) -> Bool {
    func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
    return plain(CleanupProviderRoute.base(slug)) == plain(name)
  }

  // MARK: - A refused list

  /// The statuses of a request turned down for the providers it asks for: a tier the account
  /// may not use (403), no such provider (404), or a field that is not accepted (400).
  static func isRefusal(_ error: Error) -> Bool {
    guard case ProviderError.http(let status, _) = error else { return false }
    return [400, 403, 404].contains(status)
  }

  /// Leaves the model's list alone until the app is opened again.
  func markRefused(model: String) {
    lock.withLock { _ = refused.insert(model.lowercased()) }
  }

  /// Call with the lock held.
  private func ranking(for model: String) -> ProviderRanking? {
    let model = model.lowercased()
    return rankings[model] ?? lists.first { $0.models.contains(model) }.map { ProviderRanking($0.providers) }
  }
}

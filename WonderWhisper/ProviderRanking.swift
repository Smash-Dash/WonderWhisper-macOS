import Foundation

/// Puts the providers of one model in the order to ask them in: a measured starting order,
/// changed by how quickly each has answered on this Mac lately. A provider that is only slow is
/// not left by the gateway, which moves on for errors alone.
///
/// Pure: it is told every result and the time, asks nobody and keeps nothing on disk.
struct ProviderRanking: Sendable, Equatable {
  struct Candidate: Sendable, Equatable {
    /// The slug a request names it by, tier included.
    let slug: String
    /// Seconds a typical answer took when the starting order was measured.
    let usual: TimeInterval
  }

  /// One sign of how quickly a provider would answer now. A finished cleanup is one; anything
  /// else that can be put as a time for a typical answer can be another, with a lower weight if
  /// it says less.
  struct Signal: Sendable, Equatable {
    let slug: String
    let seconds: TimeInterval
    /// Seconds on any clock that keeps running, the same one `order(at:)` is asked with.
    let at: TimeInterval
    var weight = 1.0

    init(slug: String, seconds: TimeInterval, at: TimeInterval, weight: Double = 1) {
      self.slug = slug
      self.seconds = seconds
      self.at = at
      self.weight = weight
    }

    /// An answer. A long one takes longer to write, which says nothing about the provider, so
    /// its writing time counts as that of a typical one.
    init(
      slug: String, firstToken: TimeInterval, finish: TimeInterval, characters: Int, at: TimeInterval
    ) {
      let share = min(1, Double(Self.typicalCharacters) / Double(max(1, characters)))
      self.init(slug: slug, seconds: firstToken + max(0, finish - firstToken) * share, at: at)
    }

    static let typicalCharacters = 400
  }

  /// The newest results that count for a provider, by weight.
  static let window = 4.0
  /// The time in which a result loses half its weight. The starting order never loses any, so a
  /// provider that was slow is tried again after a while.
  static let halfLife: TimeInterval = 1_200
  /// An earlier provider keeps its place until another is quicker by more than this.
  static let slack = 1.25

  let candidates: [Candidate]
  private var signals: [Signal] = []

  init(_ candidates: [Candidate]) { self.candidates = candidates }

  /// Results of a provider that is not in the list say nothing about its order.
  mutating func add(_ signal: Signal) {
    guard signal.seconds.isFinite, signal.seconds >= 0, signal.weight > 0,
          candidates.contains(where: { $0.slug == signal.slug }) else { return }
    signals.append(signal)
    var room = Self.window
    var kept: [Signal] = []
    for old in signals.reversed() where old.slug != signal.slug || room > 0 {
      if old.slug == signal.slug { room -= old.weight }
      kept.append(old)
    }
    signals = kept.reversed()
  }

  /// Every candidate, the one to ask first at the front.
  func order(at now: TimeInterval) -> [String] {
    var left = candidates.map { (slug: $0.slug, seconds: expected($0, at: now)) }
    var order: [String] = []
    while let quickest = left.map(\.seconds).min(),
          let next = left.firstIndex(where: { $0.seconds <= quickest * Self.slack }) {
      order.append(left.remove(at: next).slug)
    }
    return order
  }

  /// The weighted median of the measured time and the recent results: one very slow answer
  /// moves it no further than any other slow one would.
  private func expected(_ candidate: Candidate, at now: TimeInterval) -> TimeInterval {
    let recent = signals.filter { $0.slug == candidate.slug }.map { signal in
      (seconds: signal.seconds, weight: signal.weight * pow(0.5, max(0, now - signal.at) / Self.halfLife))
    }
    let all = (recent + [(seconds: candidate.usual, weight: 1)]).sorted { $0.seconds < $1.seconds }
    let half = all.reduce(0) { $0 + $1.weight } / 2
    var passed = 0.0
    for value in all {
      passed += value.weight
      if passed >= half { return value.seconds }
    }
    return candidate.usual
  }
}

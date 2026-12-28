import Foundation

/// Which OpenRouter providers the cleanup of a dictation may go to.
enum CleanupProviderRoute: Sendable, Equatable {
  /// No provider is named: the routing setting's sort decides, as for every other request.
  case routing
  /// The measured providers of a known model, in the order to ask them. Others may still answer
  /// when none of these can.
  case measured([String])
  /// The one provider the user chose. The text goes nowhere else.
  case fixed(String)

  /// The user's own provider wins. The measured list serves the Auto and Latency routings;
  /// any other routing is the user's choice of a sort and is kept.
  static func resolve(fixed: String?, measured: [String], preference: String) -> CleanupProviderRoute {
    if let fixed, !fixed.isEmpty { return .fixed(fixed) }
    let chosen = preference.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !measured.isEmpty, ["", "auto", "latency"].contains(chosen) else { return .routing }
    return .measured(measured)
  }

  var isMeasured: Bool {
    if case .measured = self { return true }
    return false
  }

  /// The `provider` field of the first request. Nil leaves the routing setting's own.
  var options: OpenRouterHTTPClient.ChatRequest.ProviderOptions? {
    switch self {
    case .routing: return nil
    case .measured(let providers): return .init(order: providers)
    case .fixed(let provider): return .init(only: [provider])
    }
  }

  /// Leaves the flex and priority offers out of a provider's bare name. A tier the slug names
  /// wins over it, checked with real requests. It does not leave out a provider's other regions.
  var serviceTier: String? {
    if case .fixed = self { return "default" }
    return nil
  }

  /// The `provider` field of the second request, when it differs from the first one's: the
  /// list from its first other provider on, and never the provider the first request asked for.
  var hedgeOptions: OpenRouterHTTPClient.ChatRequest.ProviderOptions? {
    guard case .measured(let providers) = self, let first = providers.first else { return nil }
    let others = Self.others(in: providers)
    return others.isEmpty ? nil : .init(order: others, ignore: [Self.base(first)])
  }

  /// When a second request to another provider is due. Fixed: the measured providers start to
  /// answer in 0.36 to 0.5 s, and a delay taken from past answers would grow with the very
  /// slowness it is there for. Nil when the second request would go to the same provider: its
  /// delay is measured (`ChatFirstTokenBudget`).
  var hedgeDelay: TimeInterval? { hedgeOptions == nil ? nil : 0.55 }

  /// How much later that is after a minute without a request. The first byte then came 0.3 s
  /// later, and the slowest of 20 answers began after 0.82 s: 0.55 s was too soon for all of
  /// them, and 0.85 s for none.
  static let coldKeyDelay: TimeInterval = 0.3

  /// How much later it is for a long text. Up to 280 words the first token came at most 0.2 ms
  /// later for each word. Past half a second more, an answer is late whatever its length.
  static func textDelay(words: Int) -> TimeInterval {
    min(0.5, Double(max(0, words)) * 0.000_2)
  }

  /// The offers in `providers` that are not from the first one's provider.
  static func others(in providers: [String]) -> [String] {
    guard let first = providers.first.map(base) else { return [] }
    return providers.filter { base($0) != first }
  }

  /// Keeps the first-token times of different routes to one model apart.
  var budgetKey: String {
    switch self {
    case .routing: return ""
    case .measured: return "measured"
    case .fixed(let provider): return "only:" + provider
    }
  }

  /// The provider in a slug such as `fireworks/ultrafast`, without its tier or variant.
  static func base(_ slug: String) -> String {
    slug.split(separator: "/", maxSplits: 1).first.map(String.init) ?? slug
  }
}

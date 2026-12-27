import Foundation

/// One provider OpenRouter can send a model's requests to, with its price.
struct OpenRouterModelProvider: Identifiable, Equatable, Sendable {
  /// The slug a request names it by.
  let tag: String
  let name: String
  /// Dollars per million tokens.
  let inputPrice: Double
  let outputPrice: Double

  var id: String { tag }

  /// The name, with what tells one offer of a provider from another: "Particle AI (US, fast)".
  var title: String {
    let variant = tag.split(separator: "/").dropFirst()
      .map { $0 == "us" ? "US" : String($0) }.joined(separator: ", ")
    return variant.isEmpty ? name : "\(name) (\(variant))"
  }

  var price: String { "\(Self.dollars(inputPrice)) / \(Self.dollars(outputPrice))" }

  private static func dollars(_ amount: Double) -> String {
    String(format: amount > 0 && amount < 0.1 ? "$%.3f" : "$%.2f", amount)
  }
}

/// Asks OpenRouter which providers serve a model now. The list is public: no key is sent, and
/// nothing but the model's ID.
enum OpenRouterProviderCatalog {
  typealias Loader = @Sendable (_ model: String) async throws -> [OpenRouterModelProvider]

  /// A test run asks nobody.
  static let live: Loader = { model in
    guard !AppConfig.isTestRun else { return [] }
    return try await providers(of: model) { try await fetch($0) }
  }

  /// A `~…-latest` alias has no providers of its own: they are those of the model it stands for.
  static func providers(
    of model: String, fetch: (URL) async throws -> Data
  ) async throws -> [OpenRouterModelProvider] {
    let endpoints = AppConfig.openrouterModels.appending(path: "\(model)/endpoints")
    let own = try decode(try await fetch(endpoints))
    guard own.isEmpty, model.hasPrefix("~") else { return own }
    let details = AppConfig.openrouterModels.deletingLastPathComponent().appending(path: "model/\(model)")
    let alias = try JSONDecoder().decode(AliasResponse.self, from: try await fetch(details))
    guard let target = alias.data.alias_target?.slug, !target.hasPrefix("~") else { return [] }
    return try decode(try await fetch(AppConfig.openrouterModels.appending(path: "\(target)/endpoints")))
  }

  /// The providers that are up, by name. Flex offers are left out: they are cheap because they
  /// make a request wait.
  static func decode(_ data: Data) throws -> [OpenRouterModelProvider] {
    let endpoints = try JSONDecoder().decode(EndpointsResponse.self, from: data).data.endpoints ?? []
    var seen: Set<String> = []
    return endpoints
      .filter { ($0.status ?? 0) >= 0 && $0.service_tier != "flex" && seen.insert($0.tag).inserted }
      .map {
        OpenRouterModelProvider(
          tag: $0.tag,
          name: $0.provider_name,
          inputPrice: (Double($0.pricing.prompt) ?? 0) * 1_000_000,
          outputPrice: (Double($0.pricing.completion) ?? 0) * 1_000_000
        )
      }
      .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
  }

  private static func fetch(_ url: URL) async throws -> Data {
    let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    let (data, response) = try await OpenRouterHTTPClient.session.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200...299).contains(status) else {
      throw ProviderError.http(status: status, body: OpenRouterStreamParser.errorMessage(in: data))
    }
    return data
  }

  private struct EndpointsResponse: Decodable {
    struct Model: Decodable { let endpoints: [Endpoint]? }
    struct Endpoint: Decodable {
      struct Pricing: Decodable {
        let prompt: String
        let completion: String
      }
      let tag: String
      let provider_name: String
      let service_tier: String?
      let status: Int?
      let pricing: Pricing
    }
    let data: Model
  }

  private struct AliasResponse: Decodable {
    struct Model: Decodable {
      struct Target: Decodable { let slug: String }
      let alias_target: Target?
    }
    let data: Model
  }
}

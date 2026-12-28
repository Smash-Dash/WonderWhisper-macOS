import Foundation
import os
import Testing
@testable import WonderWhisper

/// Which providers a dictation's cleanup asks OpenRouter for: the measured list, the user's own
/// choice, or neither. Checked on the requests a loopback server receives.
struct CleanupProviderRouteTests {
  private typealias Server = ChatStreamStubServer

  private static let list = ["quick/ultrafast", "second", "quick/us", "third/fast"]
  private static let answer: [Server.Step] = [
    .send(Server.delta("Clean text.")), .send(Server.finish() + Server.usage + Server.done), .end
  ]

  private static func server(_ responses: Server.Response...) async throws -> (Server, URL) {
    let server = try Server(responses)
    return (server, try await server.start())
  }

  /// The first request of a measured model never gets an answer, any other does.
  private static func stallingServer() async throws -> (Server, URL) {
    let server = try Server { _, request in
      isFirst(request) ? .stream([.send(Server.comment), .stall]) : .stream(answer)
    }
    return (server, try await server.start())
  }

  /// Asks for the list's own first provider; the second request ignores that one.
  private static func isFirst(_ request: Server.Request) -> Bool {
    let routing = try? routing(request)
    return routing?["order"] != nil && routing?["ignore"] == nil
  }

  /// Each provider gets lists of its own, so no test learns from another.
  private static func provider(
    preference: String = "auto", choice: String? = nil, list: [String] = list,
    hedgeCount: CleanupHedgeCount = CleanupHedgeCount()
  ) -> OpenRouterLLMProvider {
    OpenRouterLLMProvider(
      client: OpenRouterHTTPClient(
        apiKeyProvider: { "provider-route-placeholder-key" },
        session: URLSession(configuration: .ephemeral)
      ),
      routingPrefProvider: { preference },
      providerChoice: { _ in choice },
      measuredProviders: MeasuredCleanupProviders(lists: lists(list)), hedgeCount: hedgeCount
    )
  }

  private static func lists(_ list: [String]) -> MeasuredCleanupProviders.Lists {
    guard !list.isEmpty else { return [] }
    return [(models, list.map { .init(slug: $0, usual: 0.45) })]
  }

  /// First-token times are kept per model, so each test takes the next of these.
  private static let models = (0..<200).map { "vendor/route-\($0)" }
  private static let taken = OSAllocatedUnfairLock(initialState: 0)
  private static func model() -> String {
    models[taken.withLock { index in
      defer { index += 1 }
      return index
    }]
  }

  private static func clean(
    _ provider: OpenRouterLLMProvider, url: URL, model: String, words: Int = 12,
    hedgeAfter: TimeInterval? = nil
  ) async -> StreamedCleanup {
    await provider.processStreamed(
      text: "tidy this up", userPrompt: "", settings: LLMSettings(endpoint: url, model: model),
      dictation: DictationCleanupRequest(transcriptWords: words),
      deadlines: ChatStreamDeadlines(firstToken: 60, idle: 60, hedgeAfter: hedgeAfter)
    )
  }

  private static func json(_ request: Server.Request) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
  }

  private static func routing(_ request: Server.Request) throws -> NSDictionary? {
    try json(request)["provider"] as? NSDictionary
  }

  // MARK: - What is asked for

  @Test(arguments: [("auto", 12), ("auto", 400), ("", 12), ("latency", 12), ("latency", 400)])
  func aMeasuredModelAsksForItsQuickestProviders(preference: String, words: Int) async throws {
    let (server, url) = try await Self.server(.stream(Self.answer))
    defer { server.stop() }

    let cleaned = await Self.clean(
      Self.provider(preference: preference), url: url, model: Self.model(), words: words
    )

    #expect(try cleaned.result.get() == "Clean text.")
    let request = try #require(server.requests.first)
    // Only the order: no sort beside it, and fallbacks stay on by default.
    #expect(try Self.routing(request) == ["order": Self.list])
    #expect(try Self.json(request)["service_tier"] == nil)
    #expect(server.requests.count == 1)
  }

  /// Throughput is the user's own choice of a sort, with a measured model too.
  @Test func throughputKeepsItsSort() async throws {
    let (server, url) = try await Self.server(.stream(Self.answer))
    defer { server.stop() }
    _ = await Self.clean(Self.provider(preference: "throughput"), url: url, model: Self.model())
    let request = try #require(server.requests.first)
    #expect(try Self.routing(request) == ["sort": "throughput"])
    #expect(try Self.json(request)["service_tier"] == nil)
  }

  @Test(arguments: [(12, "latency"), (400, "throughput")])
  func aModelWithoutAListIsSortedAsBefore(words: Int, sort: String) async throws {
    let (server, url) = try await Self.server(.stream(Self.answer))
    defer { server.stop() }
    _ = await Self.clean(Self.provider(list: []), url: url, model: Self.model(), words: words)
    let request = try #require(server.requests.first)
    #expect(try Self.routing(request) == ["sort": sort])
    #expect(try Self.json(request)["service_tier"] == nil)
  }

  /// Only the cleanup of a live dictation uses the list. The callers of `process` do not.
  @Test func otherRequestsNeverUseTheList() async throws {
    let provider = Self.provider(preference: "latency")
    let settings = LLMSettings(endpoint: AppConfig.openrouterChatCompletions, model: Self.model())
    for isCleanup in [false, true] {
      let request = provider.prepare(
        text: "text", userPrompt: "", settings: settings, imageAttachment: nil,
        stripsThinkBlocks: isCleanup
      )
      #expect(request.body.provider == .init(sort: "latency"))
      #expect(request.body.service_tier == nil)
      #expect(request.hedgeBody == nil && request.bodyWithoutList == nil)
    }
  }

  /// Provider routing belongs to OpenRouter: no other gateway is sent any of it.
  @Test(arguments: ["vercel:vendor/model", "local:model"])
  func otherGatewaysAreSentNoProvider(model: String) {
    let request = Self.provider(choice: "second").prepare(
      text: "text", userPrompt: "",
      settings: LLMSettings(endpoint: AppConfig.openrouterChatCompletions, model: model),
      imageAttachment: nil, stripsThinkBlocks: true,
      dictation: DictationCleanupRequest(transcriptWords: 12)
    )
    #expect(request.body.provider == nil)
    #expect(request.body.service_tier == nil)
    #expect(request.hedgeBody == nil)
  }

  // MARK: - The second request

  /// It asks for the rest of the list and never the provider that is already being waited for,
  /// in any of its tiers. A third request never starts.
  @Test func theHedgeGoesToAnotherProvider() async throws {
    let (server, url) = try await Self.stallingServer()
    defer { server.stop() }

    let cleaned = await Self.clean(Self.provider(), url: url, model: Self.model(), hedgeAfter: 0.5)

    #expect(try cleaned.result.get() == "Clean text.")
    #expect(cleaned.report?.hedgeWon == true)
    #expect(await server.wait { $0.finishedResponses.count == 1 && $0.requests.count == 2 })
    let requests = server.requests.sorted { first, _ in Self.isFirst(first) }
    #expect(requests.count == 2)
    #expect(try Self.routing(requests[0]) == ["order": Self.list])
    #expect(try Self.routing(requests[1]) == ["order": ["second", "third/fast"], "ignore": ["quick"]])
    // Nothing else differs.
    var first = try Self.json(requests[0])
    var second = try Self.json(requests[1])
    first["provider"] = nil
    second["provider"] = nil
    #expect(first as NSDictionary == second as NSDictionary)
  }

  /// The user's provider is the only one asked, by the second request as well.
  @Test func theHedgeStaysWithTheChosenProvider() async throws {
    let (server, url) = try await Self.server(
      .stream([.send(Server.comment), .stall]), .stream(Self.answer)
    )
    defer { server.stop() }

    let cleaned = await Self.clean(
      Self.provider(preference: "throughput", choice: "chosen/fp8"), url: url, model: Self.model(),
      hedgeAfter: 0.5
    )

    #expect(try cleaned.result.get() == "Clean text.")
    #expect(server.requests.count == 2)
    for request in server.requests {
      #expect(try Self.routing(request) == ["only": ["chosen/fp8"]])
      #expect(try Self.json(request)["service_tier"] as? String == "default")
    }
  }

  /// A fixed time for the providers of a list, whatever was measured before. Any other second
  /// request keeps its measured delay, per route.
  @Test func theHedgeToAnotherProviderIsDueAtAFixedTime() throws {
    #expect(CleanupProviderRoute.measured(Self.list).hedgeDelay == 0.55)
    #expect(CleanupProviderRoute.measured(["one/a", "one/b"]).hedgeOptions == nil)
    #expect(CleanupProviderRoute.measured(["one/a", "one/b"]).hedgeDelay == nil)
    #expect(CleanupProviderRoute.fixed("one").hedgeDelay == nil)
    #expect(CleanupProviderRoute.routing.hedgeDelay == nil)

    let url = try #require(URL(string: "https://route-budget.example.test/v1"))
    let model = Self.model()
    let fixed = CleanupProviderRoute.fixed("one").budgetKey
    for _ in 0..<8 { ChatFirstTokenBudget.record(4, url: url, model: model, route: fixed) }
    #expect(ChatFirstTokenBudget.hedgeDelay(url: url, model: model, route: fixed) == 5)
    #expect(ChatFirstTokenBudget.hedgeDelay(url: url, model: model)
      == ChatFirstTokenBudget.fallback)
  }

  /// The app's own deadlines: the second request is due at the same time, though this model has
  /// been slow all along.
  @Test func aSlowSpellDoesNotPutTheHedgeOff() {
    let model = Self.model()
    let settings = LLMSettings(
      endpoint: AppConfig.openrouterChatCompletions, model: model, timeout: 60
    )
    for route in ["", "measured"] {
      for _ in 0..<20 {
        ChatFirstTokenBudget.record(6, url: settings.endpoint, model: model, route: route)
      }
    }
    func hedgeAfter(_ provider: OpenRouterLLMProvider) -> TimeInterval? {
      let request = provider.prepare(
        text: "text", userPrompt: "", settings: settings, imageAttachment: nil,
        stripsThinkBlocks: true, dictation: DictationCleanupRequest(transcriptWords: 12)
      )
      return OpenRouterLLMProvider.deadlines(for: request, route: request.route).hedgeAfter
    }
    #expect(hedgeAfter(Self.provider()) == 0.55 + CleanupProviderRoute.textDelay(words: 12))
    // Without a list it follows the past answers, as before.
    #expect(hedgeAfter(Self.provider(list: [])) == 7.5)
  }

  @Test func theSecondRequestsAreCounted() {
    let count = CleanupHedgeCount()
    #expect(count.note(ChatStreamReport()) == "[LLMHedge] cleanups=1 hedges=0 won=0")
    #expect(count.note(ChatStreamReport(hedgeStartedAfter: 0.55))
      == "[LLMHedge] cleanups=2 hedges=1 won=0")
    #expect(count.note(ChatStreamReport(hedgeStartedAfter: 0.55, hedgeWon: true))
      == "[LLMHedge] cleanups=3 hedges=2 won=1")
  }

  // MARK: - A request that is thrown away

  /// A cancelled cleanup is not a slow one, also when the second request had begun to answer:
  /// the order, the first-token budget and the count stay as they were, and both requests end.
  @Test(arguments: [false, true])
  func aCancelledCleanupTeachesNothingAndLeavesNothingRunning(secondAnswers: Bool) async throws {
    let started: [Server.Step] = secondAnswers
      ? [.send(Server.delta("Clean")), .stall] : [.send(Server.comment), .stall]
    let server = try Server { _, request in
      Self.isFirst(request) ? .stream([.send(Server.comment), .stall]) : .stream(started)
    }
    let url = try await server.start()
    defer { server.stop() }
    let count = CleanupHedgeCount()
    let provider = Self.provider(hedgeCount: count)
    let model = Self.model()
    let settings = LLMSettings(endpoint: url, model: model)
    // Twice: two real stalls would put another provider first.
    for round in 1...2 {
      let cleanup = Task { await Self.clean(provider, url: url, model: model, hedgeAfter: 0.3) }
      #expect(await server.wait { $0.requests.count == round * 2 })
      // Time for the second one's first words to be read.
      try await Task.sleep(nanoseconds: 200_000_000)
      cleanup.cancel()
      let cleaned = await cleanup.value
      #expect(throws: CancellationError.self) { try cleaned.result.get() }
      #expect(await server.wait { $0.abandonedRequests.count == round * 2 }, "both have ended")
    }
    let next = provider.prepare(
      text: "text", userPrompt: "", settings: settings, imageAttachment: nil,
      stripsThinkBlocks: true, dictation: DictationCleanupRequest(transcriptWords: 12)
    )
    #expect(next.body.provider?.order == Self.list)
    #expect(ChatFirstTokenBudget.hedgeDelay(url: url, model: model, route: "measured")
      == ChatFirstTokenBudget.fallback)
    #expect(count.note(ChatStreamReport()) == "[LLMHedge] cleanups=1 hedges=0 won=0")
    #expect(server.requests.count == 4, "nothing was sent after a cancellation")
  }

  @Test func aCleanupCancelledBeforeItStartsSendsNothing() async throws {
    let (server, url) = try await Self.server(.stream(Self.answer))
    defer { server.stop() }
    let provider = Self.provider()
    let model = Self.model()
    let cleanup = Task {
      while !Task.isCancelled { await Task.yield() }
      return await Self.clean(provider, url: url, model: model)
    }
    cleanup.cancel()
    let cleaned = await cleanup.value
    #expect(throws: CancellationError.self) { try cleaned.result.get() }
    #expect(server.requests.isEmpty)
  }

  /// An answer that came in full and is thrown away: only once it is used does it say anything
  /// about its provider.
  @Test func anAnswerTeachesOnlyOnceItIsUsed() async throws {
    let (server, url) = try await Self.server(.stream(Self.answer))
    defer { server.stop() }
    let count = CleanupHedgeCount()
    let model = Self.model()
    let call = DictationCleanupCall(
      llm: Self.provider(hedgeCount: count), text: "tidy this up", userPrompt: "",
      settings: LLMSettings(endpoint: url, model: model),
      dictation: DictationCleanupRequest(transcriptWords: 12), sessionEpoch: 1
    )
    let cleaned = await call.send()
    #expect(try cleaned.result.get() == "Clean text.")
    #expect(count.note(ChatStreamReport()) == "[LLMHedge] cleanups=1 hedges=0 won=0")
    cleaned.learn()
    #expect(count.note(ChatStreamReport()) == "[LLMHedge] cleanups=3 hedges=0 won=0")
  }

  /// Escape at the very last moment, as a request is about to leave: the first one, the second
  /// one after a slow start, and the one without a list after a refusal. The request that is due
  /// then is not sent.
  @Test(arguments: ["first", "hedge", "retry"])
  func nothingLeavesAfterACancellation(at moment: String) async throws {
    let refusal = #"{"error":{"message":"This tier is not allowed for this key"}}"#
    let server = try Server { _, _ in
      moment == "retry" ? .error(403, refusal) : .stream([.send(Server.comment), .stall])
    }
    let url = try await server.start()
    defer { server.stop() }
    let cleanup = OSAllocatedUnfairLock<Task<StreamedCleanup, Never>?>(initialState: nil)
    let isStored = DictationReplayHarness.BlockingGate()
    let keysRead = DictationReplayHarness.Counter()
    let provider = OpenRouterLLMProvider(
      client: OpenRouterHTTPClient(
        apiKeyProvider: {
          // Read while a request is being put together, right before it is sent.
          keysRead.add()
          if keysRead.count == (moment == "first" ? 1 : 2) {
            isStored.wait()
            cleanup.withLock { $0 }?.cancel()
          }
          return "provider-route-placeholder-key"
        },
        session: URLSession(configuration: .ephemeral)
      ),
      routingPrefProvider: { "auto" }, providerChoice: { _ in nil },
      measuredProviders: MeasuredCleanupProviders(lists: Self.lists(Self.list)),
      hedgeCount: CleanupHedgeCount()
    )
    let model = Self.model()
    let task = Task {
      await Self.clean(provider, url: url, model: model, hedgeAfter: moment == "hedge" ? 0.01 : nil)
    }
    cleanup.withLock { $0 = task }
    isStored.open()
    let cleaned = await task.value
    #expect(throws: CancellationError.self) { try cleaned.result.get() }
    #expect(keysRead.count == (moment == "first" ? 1 : 2))
    // The server answers its requests in order: this one is the last it can have seen.
    var probe = URLRequest(url: url)
    probe.httpMethod = "POST"
    probe.httpBody = Data("probe".utf8)
    let probing = Task { try await URLSession(configuration: .ephemeral).bytes(for: probe) }
    #expect(await server.wait { $0.requests.contains { $0.body == Data("probe".utf8) } })
    probing.cancel()
    #expect(server.requests.count <= (moment == "first" ? 1 : 2), "the probe, and what had left before")
  }

  // MARK: - A list that is turned down

  /// The same dictation is still cleaned up, with the request it would have been without a
  /// list, and the next one does not ask again.
  @Test(arguments: [400, 403, 404])
  func aRefusedListFallsBackToTheSort(status: Int) async throws {
    let refusal = #"{"error":{"message":"This tier is not allowed for this key"}}"#
    let (server, url) = try await Self.server(
      .error(status, refusal), .stream(Self.answer), .stream(Self.answer)
    )
    defer { server.stop() }
    let model = Self.model()
    let provider = Self.provider()

    #expect(try await Self.clean(provider, url: url, model: model).result.get() == "Clean text.")
    #expect(try await Self.clean(provider, url: url, model: model).result.get() == "Clean text.")

    #expect(server.requests.count == 3)
    #expect(try server.requests.map { try Self.routing($0) } == [
      ["order": Self.list], ["sort": "latency"], ["sort": "latency"]
    ])
    #expect(try Self.json(server.requests[1])["service_tier"] == nil)
  }

  /// The refusal comes after the second request has left, which then fails for a reason of its
  /// own. In whichever order the two fail, the dictation is still sent once without the list.
  @Test(arguments: [true, false])
  func aRefusalIsNotLostToTheSecondRequest(isRefusedFirst: Bool) async throws {
    let refusal = #"{"error":{"message":"This tier is not allowed for this key"}}"#
    let server = try Server { _, request in
      let routing = try? Self.routing(request)
      if routing?["sort"] != nil { return .stream(Self.answer) }
      let isRefused = Self.isFirst(request)
      return .error(isRefused ? 403 : 503, isRefused ? refusal : #"{"error":{"message":"Down"}}"#) {
        // Both are under way before either fails, and then one fails after the other.
        $0.requests.count == 2 && (isRefused == isRefusedFirst || $0.finishedResponses.count == 1)
      }
    }
    let url = try await server.start()
    defer { server.stop() }
    let model = Self.model()
    let provider = Self.provider()

    let cleaned = await Self.clean(provider, url: url, model: model, hedgeAfter: 0.05)
    #expect(try cleaned.result.get() == "Clean text.")
    #expect(server.requests.count == 3)
    #expect(try Self.routing(server.requests[2]) == ["sort": "latency"])

    #expect(try await Self.clean(provider, url: url, model: model).result.get() == "Clean text.")
    #expect(try Self.routing(server.requests[3]) == ["sort": "latency"], "not asked for again")
  }

  /// Any other failure is not the list's: it is reported, not sent again.
  @Test(arguments: [401, 402, 429, 503])
  func anotherFailureIsNotSentAgain(status: Int) async throws {
    let (server, url) = try await Self.server(.error(status, #"{"error":{"message":"No"}}"#))
    defer { server.stop() }
    let model = Self.model()
    let provider = Self.provider()
    let cleaned = await Self.clean(provider, url: url, model: model)
    #expect(throws: ProviderError.self) { try cleaned.result.get() }
    #expect(server.requests.count == 1)
    let next = provider.prepare(
      text: "text", userPrompt: "", settings: LLMSettings(endpoint: url, model: model),
      imageAttachment: nil, stripsThinkBlocks: true,
      dictation: DictationCleanupRequest(transcriptWords: 12)
    )
    #expect(next.body.provider == .init(order: Self.list), "the list is still used")
  }

  /// The user's provider is never swapped for another, not even when it is turned down.
  @Test(arguments: [403, 404])
  func aRefusedChoiceIsNotSentAnywhereElse(status: Int) async throws {
    let (server, url) = try await Self.server(.error(status, #"{"error":{"message":"No"}}"#))
    defer { server.stop() }
    let cleaned = await Self.clean(Self.provider(choice: "chosen"), url: url, model: Self.model())
    #expect(throws: ProviderError.self) { try cleaned.result.get() }
    #expect(server.requests.count == 1)
  }

  // MARK: - The lists

  @Test func everyListGivesTheHedgeAnotherProvider() {
    for list in MeasuredCleanupProviders.measured.map({ $0.providers.map(\.slug) }) {
      #expect(Set(list).count == list.count)
      #expect(CleanupProviderRoute.measured(list).hedgeOptions != nil, "\(list)")
    }
  }

  /// A list belongs to one revision. The alias has it too, and other models have none.
  @Test func onlyTheMeasuredRevisionHasAList() {
    let providers = MeasuredCleanupProviders()
    for model in ["deepseek/deepseek-v4.1-flash-1214", "~deepseek/deepseek-flash-latest"] {
      #expect(providers.order(for: model) == ["morph/fast", "particle-ai/us/fast", "wafer/fast"])
    }
    for other in ["deepseek/deepseek-v4.1-flash", "deepseek/deepseek-v4.1-flash-1017",
                  "deepseek/deepseek-v4.1-flash-1214:tee", AppConfig.defaultLLMModel] {
      #expect(providers.order(for: other).isEmpty, "\(other)")
    }
  }

  /// Two dictations whose first provider stalls: the third asks another one first.
  @Test func aProviderThatKeepsStallingIsNoLongerAskedFirst() async throws {
    let (server, url) = try await Self.stallingServer()
    defer { server.stop() }
    let provider = Self.provider()
    let model = Self.model()
    func firstAsked() -> String? {
      provider.prepare(
        text: "text", userPrompt: "", settings: LLMSettings(endpoint: url, model: model),
        imageAttachment: nil, stripsThinkBlocks: true,
        dictation: DictationCleanupRequest(transcriptWords: 12)
      ).body.provider?.order?.first
    }
    for _ in 0..<2 {
      #expect(firstAsked() == Self.list.first, "one stall changes nothing")
      let cleaned = await Self.clean(provider, url: url, model: model, hedgeAfter: 1)
      #expect(try cleaned.result.get() == "Clean text.")
    }
    // Which of the others comes first depends on how quickly this machine read their answers.
    #expect(firstAsked() != Self.list.first)
  }
}

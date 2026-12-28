import Foundation
import Testing
@testable import WonderWhisper

/// OpenRouter answers later when it has not seen the user's key for a minute. The key is used
/// once ahead of a dictation's cleanup, and what the wait still costs is not taken for a slow
/// provider. A loopback server stands in for OpenRouter, and the clock is the test's own.
struct OpenRouterKeyWarmthTests {
  private typealias Server = ChatStreamStubServer
  private typealias Session = DictationControllerSessionTests

  private static let key = "key-warmth-placeholder"
  private static let answer: [Server.Step] = [
    .send(Server.delta("Clean text.")), .send(Server.finish() + Server.usage + Server.done), .end
  ]

  /// OpenRouter's answer about the key.
  private static let answered = Server.Response.stream([.send(#"{"data":{"usage":1}}"#), .end])

  private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 1_000
    var now: TimeInterval { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
    func set(_ time: TimeInterval) { lock.withLock { value = time } }
  }

  /// OpenRouter as this test's requests see it.
  private struct Gateway {
    let server: Server
    let url: URL
    let clock: Clock
    let warmth: OpenRouterKeyWarmth
    let session = URLSession(configuration: .ephemeral)

    init(server: Server, url: URL, clock: Clock = Clock()) {
      self.server = server
      self.url = url
      self.clock = clock
      warmth = OpenRouterKeyWarmth(chatEndpoint: url) { clock.now }
    }

    /// `keyAnswer`: what the request for the key gets.
    init(keyAnswer: Server.Response = answered) async throws {
      let server = try Server { _, request in
        request.head.hasPrefix("GET ") ? keyAnswer : .stream(answer)
      }
      self.init(server: server, url: try await server.start())
    }

    func warm(_ key: String? = key, for other: URL? = nil) async {
      let session = session
      await warmth.warm(for: other ?? url, key: { key }) { session }?.value
    }

    func client(
      key: String? = key, sink: OpenRouterMetricsCollector.Sink? = nil
    ) -> OpenRouterHTTPClient {
      OpenRouterHTTPClient(
        apiKeyProvider: { key }, session: session, metricsSink: sink, keyWarmth: warmth
      )
    }

    var state: OpenRouterKeyWarmth.State? { warmth.state(for: url, key: OpenRouterKeyWarmthTests.key) }
    /// The first line of each request that arrived.
    var asked: [String] {
      server.requests.map { $0.head.components(separatedBy: "\r\n")[0] }
    }
  }

  private static let keyLine = "GET /v1/key HTTP/1.1"
  private static let chatLine = "POST /v1/chat/completions HTTP/1.1"

  // MARK: - What is sent, and when

  @Test func theKeyIsAllThatIsSent() async throws {
    let gateway = try await Gateway()
    defer { gateway.server.stop() }
    await gateway.warm()

    #expect(gateway.asked == [Self.keyLine])
    let request = try #require(gateway.server.requests.first)
    #expect(request.body.isEmpty)
    let headers = request.head.components(separatedBy: "\r\n").dropFirst()
      .compactMap { $0.split(separator: ":").first?.lowercased() }
    #expect(request.head.contains("\r\nAuthorization: Bearer \(Self.key)"))
    // URLSession's own, and nothing of the app's or the dictation's beside the key.
    let ownHeaders = Set(headers).subtracting([
      "host", "accept", "accept-language", "accept-encoding", "user-agent", "connection",
      "cache-control", "pragma", "priority"
    ])
    #expect(ownHeaders == ["authorization"])
    #expect(gateway.state == .init(idle: 0, wasWarmed: true))
  }

  /// The real address, without asking it.
  @Test func onlyOpenRouterEverGetsTheKey() async throws {
    let gateway = try await Gateway()
    defer { gateway.server.stop() }
    let warmth = OpenRouterKeyWarmth()
    let others = [
      AppConfig.vercelGatewayChatCompletions, gateway.url, AppConfig.groqAudioTranscriptions,
      try #require(URL(string: "http://openrouter.ai/api/v1/chat/completions")),
      try #require(URL(string: "https://openrouter.ai.example.test/api/v1/chat/completions"))
    ]
    for other in others {
      #expect(warmth.warm(for: other, key: { Self.key }) { gateway.session } == nil, "\(other)")
      #expect(warmth.state(for: other, key: Self.key) == nil)
    }
    #expect(warmth.state(for: AppConfig.openrouterChatCompletions, key: Self.key) == .init())
    // Under the test host the app's own never sends anything.
    #expect(OpenRouterKeyWarmth.shared.warm(
      for: AppConfig.openrouterChatCompletions, key: { Self.key }
    ) { gateway.session } == nil)
    #expect(gateway.server.requests.isEmpty)
  }

  @Test func otherModelsAndAMissingKeySendNothing() async throws {
    let gateway = try await Gateway()
    defer { gateway.server.stop() }
    for model in ["local:model", "vercel:vendor/model"] {
      OpenRouterLLMProvider(client: gateway.client())
        .prewarmConnection(settings: LLMSettings(endpoint: gateway.url, model: model))
    }
    await gateway.warm(nil)
    await gateway.warm("")
    #expect(gateway.server.requests.isEmpty)
    // The control: the same call with an OpenRouter model.
    OpenRouterLLMProvider(client: gateway.client())
      .prewarmConnection(settings: LLMSettings(endpoint: gateway.url, model: "vendor/model"))
    #expect(await gateway.server.wait { !$0.requests.isEmpty })
    #expect(gateway.asked == [Self.keyLine])
  }

  @Test func theKeyIsUsedAgainOnlyAfterFiftySeconds() async throws {
    let gateway = try await Gateway()
    defer { gateway.server.stop() }
    await gateway.warm()
    gateway.clock.advance(50)
    await gateway.warm()
    #expect(gateway.asked.count == 1)
    gateway.clock.advance(1)
    await gateway.warm()
    #expect(gateway.asked.count == 2)
    // Another key was never seen.
    #expect(gateway.warmth.state(for: gateway.url, key: "another")?.isCold == true)
    await gateway.warm("another")
    #expect(gateway.asked.count == 3)
  }

  /// A cleanup's own answer serves as well, and is not called an early use.
  @Test func anAnsweredRequestCounts() async throws {
    let gateway = try await Gateway()
    defer { gateway.server.stop() }
    #expect(gateway.state?.isCold == true)
    _ = await Self.clean(gateway)
    #expect(gateway.state == .init(idle: 0, wasWarmed: false))
    gateway.clock.advance(50)
    await gateway.warm()
    #expect(gateway.asked == [Self.chatLine])
    gateway.clock.advance(9.9)
    #expect(gateway.state?.isCold == false)
    gateway.clock.advance(0.1)
    #expect(gateway.state?.isCold == true)
  }

  @Test(arguments: [401, 403, 429, 500])
  func aRefusalIsSilentAndCountsForNothing(status: Int) async throws {
    let gateway = try await Gateway(keyAnswer: .error(status, "{}"))
    defer { gateway.server.stop() }
    await gateway.warm()
    #expect(gateway.asked == [Self.keyLine])
    #expect(gateway.state == .init())
    #expect(try await Self.clean(gateway).result.get() == "Clean text.")
  }

  /// The key never follows a redirect to another address.
  @Test func aRedirectIsNotFollowed() async throws {
    let other = try Server([Self.answered])
    let elsewhere = try await other.start()
    defer { other.stop() }
    var redirect = Server.Response.error(302, "")
    redirect.headers = "Location: \(elsewhere.absoluteString)\r\n"
    let gateway = try await Gateway(keyAnswer: redirect)
    defer { gateway.server.stop() }
    await gateway.warm()
    #expect(gateway.asked == [Self.keyLine])
    #expect(other.requests.isEmpty)
    #expect(gateway.state == .init())
  }

  // MARK: - In a dictation

  private static func controller(
    _ gateway: Gateway, cleanup: Bool = true
  ) async -> (DictationController, Session.FakeInserter) {
    let inserter = Session.FakeInserter()
    let controller = DictationController(
      recorder: Session.FakeRecorder(samples: DictationAudioFixtures.sine(seconds: 0.5, rmsDBFS: -25)),
      transcriber: Session.FakeTranscriber(),
      transcriberSettings: TranscriptionSettings(endpoint: gateway.url, model: "parakeet-local"),
      llm: OpenRouterLLMProvider(client: gateway.client()),
      llmSettings: LLMSettings(endpoint: gateway.url, model: "vendor/warmth-\(UUID().uuidString)"),
      inserter: inserter,
      releaseTail: 0
    )
    await controller.updateLLMEnabled(cleanup)
    await controller.updateScreenContextEnabled(false)
    await controller.updateClipboardContextEnabled(false)
    await controller.updateSelectedTextEnabled(false)
    await controller.updateActiveTextFieldEnabled(false)
    return (controller, inserter)
  }

  /// At the start, and once more at the stop of a recording that outlasted it. The cleanup does
  /// not wait for the second one, which here is never answered.
  @Test func aDictationUsesTheKeyAtItsStartAndAgainWhenItWasLong() async throws {
    let server = try Server { index, request in
      guard request.head.hasPrefix("GET ") else {
        // Not before the second use has left: this answer would make it needless.
        var cleanup = Server.Response.stream(Self.answer)
        cleanup.holdUntil = { $0.requests.count == 3 }
        return cleanup
      }
      return index == 0 ? Self.answered : .stream([.stall])
    }
    let url = try await server.start()
    defer { server.stop() }
    let gateway = Gateway(server: server, url: url)
    let (controller, inserter) = await Self.controller(gateway)

    await controller.toggle(userPrompt: "")
    #expect(await server.wait { _ in gateway.state?.idle == 0 })
    gateway.clock.advance(70)
    await controller.finish(userPrompt: "")

    #expect(inserter.inserted == ["Clean text. "])
    #expect(await server.wait { $0.requests.count == 3 })
    #expect(gateway.asked.first == Self.keyLine)
    #expect(gateway.asked.dropFirst().sorted() == [Self.keyLine, Self.chatLine])
  }

  @Test func escapeEndsTheEarlyUse() async throws {
    let gateway = try await Gateway(keyAnswer: .stream([.stall]))
    defer { gateway.server.stop() }
    let (controller, _) = await Self.controller(gateway)
    await controller.toggle(userPrompt: "")
    #expect(await gateway.server.wait { $0.requests.count == 1 })
    await controller.cancel()
    #expect(await gateway.server.wait { $0.abandonedRequests == [0] })
    #expect(gateway.state == .init())
  }

  @Test func withoutCleanupNothingIsSent() async throws {
    let gateway = try await Gateway()
    defer { gateway.server.stop() }
    let (controller, inserter) = await Self.controller(gateway, cleanup: false)
    await controller.toggle(userPrompt: "")
    await controller.finish(userPrompt: "")
    #expect(inserter.inserted.count == 1)
    #expect(gateway.server.requests.isEmpty)
  }

  // MARK: - What a cold key costs

  private static func clean(
    _ gateway: Gateway, model: String = "vendor/warmth-\(UUID().uuidString)",
    sink: OpenRouterMetricsCollector.Sink? = nil
  ) async -> StreamedCleanup {
    await OpenRouterLLMProvider(client: gateway.client(sink: sink)).processStreamed(
      text: "tidy", userPrompt: "", settings: LLMSettings(endpoint: gateway.url, model: model),
      dictation: DictationCleanupRequest(transcriptWords: 4),
      deadlines: ChatStreamDeadlines(firstToken: 60, idle: 60)
    )
  }

  private static func hedgeAfter(words: Int, isKeyCold: Bool = false, isListed: Bool = true) -> TimeInterval? {
    let model = "vendor/warmth-limit-\(UUID().uuidString.lowercased())"
    let provider = OpenRouterLLMProvider(
      client: OpenRouterHTTPClient(apiKeyProvider: { key }),
      routingPrefProvider: { "auto" },
      measuredProviders: MeasuredCleanupProviders(
        lists: isListed ? [([model], ["one", "two"].map { .init(slug: $0, usual: 0.45) })] : []
      )
    )
    let request = provider.prepare(
      text: "text", userPrompt: "",
      settings: LLMSettings(endpoint: AppConfig.openrouterChatCompletions, model: model, timeout: 60),
      imageAttachment: nil, stripsThinkBlocks: true,
      dictation: DictationCleanupRequest(transcriptWords: words)
    )
    return OpenRouterLLMProvider.deadlines(for: request, route: request.route, isKeyCold: isKeyCold)
      .hedgeAfter.map { ($0 * 1_000).rounded() / 1_000 }
  }

  @Test func aColdKeyGivesTheFirstRequestLonger() {
    #expect(Self.hedgeAfter(words: 0) == 0.55)
    #expect(Self.hedgeAfter(words: 0, isKeyCold: true) == 0.85)
    #expect(Self.hedgeAfter(words: 0, isKeyCold: true, isListed: false)
      == ChatFirstTokenBudget.fallback + 0.3)
  }

  @Test func aLongTextGivesTheFirstRequestLonger() {
    #expect(Self.hedgeAfter(words: 25) == 0.555)
    #expect(Self.hedgeAfter(words: 280) == 0.606)
    #expect(Self.hedgeAfter(words: 1_000) == 0.75)
    // However long the text, an answer that has not begun by then is late.
    #expect(Self.hedgeAfter(words: 100_000) == 1.05)
  }

  /// The longer wait gives way when the timeout would come before it: the second request then
  /// keeps its usual time, and is never lost.
  @Test func theLongerWaitNeverCostsTheSecondRequest() {
    let model = "vendor/warmth-timeout-\(UUID().uuidString)"
    let url = AppConfig.openrouterChatCompletions
    for seconds in [0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 3.8] {
      ChatFirstTokenBudget.record(seconds, url: url, model: model)
    }
    func deadlines(timeout: TimeInterval) -> ChatStreamDeadlines {
      let request = OpenRouterLLMProvider(
        client: OpenRouterHTTPClient(apiKeyProvider: { nil }), routingPrefProvider: { "auto" }
      ).prepare(
        text: "text", userPrompt: "",
        settings: LLMSettings(endpoint: url, model: model, timeout: timeout),
        imageAttachment: nil, stripsThinkBlocks: true,
        dictation: DictationCleanupRequest(transcriptWords: 4)
      )
      return OpenRouterLLMProvider.deadlines(for: request, route: request.route, isKeyCold: true)
    }
    #expect(deadlines(timeout: 5)
      == .init(firstToken: 5, idle: 5, hedgeAfter: 4.75, hedgeOnFailureAfter: nil))
    #expect(deadlines(timeout: 6)
      == .init(firstToken: 6, idle: 6, hedgeAfter: 5.05, hedgeOnFailureAfter: 4.75))
  }

  /// A first request that fails after the second one's usual time, and before its later one,
  /// brings it forward. Before the usual time, and for a refusal, nothing more is sent.
  @Test(arguments: [(0.58, 503, 2), (0.56, 429, 2), (0.54, 503, 1), (0.58, 401, 1)])
  func aFailureDuringTheLongerWaitStartsTheSecondRequest(
    failsAt: TimeInterval, status: Int, sent: Int
  ) async throws {
    let clock = Clock()
    let start = clock.now
    let server = try Server { index, _ in
      guard index == 0 else { return .stream(Self.answer) }
      return .error(status, #"{"error":{"message":"No"}}"#) { _ in
        clock.set(start + failsAt)
        return true
      }
    }
    let url = try await server.start()
    defer { server.stop() }
    let client = OpenRouterHTTPClient(
      apiKeyProvider: { Self.key }, session: URLSession(configuration: .ephemeral)
    )
    let answer = await client.completeStreamedChat(
      to: url,
      body: .init(
        model: "vendor/model", messages: [.init(role: "user", text: "tidy", attachment: nil)],
        temperature: nil, provider: nil
      ),
      // Real time never gets there: only the failure can start the second request.
      deadlines: .init(firstToken: 600, idle: 600, hedgeAfter: 300, hedgeOnFailureAfter: 0.55),
      clock: { clock.now }
    )
    #expect(server.requests.count == sent)
    #expect((try? answer.result.get()) == (sent == 2 ? "Clean text." : nil))
    #expect(answer.report.hedgeWon == (sent == 2))
  }

  /// Answers after a pause leave the first-token budget alone; the others fill it.
  @Test func aColdAnswerIsNotInTheFirstTokenBudget() async throws {
    let gateway = try await Gateway()
    defer { gateway.server.stop() }
    let model = "vendor/warmth-budget-\(UUID().uuidString)"
    func delay() -> TimeInterval { ChatFirstTokenBudget.hedgeDelay(url: gateway.url, model: model) }
    for _ in 0..<ChatFirstTokenBudget.minimumSamples {
      gateway.clock.advance(60)
      let cleaned = await Self.clean(gateway, model: model)
      #expect(cleaned.report?.keyWasCold == true)
    }
    for _ in 1..<ChatFirstTokenBudget.minimumSamples {
      #expect(await Self.clean(gateway, model: model).report?.keyWasCold == false)
    }
    // One short of enough: the cold ones are not among them.
    #expect(delay() == ChatFirstTokenBudget.fallback)
    _ = await Self.clean(gateway, model: model)
    #expect(delay() != ChatFirstTokenBudget.fallback)
  }

  // MARK: - The log

  @Test func theLogSaysHowLongTheKeyWasIdle() async throws {
    let gateway = try await Gateway()
    defer { gateway.server.stop() }
    let (lines, sink) = AsyncStream<String>.makeStream()
    func line() async -> String? {
      _ = await Self.clean(gateway) { sink.yield($0.logLine()) }
      return await lines.first { _ in true }
    }
    let first = try #require(await line())
    #expect(first.hasSuffix(" keyIdleMs=- keyWarmed=0"))
    gateway.clock.advance(55)
    await gateway.warm()
    gateway.clock.advance(2)
    let second = try #require(await line())
    #expect(second.hasSuffix(" keyIdleMs=2000 keyWarmed=1"))
    gateway.clock.advance(3)
    let third = try #require(await line())
    #expect(third.hasSuffix(" keyIdleMs=3000 keyWarmed=0"))
    for line in [first, second, third] { #expect(!line.contains(Self.key)) }
  }
}

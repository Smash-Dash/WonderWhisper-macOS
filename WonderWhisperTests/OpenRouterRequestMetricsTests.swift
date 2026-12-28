import Foundation
import Testing
@testable import WonderWhisper

/// The `[LLMNet]` line: network timings of a chat request from `URLSessionTaskMetrics`, with
/// nothing that identifies the request. The live requests go to a loopback server only.
struct OpenRouterRequestMetricsTests {
  private static let key = "metrics-test-placeholder-key"
  private static let model = "vendor/metrics-model"
  private static let prompt = "tidy this sentence please"
  private static let answer =
    #"{"choices":[{"index":0,"message":{"role":"assistant","content":"Clean text."}}]}"#
  private static let sse = """
  data: {"choices":[{"delta":{"content":"Clean text."},"finish_reason":"stop"}]}

  data: [DONE]

  """

  private final class Sink: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [OpenRouterRequestMetrics] = []
    var all: [OpenRouterRequestMetrics] { lock.withLock { stored } }
    func add(_ metrics: OpenRouterRequestMetrics) { lock.withLock { stored.append(metrics) } }

    /// The metrics arrive on the session's delegate queue, around the time the request returns.
    func first(timeout: TimeInterval = 20) async -> OpenRouterRequestMetrics? {
      let deadline = Date().addingTimeInterval(timeout)
      while all.isEmpty, Date() < deadline {
        try? await Task.sleep(nanoseconds: 10_000_000)
      }
      return all.first
    }
  }

  private static func request() -> OpenRouterHTTPClient.ChatRequest {
    .init(
      model: model,
      messages: [.init(role: "user", text: prompt, attachment: nil)],
      temperature: nil,
      provider: nil
    )
  }

  private static func client(_ sink: Sink) -> OpenRouterHTTPClient {
    OpenRouterHTTPClient(
      apiKeyProvider: { key },
      session: URLSession(configuration: .ephemeral),
      metricsSink: { sink.add($0) }
    )
  }

  private static func transaction(
    at start: Date, reused: Bool
  ) -> OpenRouterRequestMetrics.Transaction {
    func after(_ milliseconds: Double) -> Date { start.addingTimeInterval(milliseconds / 1_000) }
    return .init(
      fetchStart: after(-1),
      domainLookupStart: reused ? nil : after(0),
      domainLookupEnd: reused ? nil : after(12),
      connectStart: reused ? nil : after(12),
      connectEnd: reused ? nil : after(87),
      secureConnectionStart: reused ? nil : after(42),
      secureConnectionEnd: reused ? nil : after(87),
      requestStart: after(88),
      requestEnd: after(90),
      responseStart: after(468),
      reusedConnection: reused,
      networkProtocol: "h2",
      status: 200
    )
  }

  @Test func newConnectionReportsEachPhase() {
    let metrics = OpenRouterRequestMetrics(
      kind: .chat,
      route: "openrouter",
      transaction: Self.transaction(at: Date(timeIntervalSince1970: 1_000), reused: false),
      transactions: 1,
      total: 0.640
    )
    #expect(metrics.connectionReused == false)
    #expect(metrics.logLine() == "[LLMNet] kind=chat route=openrouter status=200 proto=h2 "
      + "reused=0 transactions=1 queuedMs=89 dnsMs=12 tcpMs=30 tlsMs=45 requestMs=2 ttfbMs=380 ttftMs=- totalMs=640 hedge=- provider=- firstDataMs=- "
      + "maxGapMs=- finishMs=- ttftDelayMs=- finishDelayMs=- reasoningTokens=- cachedTokens=- "
      + "keyIdleMs=- keyWarmed=-")
  }

  @Test func reusedConnectionHasNoSetupPhases() {
    let metrics = OpenRouterRequestMetrics(
      kind: .stream,
      route: "vercel",
      transaction: Self.transaction(at: Date(timeIntervalSince1970: 1_000), reused: true),
      transactions: 1,
      total: 0.410
    )
    #expect(metrics.dns == nil && metrics.tcp == nil && metrics.tls == nil)
    #expect(metrics.logLine() == "[LLMNet] kind=stream route=vercel status=200 proto=h2 "
      + "reused=1 transactions=1 queuedMs=89 dnsMs=- tcpMs=- tlsMs=- requestMs=2 ttfbMs=380 ttftMs=- totalMs=410 hedge=- provider=- firstDataMs=- "
      + "maxGapMs=- finishMs=- ttftDelayMs=- finishDelayMs=- reasoningTokens=- cachedTokens=- "
      + "keyIdleMs=- keyWarmed=-")
  }

  @Test func requestThatNeverConnectedStillReportsItsTotal() {
    let metrics = OpenRouterRequestMetrics(
      kind: .chat, route: "custom", transaction: nil, transactions: 0, total: 1.5
    )
    #expect(metrics.logLine() == "[LLMNet] kind=chat route=custom status=- proto=- reused=- "
      + "transactions=0 queuedMs=- dnsMs=- tcpMs=- tlsMs=- requestMs=- ttfbMs=- ttftMs=- totalMs=1500 hedge=- provider=- firstDataMs=- "
      + "maxGapMs=- finishMs=- ttftDelayMs=- finishDelayMs=- reasoningTokens=- cachedTokens=- "
      + "keyIdleMs=- keyWarmed=-")
  }

  /// The first response byte is HTTP time to first byte. The first generated token, which a
  /// streamed answer can deliver later, is `ttftMs`, a field of its own.
  @Test func firstResponseByteIsReportedAsTimeToFirstByte() throws {
    var metrics = OpenRouterRequestMetrics(
      kind: .stream,
      route: "openrouter",
      transaction: Self.transaction(at: Date(timeIntervalSince1970: 1_000), reused: true),
      transactions: 1,
      total: 0.410
    )
    #expect(abs(try #require(metrics.ttfb) - 0.380) < 0.000_001)
    #expect(metrics.logLine().contains(" ttfbMs=380 ttftMs=- "))
    metrics.ttft = 0.612
    #expect(metrics.logLine().contains(" ttfbMs=380 ttftMs=612 "))
  }

  @Test func routeNamesTheGatewayClassNeverTheHost() throws {
    let custom = try #require(URL(string: "https://llm.internal.example.test/v1/chat/completions"))
    #expect(OpenRouterRequestMetrics.route(for: AppConfig.openrouterChatCompletions, local: false)
      == "openrouter")
    #expect(OpenRouterRequestMetrics.route(for: AppConfig.vercelGatewayChatCompletions, local: false)
      == "vercel")
    #expect(OpenRouterRequestMetrics.route(for: custom, local: false) == "custom")
    #expect(OpenRouterRequestMetrics.route(for: custom, local: true) == "local")
  }

  private static func expectNoRequestDetails(in line: String, port: UInt16) {
    for secret in [key, "Bearer", "Authorization", prompt, model, "Clean text", "127.0.0.1", "\(port)",
                   "chat/completions"] {
      #expect(!line.contains(secret), "\(secret) leaked into \(line)")
    }
  }

  @Test func chatRequestReportsItsNetworkTimingsWithoutRequestDetails() async throws {
    let server = try LocalWireServer(mode: .http(responseBody: Data(Self.answer.utf8)))
    let port = try await server.start()
    defer { server.stop() }
    let url = try #require(URL(string: "http://127.0.0.1:\(port)/v1/chat/completions"))
    let sink = Sink()

    let data = try await Self.client(sink).postChat(to: url, body: Self.request(), timeout: 5)

    #expect(try OpenRouterLLMProvider.decodeContent(from: data) == "Clean text.")
    // The request itself is unchanged: the key still reaches the server.
    let head = try #require(server.httpRequests.first?.head.lowercased())
    #expect(head.contains("authorization: bearer \(Self.key)"))

    let metrics = try #require(await sink.first())
    #expect(metrics.kind == .chat)
    #expect(metrics.route == "custom")
    #expect(metrics.status == 200)
    #expect(metrics.connectionReused == false)
    #expect(metrics.transactions == 1)
    #expect(metrics.total > 0)
    #expect(try #require(metrics.tcp) >= 0)
    #expect(metrics.tls == nil)
    #expect(try #require(metrics.request) >= 0)
    let firstByte = try #require(metrics.ttfb)
    #expect(firstByte >= 0 && firstByte <= metrics.total)
    Self.expectNoRequestDetails(in: metrics.logLine(), port: port)
    #expect(sink.all.count == 1)
  }

  @Test func localRequestIsReportedAsLocalAndCarriesNoKey() async throws {
    let server = try LocalWireServer(mode: .http(responseBody: Data(Self.answer.utf8)))
    let port = try await server.start()
    defer { server.stop() }
    let url = try #require(URL(string: "http://127.0.0.1:\(port)/v1/chat/completions"))
    let sink = Sink()

    _ = try await Self.client(sink).postChat(to: url, body: Self.request(), timeout: 5, local: true)

    let head = try #require(server.httpRequests.first?.head.lowercased())
    #expect(!head.contains("authorization"))
    let metrics = try #require(await sink.first())
    #expect(metrics.route == "local")
    #expect(metrics.status == 200)
    Self.expectNoRequestDetails(in: metrics.logLine(), port: port)
  }

  @Test func streamedRequestReportsItsNetworkTimings() async throws {
    let server = try LocalWireServer(mode: .http(responseBody: Data(Self.sse.utf8)))
    let port = try await server.start()
    defer { server.stop() }
    let url = try #require(URL(string: "http://127.0.0.1:\(port)/v1/chat/completions"))
    let sink = Sink()

    var text = ""
    for try await piece in Self.client(sink).streamChat(to: url, body: Self.request(), timeout: 5) {
      text += piece
    }

    #expect(text == "Clean text.")
    let metrics = try #require(await sink.first())
    #expect(metrics.kind == .stream)
    #expect(metrics.status == 200)
    #expect(try #require(metrics.ttfb) >= 0)
    Self.expectNoRequestDetails(in: metrics.logLine(), port: port)
  }

  /// A failed request is timed too: its status is on the line and the error is still thrown.
  @Test func failedRequestIsStillReported() async throws {
    let body = Data(#"{"error":{"message":"upstream overloaded"}}"#.utf8)
    let server = try LocalWireServer(mode: .scripted([(status: 503, body: body)]))
    let port = try await server.start()
    defer { server.stop() }
    let url = try #require(URL(string: "http://127.0.0.1:\(port)/v1/chat/completions"))
    let sink = Sink()

    await #expect(throws: ProviderError.self) {
      _ = try await Self.client(sink).postChat(to: url, body: Self.request(), timeout: 5)
    }

    let metrics = try #require(await sink.first())
    #expect(metrics.status == 503)
    // An error response has a first byte too, which is why the field is not called first token.
    #expect(try #require(metrics.ttfb) >= 0)
    #expect(metrics.logLine().contains(" ttfbMs="))
    #expect(!metrics.logLine().contains("overloaded"))
  }

  // MARK: - What the reader of a stream notes

  private static let details = #"""
  data: {"provider":"Together","choices":[],"usage":{"completion_tokens_details":\#
  {"reasoning_tokens":7},"prompt_tokens_details":{"cached_tokens":512}}}
  """#

  @Test func streamDetailsAreNumbersAndAPlainProviderName() throws {
    #expect(OpenRouterStreamParser.details(in: Self.details)
      == .init(provider: "Together", reasoningTokens: 7, cachedTokens: 512))
    // Text that only looks like it is not read, and neither is a chunk without any of it.
    #expect(OpenRouterStreamParser.details(in: ServerEvents.delta("the \"provider\" said")) == nil)
    #expect(OpenRouterStreamParser.details(in: ": OPENROUTER PROCESSING") == nil)
    #expect(OpenRouterStreamParser.details(in: "data: [DONE]") == nil)
    #expect(OpenRouterStreamParser.details(in: ServerEvents.usage) == nil)

    #expect(OpenRouterStreamParser.providerName("Particle AI") == "Particle_AI")
    #expect(OpenRouterStreamParser.providerName("a=1\nkey: b/c") == "a1key_bc")
    #expect(OpenRouterStreamParser.providerName(String(repeating: "x", count: 90))?.count == 40)
    #expect(OpenRouterStreamParser.providerName(" \n ") == nil)
  }

  private enum ServerEvents {
    static func delta(_ text: String) -> String {
      ChatStreamStubServer.delta(text).trimmingCharacters(in: .newlines)
    }
    static let usage = ChatStreamStubServer.usage.trimmingCharacters(in: .newlines)
  }

  /// Each time is measured from the request, the gap only up to the end of the answer.
  @Test func theMarkTimesTheStream() throws {
    let now = Now()
    let mark = ChatStreamMark(isHedge: false, clock: { now.value })
    for (time, isToken) in [(100.3, false), (100.5, true), (101.2, false)] {
      now.value = time
      mark.noteData()
      if isToken { mark.noteFirstToken() }
    }
    mark.noteFinish()
    now.value = 109
    mark.noteData()
    mark.noteFinish()
    mark.note(.init(provider: "Together", reasoningTokens: 0, cachedTokens: nil))
    mark.note(.init(provider: nil, reasoningTokens: nil, cachedTokens: 9))

    let read = Read()
    mark.whenRead { read.facts = $0 }
    #expect(read.facts == nil, "handed over before the reader had finished")
    mark.close()
    let facts = try #require(read.facts)
    func isClose(_ value: TimeInterval?, _ expected: TimeInterval) -> Bool {
      value.map { abs($0 - expected) < 0.000_1 } ?? false
    }
    #expect(isClose(facts.firstData, 0.3))
    #expect(isClose(facts.firstToken, 0.5))
    #expect(isClose(facts.longestGap, 0.7))
    #expect(isClose(facts.finish, 1.2))
    #expect(facts.provider == "Together" && facts.reasoningTokens == 0 && facts.cachedTokens == 9)

    // A mark nobody closes hands over at once.
    let plain = Read()
    ChatStreamMark().whenRead { plain.facts = $0 }
    #expect(plain.facts == ChatStreamFacts())
  }

  /// An answer that had arrived at 0.5 s and was read at 1.2 s was 0.7 s late because of us.
  @Test func theMarkTellsOurOwnDelay() throws {
    let now = Now()
    let mark = ChatStreamMark(isHedge: false, clock: { now.value })
    now.value = 100.4
    mark.noteOpened()
    mark.noteOpenedRead()
    now.value = 100.5
    mark.noteArrival(of: 40)
    now.value = 101.2
    mark.noteLine(endingAt: 39)
    mark.noteFirstToken()
    now.value = 101.3
    mark.noteArrival(of: 80)
    mark.noteLine(endingAt: 79)
    mark.noteFinish()
    mark.close()
    let read = Read()
    mark.whenRead { read.facts = $0 }
    let facts = try #require(read.facts)
    let delay = try #require(facts.firstTokenDelay)
    #expect(abs(delay - 0.7) < 0.000_1)
    #expect(facts.finishDelay == 0)
  }

  /// A request that is cancelled while it opens can be closed before, while or after its task is
  /// made. Whichever it is, nothing goes on watching the task.
  @Test func nothingWatchesATaskOnceTheMarkIsClosed() throws {
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let url = try #require(URL(string: "http://127.0.0.1:9/"))
    func opened() -> (mark: ChatStreamMark, task: URLSessionTask) {
      (ChatStreamMark(isHedge: true), session.dataTask(with: url))
    }

    let closedFirst = opened()
    closedFirst.mark.close()
    closedFirst.mark.follow(closedFirst.task)
    #expect(!closedFirst.mark.isFollowing)

    // The task has ended, though its reader has not caught up yet.
    let ended = opened()
    ended.mark.follow(ended.task)
    #expect(ended.mark.isFollowing)
    ended.mark.stopFollowing()
    #expect(!ended.mark.isFollowing)
    ended.mark.follow(ended.task)
    #expect(!ended.mark.isFollowing)

    for _ in 0..<1_000 {
      let raced = opened()
      DispatchQueue.concurrentPerform(iterations: 2) { index in
        if index == 0 { raced.mark.follow(raced.task) } else { raced.mark.close() }
      }
      #expect(!raced.mark.isFollowing)
      raced.task.cancel()
    }
  }

  /// The same with real requests, cancelled at every stage of opening.
  @Test func cancellingWhileOpeningIsSafe() async throws {
    let server = try ChatStreamStubServer([.stream([.send(ChatStreamStubServer.comment), .stall])])
    let url = try await server.start()
    defer { server.stop() }
    let client = Self.client(Sink())
    let deadlines = ChatStreamDeadlines(firstToken: 60, idle: 60)
    for round in 0..<200 {
      let request = Task {
        await client.completeStreamedChat(to: url, body: Self.request(), deadlines: deadlines)
      }
      for _ in 0..<(round % 40) { await Task.yield() }
      request.cancel()
      let answer = await request.value
      #expect(throws: CancellationError.self) { try answer.result.get() }
    }
  }

  private final class Now: @unchecked Sendable { var value: TimeInterval = 100 }
  private final class Read: @unchecked Sendable { var facts: ChatStreamFacts? }

  /// The line of a cleanup request says who answered and how, though the usage comes after the
  /// answer has already been returned. A failed one is logged too.
  @Test func aCleanupRequestLogsItsProviderAndTokens() async throws {
    typealias Server = ChatStreamStubServer
    let server = try Server([
      .stream([
        .send(Server.delta("Clean")), .send(Server.delta(" text.") + Server.finish()),
        .send(Self.details + "\n\n" + Server.done), .end
      ]),
      .error(503, #"{"error":{"message":"upstream overloaded"}}"#)
    ])
    let url = try await server.start()
    defer { server.stop() }
    let sink = Sink()
    let client = Self.client(sink)
    let deadlines = ChatStreamDeadlines(firstToken: 60, idle: 60)

    let answer = await client.completeStreamedChat(to: url, body: Self.request(), deadlines: deadlines)

    #expect(try answer.result.get() == "Clean text.")
    let metrics = try #require(await sink.first())
    #expect(metrics.stream.provider == "Together")
    #expect(metrics.stream.reasoningTokens == 7 && metrics.stream.cachedTokens == 512)
    // Only their order: how long each takes depends on the machine (`theMarkTimesTheStream`).
    let firstData = try #require(metrics.stream.firstData)
    let finish = try #require(metrics.stream.finish)
    #expect(metrics.stream.longestGap != nil && firstData <= finish)
    let line = metrics.logLine()
    // The local server's bytes were seen arriving, before they were read.
    let delay = try #require(metrics.stream.firstTokenDelay)
    let firstToken = try #require(metrics.stream.firstToken)
    #expect(delay >= 0 && delay <= firstToken)
    #expect(metrics.stream.finishDelay != nil)
    #expect(line.contains(" hedge=0 provider=Together ") && line.contains(" reasoningTokens=7 cachedTokens=512 "))
    Self.expectNoRequestDetails(in: line, port: UInt16(url.port ?? 0))

    let failed = await client.completeStreamedChat(to: url, body: Self.request(), deadlines: deadlines)
    #expect(throws: ProviderError.self) { try failed.result.get() }
    #expect(await server.wait { _ in sink.all.count == 2 })
    #expect(sink.all.last?.status == 503)
    #expect(sink.all.last?.stream == ChatStreamFacts(isHedge: false))
  }
}

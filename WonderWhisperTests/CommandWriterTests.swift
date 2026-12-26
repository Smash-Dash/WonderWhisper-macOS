import Foundation
import os
import Testing
@testable import WonderWhisper

/// Every request goes to a loopback server with a scripted stream; no model is called.
struct CommandWriterTests {
  private typealias Server = ChatStreamStubServer

  private static let messages = [
    CommandPrompt.Message(role: .system, text: "rules"),
    CommandPrompt.Message(role: .user, text: "turn")
  ]

  /// What an untouched installation resolves to.
  static func settings(timeout: TimeInterval = 10) -> CommandLLMSettings {
    let resolved = CommandLLMSettings.resolve(
      CommandLLMPreferences(), dictationModel: "", dictationTimeout: 10
    )
    // Shorter than a user can choose, to keep the tests short.
    return CommandLLMSettings(
      model: resolved.model, reasoning: resolved.reasoning, routing: resolved.routing,
      timeout: timeout, followsDictation: resolved.followsDictation
    )
  }

  private static func write(
    _ steps: [Server.Step], timeout: TimeInterval = 60,
    onText: @escaping @Sendable (String) -> Void = { _ in }
  ) async throws -> (answer: Result<String, Error>, server: Server) {
    let server = try Server([.stream(steps)])
    let url = try await server.start()
    let writer = CommandWriter { _ in
      OpenRouterHTTPClient(
        apiKeyProvider: { "command-writer-placeholder-key" },
        session: URLSession(configuration: .ephemeral)
      )
    }
    do {
      let answer = try await writer.write(
        messages, settings: Self.settings(timeout: timeout), endpoint: url, onText: onText
      )
      return (.success(answer), server)
    } catch {
      return (.failure(error), server)
    }
  }

  @Test func streamsTheAnswerInOneRequest() async throws {
    let seen = OSAllocatedUnfairLock(initialState: [String]())
    let (answer, server) = try await Self.write([
      .send(Server.comment), .send(Server.delta("One")), .send(Server.delta(" two")),
      .send(Server.finish() + Server.done), .end
    ]) { text in seen.withLock { $0.append(text) } }
    defer { server.stop() }
    #expect(try answer.get() == "One two")
    #expect(seen.withLock { $0 } == ["One", "One two"])
    #expect(server.requests.count == 1)
    let body = try #require(
      try JSONSerialization.jsonObject(with: server.requests[0].body) as? [String: Any]
    )
    #expect(body["model"] as? String == "moonshotai/kimi-k3.2-flash")
    #expect(body["stream"] as? Bool == true)
    #expect((body["provider"] as? [String: Any])?["sort"] as? String == "latency")
    #expect((body["reasoning"] as? [String: Any])?["effort"] as? String == "low")
    #expect((body["messages"] as? [[String: Any]])?.compactMap { $0["role"] as? String }
      == ["system", "user"])
  }

  @Test func cutOffAnswersAreFailures() async throws {
    let endings: [[Server.Step]] = [
      [.send(Server.delta("Half")), .end],
      [.send(Server.delta("Half")), .send(Server.finish("length")), .end]
    ]
    for ending in endings {
      let (answer, server) = try await Self.write(ending)
      defer { server.stop() }
      #expect(throws: (any Error).self) { try answer.get() }
      #expect(server.requests.count == 1)
    }
  }

  @Test func silenceEndsTheRequest() async throws {
    let (never, quiet) = try await Self.write([.send(Server.comment), .stall], timeout: 1)
    defer { quiet.stop() }
    #expect(throws: ChatStreamError.noFirstToken) { try never.get() }
    let (part, stalled) = try await Self.write([.send(Server.delta("Half")), .stall], timeout: 3)
    defer { stalled.stop() }
    #expect(throws: ChatStreamError.stalled) { try part.get() }
  }

  @Test func cancellingStopsTheRequest() async throws {
    let started = OSAllocatedUnfairLock(initialState: false)
    let task = Task {
      try await Self.write([.send(Server.delta("Half")), .stall]) { _ in
        started.withLock { $0 = true }
      }
    }
    while !started.withLock({ $0 }) { try await Task.sleep(nanoseconds: 10_000_000) }
    task.cancel()
    let (answer, server) = try await task.value
    defer { server.stop() }
    #expect(throws: (any Error).self) { try answer.get() }
    #expect(await server.wait { $0.abandonedRequests == [0] })
  }
}

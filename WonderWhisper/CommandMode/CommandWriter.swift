import Foundation

/// Sends one turn's request and streams its answer. One request per turn: nothing is hedged and
/// nothing is sent again without the user asking. `CommandLLMSettings.timeout` is the longest
/// silence before the first word and between two pieces of the answer; the answer itself may take
/// as long as it keeps arriving.
struct CommandWriter {
  let client: @Sendable (_ keyAlias: String) -> OpenRouterHTTPClient
  var runtime = LocalCleanupRuntime.shared
  /// The longest answer of the model inside the app, which could go on without an end.
  static let localMaxTokens = 2_000

  /// The raw answer once the model has finished it. `onText` gets everything received so far,
  /// each time more arrives. A partial answer is never returned.
  func write(
    _ messages: [CommandPrompt.Message], settings: CommandLLMSettings, endpoint: URL? = nil,
    onText: @escaping @Sendable (String) -> Void
  ) async throws -> String {
    let sent = messages.map {
      OpenRouterHTTPClient.ChatRequest.Message(role: $0.role.rawValue, text: $0.text, attachment: nil)
    }
    if settings.gateway == .thisMac {
      let prompt = LocalCleanupPromptText(
        conversation: LocalCleanupChatTemplate.conversation(sent),
        dictation: messages.last { $0.role == .user }?.text ?? "", maxTokens: Self.localMaxTokens)
      let answer = CommandLocalAnswer.repaired(
        try await runtime.answer(prompt, timeout: settings.timeout).text)
      onText(answer)
      return answer
    }
    let route = AppConfig.llmRoute(for: settings.model)
    let url = endpoint ?? route.endpoint
    let isLocal = settings.model.hasPrefix(LocalLLMServer.modelPrefix)
    let options = OpenRouterLLMProvider.gatewayRequestOptions(
      endpoint: url, routingPref: settings.routing, reasoningMode: settings.reasoning,
      isLocal: isLocal
    )
    let body = OpenRouterHTTPClient.ChatRequest(
      model: route.requestModel,
      messages: sent,
      temperature: 0.2, provider: options.provider, reasoning: options.reasoning
    )
    let client = client(route.keyAlias)
    if isLocal {
      // A local model server has no streaming path in the app.
      let data = try await client.postChat(
        to: url, body: body, timeout: settings.timeout, local: true
      )
      guard let answer = try OpenRouterStreamParser.plainAnswer(
        in: String(decoding: data, as: UTF8.self)
      ) else { throw ProviderError.decodingFailed }
      return try Self.whole(answer.text, finishReason: answer.finishReason)
    }
    return try await stream(client, to: url, body: body, silence: settings.timeout, onText: onText)
  }

  private func stream(
    _ client: OpenRouterHTTPClient, to url: URL, body: OpenRouterHTTPClient.ChatRequest,
    silence: TimeInterval, onText: @escaping @Sendable (String) -> Void
  ) async throws -> String {
    let activity = Activity()
    return try await withThrowingTaskGroup(of: String.self) { group in
      group.addTask {
        try await Self.read(client, to: url, body: body, silence: silence, activity: activity,
                            onText: onText)
      }
      group.addTask {
        while true {
          let (last, hasStarted) = activity.state
          let remaining = last + silence - DictationClock.now()
          if remaining <= 0 { throw hasStarted ? ChatStreamError.stalled : .noFirstToken }
          try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
        }
      }
      defer { group.cancelAll() }
      guard let answer = try await group.next() else { throw CancellationError() }
      return answer
    }
  }

  private static func read(
    _ client: OpenRouterHTTPClient, to url: URL, body: OpenRouterHTTPClient.ChatRequest,
    silence: TimeInterval, activity: Activity, onText: @Sendable (String) -> Void
  ) async throws -> String {
    // The session's own timer counts keep-alive comments too, so it is only a backstop.
    let stream = try await client.openStream(to: url, body: body, timeout: silence + 5)
    var text = ""
    var plainBody = ""
    var isEventStream = false
    func add(_ piece: String) {
      guard !piece.isEmpty else { return }
      if text.isEmpty { stream.mark.noteFirstToken() }
      text += piece
      activity.touch(started: true)
      onText(text)
    }
    for try await line in stream.bytes.lines {
      guard OpenRouterStreamParser.isDataLine(line) else {
        if !isEventStream { plainBody += line + "\n" }
        continue
      }
      isEventStream = true
      // Before the first word only words count: a model may think for longer than it may stall.
      if !text.isEmpty { activity.touch(started: true) }
      switch OpenRouterStreamParser.event(for: line) {
      case .delta(let piece): add(piece)
      case .finished(let piece, let reason):
        add(piece)
        let answer = try whole(text, finishReason: reason)
        stream.remember()
        return answer
      case .done:
        stream.remember()
        return text
      case .failure(let status, let message):
        throw ProviderError.http(status: status, body: message)
      case .ignore: continue
      }
    }
    try Task.checkCancellation()
    // An endpoint that ignored `stream` answers in one piece.
    guard !isEventStream, let answer = try OpenRouterStreamParser.plainAnswer(in: plainBody) else {
      throw OpenRouterStreamParser.StreamError.endedEarly
    }
    stream.remember()
    return try whole(answer.text, finishReason: answer.finishReason)
  }

  private static func whole(_ text: String, finishReason: String?) throws -> String {
    if let finishReason, OpenRouterStreamParser.isTruncation(finishReason) {
      throw ChatStreamError.truncated(reason: finishReason)
    }
    return text
  }

  /// When the answer last moved, on the monotonic clock.
  private final class Activity: @unchecked Sendable {
    private let lock = NSLock()
    private var last = DictationClock.now()
    private var started = false

    var state: (last: TimeInterval, started: Bool) { lock.withLock { (last, started) } }
    func touch(started: Bool) {
      lock.withLock {
        last = DictationClock.now()
        self.started = started
      }
    }
  }
}

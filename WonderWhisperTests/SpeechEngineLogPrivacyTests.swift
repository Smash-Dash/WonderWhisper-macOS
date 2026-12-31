import FluidAudio
import Foundation
import Testing
@testable import WonderWhisper

/// The speech engines log counts, categories and codes, never content. Each test plants a
/// different made-up canary in something private and reads the lines through the engine's own
/// log sink, so what macOS would redact on this machine cannot hide a leak.
@Suite(.serialized)
struct SpeechEngineLogPrivacyTests {
  private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    var all: [String] { lock.withLock { items } }
    func append(_ line: String) { lock.withLock { items.append(line) } }
    var log: SpeechEngineLog { SpeechEngineLog { line, _ in self.append(line) } }

    func contain(_ part: String) -> Bool { all.contains { $0.contains(part) } }
  }

  private enum Canary {
    static let vocabulary = "leakVocabularyQuokka"
    static let fact = "leakFactPangolin"
    static let transcript = "leakTranscriptAxolotl"
    static let jsonKey = "leakKeyNarwhal"
    static let jsonValue = "leakValueOkapi"
    static let notJSON = "leakNotJSONTapir"
    static let serverError = "leakServerErrorIbex"
    static let errorType = "leakErrorTypeLemur"
    static let closeReason = "leakCloseReasonFossa"
    static let path = "/Users/leakHomeNumbat/recording.wav"
    static let decode = "leakDecodeKinkajou"
  }

  private static func expectNoCanary(
    _ lines: [String], sourceLocation: SourceLocation = #_sourceLocation
  ) {
    #expect(!lines.isEmpty, sourceLocation: sourceLocation)
    for line in lines {
      #expect(!line.localizedCaseInsensitiveContains("leak"), "\(line)", sourceLocation: sourceLocation)
    }
  }

  /// An error whose description, reason, `userInfo` and path are all private.
  private static func privateError(code: Int = 77) -> NSError {
    NSError(domain: "TestEngine", code: code, userInfo: [
      NSLocalizedDescriptionKey: Canary.serverError,
      NSLocalizedFailureReasonErrorKey: Canary.transcript,
      NSFilePathErrorKey: Canary.path
    ])
  }

  private static func makeSoniox(port: UInt16, log: SpeechEngineLog) throws -> SonioxStreamingProvider {
    SonioxStreamingProvider(
      apiKeyProvider: { "test-soniox-privacy-key" },
      contextTerms: [Canary.vocabulary],
      contextGeneral: [.init(key: "topic", value: Canary.fact)],
      languageProvider: { "en" },
      endpoint: try #require(URL(string: "ws://127.0.0.1:\(port)/transcribe-websocket")),
      log: log
    )
  }

  // MARK: - Soniox

  /// Vocabulary, context facts, live text, an unexpected message and a message that is not JSON,
  /// with verbose logging off and on: none of it is logged, all of it still reaches its user.
  @Test(arguments: [false, true])
  func sonioxSessionLogsNoContent(verbose: Bool) async throws {
    let unexpected = #"{"\#(Canary.jsonKey)":"\#(Canary.jsonValue)"}"#
    let server = try SonioxScriptedWebSocketServer { frame, reply in
      switch frame {
      case .binary:
        reply.sendText(unexpected)
        reply.sendText(Canary.notJSON)
        reply.sendText(#"{"tokens":[{"text":"\#(Canary.transcript)","is_final":true}],"total_audio_proc_ms":100,"final_audio_proc_ms":100}"#)
      case .text(let text) where text.isEmpty:
        reply.sendText(#"{"finished":true}"#)
      default:
        break
      }
    }
    let port = try await server.start()
    defer { server.stop() }
    let lines = Lines()
    let previews = Lines()
    let provider = try Self.makeSoniox(port: port, log: lines.log)
    AppConfig.defaults.set(verbose, forKey: "soniox.debugMessages")
    defer { AppConfig.defaults.removeObject(forKey: "soniox.debugMessages") }
    await provider.setOnPreviewUpdate { previews.append($0) }
    let expectedStart = try await provider.startRequest(apiKey: "test-soniox-privacy-key")

    try await provider.beginRealtime()
    provider.enqueuePCM16(Data(repeating: 1, count: 3_200))
    #expect(await server.wait { _ in previews.contain(Canary.transcript) })
    let transcript = try await provider.endRealtime()

    Self.expectNoCanary(lines.all)
    // Counts stay accurate.
    let startBytes = expectedStart.message.utf8.count
    #expect(lines.contain("Sending config bytes=\(startBytes)"))
    #expect(lines.contain("No tokens in message keys=1 bytes=\(unexpected.utf8.count)"))
    #expect(lines.contain("Failed to parse JSON bytes=\(Canary.notJSON.utf8.count)"))
    #expect(lines.contain("transcript length: \(Canary.transcript.count)"))
    #expect(lines.contain("Received message bytes=\(unexpected.utf8.count)") == verbose)
    #expect(lines.contain("Current transcript length=\(Canary.transcript.count)") == verbose)
    // The request, the preview callback and the result carry the content as before.
    #expect(server.textFrames.first == expectedStart.message)
    #expect(expectedStart.message.contains(Canary.vocabulary))
    #expect(expectedStart.message.contains(Canary.fact))
    #expect(
      expectedStart.request.value(forHTTPHeaderField: "Authorization")
        == "Bearer test-soniox-privacy-key"
    )
    #expect(transcript == Canary.transcript)
  }

  /// A server error is logged by its number; its text still reaches the user and the thrown error.
  @Test(arguments: [false, true])
  func sonioxServerErrorIsLoggedByCodeOnly(verbose: Bool) async throws {
    let message = #"{"error_code":503,"error_type":"\#(Canary.errorType)","error_message":"\#(Canary.serverError)"}"#
    let server = try SonioxScriptedWebSocketServer { frame, reply in
      if case .binary = frame { reply.sendText(message) }
    }
    let port = try await server.start()
    defer { server.stop() }
    let lines = Lines()
    let errors = Lines()
    let provider = try Self.makeSoniox(port: port, log: lines.log)
    AppConfig.defaults.set(verbose, forKey: "soniox.debugMessages")
    defer { AppConfig.defaults.removeObject(forKey: "soniox.debugMessages") }
    await provider.setOnStreamError { errors.append($0) }

    try await provider.beginRealtime()
    provider.enqueuePCM16(Data(repeating: 1, count: 3_200))
    #expect(await server.wait { _ in !errors.all.isEmpty })

    var thrown: Error?
    do { _ = try await provider.endRealtime() } catch { thrown = error }
    let failure = try #require(thrown)
    let shown = "503 \(Canary.errorType): \(Canary.serverError)"
    #expect(errors.all == [shown])
    #expect(failure.localizedDescription == "Network error: \(shown)")

    Self.expectNoCanary(lines.all)
    #expect(lines.contain("Server error code=503 bytes=\(message.utf8.count)"))
    // The controller logs the same failure again when it falls back to the recording.
    #expect(SpeechEngineLog.describe(failure) == "provider=networkError")
  }

  @Test func sonioxSocketDelegateLogsCloseCodeAndSizeOnly() throws {
    let lines = Lines()
    let delegate = SonioxSessionDelegate(log: lines.log)
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    // Never resumed: only a task object to pass in.
    let task = session.webSocketTask(with: try #require(URL(string: "ws://127.0.0.1:9/never")))

    delegate.urlSession(
      session, webSocketTask: task, didCloseWith: .policyViolation, reason: Data(Canary.closeReason.utf8)
    )
    delegate.urlSession(session, webSocketTask: task, didCloseWith: .normalClosure, reason: nil)
    delegate.urlSession(session, task: task, didCompleteWithError: Self.privateError())

    #expect(lines.all == [
      "SonioxStreaming: WebSocket closed code=1008 reasonBytes=\(Canary.closeReason.utf8.count)",
      "SonioxStreaming: WebSocket closed code=1000 reasonBytes=0",
      "SonioxStreaming: Connection error: domain=TestEngine code=77"
    ])
  }

  // MARK: - Parakeet

  @Test func parakeetLoadFailureIsLoggedByDomainAndCode() async {
    let lines = Lines()
    let provider = ParakeetTranscriptionProvider(
      boostingEnabled: { true },
      vocabularyTerms: { [Canary.vocabulary] },
      isInstalled: { _ in true },
      selectedModel: { .unified },
      backendLoader: { _ in throw Self.privateError() },
      log: lines.log
    )
    await provider.warmUp()

    Self.expectNoCanary(lines.all)
    #expect(lines.contain("[Parakeet] warmUp failed: domain=TestEngine code=77"))
  }

  /// A decode that fails (the manager has no models) logs a code and still throws its error.
  @Test(arguments: [ParakeetModelKind.unified, .ultra, .barkClean])
  func parakeetDecodeFailureIsLoggedByDomainAndCode(kind: ParakeetModelKind) async throws {
    let url = DictationAudioFixtures.temporaryURL("leak-file-\(UUID().uuidString)")
    try DictationAudioFixtures.writeWAV(DictationAudioFixtures.sine(seconds: 2, rmsDBFS: -20), to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let lines = Lines()
    let provider = ParakeetTranscriptionProvider(
      boostingEnabled: { false },
      vocabularyTerms: { [] },
      isInstalled: { _ in true },
      selectedModel: { kind },
      backendLoader: { $0.usesUnifiedBackend ? .unified(UnifiedAsrManager()) : .tdt(AsrManager()) },
      log: lines.log
    )
    let settings = TranscriptionSettings(
      endpoint: try #require(URL(string: "https://localhost")), model: "parakeet-local"
    )
    await #expect(throws: (any Error).self) {
      _ = try await provider.transcribe(fileURL: url, settings: settings)
    }

    Self.expectNoCanary(lines.all)
    #expect(lines.all.contains { $0.contains("transcribe failed: domain=") && $0.contains(" code=") })
  }

  @Test func parakeetResultLineHasTheLengthOnly() {
    for stage in ["ASR", "Unified", "Bark", "Raw mode"] {
      #expect(
        ParakeetTranscriptionProvider.resultLine(stage, Canary.transcript)
          == "[Parakeet] \(stage) result length=\(Canary.transcript.count)"
      )
    }
  }

  // MARK: - Qwen

  private final class CanaryEngine: QwenASREngine {
    private let output: String
    init(output: String) { self.output = output }
    func decode(samples: [Float], language: String?, context: String?, maxTokens: Int) -> String { output }
    func unload() {}
  }

  private struct CanaryLoader: QwenASREngineLoader {
    var output = ""
    var failure: Error?
    func verifyFiles(directory: URL) throws -> String { "fake" }
    func load(directory: URL, log: (String) -> Void) throws -> QwenASREngine {
      if let failure { throw failure }
      return CanaryEngine(output: output)
    }
    func clearCache() {}
  }

  private static func makeRuntime(
    _ loader: CanaryLoader, canary: QwenCanary? = nil, log: SpeechEngineLog
  ) -> QwenASRRuntime {
    QwenASRRuntime(
      loader: loader,
      modelDirectory: { URL(fileURLWithPath: Canary.path) },
      canary: { canary },
      idleSeconds: { nil },
      log: log
    )
  }

  @Test func qwenResultIsLoggedByLength() async throws {
    let url = DictationAudioFixtures.temporaryURL()
    try DictationAudioFixtures.writeWAV(DictationAudioFixtures.sine(seconds: 1, rmsDBFS: -20), to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let lines = Lines()
    let runtime = Self.makeRuntime(CanaryLoader(output: Canary.decode), log: lines.log)
    let provider = QwenASRTranscriptionProvider(runtime: runtime, log: lines.log)
    let settings = TranscriptionSettings(
      endpoint: try #require(URL(string: "https://localhost")), model: "qwen",
      vocabularyTerms: [Canary.vocabulary]
    )

    #expect(try await provider.transcribe(fileURL: url, settings: settings) == Canary.decode)
    Self.expectNoCanary(lines.all)
    #expect(lines.contain("result length=\(Canary.decode.count)"))
  }

  @Test func qwenDegenerateDecodeKeepsItsTextOutOfLogsAndHealth() async throws {
    let garbage = Canary.decode + String(repeating: "!", count: 40)
    let lines = Lines()
    let runtime = Self.makeRuntime(CanaryLoader(output: garbage), log: lines.log)

    var thrown: Error?
    do {
      _ = try await runtime.transcribe(
        samples: [Float](repeating: 0.1, count: 16_000), language: nil, context: nil
      )
    } catch { thrown = error }

    let failure = try #require(thrown as? QwenASRError)
    #expect(failure == .degenerateTranscript("token-0 '!' run"))
    Self.expectNoCanary(lines.all)
    #expect(lines.contain("(token-0 '!' run) length=\(garbage.count)"))
    let snapshot = await runtime.statusSnapshot()
    Self.expectNoCanary([String(describing: snapshot), failure.localizedDescription])
  }

  /// A load that fails twice, and a load check whose decode is wrong: neither the library's
  /// error text (it can quote the models path) nor the decoded text is logged.
  @Test func qwenLoadFailureAndFailedLoadCheckLogNoErrorTextOrDecode() async {
    let failing = Lines()
    let broken = Self.makeRuntime(CanaryLoader(failure: Self.privateError()), log: failing.log)
    await #expect(throws: QwenASRError.self) { try await broken.warmUp() }
    Self.expectNoCanary(failing.all)
    #expect(failing.contain("attempt 2 FAILED: domain=TestEngine code=77"))
    #expect(failing.contain("Qwen marked unhealthy: qwen=unhealthy"))

    let checked = Lines()
    let wrong = Self.makeRuntime(
      CanaryLoader(output: Canary.decode),
      canary: QwenCanary(samples: [Float](repeating: 0, count: 16_000)),
      log: checked.log
    )
    await #expect(throws: QwenASRError.self) { try await wrong.warmUp() }
    Self.expectNoCanary(checked.all)
    #expect(checked.contain("length=\(Canary.decode.count)"))
  }

  // MARK: - Errors and sources

  @Test func describedErrorsCarryKindAndCodeOnly() {
    let described = [
      ProviderError.http(status: 429, body: Canary.serverError),
      ProviderError.networkError(Canary.serverError),
      ProviderError.invalidAPIKey(Canary.serverError),
      QwenASRError.unhealthy(Canary.path),
      QwenASRError.degenerateTranscript(Canary.decode),
      Self.privateError(code: -1002)
    ].map(SpeechEngineLog.describe)
    #expect(described == [
      "provider=http status=429 bodyBytes=\(Canary.serverError.utf8.count)",
      "provider=networkError", "provider=invalidAPIKey", "qwen=unhealthy",
      "qwen=degenerateTranscript", "domain=TestEngine code=-1002"
    ])
  }

  /// No log call in these files names a source of content. Reads the calls themselves, so a new
  /// one that bypasses the sink is caught too.
  @Test func engineLogCallsNeverNameContent() throws {
    let sources = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("WonderWhisper", isDirectory: true)
    let forbidden = [
      "localizedDescription", "userInfo", ".path", "prefix(", "preview)", "jsonString)",
      "\\(error)", "keys)", "reasonStr"
    ]
    for file in ["ParakeetTranscriptionProvider.swift", "SonioxStreamingProvider.swift",
                 "QwenASRTranscriptionProvider.swift", "QwenASRRuntime.swift",
                 "QwenASREngine.swift", "QwenMLXEngine.swift"] {
      let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
      let calls = Self.logCalls(in: text)
      #expect(!calls.isEmpty, "\(file)")
      for call in calls {
        for part in forbidden { #expect(!call.contains(part), "\(file): \(call)") }
      }
    }
    // The controller logs engine failures again; those lines must not undo the redaction.
    let controller = try String(
      contentsOf: sources.appendingPathComponent("DictationController.swift"), encoding: .utf8
    )
    for call in Self.logCalls(in: controller) {
      #expect(!call.contains("userInfo"), "\(call)")
      #expect(!call.contains("localizedDescription, privacy: .public"), "\(call)")
    }
  }

  /// Every `log(...)`, `log.x(...)`, `logger.x(...)` and `AppLog.y.x(...)` call, arguments included.
  private static func logCalls(in source: String) -> [String] {
    let pattern = #"\b(?:AppLog\.\w+\.\w+|log(?:ger)?\.\w+|log|record)\("#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let whole = NSRange(source.startIndex..., in: source)
    return regex.matches(in: source, range: whole).compactMap { match in
      guard let range = Range(match.range, in: source) else { return nil }
      var depth = 1
      var end = range.upperBound
      while end < source.endIndex, depth > 0 {
        if source[end] == "(" { depth += 1 }
        if source[end] == ")" { depth -= 1 }
        end = source.index(after: end)
      }
      return String(source[range.lowerBound..<end])
    }
  }

  // MARK: - TinyASR

  /// Vocabulary, screen terms, live and file text, a failed load and an unreadable answer: the
  /// log gets counts and kinds.
  @Test func tinyASRLogsNoContent() async throws {
    let lines = Lines()
    let engine = FakeTinyASREngine()
    let store = TinyASRFixture.store()
    defer { try? FileManager.default.removeItem(at: store.directory) }
    try TinyASRFixture.fill(TinyASRPack.english.files, in: store)
    engine.onPush = { _ in [.partial([TinyASRWord(Canary.transcript)])] }
    engine.onFinish = { [.commit([TinyASRWord(Canary.transcript, start: 0, end: 60)])] }
    engine.onFile = { _ in [TinyASRWord(Canary.decode, start: 0, end: 60)] }
    let provider = TinyASRFixture.provider(engine, store: store, log: lines.log)
    let settings = TinyASRFixture.settings(
      vocabulary: [Canary.vocabulary], screenTerms: [Canary.fact, Canary.jsonKey])
    #expect(await provider.beginLiveStream(settings: settings))
    provider.enqueuePCM16(TinyASRFixture.pcm16(seconds: 0.1))
    #expect(try await provider.endLiveStream() == Canary.transcript)
    let url = try DictationAudioFixtures.writeWAV(
      DictationAudioFixtures.sine(seconds: 0.5, rmsDBFS: -25), to: DictationAudioFixtures.temporaryURL())
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(try await provider.transcribe(fileURL: url, settings: settings) == Canary.decode)
    Self.expectNoCanary(lines.all)
    #expect(lines.contain("live done language=en"))
    #expect(lines.contain("vocabulary=1 screenTerms=2"))
    #expect(lines.contain("chars=\(Canary.transcript.count)"))

    let failures = Lines()
    let broken = TinyASRTranscriptionProvider(
      store: store, loader: { _, _ in throw TinyASRError.loadFailed(Canary.path) },
      keepResidentSeconds: { nil }, log: failures.log)
    await broken.warmUp(settings: settings)
    Self.expectNoCanary(failures.all)
    #expect(failures.contain("warm-up failed"))
    #expect(await broken.statusSnapshot().failures[.english]?.contains(Canary.path) == true)
  }
}

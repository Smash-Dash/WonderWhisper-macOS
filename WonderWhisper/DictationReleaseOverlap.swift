import Foundation

/// Everything that decides what a dictation's cleanup request says and where it goes.
struct DictationCleanupCall {
  let llm: OpenRouterLLMProvider
  let text: String
  let userPrompt: String
  let settings: LLMSettings
  let dictation: DictationCleanupRequest?
  /// Read by the provider when it builds the request.
  let routing: String?
  let sessionEpoch: Int

  func send() async -> StreamedCleanup {
    await llm.processStreamed(
      text: text, userPrompt: userPrompt, settings: settings, dictation: dictation
    )
  }

  /// Whether `other` would send the same bytes to the same place for the same dictation. Text
  /// is compared byte for byte: Swift's `==` takes two spellings of one character as equal.
  func isIdentical(to other: DictationCleanupCall) -> Bool {
    func same(_ one: String?, _ two: String?) -> Bool {
      one.map { Array($0.utf8) } == two.map { Array($0.utf8) }
    }
    return llm === other.llm && sessionEpoch == other.sessionEpoch
      && same(text, other.text) && same(userPrompt, other.userPrompt)
      && same(settings.systemPrompt, other.settings.systemPrompt)
      && settings.endpoint == other.settings.endpoint && same(settings.model, other.settings.model)
      && settings.timeout == other.settings.timeout
      && settings.temperature == other.settings.temperature
      && settings.openRouterReasoning == other.settings.openRouterReasoning
      && dictation == other.dictation && routing == other.routing
  }
}

/// Work done while the release tail is still recording: the transcript up to a moment of quiet
/// after the key was released, and the cleanup of it. It is a guess that the tail holds nothing
/// more, so it is used only once the finished recording proves that, and only for a request
/// that comes out byte for byte the same.
struct DictationReleaseOverlap {
  struct Cleanup {
    let call: DictationCleanupCall
    /// The answer, and how long the request took.
    let task: Task<(answer: StreamedCleanup, seconds: TimeInterval), Never>
  }

  /// Waits for quiet, decodes and sends.
  let task: Task<Void, Never>
  var snapshot: DictationSegmentSession.Snapshot?
  var text: Task<String?, Never>?
  var cleanup: Cleanup?

  func cancel() {
    task.cancel()
    text?.cancel()
    cleanup?.task.cancel()
  }
}

/// What the `[Timing]` line says about work that ran beside another stage. Numbers and fixed
/// words only.
struct DictationOverlapTimings: Sendable, Equatable {
  enum Use: String, Sendable {
    case used
    case redone
  }

  enum Reason: String, Sendable {
    /// The release tail never fell quiet, so nothing was started early.
    case noQuiet
    /// The tail held more than quiet after the early transcript was taken.
    case sound
    /// The audio after it was not provably whole.
    case unproven
    /// The final cleanup request was not the one sent early.
    case request
    /// The segments could not be used (`segmentFallback` says why).
    case segments
  }

  /// Segments cut while the user was talking.
  var segments: Int?
  var segmentFallback: DictationSegmentSession.Failure?
  var text: Use?
  var llm: Use?
  var reason: Reason?
  /// The stop reaching the controller to the early transcript being started.
  var start: TimeInterval?
  /// The early transcript, from being started to its text.
  var asr: TimeInterval?
  /// The early cleanup request, start to finish. `llm` on the line is only what was waited for.
  var llmRequest: TimeInterval?
}

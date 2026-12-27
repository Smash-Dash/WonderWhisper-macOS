import Foundation

/// A dictation's cleanup request: ready to send, with everything that decided what it says and
/// where it goes.
struct DictationCleanupCall {
  let llm: OpenRouterLLMProvider
  let text: String
  let userPrompt: String
  let settings: LLMSettings
  let dictation: DictationCleanupRequest?
  let sessionEpoch: Int
  private let request: OpenRouterLLMProvider.PreparedRequest

  init(
    llm: OpenRouterLLMProvider, text: String, userPrompt: String, settings: LLMSettings,
    dictation: DictationCleanupRequest?, sessionEpoch: Int
  ) {
    self.llm = llm
    self.text = text
    self.userPrompt = userPrompt
    self.settings = settings
    self.dictation = dictation
    self.sessionEpoch = sessionEpoch
    request = llm.prepare(
      text: text, userPrompt: userPrompt, settings: settings, imageAttachment: nil,
      stripsThinkBlocks: dictation != nil, dictation: dictation
    )
  }

  /// The answer teaches nothing about its provider until `StreamedCleanup.learn` is called.
  func send() async -> StreamedCleanup {
    await llm.stream(request, isDictation: dictation != nil)
  }

  /// Whether the user's text and settings make `other` the same request for the same dictation,
  /// to the same server. The measured order of providers is left out: it can change between two
  /// moments without the user's text or settings having changed.
  /// Text is compared byte for byte: Swift's `==` takes two spellings of one character as equal.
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
      && dictation == other.dictation && request.destination == other.request.destination
  }
}

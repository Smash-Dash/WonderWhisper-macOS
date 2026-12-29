import Foundation

/// A dictation for the built-in clean-up model. It says what the request of any other model says,
/// and has no address: nothing here can be sent anywhere.
struct LocalCleanupRequest: Sendable {
  let messages: [OpenRouterHTTPClient.ChatRequest.Message]
  private let transcript: String
  /// Everything sent but the system prompt, for reading the answer as another model's is read.
  private let input: String
  /// What the user wrote into the system prompt, for the checks of the answer.
  private let instructions: String
  /// Seconds until the first word has to be there.
  let timeout: TimeInterval

  /// `text` is the message `PromptBuilder` made of the transcript and its context.
  init(transcript: String, text: String, userPrompt: String, settings: LLMSettings) {
    messages = OpenRouterLLMProvider.messages(text: text, userPrompt: userPrompt, settings: settings)
    self.transcript = transcript
    input = text + "\n" + userPrompt
    instructions = LocalCleanupGuard.ownInstructions(in: settings.systemPrompt ?? "")
    timeout = settings.timeout
  }

  var prompt: LocalCleanupPromptText {
    // About twice what the dictation itself takes, and room for a greeting and a signature.
    LocalCleanupPromptText(
      conversation: LocalCleanupChatTemplate.conversation(messages), dictation: transcript,
      maxTokens: 250 + transcript.utf8.count / 2)
  }

  /// The conversation up to where the transcript starts, for reading while the user still talks.
  static func start(settings: LLMSettings) -> String {
    let text = PromptBuilder.buildUserMessage(
      transcription: "", selectedText: nil, activeTextField: nil, appName: nil, screenContents: nil,
      customVocabulary: nil)
    let conversation = LocalCleanupChatTemplate.conversation(
      OpenRouterLLMProvider.messages(text: text, userPrompt: "", settings: settings))
    return conversation.range(of: "\n</TRANSCRIPT>", options: .backwards)
      .map { String(conversation[..<$0.lowerBound]) } ?? conversation
  }

  /// What the model answered, read as any model's answer is, then checked; throws when it should
  /// not be pasted.
  func checked(_ answer: String) throws -> String {
    let answer = OpenRouterLLMProvider.extractFormattedText(from: answer, dictationInput: input)
    let text = LocalCleanupNumbers.keepingCurrency(of: transcript, instructions: instructions, in: answer)
    let said = transcript + "\n" + LocalCleanupNumbers.writingTimesAsDigits(transcript)
    if let finding = LocalCleanupGuard.finding(
      said: transcript, heard: said, instructions: instructions, answer: text) {
      throw LocalCleanupError.doubtful(finding)
    }
    return text
  }

  func answer(from runtime: LocalCleanupRuntime = .shared) async throws -> String {
    try checked(await runtime.answer(prompt, timeout: timeout).text)
  }
}

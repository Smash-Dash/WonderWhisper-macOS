import Foundation

/// A dictation for the built-in clean-up model. It has no address: nothing here can be sent
/// anywhere.
struct LocalCleanupRequest: Equatable, Sendable {
  let transcript: String
  /// The user's own instructions (`LocalCleanupInstructions`). Empty when they cleared them.
  let instructions: String
  let appName: String
  /// Vocabulary first, then names read from the screen.
  let names: String
  /// The end of the text before the cursor, so the new text fits on to it.
  let field: String
  /// Seconds until the first word has to be there.
  let timeout: TimeInterval

  init(
    transcript: String, instructions: String?, appName: String?, vocabulary: String?,
    screenTerms: String? = nil, field: String? = nil, cursor: Int? = nil, timeout: TimeInterval
  ) {
    self.transcript = transcript
    self.instructions = (instructions ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let app = (appName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    self.appName = app.isEmpty ? "Notes" : app
    names = Self.names(vocabulary: vocabulary, screenTerms: screenTerms)
    self.field = Self.textBefore(cursor, in: field ?? "")
    self.timeout = timeout
  }

  /// `cursor` counts UTF-16 units; without one the text goes to the end. Kept short: every word
  /// here is read after the key is released.
  private static func textBefore(_ cursor: Int?, in text: String) -> String {
    let before = cursor.flatMap { String(text.utf16.prefix(max(0, $0))) } ?? text
    return String(before.suffix(300)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func names(vocabulary: String?, screenTerms: String?) -> String {
    [vocabulary, screenTerms].compactMap { $0 }
      .flatMap { $0.components(separatedBy: CharacterSet(charactersIn: ",\n\r")) }
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .joined(separator: ", ")
  }

  /// The user's turn as the model reads it, also shown with the History entry.
  var message: String {
    let language = LocalCleanupLanguage.detected(in: transcript)
    return LocalCleanupPrompt.message(
      instructions: instructions, names: names, app: appName, field: field,
      language: LocalCleanupLanguage.line(for: language, instructions: instructions),
      dictation: dictation(isEnglish: language == nil))
  }

  private func dictation(isEnglish: Bool) -> String {
    isEnglish ? LocalCleanupNumbers.writingTimesAsDigits(transcript) : transcript
  }

  var prompt: LocalCleanupPromptText {
    // About twice what the dictation itself takes, and room for a greeting and a signature.
    LocalCleanupPromptText(
      conversation: LocalCleanupPrompt.conversation(message: message), dictation: transcript,
      maxTokens: 250 + transcript.utf8.count / 2)
  }

  /// The conversation up to where the dictation starts, for reading while the user still talks.
  static func start(instructions: String?, appName: String?, vocabulary: String?) -> String {
    let request = LocalCleanupRequest(
      transcript: "", instructions: instructions, appName: appName, vocabulary: vocabulary, timeout: 0)
    let conversation = LocalCleanupPrompt.conversation(message: request.message)
    return conversation.range(of: "\n</DICTATION>", options: .backwards)
      .map { String(conversation[..<$0.lowerBound]) } ?? conversation
  }

  /// What the model answered, put right and checked; throws when it should not be pasted.
  func checked(_ answer: String) throws -> String {
    let text = LocalCleanupNumbers.keepingCurrency(
      of: transcript, instructions: instructions, in: LocalCleanupPrompt.unescaped(answer))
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

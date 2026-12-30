import Foundation

/// Gemma 4's own chat template (`chat_template.jinja` of the model) for plain messages, without
/// thinking: what LM Studio and Ollama do to a request before the model reads it.
enum LocalCleanupChatTemplate {
  static let answerStart = "<turn|>\n<|turn>model\n"

  static func conversation(_ messages: [OpenRouterHTTPClient.ChatRequest.Message]) -> String {
    let turns = messages.compactMap { message -> String? in
      guard case .text(let text) = message.content else { return nil }
      return turn(message.role, text)
    }
    return "<bos>" + turns.joined(separator: "<turn|>\n") + answerStart
  }

  /// Everything before the first user message, for reading while the user still talks.
  static func start(system: String) -> String {
    "<bos>" + turn("system", system) + "<turn|>\n<|turn>user\n"
  }

  private static func turn(_ role: String, _ text: String) -> String {
    let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return "<|turn>\(role == "assistant" ? "model" : role)\n"
      + (role == "system" ? content : withoutMarkers(content))
  }

  private static let marker = LocalCleanupPattern(#"<\|\w+\|?>|<\w+\|>|<(?:bos|eos|pad)>"#)

  /// Text from the screen or the clipboard can start no turn of its own.
  private static func withoutMarkers(_ text: String) -> String { marker.replacing(in: text) { _ in "" } }
}

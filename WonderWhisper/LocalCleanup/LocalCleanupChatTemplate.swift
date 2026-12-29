import Foundation

/// Gemma 4's own chat template (`chat_template.jinja` of the model) for plain messages, without
/// thinking: what LM Studio and Ollama do to a request before the model reads it.
enum LocalCleanupChatTemplate {
  static let answerStart = "<turn|>\n<|turn>model\n"

  static func conversation(_ messages: [OpenRouterHTTPClient.ChatRequest.Message]) -> String {
    let turns = messages.compactMap { message -> String? in
      guard case .text(let text) = message.content else { return nil }
      let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
      return "<|turn>\(message.role)\n" + (message.role == "user" ? withoutMarkers(content) : content)
    }
    return "<bos>" + turns.joined(separator: "<turn|>\n") + answerStart
  }

  private static let marker = LocalCleanupPattern(#"<\|\w+\|?>|<\w+\|>|<(?:bos|eos|pad)>"#)

  /// Text from the screen or the clipboard can start no turn of its own.
  private static func withoutMarkers(_ text: String) -> String { marker.replacing(in: text) { _ in "" } }
}

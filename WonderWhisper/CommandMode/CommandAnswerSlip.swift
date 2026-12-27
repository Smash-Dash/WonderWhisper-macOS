import Foundation

/// Something wrong with an answer that has the right form and keeps every rule: a fact from memory
/// or a line that went missing. It is worth the one automatic second request of a turn.
struct CommandAnswerSlip: Error, Equatable {
  /// For the log.
  let name: String
  /// What the writer is told about it.
  let correction: String
  /// Whether the answer was probably about the wrong blocks.
  var isScopeInDoubt = false

  /// `messages` once more, with the answer and what was wrong with it after them.
  func correcting(
    _ answer: String, in messages: [CommandPrompt.Message]
  ) -> [CommandPrompt.Message] {
    messages + [
      CommandPrompt.Message(role: .assistant, text: answer),
      CommandPrompt.Message(role: .user, text: correction)
    ]
  }
}

/// Finds the slips in the answers to one request.
struct CommandAnswerCheck: Sendable {
  private let lines: CommandLostLine
  private let facts: CommandGuessedFact

  init(_ exchange: CommandExchange, messages: [CommandPrompt.Message]) {
    lines = CommandLostLine(exchange)
    facts = CommandGuessedFact(exchange, messages: messages)
  }

  /// Only for an answer that can be asked for again by itself: not the second one, nor any after
  /// "Try again". Those are taken, because a slip is a guess and must not cost the user the turn.
  func check(_ answer: CommandAnswer) throws {
    try lines.check(answer)
    try facts.check(answer)
  }
}

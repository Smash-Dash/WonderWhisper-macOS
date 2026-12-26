import Foundation

/// How one spoken turn was read.
enum CommandReading: String, Equatable, Sendable, CaseIterable {
  /// Words to write up.
  case content
  /// A request about the draft.
  case instruction
  /// Both in one turn.
  case mixed

  /// The reading one key press switches to.
  var flipped: CommandReading { self == .content ? .instruction : .content }
}

/// One thing the user said, as transcribed.
struct CommandTurn: Equatable, Sendable, Identifiable {
  let id: Int
  let transcript: String
  /// Whether a finished answer has taken it into account.
  var isAnswered = false
}

/// The writer's finished answer to a request.
struct CommandAnswer: Equatable, Sendable {
  /// Nil when the model did not say.
  var reading: CommandReading?
  var draft: String
  /// A public fact the model asked for instead of guessing. The draft has a visible gap there.
  var lookup: String?
}

/// One state of the text. Versions are never changed once another one follows them.
struct CommandVersion: Equatable, Sendable, Identifiable {
  enum Origin: Equatable, Sendable {
    /// The text that was selected when the session started.
    case selection
    /// The writer's answer to a turn, written from the version `base` (nil: from nothing).
    case turn(Int, reading: CommandReading?, base: Int?)
    /// The user's own typing in the panel.
    case hand
  }

  let id: Int
  var text: String
  let origin: Origin
}

/// One request to the writer and its answer, as later requests repeat it.
struct CommandExchange: Equatable, Sendable {
  /// What happened to the draft between the last answer and this request. The writer is told, so
  /// that it never brings back what the user removed.
  enum DraftChange: Equatable, Sendable {
    case none
    /// The user went back to an earlier version: the last answer was rejected.
    case undone
    case edited
    /// The same words again, because the user said they were read the wrong way.
    case reread
  }

  let spoken: [CommandTurn]
  let readAs: CommandReading?
  let change: DraftChange
  /// The draft the request starts from; nil when there is none yet.
  let start: String?
  var answer: CommandAnswer?
}

/// Names one attempt to answer one turn. A result carrying an older ticket is dropped.
struct CommandTicket: Equatable, Sendable {
  let turn: Int
  let attempt: Int
}

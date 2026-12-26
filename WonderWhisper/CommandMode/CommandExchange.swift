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

/// The writer's finished answer to a request, as `CommandAnswerResolver` let it through.
struct CommandAnswer: Equatable, Sendable {
  /// How it was written, which later requests repeat.
  enum Form: Equatable, Sendable {
    case whole
    case edits([CommandEdit], scope: CommandScope)
  }

  /// Nil when the model did not say.
  var reading: CommandReading?
  /// The whole new draft, also when the answer only had edits.
  var draft: String
  /// A public fact the model asked for instead of guessing. The draft has a visible gap there.
  var lookup: String?
  var form = Form.whole
  /// Words this turn asked to keep, which are in the draft.
  var locks: [String] = []
  /// Locked words this turn said may change.
  var releases: [String] = []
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
  /// Whether a looked-up fact has taken the place of a gap in it.
  var isFilled = false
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
    /// A gap the last answer left was filled in with what a search found.
    case filled
    /// The same words again, because the user said they were read the wrong way.
    case reread
  }

  /// What the writer is told when its answer before this one was refused.
  enum Hint: Equatable, Sendable {
    /// Its edits could not be used.
    case wholeText
    /// It changed more than the user allowed.
    case onlyEdits
  }

  let spoken: [CommandTurn]
  let readAs: CommandReading?
  let change: DraftChange
  /// The draft the request starts from; nil when there is none yet.
  let start: String?
  /// Names that draft, so that edits made for another one are noticed.
  let draftNumber: Int?
  /// The locked words that are in that draft.
  let locks: [String]
  let hint: Hint?
  var answer: CommandAnswer?
}

/// Names one attempt to answer one turn. A result carrying an older ticket is dropped.
struct CommandTicket: Equatable, Sendable {
  let turn: Int
  let attempt: Int
}

import Foundation

/// How one spoken turn was read.
enum CommandReading: String, Codable, Equatable, Sendable, CaseIterable {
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
struct CommandTurn: Codable, Equatable, Sendable, Identifiable {
  let id: Int
  let transcript: String
  /// Whether a finished answer has taken it into account.
  var isAnswered = false
}

/// The writer's finished answer to a request, as `CommandAnswerResolver` let it through.
struct CommandAnswer: Codable, Equatable, Sendable {
  /// How it was written, which later requests repeat.
  enum Form: Codable, Equatable, Sendable {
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
  /// What this turn asked to have remembered for other sessions.
  var remembers: CommandMemoryRequest?

  /// Without `remembers`: it is saved once, when the answer arrives.
  private enum CodingKeys: CodingKey { case reading, draft, lookup, form, locks, releases }
}

/// One state of the text. Versions are never removed, and never changed once another one follows
/// them, except that a looked-up fact takes the place of its gap in each that has it.
struct CommandVersion: Codable, Equatable, Sendable, Identifiable {
  enum Origin: Codable, Equatable, Sendable {
    /// The text that was selected when the session started.
    case selection
    /// The writer's answer to a turn, written from the version `base` (nil: from nothing).
    case turn(Int, reading: CommandReading?, base: Int?)
    /// The user's own typing in the panel, in the version `base`.
    case hand(base: Int)
  }

  /// Its place in the session's versions.
  let id: Int
  var text: String
  let origin: Origin
  /// Whether a looked-up fact has taken the place of a gap in it.
  var isFilled = false

  /// The version it was made from; nil when there was none.
  var base: Int? {
    switch origin {
    case .selection: return nil
    case .turn(_, _, let base): return base
    case .hand(let base): return base
    }
  }

  /// The turn it answers.
  var turn: Int? {
    if case .turn(let id, _, _) = origin { return id }
    return nil
  }

  /// How that turn was read, when the writer said.
  var reading: CommandReading? {
    if case .turn(_, let reading, _) = origin { return reading }
    return nil
  }

  var isHandEdit: Bool {
    if case .hand = origin { return true }
    return false
  }
}

/// One request to the writer and its answer, as later requests repeat it.
struct CommandExchange: Codable, Equatable, Sendable {
  /// What happened to the draft between the last answer and this request. The writer is told, so
  /// that it never brings back what the user removed.
  enum DraftChange: String, Codable, Equatable, Sendable {
    case none
    /// The user went back to an earlier version and goes on from there.
    case wentBack
    /// The same, and typed in it first.
    case wentBackAndEdited
    case edited
    /// A gap the last answer left was filled in with what a search found.
    case filled
    /// The same words again, because the user said they were read the wrong way.
    case reread
  }

  /// What the writer is told when its answer before this one was refused.
  enum Hint: String, Codable, Equatable, Sendable {
    /// Its edits could not be used.
    case wholeText
    /// It changed more than the user allowed.
    case onlyEdits
    /// It changed locked words.
    case keepWords
  }

  let spoken: [CommandTurn]
  let readAs: CommandReading?
  let change: DraftChange
  /// The draft the request starts from; nil when there is none yet.
  let start: String?
  /// Its number in the panel, 0 for the selected text, so that edits made for another draft are
  /// noticed.
  let draftNumber: Int?
  /// The locked words that are in that draft.
  let locks: [String]
  let hint: Hint?
  /// The blocks the refused answers to these same words named, when they said so.
  var named: CommandScope?
  /// Words these turns asked to keep, whose lock the user took off by hand since.
  var letGo: [String] = []
  var answer: CommandAnswer?
}

/// Names one attempt to answer one turn. A result carrying an older ticket is dropped.
struct CommandTicket: Equatable, Sendable {
  let turn: Int
  let attempt: Int
}

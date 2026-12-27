import Foundation

/// The web lookup of one answer: which gap it is for, in which version, and how it stands.
struct CommandLookup: Equatable, Sendable {
  enum State: Equatable, Sendable {
    case searching
    case found(CommandFact)
    /// Nothing reliable came back.
    case notFound
    /// The search itself did not work.
    case failed
    /// The user stopped it.
    case stopped
  }

  /// Names one search. A result for an older one is dropped.
  let id: Int
  /// The answer that needs the fact.
  let ticket: CommandTicket
  /// What is searched for: the words in the brackets of the gap.
  let words: String
  var state = State.searching
  /// Whether the answer that started it was refused. The next one keeps it only when it lacks the
  /// same thing.
  var isCarriedOver = false
  /// Where the fact belongs; nil until the answer has been let through.
  var gap: Gap?

  struct Gap: Equatable, Sendable {
    let text: String
    /// The version the answer made.
    let version: Int
  }
}

/// What a search came back with.
enum CommandLookupOutcome: Equatable, Sendable {
  case found(CommandFact)
  case notFound
  case failed
}

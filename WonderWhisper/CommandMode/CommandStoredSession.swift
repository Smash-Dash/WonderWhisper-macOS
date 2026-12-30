import Foundation

/// A session as it is kept beside its History entry: what was said and every draft. What was read
/// for it (the window, messages, notes, the clipboard) and the memories it used are not in it.
struct CommandStoredSession: Codable, Equatable, Sendable {
  /// A draft that was pasted.
  struct Pasted: Codable, Equatable, Sendable {
    let text: String
    let date: Date
    let appName: String?
    let bundleID: String?
  }

  static let currentVersion = 1

  var version = CommandStoredSession.currentVersion
  let id: UUID
  /// When it was last pasted or closed.
  let date: Date
  /// The app it was started in, also when its text went into another.
  let appName: String?
  let bundleID: String?
  let session: CommandSession.Kept
  /// Nil for a session that was only closed. Those are listed, but nothing is learnt from them and
  /// none of their drafts counts as one the user sent.
  let pasted: Pasted?
  /// How many of its drafts a learning request has had.
  let learntVersions: Int
  /// Whether it was written with the model inside the app. Then no other model may have any of it,
  /// also after it was opened again. Nil means no.
  var isPrivate: Bool?
  /// The History entries it made, newest last. The archive fills this in.
  var entries: [UUID] = []

  /// Whether it has the same drafts, whatever the date.
  func isSame(as other: CommandStoredSession) -> Bool {
    session == other.session && pasted == other.pasted && learntVersions == other.learntVersions
      && isPrivate == other.isPrivate
  }
}

/// What the list shows of a stored session.
struct CommandSessionSummary: Equatable, Sendable, Identifiable {
  let id: UUID
  let date: Date
  let appName: String?
  let bundleID: String?
  /// The start of the draft it opens with, on one line.
  let firstWords: String
  let draftCount: Int

  /// Nil when it would not open.
  init?(_ stored: CommandStoredSession) {
    guard let session = CommandSession(kept: stored.session) else { return nil }
    let text = session.draft ?? session.unansweredText ?? ""
    id = stored.id
    date = stored.date
    appName = stored.appName
    bundleID = stored.bundleID
    firstWords = text.prefix(400).split(whereSeparator: \.isWhitespace).prefix(24)
      .joined(separator: " ")
    draftCount = session.draftCount
  }
}

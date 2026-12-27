import Foundation

/// Words the user asked to keep, for the whole session.
struct CommandLock: Codable, Equatable, Sendable {
  let phrase: String
  /// The turn that asked for it.
  let turn: Int
  /// The turns that said it may change again. More than one when they started from different drafts.
  var releasedIn: Set<Int> = []

  /// As written: `==` takes two spellings of one letter for the same.
  func isFor(_ phrase: String) -> Bool { self.phrase.utf8.elementsEqual(phrase.utf8) }
}

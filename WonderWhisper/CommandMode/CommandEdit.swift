import Foundation

/// One change the writer makes to the draft.
struct CommandEdit: Codable, Equatable, Sendable {
  enum Place: Codable, Equatable, Sendable {
    case replacing(ClosedRange<Int>)
    /// New text after this block; 0 is before the first.
    case after(Int)
  }

  let place: Place
  /// Empty removes the blocks.
  var text: String
}

/// Why edits were not made. None of them was.
enum CommandEditError: Error, Equatable {
  case malformed
  /// It is not said which blocks may change.
  case noScope
  case outsideScope
  case missingBlock
  case overlap
  /// The numbers belong to another draft.
  case staleDraft
  case nothingLeft
}

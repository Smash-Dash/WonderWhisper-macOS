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

/// Which blocks a request may change, as the writer states it before it writes anything.
enum CommandScope: Codable, Equatable, Sendable {
  case all
  /// `after`: blocks that new text may follow, which are not to be changed themselves.
  case blocks([ClosedRange<Int>], after: [Int] = [])

  static let nothing = CommandScope.blocks([])

  /// Reads "all", "none" or a list such as "2, 4-6, 7+". Nil when any part of it is something else.
  init?(_ text: String) {
    let text = text.lowercased()
      .replacingOccurrences(of: #"\bblocks?\b"#, with: "", options: .regularExpression)
      .replacingOccurrences(of: #"\band\b"#, with: ",", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    switch text {
    case "all": self = .all
    case "none": self = .nothing
    default:
      var ranges: [ClosedRange<Int>] = [], after: [Int] = []
      for part in text.split(separator: ",", omittingEmptySubsequences: false) {
        let part = part.trimmingCharacters(in: .whitespacesAndNewlines)
        if part.hasSuffix("+") {
          guard let number = Self.number(String(part.dropLast())) else { return nil }
          after.append(number)
        } else {
          guard let range = Self.range(part) else { return nil }
          ranges.append(range)
        }
      }
      self = .blocks(ranges, after: after)
    }
  }

  func allows(block: Int) -> Bool {
    switch self {
    case .all: return true
    case .blocks(let ranges, _): return ranges.contains { $0.contains(block) }
    }
  }

  /// Text next to a block that may change is allowed too: no other block is touched by it.
  func allows(after block: Int) -> Bool {
    switch self {
    case .all: return true
    case .blocks(_, let after):
      return after.contains(block) || allows(block: block) || allows(block: block + 1)
    }
  }

  /// The way the writer writes it.
  var text: String {
    guard case .blocks(let ranges, let after) = self else { return "all" }
    let parts = ranges.map { Self.text($0) } + after.map { "\($0)+" }
    return parts.isEmpty ? "none" : parts.joined(separator: ", ")
  }

  static func text(_ range: ClosedRange<Int>) -> String {
    range.count == 1 ? "\(range.lowerBound)" : "\(range.lowerBound)-\(range.upperBound)"
  }

  /// "3" or "3-5".
  static func range(_ text: String) -> ClosedRange<Int>? {
    let ends = text.split(separator: "-", omittingEmptySubsequences: false).map {
      number($0.trimmingCharacters(in: .whitespaces))
    }
    guard let first = ends.first ?? nil, let last = ends.last ?? nil, ends.count <= 2,
          first >= 1, first <= last else { return nil }
    return first...last
  }

  static func number(_ text: String) -> Int? {
    guard !text.isEmpty, text.count <= 6, text.utf8.allSatisfy({ (48...57).contains($0) }) else {
      return nil
    }
    return Int(text)
  }
}

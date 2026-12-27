import Foundation

/// Which blocks a request may change, as the writer states it before it writes anything. A block
/// goes by its label, "b4". A bare number is never one: it could be the number of a list item.
enum CommandScope: Codable, Equatable, Sendable {
  case all
  /// `after`: blocks that new text may follow, which are not to be changed themselves.
  case blocks([ClosedRange<Int>], after: [Int] = [])

  static let nothing = CommandScope.blocks([])

  /// Reads "all", "none" or a list such as "b2, b4-b6, b7+". Nil when any part is something else.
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
          guard let number = Self.block(String(part.dropLast())) else { return nil }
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

  /// Whether it names every one of `count` blocks, whichever way it says so.
  func coversAll(of count: Int) -> Bool { (1...max(1, count)).allSatisfy(allows(block:)) }

  /// What both allow in a draft of `count` blocks.
  func narrowed(to other: CommandScope, blocks count: Int) -> CommandScope {
    guard count > 0 else { return .nothing }
    var ranges: [ClosedRange<Int>] = []
    for block in 1...count where allows(block: block) && other.allows(block: block) {
      if let last = ranges.last, last.upperBound == block - 1 {
        ranges[ranges.count - 1] = last.lowerBound...block
      } else {
        ranges.append(block...block)
      }
    }
    let blocks = CommandScope.blocks(ranges)
    return .blocks(ranges, after: (0...count).filter {
      allows(after: $0) && other.allows(after: $0) && !blocks.allows(after: $0)
    })
  }

  /// The way the writer writes it.
  var text: String {
    guard case .blocks(let ranges, let after) = self else { return "all" }
    let parts = ranges.map { Self.text($0) } + after.map { "\(Self.label($0))+" }
    return parts.isEmpty ? "none" : parts.joined(separator: ", ")
  }

  static func text(_ range: ClosedRange<Int>) -> String {
    range.count == 1 ? label(range.lowerBound)
      : "\(label(range.lowerBound))-\(label(range.upperBound))"
  }

  static func label(_ block: Int) -> String { "b\(block)" }

  /// "b3", also with the brackets it has in the draft.
  static func block(_ text: String) -> Int? {
    guard let match = text.wholeMatch(of: #/\[?[bB]([0-9]+)\]?/#) else { return nil }
    return number(String(match.output.1))
  }

  /// "b3" or "b3-b5".
  static func range(_ text: String) -> ClosedRange<Int>? {
    let ends = text.split(separator: "-", omittingEmptySubsequences: false).map {
      block($0.trimmingCharacters(in: .whitespaces))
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

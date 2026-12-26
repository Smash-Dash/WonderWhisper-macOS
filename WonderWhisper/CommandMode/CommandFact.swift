import Foundation

/// A page a looked-up fact is from.
struct CommandSource: Codable, Equatable, Sendable {
  let url: URL
  let host: String
  var title: String?

  /// Nil for anything but an ordinary https page.
  init?(address: String, title: String?) {
    guard address.count <= 2_000, let url = URL(string: address), url.scheme == "https",
          url.user == nil, url.password == nil, url.port == nil,
          let host = url.host()?.lowercased(), host.contains("."), !host.hasSuffix(".") else {
      return nil
    }
    self.url = url
    self.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    let title = title.map { CommandFact.line($0) } ?? ""
    self.title = title.isEmpty || title.contains("://") ? nil : title
  }
}

/// A fact from the web and where it is from. A search result is untrusted text, so this holds one
/// plain line or it does not come about: no tags, no gap, no link nobody asked for.
struct CommandFact: Codable, Equatable, Sendable {
  static let characterLimit = 300

  let text: String
  let sources: [CommandSource]

  /// Nil when the answer holds nothing that may go into a draft.
  init?(_ answer: String, sources: [CommandSource], cue: CommandSpokenCue) {
    guard !sources.isEmpty else { return nil }
    let text = Self.line(Self.withoutMarkup(answer))
    guard !text.isEmpty, text.count <= Self.characterLimit,
          text.contains(where: { $0.isLetter || $0.isNumber }),
          !text.contains(where: { "<>[]{}".contains($0) }),
          Self.hasNoOtherLink(text, sources: sources, cue: cue) else { return nil }
    self.text = text
    self.sources = sources
  }

  /// On one line, without control characters or anything else that cannot be seen.
  static func line(_ text: String) -> String {
    let visible = text.unicodeScalars.filter {
      $0.properties.isWhitespace || ![.control, .format, .privateUse, .unassigned, .surrogate]
        .contains($0.properties.generalCategory)
    }
    return String(String.UnicodeScalarView(visible)).split(whereSeparator: \.isNewline)
      .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
      .filter { !$0.isEmpty }
      .reduce(into: "") { line, next in
        if !line.isEmpty { line += line.last.map { ",;:".contains($0) } == true ? " " : ", " }
        line += next
      }
  }

  /// Without the marks a model puts around a fact: citations, bold, code and quotes.
  private static func withoutMarkup(_ text: String) -> String {
    text
      .replacing(#/\s?\(?\[[^\[\]\n]*\]\([^()\s]*\)\)?/#, with: "")
      .replacing(#/\s?(?:\[\d+\]|【[^】\n]*】)/#, with: "")
      .replacing(#/\*\*|__|`/#, with: "")
      .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”").union(.whitespacesAndNewlines))
  }

  private static let links = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType.link.rawValue
  )

  /// Whether every link in `text` was asked for and goes to one of the sources.
  private static func hasNoOtherLink(
    _ text: String, sources: [CommandSource], cue: CommandSpokenCue
  ) -> Bool {
    guard let links else { return false }
    var rest = text
    for match in links.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
      guard let range = Range(match.range, in: text), let url = match.url else { return false }
      if url.scheme == "mailto" {
        guard cue.asksForEmailAddress, !text[range].contains(":") else { return false }
      } else {
        // The detector reads a bare "example.com" as http.
        let isWritten = text[range].contains("://")
        guard cue.asksForLink, !isWritten || url.scheme == "https", url.user == nil,
              let host = url.host()?.lowercased(),
              sources.contains(where: { host == $0.host || host == "www." + $0.host }) else {
          return false
        }
      }
      rest.replaceSubrange(range, with: "")
    }
    return rest.range(of: #"://|\bwww\.|\bjavascript:|\bdata:"#, options: [
      .regularExpression, .caseInsensitive
    ]) == nil
  }
}

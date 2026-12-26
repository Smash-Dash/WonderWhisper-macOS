import Foundation

extension CommandMemory {
  /// Return text to the caller. Indent user text as literal Markdown, including embedded lines.
  func markdown() -> String {
    func literal(_ text: String) -> String {
      text.components(separatedBy: .newlines).map { "    " + $0 }.joined(separator: "\n")
    }

    var lines = ["# Command Mode memory"]
    for record in records {
      let preference = record.preference
      let place: String
      switch record.scope {
      case .everywhere: place = record.exceptedApp.map { "Everywhere except \($0)" } ?? "Everywhere"
      case .app(let id): place = id
      }
      lines += [
        "", "## \(preference.kind.rawValue)", "",
        literal(preference.statement), "",
        literal("Topic: \(preference.topic)"),
        literal("Scope: \(place)"),
        literal("Origin: \(record.origin.rawValue), \(record.status.rawValue)"
          + (record.pinned ? ", pinned" : "")),
        literal("Created: \(record.created.ISO8601Format())"),
        literal("Changed: \(record.changed.ISO8601Format())")
      ]
      if let used = record.lastUsed { lines.append(literal("Last used: \(used.ISO8601Format())")) }
      for item in record.evidence {
        lines += ["", literal("\(item.date.ISO8601Format())  \(item.bundleID)  \(item.sessionID)"),
                  literal(item.excerpt)]
      }
    }
    return lines.joined(separator: "\n") + "\n"
  }
}

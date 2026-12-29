import Foundation

/// The user's own templates in the preferences. Headers have a key of their own, by template id. An
/// app version without them rewrites the whole template list at each edit, and with settings sync
/// that would delete every header on all Macs. It leaves a key it does not know alone.
enum SimplePromptTemplateStore {
  static func load(from defaults: UserDefaults) -> [SimplePromptTemplate] {
    guard let data = defaults.data(forKey: SimpleDefaultsKey.dictationPromptTemplates),
          let decoded = try? JSONDecoder().decode([SimplePromptTemplate].self, from: data) else {
      return []
    }
    let headers = headers(in: defaults)
    // None is left out, whatever its name: the next save writes this list and would delete it.
    return decoded.map { template in
      let trimmed = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
      var sanitized = template
      sanitized.name = trimmed.isEmpty ? "Untitled" : trimmed
      sanitized.header = headers[template.id.uuidString]
      sanitized.source = .custom
      return sanitized
    }
  }

  /// Never removes a header: one without a template here can belong to a template that sync has yet
  /// to bring. Headers that cannot be read stay as they are until there is one to write.
  static func save(_ templates: [SimplePromptTemplate], to defaults: UserDefaults) {
    guard let data = try? JSONEncoder().encode(templates) else { return }
    let stored = headers(in: defaults)
    var headers = stored
    for template in templates {
      if let header = template.header { headers[template.id.uuidString] = header }
    }
    if headers != stored { write(headers, to: defaults) }
    defaults.set(data, forKey: SimpleDefaultsKey.dictationPromptTemplates)
  }

  /// For a template that the user deletes.
  static func removeHeader(of id: UUID, from defaults: UserDefaults) {
    var headers = headers(in: defaults)
    if headers.removeValue(forKey: id.uuidString) != nil { write(headers, to: defaults) }
  }

  private static func headers(in defaults: UserDefaults) -> [String: String] {
    defaults.data(forKey: SimpleDefaultsKey.dictationPromptTemplateHeaders)
      .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
  }

  private static func write(_ headers: [String: String], to defaults: UserDefaults) {
    guard let data = try? JSONEncoder().encode(headers) else { return }
    defaults.set(data, forKey: SimpleDefaultsKey.dictationPromptTemplateHeaders)
  }
}

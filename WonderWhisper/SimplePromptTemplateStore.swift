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
    let headers = defaults.data(forKey: SimpleDefaultsKey.dictationPromptTemplateHeaders)
      .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    var seen: Set<String> = []
    return decoded.compactMap { template in
      let trimmed = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { return nil }

      var sanitized = template
      sanitized.name = trimmed
      sanitized.header = headers[template.id.uuidString]
      sanitized.source = .custom
      return sanitized
    }
  }

  static func save(_ templates: [SimplePromptTemplate], to defaults: UserDefaults) {
    let headers = templates.reduce(into: [String: String]()) { $0[$1.id.uuidString] = $1.header }
    guard let data = try? JSONEncoder().encode(templates),
          let headerData = try? JSONEncoder().encode(headers) else { return }
    if headers.isEmpty {
      defaults.removeObject(forKey: SimpleDefaultsKey.dictationPromptTemplateHeaders)
    } else {
      defaults.set(headerData, forKey: SimpleDefaultsKey.dictationPromptTemplateHeaders)
    }
    defaults.set(data, forKey: SimpleDefaultsKey.dictationPromptTemplates)
  }
}

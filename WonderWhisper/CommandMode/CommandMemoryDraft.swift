import Foundation

/// What is typed into the Add form.
struct CommandMemoryDraft: Equatable {
  enum Problem: Equatable { case tooLong, topicTooLong, alreadyHere }

  var statement = ""
  var kind = CommandMemory.Kind.style
  var topic = ""
  var scope = CommandMemory.Scope.everywhere

  /// Without a topic a memory is about its own text, so it replaces only itself.
  var preference: CommandMemory.Preference {
    let typed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
    let text = statement.trimmingCharacters(in: .whitespacesAndNewlines)
    return .init(kind, topic: typed.isEmpty ? CommandMemoryCopy.ownTopic(for: text) : typed,
                 statement: text)
  }

  var isEmpty: Bool { statement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  func problem(in memory: CommandMemory) -> Problem? {
    let value = preference
    if value.statement.utf8.count > 512 { return .tooLong }
    if value.topic.utf8.count > 96 { return .topicTooLong }
    let isHere = memory.recordsReplaced(by: value, in: scope).contains {
      $0.preference.matches(value) && $0.origin == .said && $0.status == .active
    }
    return isHere ? .alreadyHere : nil
  }

  /// What Add would replace, so the form can show it first.
  func replaced(in memory: CommandMemory) -> [CommandMemory.Record] {
    isEmpty ? [] : memory.recordsReplaced(by: preference, in: scope)
  }
}

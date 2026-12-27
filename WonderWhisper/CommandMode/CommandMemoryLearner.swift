import Foundation

/// The learning step after a paste: one request, away from the paste and from the next session.
/// Whether three sessions make a preference is decided by `CommandMemory`, not here.
@MainActor
final class CommandMemoryLearner {
  typealias Send = @Sendable (
    [CommandPrompt.Message], CommandLLMSettings
  ) async throws -> String

  struct Paste: Sendable {
    let sessionID: UUID
    /// The app the draft went into.
    let bundleID: String
    let date: Date
    let source: CommandLearning.Source
  }

  private let library: CommandMemoryLibrary
  private let defaults: UserDefaults
  private let send: Send

  init(library: CommandMemoryLibrary, defaults: UserDefaults, send: @escaping Send) {
    self.library = library
    self.defaults = defaults
    self.send = send
  }

  /// Starts it and returns at once. The task is for tests.
  @discardableResult
  func learn(from paste: Paste, settings: CommandLLMSettings) -> Task<Void, Never>? {
    guard CommandMemoryLearning.isOn(in: defaults) else { return nil }
    return Task(priority: .utility) { await look(at: paste, settings: settings) }
  }

  private func look(at paste: Paste, settings: CommandLLMSettings) async {
    let source = paste.source
    let turnedOff = CommandMemoryLearning.timesTurnedOff(in: defaults)
    // Before the store is open nothing can be deleted from it.
    let removals = library.store?.removals ?? 0
    let changes = await Task.detached(priority: .utility) {
      CommandLearning.changes(in: source)
    }.value
    guard !changes.isEmpty else { return }
    let store = await library.open()
    // Turned off, or something deleted, since the paste: what it was about is for nothing. Asked
    // before anything leaves the Mac, and again right before the file is written, because other
    // changes can be waiting there first.
    let isWanted: @MainActor () -> Bool = { [defaults] in
      CommandMemoryLearning.isOn(in: defaults)
        && CommandMemoryLearning.timesTurnedOff(in: defaults) == turnedOff
        && store.removals == removals
    }
    guard isWanted() else { return }
    let started = DictationClock.now()
    let answer: String
    do {
      answer = try await send(CommandLearningPrompt.messages(for: changes), settings)
    } catch {
      AppLog.dictation.error(
        "Command learning failed: \(SpeechEngineLog.describe(error), privacy: .public)"
      )
      return
    }
    let findings = CommandLearningPrompt.findings(in: answer, changes: changes.count)
    let line = "[CommandLearning] changes=\(changes.count) findings=\(findings.count) "
      + "ms=\(Int(((DictationClock.now() - started) * 1_000).rounded()))"
    AppLog.dictation.log("\(line, privacy: .public)")
    let inputs = findings.map { finding in
      CommandMemory.Input.correction(CommandMemory.UserCorrection(
        preference: CommandMemorySameness.known(
          CommandMemoryTopic.learnt(finding.statement, suggested: finding.topic),
          in: store.memory, app: paste.bundleID
        ),
        words: changes[finding.change].words
      ))
    }
    for change in CommandMemory.learningChanges(
      sessionID: paste.sessionID, bundleID: paste.bundleID, pasted: true, inputs: inputs,
      pastedAt: paste.date
    ) {
      _ = try? await store.submit(change, onlyIf: isWanted).value
    }
  }
}

/// Whether two statements ask for the same. The store counts a preference only when it comes out
/// in the same words, and a model does not always say it in the same words.
enum CommandMemorySameness {
  /// The preference as `app` already has it, seen or in use; otherwise as it is.
  static func known(
    _ preference: CommandMemory.Preference, in memory: CommandMemory, app: String
  ) -> CommandMemory.Preference {
    memory.records.filter { $0.scope.includes(.app(app)) }.map(\.preference).first {
      $0.sameTopic(as: preference) && isSame(
        $0.statement, preference.statement, topic: CommandMemoryTopic(rawValue: preference.topic)
      )
    } ?? preference
  }

  /// The same names, numbers and negation, and at least half of the other words that matter. For
  /// a form of dates, times or numbers every mark matters, and the order.
  static func isSame(
    _ one: String, _ other: String, topic: CommandMemoryTopic? = nil
  ) -> Bool {
    if let value = CommandFixedPreference(one), let second = CommandFixedPreference(other) {
      return value == second
    }
    if let topic = topic ?? CommandMemoryTopic.find(in: one),
       [.dates, .times, .numbers].contains(topic) {
      return normalised(one) == normalised(other)
    }
    let first = parts(of: one), second = parts(of: other)
    guard first.exact == second.exact, first.isNegative == second.isNegative else { return false }
    let all = first.words.union(second.words)
    return all.isEmpty || first.words.intersection(second.words).count * 2 >= all.count
  }

  private static func normalised(_ statement: String) -> String {
    let words = statement.lowercased().filter { !"“”\"".contains($0) }.split(separator: " ")
    return words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "."))
  }

  private static let negations: Set<String> = [
    "not", "dont", "never", "no", "without", "avoid", "leave", "remove", "omit", "skip", "drop"
  ]
  private static let fillers: Set<String> = [
    "a", "an", "the", "it", "to", "with", "and", "of", "in", "for", "as", "at", "be", "is", "always",
    "use", "write", "keep", "make", "out", "your", "my", "i", "prefer", "please", "all"
  ]

  private static func parts(
    of statement: String
  ) -> (exact: Set<String>, isNegative: Bool, words: Set<String>) {
    let quoted = statement.matches(of: #/[“"]([^”"]+)[”"]/#).map { String($0.output.1) }
    let names = quoted.flatMap { CommandSpokenCue.plain($0).split(separator: " ").map(String.init) }
    let words = CommandSpokenCue.plain(statement).split(separator: " ").map(String.init)
    let numbers = words.filter { $0.contains(where: \.isNumber) }
    // "Keep it short" and "Keep sentences short" are two things.
    let sentences = words.filter { $0 == "sentence" || $0 == "sentences" }.map { _ in "sentences" }
    let exact = Set(names + numbers + sentences)
    return (
      exact, words.contains(where: negations.contains),
      Set(words.filter { $0 != "sentence" && !negations.union(fillers).union(exact).contains($0) }
        .map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 })
    )
  }
}

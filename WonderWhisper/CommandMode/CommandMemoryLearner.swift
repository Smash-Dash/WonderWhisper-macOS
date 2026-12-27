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

import Foundation

/// The stored sessions, from the main thread.
@MainActor
struct CommandSessionArchive {
  let files: CommandSessionFiles
  private let queue: DispatchQueue

  init(historyDirectory: URL, queue: DispatchQueue = HistorySyncLocal.diskQueue) {
    files = CommandSessionFiles(historyDirectory: historyDirectory)
    self.queue = queue
  }

  func save(_ stored: CommandStoredSession, entry: UUID) {
    write { try $0.save(stored, entry: entry) }
  }

  func update(_ stored: CommandStoredSession) { write { try $0.update(stored) } }

  func list() async -> [CommandSessionSummary] {
    await read { $0.sessions().compactMap(CommandSessionSummary.init) }
  }

  func session(_ id: UUID) async -> CommandStoredSession? { await read { $0.session(id) } }

  /// Whether a kept session goes with `entry`. Off the main thread: without a session named after
  /// the entry every one of them is read.
  func has(entry: UUID) async -> Bool { await read { $0.has(entry: entry) } }

  /// Returns once everything that was on the queue is on disk.
  func waitForWrites() async { await read { _ in } }

  /// The draft a turn means that asks for one like it. Empty when there is none, or when looking
  /// takes too long. Drafts from an app the user excluded, or pasted into one, are never used.
  /// `includesPrivate`: whether the request stays on this Mac, so that private drafts may go in it.
  func earlierDraft(
    for transcript: String, preferences: CommandPreferences, includesPrivate: Bool = false
  ) async -> String {
    let files = files, queue = queue
    // Something long can be ahead of it on the queue, so the wait ends by itself.
    let text = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
      let first = FirstResult(continuation)
      queue.async {
        let drafts = files.sessions()
          .filter { !preferences.excludes($0.bundleID) && (includesPrivate || $0.isPrivate != true) }
          .compactMap(\.pasted).filter { !preferences.excludes($0.bundleID) }
        first.resume(CommandEarlierDraft.find(for: transcript, in: drafts)?.text ?? "")
      }
      DispatchQueue.global(qos: .userInitiated)
        .asyncAfter(deadline: .now() + CommandEarlierDraft.timeLimit) { first.resume("") }
    }
    return String(text.prefix(CommandEarlierDraft.characterLimit))
  }

  /// Gives a waiting task the first of two results.
  private final class FirstResult: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Never>?

    init(_ continuation: CheckedContinuation<String, Never>) { self.continuation = continuation }

    func resume(_ text: String) {
      let waiting = lock.withLock {
        defer { continuation = nil }
        return continuation
      }
      waiting?.resume(returning: text)
    }
  }

  private func write(_ work: @escaping @Sendable (CommandSessionFiles) throws -> Void) {
    let files = files
    queue.async {
      do {
        try work(files)
      } catch {
        AppLog.dictation.error("Command session not stored: \(error.localizedDescription)")
      }
    }
  }

  private func read<Value: Sendable>(
    _ work: @escaping @Sendable (CommandSessionFiles) -> Value
  ) async -> Value {
    await Self.read(files, on: queue, work)
  }

  nonisolated private static func read<Value: Sendable>(
    _ files: CommandSessionFiles, on queue: DispatchQueue,
    _ work: @escaping @Sendable (CommandSessionFiles) -> Value
  ) async -> Value {
    await withCheckedContinuation { continuation in
      queue.async { continuation.resume(returning: work(files)) }
    }
  }
}

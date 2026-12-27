import Foundation

/// The files of the stored sessions, in `History/command-sessions/`. One session is one file, named
/// `<session>_<entry>.json` after its newest History entry, and it lives as long as that entry: the
/// retention and the deletions of History take it along. Everything runs on History's own queue, so
/// it is in order with them.
struct CommandSessionFiles: Sendable {
  let historyDirectory: URL

  private var directory: URL {
    historyDirectory.appendingPathComponent("command-sessions", isDirectory: true)
  }

  private struct File {
    let url: URL
    let session: UUID
    let entry: UUID
  }

  /// Names only; nothing is read.
  private func files() -> [File] {
    let urls = (try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
    )) ?? []
    return urls.compactMap { url in
      let ids = url.deletingPathExtension().lastPathComponent.split(separator: "_")
        .compactMap { UUID(uuidString: String($0)) }
      return url.pathExtension == "json" && ids.count == 2
        ? File(url: url, session: ids[0], entry: ids[1]) : nil
    }
  }

  private func read(_ url: URL) -> CommandStoredSession? {
    guard let data = try? Data(contentsOf: url),
          let stored = try? JSONDecoder().decode(CommandStoredSession.self, from: data),
          stored.version == CommandStoredSession.currentVersion else { return nil }
    return stored
  }

  private func hasEntry(_ id: UUID) -> Bool {
    FileManager.default.fileExists(
      atPath: historyDirectory.appendingPathComponent("entries/\(id.uuidString).json").path
    )
  }

  // MARK: - Writing

  /// Keeps `stored` with the entry it has just made. Without one, because that could not be saved
  /// or is gone already, nothing is kept.
  func save(_ stored: CommandStoredSession, entry: UUID) throws {
    let old = files().filter { $0.session == stored.id }
    guard hasEntry(entry) else { return }
    var stored = stored
    stored.entries = (old.first.flatMap { read($0.url) }?.entries ?? []) + [entry]
    try write(stored, entry: entry)
    for file in old where file.entry != entry { try FileManager.default.removeItem(at: file.url) }
  }

  /// Brings a session up to date that made no new entry. One that was deleted stays deleted.
  func update(_ stored: CommandStoredSession) throws {
    guard let file = files().first(where: { $0.session == stored.id }), hasEntry(file.entry),
          let old = read(file.url) else { return }
    var stored = stored
    stored.entries = old.entries
    try write(stored, entry: file.entry)
  }

  private func write(_ stored: CommandStoredSession, entry: UUID) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let name = "\(stored.id.uuidString)_\(entry.uuidString).json"
    try JSONEncoder().encode(stored)
      .write(to: directory.appendingPathComponent(name), options: .atomic)
  }

  // MARK: - Reading

  /// The newest sessions first. Files whose entry an older version of the app has removed go now.
  func sessions(limit: Int = 200) -> [CommandStoredSession] {
    // A folder that is not there says nothing about its entries.
    guard FileManager.default.fileExists(
      atPath: historyDirectory.appendingPathComponent("entries").path
    ) else { return [] }
    let kept = files().filter { file in
      if hasEntry(file.entry) { return true }
      try? FileManager.default.removeItem(at: file.url)
      return false
    }
    let dated = kept.map { file in
      (file.url, (try? file.url.resourceValues(forKeys: [.contentModificationDateKey]))?
        .contentModificationDate ?? .distantPast)
    }
    return dated.sorted { $0.1 > $1.1 }.prefix(limit).compactMap { read($0.0) }
      .sorted { $0.date > $1.date }
  }

  func session(_ id: UUID) -> CommandStoredSession? {
    files().first { $0.session == id && hasEntry($0.entry) }.flatMap { read($0.url) }
  }

  /// The sessions `entry` belongs to, whichever of their entries it is.
  private func files(with entry: UUID) -> [File] {
    let all = files()
    // By name, and by content only for the older entries of a session.
    let named = all.filter { $0.entry == entry }
    return named.isEmpty ? all.filter { read($0.url)?.entries.contains(entry) == true } : named
  }

  func has(entry: UUID) -> Bool { !files(with: entry).isEmpty }

  // MARK: - Removing, for History

  /// The user deleted `entry`: the session goes with all its drafts, whichever of its entries it
  /// was. False when a file could not be removed.
  func remove(withEntry entry: UUID, using remove: (URL) throws -> Void) -> Bool {
    files(with: entry).reduce(true) { isRemoved, file in
      do {
        try remove(file.url)
        return isRemoved
      } catch CocoaError.fileNoSuchFile {
        return isRemoved
      } catch {
        return false
      }
    }
  }

  /// Retention removed `entries`: what was kept with them goes too. An older entry of a session
  /// that has a newer one takes nothing along.
  func prune(withEntries entries: Set<UUID>) {
    guard !entries.isEmpty else { return }
    for file in files() where entries.contains(file.entry) {
      try? FileManager.default.removeItem(at: file.url)
    }
  }
}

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
  func earlierDraft(for transcript: String, preferences: CommandPreferences) async -> String {
    let files = files, queue = queue
    // Something long can be ahead of it on the queue, so the wait ends by itself.
    let text = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
      let first = FirstResult(continuation)
      queue.async {
        let drafts = files.sessions().filter { !preferences.excludes($0.bundleID) }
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

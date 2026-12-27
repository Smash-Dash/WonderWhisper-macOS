import Foundation

/// The question before a Timeline entry is deleted. Whether a Command session goes with the entry
/// can take reading every kept session, so that is asked once, off the main thread.
@MainActor
struct TimelineEntryDeletion {
  let item: HistoryEntry
  let copy: RecordDeleteConfirmation
  private let sessions: CommandSessionArchive
  private let hasCommandSession: Bool

  init(
    of entry: HistoryEntry, in history: HistoryStore, recordsSyncEnabled: Bool,
    sessions: CommandSessionArchive? = nil
  ) async {
    let sessions = sessions ?? CommandSessionArchive(historyDirectory: history.historyDirectory)
    item = entry
    self.sessions = sessions
    hasCommandSession = await Self.hasSession(entry, in: history, sessions: sessions)
    copy = Self.copy(
      for: entry, in: history, recordsSyncEnabled: recordsSyncEnabled,
      hasCommandSession: hasCommandSession
    )
  }

  /// Whether what the person has read still holds. The sessions are only looked through again
  /// when the entry has changed since.
  func isStillTrue(in history: HistoryStore, recordsSyncEnabled: Bool) async -> Bool {
    let isSame = history.displayEntries.first { $0.id == item.id } == item
    let hasSession = isSame
      ? hasCommandSession : await Self.hasSession(item, in: history, sessions: sessions)
    return copy == Self.copy(
      for: item, in: history, recordsSyncEnabled: recordsSyncEnabled,
      hasCommandSession: hasSession
    )
  }

  private static func hasSession(
    _ entry: HistoryEntry, in history: HistoryStore, sessions: CommandSessionArchive
  ) async -> Bool {
    guard entry.kind == .command, !history.isImported(entry) else { return false }
    return await sessions.has(entry: entry.id)
  }

  private static func copy(
    for entry: HistoryEntry, in history: HistoryStore, recordsSyncEnabled: Bool,
    hasCommandSession: Bool
  ) -> RecordDeleteConfirmation {
    RecordDeleteConfirmation(
      .entry, recordsSyncEnabled: recordsSyncEnabled, isImported: history.isImported(entry),
      hasCommandSession: hasCommandSession && !history.isImported(entry)
    )
  }
}

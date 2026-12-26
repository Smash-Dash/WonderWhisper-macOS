import Foundation

/// This Mac's own history entries (`History/entries/*.json`). Audio and screenshots never travel.
struct HistorySyncLocal: RecordSyncLocal {
  let historyDirectory: URL

  private var entriesDirectory: URL { historyDirectory.appendingPathComponent("entries") }

  private func entryURL(_ id: UUID) -> URL {
    entriesDirectory.appendingPathComponent("\(id.uuidString).json")
  }

  func list() async -> [UUID: Date]? {
    guard let urls = try? FileManager.default.contentsOfDirectory(
      at: entriesDirectory, includingPropertiesForKeys: [.contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else {
      return FileManager.default.fileExists(atPath: entriesDirectory.path) ? nil : [:]
    }
    var dates: [UUID: Date] = [:]
    for url in urls where url.pathExtension == "json" {
      guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else {
        continue
      }
      // An entry whose date can't be read makes the listing incomplete, not shorter.
      guard let date = Self.modificationDate(url) else { return nil }
      dates[id] = date
    }
    return dates
  }

  /// The date is read before and after the entry: a save in between (entries are replaced
  /// atomically) changes it, and the entry waits for the next pass instead of being published
  /// with a date that isn't its own.
  func read(_ id: UUID) async throws -> (record: HistoryEntry, modifiedAt: Date)? {
    guard let before = Self.modificationDate(entryURL(id)) else { return nil }
    let loaded = load(id)
    guard Self.modificationDate(entryURL(id)) == before else { return nil }
    guard var entry = loaded, entry.id == id else { throw CocoaError(.fileReadCorruptFile) }
    entry.audioFilename = nil
    entry.screenImageFilename = nil
    entry.screenImageMimeType = nil
    entry.screenImageWidth = nil
    entry.screenImageHeight = nil
    return (entry, before)
  }

  /// Uncached: `URL` keeps resource values it has read, so each call starts from a fresh copy.
  private static func modificationDate(_ url: URL) -> Date? {
    var url = url
    url.removeAllCachedResourceValues()
    return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
  }

  /// Serialize a remote trash with local check-and-replace, retention and deletion.
  static let diskQueue = DispatchQueue(label: "com.wonderwhisper.history", qos: .utility)

  func trash(_ id: UUID, if allowed: @escaping @Sendable () -> Bool) async -> Bool {
    Self.diskQueue.sync {
      guard allowed() else { return false }
      return delete(id, trash: true, operations: .init()) != .removalFailed
    }
  }

  /// JSON is authoritative. Media cleanup only follows a successful removal.
  func delete(_ id: UUID, trash: Bool, operations: HistoryFileOperations) -> HistoryMutationResult {
    let entry = load(id)
    do {
      try operations.remove(entryURL(id), trash)
    } catch CocoaError.fileNoSuchFile {
      return .notFound
    } catch {
      return .removalFailed
    }
    // A Command session goes with its entry, and all of its drafts with it.
    let isSessionGone = CommandSessionFiles(historyDirectory: historyDirectory)
      .remove(withEntry: id) { try operations.remove($0, trash) }
    guard let entry else { return .partialMediaCleanup }
    var result = isSessionGone ? HistoryMutationResult.success : .partialMediaCleanup
    for (folder, name) in [("audio", entry.audioFilename), ("images", entry.screenImageFilename)] {
      guard let name else { continue }
      guard let url = HistoryStore.mediaURL(
        name, in: historyDirectory.appendingPathComponent(folder), under: historyDirectory
      ) else {
        result = .partialMediaCleanup
        continue
      }
      do {
        try operations.remove(url, trash)
      } catch CocoaError.fileNoSuchFile {
        continue
      } catch {
        result = .partialMediaCleanup
      }
    }
    return result
  }

  private func load(_ id: UUID) -> HistoryEntry? {
    (try? Data(contentsOf: entryURL(id))).flatMap {
      try? JSONDecoder().decode(HistoryEntry.self, from: $0)
    }
  }
}

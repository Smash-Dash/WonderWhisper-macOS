import Foundation

/// One of this Mac's own records as published in its iCloud folder.
struct RecordSyncEnvelope<Record: Codable & Sendable>: Codable, Sendable {
  static var currentSchema: Int { 1 }
  var schema = RecordSyncEnvelope.currentSchema
  var id: UUID
  var owner: String
  var modifiedAt: Date
  var record: Record
}

/// This Mac's own records of one kind. Sync never writes or edits them; it only moves one to
/// the Bin after a user's delete on some Mac.
protocol RecordSyncLocal: Sendable {
  associatedtype Record: Codable & Sendable
  /// Nil when the records can't be listed right now, so a failed listing never reads as empty.
  func list() async -> [UUID: Date]?
  /// The record with its modification date, both from one snapshot, so an edit landing after
  /// `list` is published under its own date, never under the older listed one. Nil when
  /// busy (recording, processing) or changed while being read. Throws if unreadable.
  func read(_ id: UUID) async throws -> (record: Record, modifiedAt: Date)?
  /// False when the record is busy and must wait for a later pass. `allowed` is checked again
  /// right before the move, so a switch-off or sign-out meanwhile stops it.
  func trash(_ id: UUID, if allowed: @escaping @Sendable () -> Bool) async -> Bool
}

/// Rebuildable metadata next to a full imported meeting. An atomic replacement by
/// another build (or a quit between writes) invalidates the old summary.
private struct ImportedMeetingSummary: Codable {
  struct Stamp: Codable, Equatable {
    let inode: UInt64
    let size: UInt64
    let modified: Date

    init?(_ url: URL) {
      guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let number = attributes[.systemFileNumber] as? NSNumber,
            let bytes = attributes[.size] as? NSNumber,
            let date = attributes[.modificationDate] as? Date else { return nil }
      inode = number.uint64Value
      size = bytes.uint64Value
      modified = date
    }
  }

  let stamp: Stamp
  let folder: String
  let fileDate: Date
  let owner: String
  let modifiedAt: Date
  let manifest: Data
}

/// One pass of one-way sync for one kind (history or meetings).
///
/// Each Mac is the only writer of its own folder (`<root>/<folder id>/<kind>/`), so no two Macs
/// can overwrite each other. Other Macs' records are a rebuildable cache (`state.imported`),
/// kept on disk as one file per record next to the state file, so a change rewrites only the
/// copies that changed and a small index, never the whole cache.
/// A user's delete anywhere is a `<folder id>/tombstones/<id>.json` tombstone, never removed, so
/// delete always wins; nothing else ever removes a local record.
actor RecordSyncEngine<Local: RecordSyncLocal> {
  typealias Record = Local.Record
  typealias Envelope = RecordSyncEnvelope<Record>

  struct Imported: Codable, Sendable {
    var folder: String
    var fileDate: Date
    var envelope: Envelope
  }

  struct State: Sendable {
    /// Own records: the local modification date last published.
    var published: [UUID: Date] = [:]
    var imported: [UUID: Imported] = [:]
    /// Every valid tombstone seen, so a folder that can't be listed later can't bring a record
    /// back. Only checked tombstone files get in.
    var tombstones: Set<UUID> = []
  }

  /// `*-state.json` as written. `imported` is always written empty so an older build still
  /// decodes the file (keeping `published` and `tombstones`) and rebuilds its cache from iCloud;
  /// a file whose `importedIDs` is missing came from an older build and its inline copies are
  /// moved into per-record files at the next save.
  private struct StoredState: Codable {
    var published: [UUID: Date]
    var imported: [UUID: Imported]
    var tombstones: Set<UUID>
    var importedIDs: [UUID]?
  }

  struct Summary: Sendable {
    var published = 0
    var unpublished = 0
    var trashed = 0
    var failures = 0
    var pendingDownloads = false
    var deferred = false

    mutating func listing(
      _ read: () throws -> [String: RecordSyncFile]
    ) -> [String: RecordSyncFile]? {
      do {
        let files = try read()
        if files.values.contains(.pending) { pendingDownloads = true }
        return files
      } catch {
        failures += 1
        return nil
      }
    }
  }

  static var tombstones: String { "tombstones" }

  let kind: String
  let folderID: String
  private let owner: String
  private let local: Local
  private let cloud: any RecordSyncCloud
  private let stateURL: URL?
  private let journalURL: URL
  private let isOn: @Sendable () -> Bool
  /// One coder pair per engine, used only inside the actor, instead of one per file.
  private let encoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return encoder
  }()
  private let decoder = JSONDecoder()
  /// Loaded on first use inside the actor, so a large cache never decodes on the main actor.
  private(set) lazy var state: State = load()
  /// Each imported copy's file signature as last written to `importedDirectory`, so a save
  /// writes only the copies that changed and removes only the ones that left.
  private var savedImports: [UUID: String] = [:]
  /// `deletes.log` with the file identity it was read at. The log is append-only, so an
  /// unchanged size, date and file number means unchanged contents and it is not read again.
  private var journalCache: (stamp: [String], ids: Set<UUID>)?
  /// Only a change is saved: the index, plus the imported copies that changed.
  private var isDirty = false
  /// Bumped when the imported copies change; `onImported` runs only for a version not yet sent.
  private var importsVersion = 0
  private var sentImportsVersion: Int?

  init(
    kind: String, folderID: String, owner: String, local: Local, cloud: any RecordSyncCloud,
    stateURL: URL?, journalURL: URL, isOn: @escaping @Sendable () -> Bool
  ) {
    (self.kind, self.folderID, self.owner, self.local) = (kind, folderID, owner, local)
    (self.cloud, self.stateURL, self.journalURL, self.isOn) = (cloud, stateURL, journalURL, isOn)
  }

  /// `<state name>-imported/` beside the state file: one `<id>.json` per imported copy.
  private var importedDirectory: URL? {
    stateURL.map {
      $0.deletingLastPathComponent().appendingPathComponent(
        $0.deletingPathExtension().lastPathComponent + "-imported", isDirectory: true
      )
    }
  }

  private func summaryURL(_ url: URL) -> URL {
    url.deletingPathExtension().appendingPathExtension("summary.json")
  }

  private func readSummary(_ url: URL, id: UUID) -> Imported? {
    guard Record.self == MeetingSession.self,
          let data = try? Data(contentsOf: summaryURL(url)),
          let summary = try? decoder.decode(ImportedMeetingSummary.self, from: data),
          summary.stamp == ImportedMeetingSummary.Stamp(url),
          let session = try? decoder.decode(MeetingSession.self, from: summary.manifest),
          session.id == id, !session.isTranscriptLoaded, let record = session as? Record
    else { return nil }
    return Imported(folder: summary.folder, fileDate: summary.fileDate, envelope: Envelope(
      id: id, owner: summary.owner, modifiedAt: summary.modifiedAt, record: record
    ))
  }

  /// The full copy is already durable. A missing summary only costs a migration on next launch.
  private func summarize(_ copy: Imported, at url: URL) -> Imported {
    guard let session = copy.envelope.record as? MeetingSession else { return copy }
    let summary = session.summarized()
    if let stamp = ImportedMeetingSummary.Stamp(url),
       let manifest = try? encoder.encode(MeetingManifestRecord(session: summary)) {
      let metadata = ImportedMeetingSummary(
        stamp: stamp, folder: copy.folder, fileDate: copy.fileDate, owner: copy.envelope.owner,
        modifiedAt: copy.envelope.modifiedAt, manifest: manifest
      )
      try? encoder.encode(metadata).write(to: summaryURL(url), options: .atomic)
    }
    var result = copy
    if let record = summary as? Record { result.envelope.record = record }
    return result
  }

  private(set) var fullMeetingReads = 0

  private func readCopy(_ url: URL, id: UUID) -> Imported? {
    if Record.self == MeetingSession.self { fullMeetingReads += 1 }
    guard let data = try? Data(contentsOf: url),
          let copy = try? decoder.decode(Imported.self, from: data),
          copy.envelope.id == id else { return nil }
    if let session = copy.envelope.record as? MeetingSession,
       session.id != id || !session.isTranscriptLoaded { return nil }
    return copy
  }

  func importedMeeting(_ id: UUID, revision: UUID) -> MeetingSession? where Record == MeetingSession {
    guard isOn(), !journal().contains(id), !state.tombstones.contains(id),
          let current = state.imported[id], current.envelope.record.tokenRevision == revision,
          let url = importedDirectory?.appendingPathComponent(Self.fileName(id)),
          let copy = readCopy(url, id: id), Self.signature(copy) == Self.signature(current),
          copy.envelope.modifiedAt == current.envelope.modifiedAt else { return nil }
    var session = copy.envelope.record
    session.setImportRevision(revision)
    return session
  }

  private func load() -> State {
    guard let stateURL, let data = try? Data(contentsOf: stateURL),
          let stored = try? decoder.decode(StoredState.self, from: data) else { return State() }
    var state = State(published: stored.published, imported: [:], tombstones: stored.tombstones)
    let manager = FileManager.default
    guard let ids = stored.importedIDs, let directory = importedDirectory else {
      // An older build's inline cache: kept, and split into per-record files at the next save.
      // Files left by an earlier newer build are stale against it, so they go first.
      if let directory = importedDirectory { try? manager.removeItem(at: directory) }
      state.imported = stored.imported
      isDirty = true
      return state
    }
    // A copy written just before a quit, before its index, is not listed: removed.
    var listed = Set(ids.map(Self.fileName))
    if Record.self == MeetingSession.self {
      listed.formUnion(ids.map { "\($0.uuidString).summary.json" })
    }
    for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? []
    where !listed.contains(name) {
      try? manager.removeItem(at: directory.appendingPathComponent(name))
    }
    for id in ids {
      // A missing or unreadable copy is dropped: the next pass reads it again from iCloud.
      let url = directory.appendingPathComponent(Self.fileName(id))
      guard let copy = readSummary(url, id: id) ?? readCopy(url, id: id).map({
        summarize($0, at: url)
      }) else {
        isDirty = true
        continue
      }
      state.imported[id] = copy
      savedImports[id] = Self.signature(copy)
    }
    return state
  }

  private static func signature(_ copy: Imported) -> String {
    "\(copy.folder) \(copy.fileDate.timeIntervalSinceReferenceDate)"
  }

  /// The journal's ids, read from disk only when the file changed since the last read.
  private func journal() -> Set<UUID> {
    let attributes = try? FileManager.default.attributesOfItem(atPath: journalURL.path)
    let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate
    let stamp = [
      (attributes?[.size] as? NSNumber)?.stringValue,
      modified.map { "\($0)" },
      (attributes?[.systemFileNumber] as? NSNumber)?.stringValue
    ].map { $0 ?? "-" }
    if let journalCache, journalCache.stamp == stamp { return journalCache.ids }
    // A read that fails (missing file, or a transient error after the stat) caches nothing, so
    // the next call reads again; the ids already known still count, since the log only grows.
    guard let data = try? Data(contentsOf: journalURL) else { return journalCache?.ids ?? [] }
    let ids = RecordSyncJournal.ids(in: data)
    journalCache = (stamp, ids)
    return ids
  }

  /// The cached copies, minus any delete already journaled or seen, so a delete made just
  /// before a quit can't bring a record back at the next launch.
  var importedRecords: [(record: Record, owner: String)] {
    let deleted = journal().union(state.tombstones)
    if isDirty, Record.self == MeetingSession.self { save() }
    return state.imported.values.filter { !deleted.contains($0.envelope.id) }
      .sorted { $0.envelope.id.uuidString < $1.envelope.id.uuidString }
      .map { ($0.envelope.record, $0.envelope.owner) }
  }

  func clearImported() {
    setImported([:])
    save()
  }

  /// The next pass sends the imported copies again (after the lists were cleared).
  func resendImports() {
    sentImportsVersion = nil
  }

  private func setImported(_ imported: [UUID: Imported]) {
    guard imported.mapValues(Self.signature) != state.imported.mapValues(Self.signature) else {
      return
    }
    state.imported = imported
    isDirty = true
    importsVersion += 1
  }

  /// Rechecked after every suspension: a switch-off, sign-out or cancel mid-pass must stop the
  /// very next write.
  private func allowed() -> Bool {
    !Task.isCancelled && isOn() && cloud.isAvailable
  }

  /// `onImported` gets other Macs' records as soon as they are known, before this Mac's own
  /// records are published, so a first enable with a large library shows them in seconds.
  func sync(
    onImported: (@Sendable ([(record: Record, owner: String)]) async -> Void)? = nil
  ) async -> Summary {
    guard allowed() else { return Summary() }
    var summary = await runPass(onImported: onImported)
    save()
    // A configured cache stays dirty when writing a copy or its index failed.
    if stateURL != nil && isDirty { summary.failures += 1 }
    return summary
  }

  private func runPass(
    onImported: (@Sendable ([(record: Record, owner: String)]) async -> Void)?
  ) async -> Summary {
    var summary = Summary()
    let journal = self.journal()
    let folders = try? cloud.folders()
    if folders == nil { summary.failures += 1 }

    // 1. Deletes from every Mac. The journal counts at once, even before its tombstone lands.
    // Only a downloaded file that decodes as this record's tombstone counts; anything else is
    // ignored and left in place.
    var mine: Set<UUID>?
    for folder in Set((folders ?? []) + [folderID]).sorted() {
      guard let files = summary.listing({ try cloud.list(folder, Self.tombstones) }) else {
        continue
      }
      var ids = Set<UUID>()
      for (name, file) in files {
        guard file != .pending, let id = Self.id(fromFileName: name) else { continue }
        if state.tombstones.contains(id) || Self.isTombstone(
          try? cloud.read(folder, Self.tombstones, name), for: id, using: decoder
        ) { ids.insert(id) }
      }
      if !ids.isSubset(of: state.tombstones) {
        state.tombstones.formUnion(ids)
        isDirty = true
      }
      if folder == folderID { mine = ids }
    }
    let deleted = journal.union(state.tombstones)
    for id in journal.subtracting(mine ?? journal).sorted(by: Self.order) {
      guard allowed() else { return summary }
      do {
        let data = try encoder.encode(RecordSyncTombstone(id: id))
        try cloud.write(data, to: folderID, Self.tombstones, Self.fileName(id))
      } catch {
        summary.failures += 1
      }
    }

    // 2. Own records: deleted ones go to the Bin.
    var ownListing = await local.list()
    if ownListing == nil { summary.failures += 1 }
    if var own = ownListing {
      for id in own.keys.filter(deleted.contains).sorted(by: Self.order) {
        guard allowed() else { return summary }
        let isOn = isOn, cloud = cloud
        if await local.trash(id, if: { isOn() && cloud.isAvailable }) {
          summary.trashed += 1
          own.removeValue(forKey: id)
        } else {
          summary.deferred = true
        }
      }
      ownListing = own.filter { !deleted.contains($0.key) }
    }

    // 3. Other Macs' records. Not downloaded or unreadable never means gone: the cached copy
    //    stays until a readable listing no longer has it.
    // Stage changed full meetings one at a time. Only summaries take part in the
    // folder merge, and a losing clone or cancelled pass never replaces a good copy.
    var staged: [UUID: (url: URL, signature: String)] = [:]
    defer {
      for item in staged.values { try? FileManager.default.removeItem(at: item.url) }
    }
    var next = state.imported
    if let folders {
      next = [:]
      for folder in folders.sorted() where folder != folderID {
        let cachedHere = state.imported.filter { $0.value.folder == folder }
        guard let files = summary.listing({ try cloud.list(folder, kind) }) else {
          next.merge(cachedHere) {
            $0.envelope.modifiedAt.isOnOrAfter($1.envelope.modifiedAt) ? $0 : $1
          }
          continue
        }
        for (name, file) in files.sorted(by: { $0.key < $1.key }) {
          guard let id = Self.id(fromFileName: name) else { continue }
          var candidate = cachedHere[id]
          if case .ready(let date) = file, candidate?.fileDate != date {
            if let data = try? cloud.read(folder, kind, name),
               let envelope = Self.decode(data, using: decoder), envelope.id == id {
              if let meeting = envelope.record as? MeetingSession,
                 meeting.id != id || !meeting.isTranscriptLoaded {
                summary.failures += 1
              } else {
                candidate = Imported(folder: folder, fileDate: date, envelope: envelope)
              }
            } else {
              summary.failures += 1
            }
          }
          // Two folders with one record (a cloned Mac): the newer copy wins.
          guard let candidate else { continue }
          if let other = next[id],
             other.envelope.modifiedAt.isOnOrAfter(candidate.envelope.modifiedAt) {
            continue
          }
          if let meeting = candidate.envelope.record as? MeetingSession,
             meeting.isTranscriptLoaded, let directory = importedDirectory,
             let rowRecord = meeting.summarized() as? Record {
            let temporary = directory.appendingPathComponent("\(id).pending")
            do {
              try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
              try encoder.encode(candidate).write(to: temporary, options: .atomic)
              staged[id] = (temporary, Self.signature(candidate))
              var row = candidate
              row.envelope.record = rowRecord
              next[id] = row
            } catch {
              summary.failures += 1
              if next[id] == nil { next[id] = state.imported[id] }
            }
          } else {
            next[id] = candidate
          }
        }
      }
    }
    guard isOn(), cloud.isAvailable else { return summary }
    // A delete journaled while this pass was suspended counts too.
    let late = self.journal()
    next = next.filter {
      !deleted.contains($0.key) && !late.contains($0.key) && ownListing?[$0.key] == nil
    }
    for (id, item) in staged {
      guard let winner = next[id], item.signature == Self.signature(winner),
            let directory = importedDirectory else { continue }
      let url = directory.appendingPathComponent(Self.fileName(id))
      // Same-directory rename commits the full file atomically, before its metadata.
      guard rename(item.url.path, url.path) == 0 else {
        summary.failures += 1
        next[id] = state.imported[id]
        continue
      }
      savedImports[id] = Self.signature(winner)
      next[id] = summarize(winner, at: url)
    }
    setImported(next)
    save()
    if let onImported, sentImportsVersion != importsVersion {
      sentImportsVersion = importsVersion
      await onImported(importedRecords)
    }

    // 4. The own folder mirrors the rest of this Mac's records.
    // A failed listing leaves every owner file unknown, including apparent absences.
    if let own = ownListing,
       let publishedFiles = summary.listing({ try cloud.list(folderID, kind) }) {
      for (id, date) in own.sorted(by: { Self.order($0.key, $1.key) }) {
        let name = Self.fileName(id)
        let present = publishedFiles[name] != nil
        guard state.published[id] != date || !present else { continue }
        guard inspect(name, in: publishedFiles).allowsMutation else {
          if publishedFiles[name] != .pending { summary.failures += 1 }
          continue
        }
        do {
          guard let snapshot = try await local.read(id) else {
            summary.deferred = true
            continue
          }
          guard allowed() else { return summary }
          let envelope = Envelope(
            id: id, owner: owner, modifiedAt: snapshot.modifiedAt, record: snapshot.record
          )
          try cloud.mutateRecord(
            encoder.encode(envelope), in: folderID, kind, name, schema: Envelope.currentSchema
          )
          state.published[id] = snapshot.modifiedAt
          isDirty = true
          summary.published += 1
          // A quit during a long first publish keeps what is already up.
          if summary.published.isMultiple(of: 100) { save() }
        } catch {
          summary.failures += 1
        }
      }
      for name in publishedFiles.keys.sorted() {
        guard let id = Self.id(fromFileName: name), own[id] == nil else { continue }
        guard inspect(name, in: publishedFiles).allowsMutation else {
          if publishedFiles[name] != .pending { summary.failures += 1 }
          continue
        }
        guard allowed() else { return summary }
        do {
          try cloud.mutateRecord(nil, in: folderID, kind, name, schema: Envelope.currentSchema)
          state.published.removeValue(forKey: id)
          isDirty = true
          summary.unpublished += 1
        } catch {
          summary.failures += 1
        }
      }
    }

    // A delete journaled while own records were published leaves the cache too.
    let later = self.journal()
    setImported(state.imported.filter { !later.contains($0.key) })
    return summary
  }

  private func inspect(_ name: String, in files: [String: RecordSyncFile]) -> RecordInspection {
    switch files[name] {
    case nil: return .absent
    case .pending: return .unknown
    case .ready:
      return RecordInspection(data: try? cloud.read(folderID, kind, name), schema: Envelope.currentSchema)
    }
  }

  /// Changed imported copies are written first, then the index, then copies that left are
  /// removed, so a quit at any point leaves an index whose files are all on disk.
  private func save() {
    guard isDirty, let stateURL, let directory = importedDirectory else { return }
    let manager = FileManager.default
    try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
    for id in Array(state.imported.keys) {
      guard let copy = state.imported[id] else { continue }
      let signature = Self.signature(copy)
      let url = directory.appendingPathComponent(Self.fileName(id))
      if savedImports[id] == signature {
        if let meeting = copy.envelope.record as? MeetingSession, meeting.isTranscriptLoaded {
          state.imported[id] = summarize(copy, at: url)
        }
        continue
      }
      guard let data = try? encoder.encode(copy),
            (try? data.write(to: url, options: .atomic)) != nil else { return }
      savedImports[id] = signature
      if Record.self == MeetingSession.self { state.imported[id] = summarize(copy, at: url) }
    }
    let stored = StoredState(
      published: state.published, imported: [:], tombstones: state.tombstones,
      importedIDs: state.imported.keys.sorted(by: Self.order)
    )
    guard let data = try? encoder.encode(stored),
          (try? data.write(to: stateURL, options: .atomic)) != nil else { return }
    for id in savedImports.keys where state.imported[id] == nil {
      let url = directory.appendingPathComponent(Self.fileName(id))
      try? manager.removeItem(at: url)
      if Record.self == MeetingSession.self { try? manager.removeItem(at: summaryURL(url)) }
    }
    savedImports = savedImports.filter { state.imported[$0.key] != nil }
    isDirty = false
  }

  static func order(_ lhs: UUID, _ rhs: UUID) -> Bool { lhs.uuidString < rhs.uuidString }

  static func fileName(_ id: UUID) -> String { "\(id.uuidString).json" }

  static func id(fromFileName name: String) -> UUID? {
    guard name.hasSuffix(".json") else { return nil }
    return UUID(uuidString: String(name.dropLast(".json".count)))
  }

  static func isTombstone(_ data: Data?, for id: UUID, using decoder: JSONDecoder) -> Bool {
    guard let data, let tombstone = try? decoder.decode(RecordSyncTombstone.self, from: data)
    else { return false }
    return tombstone.kind == "tombstone" && tombstone.id == id
      && tombstone.schema <= RecordSyncTombstone.currentSchema
  }

  /// Nil for a newer schema: it is ignored, and never rewritten since only its owner writes it.
  /// The schema and the envelope come from one parse of the file.
  static func decode(_ data: Data, using decoder: JSONDecoder = JSONDecoder()) -> Envelope? {
    (try? decoder.decode(RecordSyncVersionedFile<Record>.self, from: data))?.envelope
  }
}

/// A published record file read in one pass: its `schema` first, then the whole envelope from
/// the same parse only when this build understands that schema.
private struct RecordSyncVersionedFile<Record: Codable & Sendable>: Decodable {
  let envelope: RecordSyncEnvelope<Record>?

  private enum CodingKeys: String, CodingKey { case schema }

  init(from decoder: any Decoder) throws {
    let schema = try decoder.container(keyedBy: CodingKeys.self).decode(Int.self, forKey: .schema)
    envelope = schema <= RecordSyncEnvelope<Record>.currentSchema
      ? try RecordSyncEnvelope<Record>(from: decoder) : nil
  }
}

/// The contents of `tombstones/<id>.json`: a user deleted record `id` on that Mac.
struct RecordSyncTombstone: Codable {
  static let currentSchema = 1
  var schema = RecordSyncTombstone.currentSchema
  var kind = "tombstone"
  var id: UUID
}

enum RecordInspection {
  case absent, compatible, newerSchema, unknown

  init(data: Data?, schema: Int) {
    guard let data, let header = try? JSONDecoder().decode(RecordSyncSchemaHeader.self, from: data),
          header.schema > 0 else {
      self = .unknown
      return
    }
    self = header.schema > schema ? .newerSchema : .compatible
  }

  var allowsMutation: Bool { self == .absent || self == .compatible }
}

private struct RecordSyncSchemaHeader: Decodable {
  let schema: Int
}

/// User deletes, one id per line, flushed to disk before the record is removed so a quit in
/// between can't lose the delete. Append-only, since tombstones are never withdrawn.
enum RecordSyncJournal {
  static func append(_ id: UUID, to url: URL) -> Bool {
    let manager = FileManager.default
    do {
      try manager.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true
      )
      if !manager.fileExists(atPath: url.path) { try Data().write(to: url) }
      let handle = try FileHandle(forUpdating: url)
      defer { try? handle.close() }
      let end = try handle.seekToEnd()
      var line = Data("\(id.uuidString)\n".utf8)
      if end > 0 {
        // A line cut short by a crash must not swallow this id.
        try handle.seek(toOffset: end - 1)
        if try handle.read(upToCount: 1) != Data("\n".utf8) { line.insert(10, at: 0) }
      }
      try handle.write(contentsOf: line)
      try handle.synchronize()
      return true
    } catch {
      return false
    }
  }

  static func read(_ url: URL) -> Set<UUID> {
    (try? Data(contentsOf: url)).map(ids(in:)) ?? []
  }

  /// Bad bytes or lines are skipped; the valid ids around them still count.
  static func ids(in data: Data) -> Set<UUID> {
    let text = String(decoding: data, as: UTF8.self)
    return Set(text.split(whereSeparator: \.isNewline).compactMap { UUID(uuidString: String($0)) })
  }
}

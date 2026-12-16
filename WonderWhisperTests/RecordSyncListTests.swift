import Foundation
import SwiftUI
import Testing
@testable import WonderWhisper

/// What the History and Meetings lists show once sync has cached another Mac's records.
/// Made-up records in a temporary folder that stands in for iCloud Drive.
@MainActor
struct RecordSyncListTests {
  @Test func recordsOnlyButtonSyncsWithoutTurningOnSettings() async throws {
    let world = try ListWorld()
    defer { try? FileManager.default.removeItem(at: world.base) }
    let history = HistoryStore(directory: world.base.appendingPathComponent("History"))
    let records = world.service(history: history, meetings: world.meetings())
    let settings = SettingsSyncService(
      defaults: world.defaults, directory: world.base.appendingPathComponent("Settings"),
      iCloudRoot: world.iCloud, observesChanges: false
    )
    let ids = try world.publishHistory(count: 1)
    let stage = OffscreenClickStage(
      Form { SettingsSyncSection(sync: settings, records: records) }.formStyle(.grouped),
      width: 640, height: 410
    )
    defer { stage.close() }
    await stage.settle()
    #expect(!settings.isEnabled)
    #expect(records.lastManualResult == nil)
    let button = try #require(stage.control(id: "icloud.syncRecords"))
    try #require(button.hitLands)
    await stage.press(button)
    for _ in 0..<200 where records.isSyncingManually { try await Task.sleep(for: .milliseconds(10)) }
    #expect(history.importedEntries.map(\.id) == ids)
    guard case .synced = records.lastManualResult else {
      Issue.record("Expected a successful manual pass")
      return
    }
    #expect(!settings.isEnabled)
    #expect(settings.lastSyncedAt == nil)
  }

  @Test func manualFeedbackDistinguishesDownloadsWritesAndSignOut() async throws {
    let world = try ListWorld()
    defer { try? FileManager.default.removeItem(at: world.base) }
    let history = HistoryStore(directory: world.base.appendingPathComponent("History"))
    let meetings = world.meetings()
    let records = world.service(history: history, meetings: meetings)
    let cloud = RecordSyncFolder(iCloudRoot: world.iCloud).root
    let remote = cloud.appendingPathComponent("other-mac/meetings")
    try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
    try Data().write(to: remote.appendingPathComponent(".\(UUID()).json.icloud"))
    for _ in 0..<200 where meetings.isLoadingSessions { try await Task.sleep(for: .milliseconds(5)) }
    await records.syncNow()
    #expect(records.lastManualResult == nil)
    await records.syncManually()
    #expect(records.lastManualResult == .pendingDownloads)

    // A directory at the tombstone destination makes the coordinated write fail.
    let id = UUID()
    let destination = cloud.appendingPathComponent(
      "\(await records.historyEngine.folderID)/tombstones/\(id).json"
    )
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    #expect(RecordSyncJournal.append(id, to: world.base.appendingPathComponent("Sync/deletes.log")))
    await records.syncManually()
    #expect(records.lastManualResult == .failed)
    try FileManager.default.removeItem(at: world.iCloud)
    await records.syncNow()
    #expect(records.lastManualResult == .failed)
    await records.syncManually()
    #expect(records.lastManualResult == .unavailable)
    #expect(!records.isSyncingManually)
    await records.setEnabled(false)
    #expect(records.lastManualResult == nil)
  }

  @Test(arguments: [true, false])
  func unreadableLocalRecordsFailTheManualPass(missingTranscript: Bool) async throws {
    let world = try ListWorld()
    defer { try? FileManager.default.removeItem(at: world.base) }
    let historyDirectory = world.base.appendingPathComponent("History")
    let history = HistoryStore(directory: historyDirectory)
    if missingTranscript {
      let root = world.base.appendingPathComponent("Meetings")
      let store = MeetingSessionStore(rootDirectory: root)
      let session = MeetingSession(
        title: "Test", status: .completed, transcriptTokens: [
          MeetingTranscriptToken(source: .microphone, startTime: 0, endTime: 1, text: "Sample")
        ]
      )
      try await store.save(session)
      try FileManager.default.removeItem(at: root.appendingPathComponent("\(session.id)/transcript.json"))
    } else {
      let entries = historyDirectory.appendingPathComponent("entries")
      try FileManager.default.createDirectory(at: entries, withIntermediateDirectories: true)
      try Data("broken".utf8).write(to: entries.appendingPathComponent("\(UUID()).json"))
    }
    let meetings = world.meetings()
    let records = world.service(history: history, meetings: meetings)
    for _ in 0..<200 where meetings.isLoadingSessions { try await Task.sleep(for: .milliseconds(5)) }
    try #require(!meetings.isLoadingSessions)
    await records.syncManually()
    #expect(records.lastManualResult == .failed)
  }

  @Test func repeatedClicksJoinOneManualPass() async throws {
    let world = try ListWorld()
    defer { try? FileManager.default.removeItem(at: world.base) }
    let history = HistoryStore(directory: world.base.appendingPathComponent("History"))
    let records = world.service(history: history, meetings: world.meetings())
    _ = try world.publishHistory(count: 30)
    let first = Task { await records.syncManually() }
    for _ in 0..<100 where !records.isSyncingManually { await Task.yield() }
    try #require(records.isSyncingManually)
    await records.syncManually()
    #expect(records.lastManualResult == nil)
    await first.value
    #expect(!records.isSyncingManually)
    #expect(history.importedEntries.count == 30)
  }

  /// The state seen on a real Mac: more imported entries than this Mac's history limit.
  @Test func everyImportedHistoryEntryAndMeetingIsListedPastThisMacsLimit() async throws {
    let world = try ListWorld()
    let history = HistoryStore(directory: world.base.appendingPathComponent("History"))
    let historyCount = history.maxEntries + 22
    let historyIDs = try world.publishHistory(count: historyCount)
    let meetingIDs = try world.publishMeetings(count: 12)
    let meetings = world.meetings()
    let service = world.service(history: history, meetings: meetings)

    await service.syncNow()

    #expect(history.importedEntries.count == historyCount)
    #expect(Set(history.displayEntries.map(\.id)) == Set(historyIDs))
    #expect(history.displayEntries.map(\.date) == history.displayEntries.map(\.date).sorted(by: >))
    #expect(historyIDs.allSatisfy { history.importedOrigins[$0] == "Other Mac" })
    #expect(Set(meetings.importedSessions.map(\.id)) == Set(meetingIDs))
    #expect(meetingIDs.allSatisfy { meetings.importedOrigins[$0] == "Other Mac" })
    #expect(history.entries.isEmpty)
  }

  @Test func sixtyCachedMeetingsOpenOfflineAndInvalidateByVersion() async throws {
    let world = try ListWorld()
    defer { try? FileManager.default.removeItem(at: world.base) }
    let history = HistoryStore(directory: world.base.appendingPathComponent("History"))
    let ids = try world.publishMeetings(count: 60)
    let id = ids[0]
    let first = world.meetings()
    await world.service(history: history, meetings: first).syncNow()
    #expect(first.importedSessions.count == 60)
    #expect(first.importedSessions.allSatisfy { !$0.isTranscriptLoaded })
    let coordinator = world.meetings()
    let service = world.service(history: history, meetings: coordinator)
    await service.showCachedImports()
    #expect(coordinator.importedSessions.count == 60)
    #expect(coordinator.importedSessions.allSatisfy { $0.transcriptTokens.isEmpty })
    #expect(await service.meetingEngine.fullMeetingReads == 0)
    #expect(await service.meetingEngine.importedRecords.allSatisfy { !$0.record.isTranscriptLoaded })

    let remote = RecordSyncFolder(iCloudRoot: world.iCloud).root.appendingPathComponent("other-mac")
    let file = remote.appendingPathComponent("meetings/\(id).json")
    let pending = remote.appendingPathComponent("meetings/.\(id).json.icloud")
    try FileManager.default.moveItem(at: file, to: pending)
    coordinator.showMeetingDetail(id)
    var call = try #require(await coordinator.loadTranscript(for: id))
    #expect(call.transcriptTokens.first?.text == "Original")
    #expect(await service.meetingEngine.fullMeetingReads == 1)
    await service.syncNow()
    #expect(coordinator.importedSessions.first { $0.id == id }?.transcriptTokens == call.transcriptTokens)
    coordinator.hideMeetingDetail(id)
    coordinator.trimTranscripts(memoryPressure: true)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    await coordinator.copyMarkdown(call, to: board)?.value
    #expect(board.string(forType: .string)?.contains("Original") == true)
    #expect(await service.meetingEngine.fullMeetingReads == 2)

    coordinator.trimTranscripts(memoryPressure: true)
    let summary = try #require(coordinator.importedSessions.first { $0.id == id })
    coordinator.writeMarkdown = { [weak coordinator] snapshot, _ in
      coordinator?.trimTranscripts(memoryPressure: true)
      #expect(coordinator?.importedSessions.first { $0.id == id }?.isTranscriptLoaded == true)
      #expect(snapshot.render().contains("Original"))
      return .failure(CocoaError(.userCancelled))
    }
    await coordinator.exportSnapshot(summary, to: world.base)
    #expect(await service.meetingEngine.fullMeetingReads == 3)
    #expect(coordinator.sessions.isEmpty)

    try FileManager.default.removeItem(at: pending)
    call.transcriptTokens = [.init(source: .microphone, startTime: 0, endTime: 1, text: "Revised")]
    try world.write(call, id: id, area: "meetings")
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(30)],
                                          ofItemAtPath: file.path)
    await service.syncNow()
    #expect(coordinator.importedSessions.first { $0.id == id }?.isTranscriptLoaded == false)
    #expect(await coordinator.loadTranscript(for: id)?.transcriptTokens == call.transcriptTokens)
    let tombstones = remote.appendingPathComponent("tombstones")
    try FileManager.default.createDirectory(at: tombstones, withIntermediateDirectories: true)
    try JSONEncoder().encode(RecordSyncTombstone(id: id))
      .write(to: tombstones.appendingPathComponent("\(id).json"))
    await service.syncNow()
    #expect(await coordinator.loadTranscript(for: id) == nil)
    #expect(coordinator.importedSessions.count == 59)
    _ = try #require(await coordinator.loadTranscript(for: ids[1]))
    await service.setEnabled(false)
    #expect(coordinator.importedSessions.isEmpty)
    #expect(await coordinator.loadTranscript(for: ids[1]) == nil)
    let cache = world.base.appendingPathComponent("Sync/meetings-state-imported")
    #expect(try FileManager.default.contentsOfDirectory(atPath: cache.path).isEmpty)
  }

  @Test func missingOrStaleSummaryMigratesOnceFromTheLocalCopy() async throws {
    let world = try ListWorld()
    defer { try? FileManager.default.removeItem(at: world.base) }
    let history = HistoryStore(directory: world.base.appendingPathComponent("History"))
    let ids = try world.publishMeetings(count: 3)
    await world.service(history: history, meetings: world.meetings()).syncNow()
    let cache = world.base.appendingPathComponent("Sync/meetings-state-imported")
    try FileManager.default.removeItem(at: cache.appendingPathComponent("\(ids[0]).summary.json"))
    let file = cache.appendingPathComponent("\(ids[1]).json")
    try Data(contentsOf: file).write(to: file, options: .atomic)
    for count in [2, 0] {
      let coordinator = world.meetings()
      let service = world.service(history: history, meetings: coordinator)
      await service.showCachedImports()
      #expect(await service.meetingEngine.fullMeetingReads == count)
      #expect(coordinator.importedSessions.count == 3)
      #expect(coordinator.importedSessions.allSatisfy { !$0.isTranscriptLoaded })
    }
  }

  /// A relaunch shows the cached copies at once instead of after a full pass.
  @Test func aRelaunchShowsCachedImportsBeforeAnyPass() async throws {
    let world = try ListWorld()
    let historyIDs = try world.publishHistory(count: 5)
    let meetingIDs = try world.publishMeetings(count: 3)
    let first = HistoryStore(directory: world.base.appendingPathComponent("History"))
    await world.service(history: first, meetings: world.meetings()).syncNow()

    let history = HistoryStore(directory: world.base.appendingPathComponent("History"))
    let meetings = world.meetings()
    let service = world.service(history: history, meetings: meetings)
    #expect(history.importedEntries.isEmpty)
    await service.showCachedImports()
    #expect(Set(history.importedEntries.map(\.id)) == Set(historyIDs))
    #expect(Set(meetings.importedSessions.map(\.id)) == Set(meetingIDs))
  }

  /// A delete of an imported copy just before a quit stays deleted at the next launch.
  @Test func aDeleteBeforeAQuitIsNotShownFromTheCache() async throws {
    let world = try ListWorld()
    let historyIDs = try world.publishHistory(count: 3)
    let meetingIDs = try world.publishMeetings(count: 2)
    let first = HistoryStore(directory: world.base.appendingPathComponent("History"))
    await world.service(history: first, meetings: world.meetings()).syncNow()
    let journal = world.base.appendingPathComponent("Sync/deletes.log")
    #expect(RecordSyncJournal.append(historyIDs[0], to: journal))
    #expect(RecordSyncJournal.append(meetingIDs[0], to: journal))

    let history = HistoryStore(directory: world.base.appendingPathComponent("History"))
    let meetings = world.meetings()
    await world.service(history: history, meetings: meetings).showCachedImports()
    #expect(Set(history.importedEntries.map(\.id)) == Set(historyIDs.dropFirst()))
    #expect(Set(meetings.importedSessions.map(\.id)) == Set(meetingIDs.dropFirst()))
  }

  /// The list merges by date, so it needs every kept local entry, not only the first page,
  /// and loading them must never trim (delete) a file.
  @Test func historyLoadsEveryKeptEntryWithoutDeletingAny() async throws {
    let world = try ListWorld()
    let directory = world.base.appendingPathComponent("History")
    let entries = directory.appendingPathComponent("entries")
    try FileManager.default.createDirectory(at: entries, withIntermediateDirectories: true)
    let limit = HistoryStore(directory: world.base.appendingPathComponent("probe")).maxEntries
    let count = limit + 30
    for index in 0..<count {
      let entry = HistoryEntry(
        id: UUID(), date: Date(timeIntervalSince1970: 1_000 + Double(index)),
        transcript: "sample \(index)", output: "Sample \(index)."
      )
      try JSONEncoder().encode(entry)
        .write(to: entries.appendingPathComponent("\(entry.id).json"))
    }

    let history = HistoryStore(directory: directory)
    for _ in 0..<300 where history.entries.count < limit || history.isLoadingMore {
      try await Task.sleep(for: .milliseconds(10))
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(history.entries.count == limit)
    #expect(try FileManager.default.contentsOfDirectory(atPath: entries.path).count == count)
  }
}

@MainActor
private struct ListWorld {
  let base: URL
  let iCloud: URL
  let defaults: UserDefaults

  init() throws {
    base = FileManager.default.temporaryDirectory
      .appendingPathComponent("RecordSyncListTests-\(UUID().uuidString)", isDirectory: true)
    iCloud = base.appendingPathComponent("iCloud", isDirectory: true)
    try FileManager.default.createDirectory(at: iCloud, withIntermediateDirectories: true)
    let suite = "RecordSyncListTests-\(UUID().uuidString)"
    defaults = try #require(UserDefaults(suiteName: suite))
    defaults.set(true, forKey: RecordSyncService.enabledKey)
  }

  func meetings() -> MeetingCoordinator {
    MeetingCoordinator(
      store: MeetingSessionStore(rootDirectory: base.appendingPathComponent("Meetings"))
    )
  }

  func service(history: HistoryStore, meetings: MeetingCoordinator) -> RecordSyncService {
    RecordSyncService(
      history: history, meetings: meetings, defaults: defaults, iCloudRoot: iCloud,
      stateDirectory: base.appendingPathComponent("Sync"), hardwareID: "hardware-1",
      observesChanges: false
    )
  }

  func publishHistory(count: Int) throws -> [UUID] {
    try (0..<count).map { index in
      let entry = HistoryEntry(
        id: UUID(), date: Date(timeIntervalSince1970: 1_000_000 + Double(index) * 3_600),
        transcript: "made up \(index)", output: "Made up \(index)."
      )
      try write(entry, id: entry.id, area: "history")
      return entry.id
    }
  }

  func publishMeetings(count: Int) throws -> [UUID] {
    try (0..<count).map { index in
      let session = MeetingSession(
        title: "Sample \(index)", startedAt: Date(timeIntervalSince1970: 2_000_000 + Double(index)),
        automaticallyStarted: false, status: .completed,
        transcriptTokens: [.init(source: .microphone, startTime: 0, endTime: 1, text: "Original")]
      )
      try write(session, id: session.id, area: "meetings")
      return session.id
    }
  }

  func write<Record: Codable & Sendable>(_ record: Record, id: UUID, area: String) throws {
    let folder = RecordSyncFolder(iCloudRoot: iCloud).root
      .appendingPathComponent("other-mac").appendingPathComponent(area)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let envelope = RecordSyncEnvelope(id: id, owner: "Other Mac", modifiedAt: Date(), record: record)
    try JSONEncoder().encode(envelope).write(to: folder.appendingPathComponent("\(id).json"))
  }
}

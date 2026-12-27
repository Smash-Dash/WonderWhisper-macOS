import Foundation
import Testing
@testable import WonderWhisper

/// Kept sessions on disk: they come and go with their History entry. A real `HistoryStore` in a
/// scratch folder, with its own defaults.
@MainActor
@Suite(.serialized)
struct CommandSessionArchiveTests {
  @MainActor
  final class Fixture {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("CommandSessions-\(UUID().uuidString)", isDirectory: true)
    let suite = "CommandSessions-\(UUID().uuidString)"
    let defaults: UserDefaults
    let queue = DispatchQueue(label: "CommandSessions")
    let history: HistoryStore
    let archive: CommandSessionArchive

    init(limit: Int = 10) throws {
      defaults = try #require(UserDefaults(suiteName: suite))
      defaults.set(limit, forKey: "history.maxEntries")
      history = HistoryStore(directory: directory, defaults: defaults, saveQueue: queue)
      archive = CommandSessionArchive(historyDirectory: directory, queue: queue)
    }

    func remove() {
      try? FileManager.default.removeItem(at: directory)
      defaults.removePersistentDomain(forName: suite)
    }

    /// One session, kept the way the app does it.
    @discardableResult
    func keep(_ text: String, id: UUID = UUID(), daysAgo: Int = 0) async throws -> UUID {
      let session = CommandStoredSession(
        id: id, date: Date().addingTimeInterval(Double(-86_400 * daysAgo)), appName: "Mail",
        bundleID: "test.mail", session: try CommandSessionTests.written(text).kept, pasted: nil,
        learntVersions: 0
      )
      let entry = await history.append(
        CommandHistoryRecord(transcript: text, output: text, session: session)
      )
      archive.save(session, entry: entry)
      return entry
    }

    var names: [String] {
      ((try? FileManager.default.contentsOfDirectory(
        atPath: directory.appendingPathComponent("command-sessions").path
      )) ?? []).filter { !$0.hasPrefix(".") }
    }
    func texts() async -> [String] { await archive.list().map(\.firstWords) }

    func wait(_ what: String, _ isDone: () async -> Bool) async {
      for _ in 0..<150 {
        if await isDone() { return }
        try? await Task.sleep(for: .milliseconds(20))
      }
      Issue.record("Never happened: \(what)")
    }
  }

  @Test func aSessionIsKeptWithItsEntryAndListedNewestFirst() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try await fixture.keep("Older one.", daysAgo: 1)
    try await fixture.keep("Newer\n\none.")
    #expect(await fixture.texts() == ["Newer one.", "Older one."])
    let first = try #require(await fixture.archive.list().first)
    let stored = try #require(await fixture.archive.session(first.id))
    #expect(CommandSession(kept: stored.session)?.draft == "Newer\n\none.")
  }

  /// Pasted twice: two entries, one session, which goes with the newer entry.
  @Test func aSessionWithTwoEntriesIsOneFile() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let id = UUID()
    let first = try await fixture.keep("One.", id: id)
    let second = try await fixture.keep("Two.", id: id)
    #expect(await fixture.texts() == ["Two."])
    #expect(fixture.names == ["\(id.uuidString)_\(second.uuidString).json"])
    let entries = try #require(await fixture.archive.session(id)).entries
    #expect(entries == [first, second])
    // What the question before a deletion goes by.
    let files = fixture.archive.files
    #expect(files.has(entry: first) && files.has(entry: second) && !files.has(entry: UUID()))
    #expect(await fixture.archive.has(entry: first))
    // The user deletes the older one: what was said in it goes, so the session does too.
    let entry = try #require(fixture.history.entries.first { $0.id == first })
    #expect(await fixture.history.delete(entry: entry) == .success)
    #expect(await fixture.texts().isEmpty && fixture.names.isEmpty)
  }

  @Test func deletingTheEntryDeletesTheSessionAndALateUpdateDoesNotBringItBack() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let id = UUID()
    let entry = try await fixture.keep("One.", id: id)
    try await fixture.keep("Stays.")
    let stored = try #require(await fixture.archive.session(id))
    let row = try #require(fixture.history.entries.first { $0.id == entry })
    #expect(await fixture.history.delete(entry: row) == .success)
    fixture.archive.update(stored)
    fixture.archive.save(stored, entry: entry)
    #expect(await fixture.texts() == ["Stays."])
    #expect(fixture.names.count == 1)
  }

  /// A deletion that arrives from another Mac goes to the Bin, and so does the session.
  @Test func theSessionTakesTheSameWayOutAsItsEntry() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let entry = try await fixture.keep("One.")
    _ = await fixture.texts()
    let local = HistorySyncLocal(historyDirectory: fixture.directory)
    for trash in [true, false] {
      final class Seen: @unchecked Sendable { var trashed: [Bool] = [] }
      let seen = Seen()
      let operations = HistoryFileOperations(remove: { _, trash in seen.trashed.append(trash) })
      #expect(local.delete(entry, trash: trash, operations: operations) == .success)
      #expect(seen.trashed == [trash, trash])
    }
  }

  @Test func retentionTakesTheSessionsOfTheEntriesItRemoves() async throws {
    let fixture = try Fixture(limit: 3)
    defer { fixture.remove() }
    for index in 1...5 { try await fixture.keep("Session \(index).") }
    await fixture.wait("the retention") { fixture.names.count == 3 }
    #expect(await fixture.texts() == ["Session 5.", "Session 4.", "Session 3."])
    fixture.history.maxEntries = 1
    await fixture.wait("the lower limit") { fixture.names.count == 1 }
    #expect(await fixture.texts() == ["Session 5."])
  }

  /// An older version of the app removes an entry and does not know of the session.
  @Test func aSessionWithoutItsEntryIsNeitherShownNorKept() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let id = UUID()
    let entry = try await fixture.keep("Orphan.", id: id)
    _ = await fixture.texts()
    try FileManager.default.removeItem(
      at: fixture.directory.appendingPathComponent("entries/\(entry.uuidString).json")
    )
    #expect(await fixture.archive.session(id) == nil)
    #expect(await fixture.texts().isEmpty && fixture.names.isEmpty)
  }

  @Test func aDamagedFileIsLeftOut() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try await fixture.keep("Fine.")
    let entry = try await fixture.keep("Broken.")
    _ = await fixture.texts()
    let name = try #require(fixture.names.first { $0.contains(entry.uuidString) })
    try Data("{".utf8).write(to: fixture.directory.appendingPathComponent("command-sessions/\(name)"))
    #expect(await fixture.texts() == ["Fine."])
  }

  @Test func aSessionThatDoesNotFitTogetherIsNotOpened() throws {
    var session = try CommandSessionTests.written("One.")
    let ticket = try CommandSessionTests.say("two", in: &session)
    CommandSessionTests.answer("Two.", ticket: ticket, in: &session)
    let data = try JSONEncoder().encode(session.kept)
    let sound = try JSONDecoder().decode(CommandSession.Kept.self, from: data)
    #expect(sound == session.kept && CommandSession(kept: sound)?.draft == "Two.")
    var object = try #require(
      try JSONSerialization.jsonObject(with: data) as? [String: Any]
    )
    object["versions"] = (object["versions"] as? [Any])?.suffix(1).map { $0 }
    let broken = try JSONDecoder().decode(
      CommandSession.Kept.self, from: JSONSerialization.data(withJSONObject: object)
    )
    #expect(CommandSession(kept: broken) == nil)
  }
}

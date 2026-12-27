import Foundation
import Testing
@testable import WonderWhisper

/// What memory and kept sessions cost where the user waits. `TEST_RUNNER_WW_MEASURE=/path` adds the
/// numbers to that file; without it only the generous limits are checked, on a machine that does
/// other things. The limits are for the fastest round: something that got slower shows there too,
/// and what else the machine is doing does not.
@MainActor
@Suite(.serialized)
struct CommandMemorySpeedTests {
  private static let file = ProcessInfo.processInfo.environment["WW_MEASURE"]
    .map { URL(fileURLWithPath: $0) }
  private static var isMeasuring: Bool { file != nil }
  private static let rounds = isMeasuring ? 60 : 6
  /// A busy machine gets more rounds until each has had a quiet one.
  private static let mostRounds = 60
  private static let margin = 20.0

  private static func summary(_ values: [TimeInterval]) -> (median: Double, p95: Double) {
    let sorted = values.sorted().map { $0 * 1_000 }
    return (sorted[sorted.count / 2], sorted[min(sorted.count - 1, sorted.count * 95 / 100)])
  }

  private static func fastest(_ values: [TimeInterval]?) -> Double {
    (values?.min() ?? .infinity) * 1_000
  }

  /// Writes down the median and gives the fastest, in milliseconds.
  private static func report(_ name: String, _ values: [TimeInterval]) -> Double {
    let (median, p95) = summary(values)
    if let file {
      let line = "\(name): median \(String(format: "%.3f", median)) ms, "
        + "95% \(String(format: "%.3f", p95)) ms, n=\(values.count)\n"
      let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
      try? (old + line).write(to: file, atomically: true, encoding: .utf8)
    }
    return fastest(values)
  }

  private static func records(_ count: Int) -> [CommandMemory.Record] {
    (0..<count).map {
      CommandUseFixture.said("Sample preference number \($0) for a text", topic: "topic \($0)")
    }
  }

  /// From the end of speech to the request. The transcript is there at once, so this is all of
  /// the app's own time in between.
  @Test func aTurnReachesTheWriterAsFastWithMemories() async throws {
    var fixtures: [(String, CommandModeFixture, CommandUseFixture?)] = [
      ("no memory service", CommandModeFixture(), nil)
    ]
    for count in [0, 15, 256] {
      let fixture = try await CommandUseFixture(Self.records(count))
      #expect(fixture.library.store?.memory.records.count == count)
      fixtures.append(("\(count) memories", fixture.command, fixture))
    }
    defer { fixtures.forEach { $0.2?.remove() } }
    var times: [String: [TimeInterval]] = [:]
    func areAllAsFast() -> Bool {
      let limit = Self.fastest(times[fixtures[0].0]) + Self.margin
      return fixtures.allSatisfy { Self.fastest(times[$0.0]) < limit }
    }
    for round in 0..<Self.mostRounds where round < Self.rounds || !areAllAsFast() {
      for (name, fixture, _) in fixtures {
        fixture.world.holdsWriter = true
        fixture.world.answer("Yes.")
        await fixture.say("yes")
        let timings = try #require(fixture.controller.timings)
        times[name, default: []].append(try #require(timings.request) - timings.keyUp)
        fixture.world.holdsWriter = false
        await fixture.reach(.ready)
        fixture.controller.close()
      }
    }
    let fastest = fixtures.map { Self.report("key-up to request, \($0.0)", times[$0.0] ?? []) }
    #expect(areAllAsFast(), "Fastest in ms: \(fastest)")
    // On its own: what is chosen, and nothing of the turn around it.
    let use = try #require(fixtures.last?.2?.use)
    let chosen = (0..<Self.rounds).map { _ -> TimeInterval in
      use.beginSession()
      let start = DictationClock.now()
      #expect(use.memories(for: CommandUseFixture.app).count == 15)
      return DictationClock.now() - start
    }
    #expect(Self.report("choosing 15 of 256", chosen) < 20)
  }

  /// A dictation ends with an entry in History, which looks for sessions to take along.
  @Test func aDictationIsSavedAsFastWithKeptSessions() async throws {
    var fastest: [Double] = []
    for count in [0, 200] {
      let fixture = try CommandSessionArchiveTests.Fixture(limit: 200)
      defer { fixture.remove() }
      for index in 0..<200 {
        let id = CommandUseFixture.entry(in: fixture.archive)
        guard index < count else { continue }
        fixture.archive.save(
          CommandStoredSession(
            id: UUID(), date: Date(), appName: "Mail", bundleID: "test.mail",
            session: try CommandSessionTests.written("Sample \(index).").kept, pasted: nil,
            learntVersions: 0
          ), entry: id
        )
      }
      _ = await fixture.texts()
      var caller: [TimeInterval] = [], disk: [TimeInterval] = []
      for _ in 0..<Self.rounds {
        let start = DictationClock.now()
        _ = await fixture.history.append(CommandHistoryRecord(transcript: "one", output: "One."))
        caller.append(DictationClock.now() - start)
        _ = await fixture.archive.session(UUID())
        disk.append(DictationClock.now() - start)
      }
      fastest.append(Self.report("saving an entry, \(count) sessions kept", caller))
      _ = Self.report("until it is on disk, \(count) sessions kept", disk)
      if count > 0 {
        var found: [TimeInterval] = [], listed: [TimeInterval] = []
        for _ in 0..<Self.rounds {
          var start = DictationClock.now()
          _ = await fixture.archive.earlierDraft(for: "like my last one", preferences: .init())
          found.append(DictationClock.now() - start)
          start = DictationClock.now()
          _ = await fixture.archive.list()
          listed.append(DictationClock.now() - start)
        }
        #expect(Self.report("finding an earlier draft in \(count)", found) < 400)
        _ = Self.report("reading the list of \(count)", listed)
      }
    }
    #expect(fastest[1] < fastest[0] + Self.margin)
  }

  /// At launch and before a dictation nothing of this is read: not the sessions, not the memory.
  @Test func nothingIsReadBeforeItIsAskedFor() async throws {
    let fixture = try await CommandUseFixture(Self.records(256), isOpen: false)
    defer { fixture.remove() }
    let made = (0..<Self.rounds).map { _ -> TimeInterval in
      let start = DictationClock.now()
      _ = CommandModeFixture(memory: fixture.use, sessions: fixture.archive)
      return DictationClock.now() - start
    }
    #expect(Self.report("making the controller", made) < 50)
    try await Task.sleep(for: .milliseconds(200))
    #expect(fixture.library.store == nil && fixture.controller.recent.rows == nil)
  }
}

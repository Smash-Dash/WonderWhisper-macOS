import Foundation
@testable import WonderWhisper

/// Made-up memories in a scratch folder, in every state the Memory page shows. Dates count from
/// today, because the store checks them against the clock when it opens.
@MainActor
final class CommandMemoryFixture {
  typealias Memory = CommandMemory
  typealias Record = CommandMemory.Record

  static let mail = "com.apple.mail"
  static let notes = "com.apple.Notes"
  static let slack = "com.tinyspeck.slackmacgap"
  static let safari = "com.apple.Safari"
  static let names = [mail: "Mail", notes: "Notes", slack: "Slack", safari: "Safari"]

  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("WWMemoryPage-\(UUID().uuidString)", isDirectory: true)
  let defaults: UserDefaults
  private let suite = "WWMemoryPage-\(UUID().uuidString)"
  var directory: URL { root.appendingPathComponent("CommandMemory", isDirectory: true) }
  var file: URL { directory.appendingPathComponent("memory.json") }

  private(set) var exports: [String] = []
  /// What Finder was last asked to show.
  private(set) var revealed: [URL] = []
  /// What the save panel answers: true for saved, false for Cancel, nil for a failed write.
  var exportAnswer: Bool? = true
  /// Holds the saves of this page's store, or makes them fail.
  let gate = SaveGate()
  /// Moves the page's clock. The store checks its file against the real one when it opens.
  var daysAhead = 0

  init() throws {
    defaults = UserDefaults(suiteName: suite) ?? AppConfig.defaults
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  func remove() {
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: root)
  }

  // MARK: - Page

  var services: CommandMemoryPageServices {
    CommandMemoryPageServices(
      now: { [weak self] in Self.day(-(self?.daysAhead ?? 0)).addingTimeInterval(60) },
      appName: { Self.names[$0] ?? $0 },
      openApps: { [Self.safari, Self.mail] },
      export: { [weak self] text in
        guard let answer = self?.exportAnswer else { throw CocoaError(.fileWriteNoPermission) }
        if answer { self?.exports.append(text) }
        return answer
      },
      showSetAside: { [weak self] in self?.revealed = $0 }
    )
  }

  func library() -> CommandMemoryLibrary {
    let (root, gate) = (root, gate)
    return CommandMemoryLibrary(
      makeStore: {
        await CommandMemoryStore(supportRoot: root, beforeReplace: { try await gate.pass() })
      },
      pause: {}
    )
  }

  /// A page model over a store that holds these records and is open.
  func model(_ records: [Record] = []) async throws -> CommandMemoryPageModel {
    if !records.isEmpty { try save(records) }
    let model = CommandMemoryPageModel(library: library(), services: services, defaults: defaults)
    await model.open()
    return model
  }

  // MARK: - File

  private struct File: Encodable {
    let version = 1
    let records: [Record]
    let forgotten: [Data] = []
  }

  func save(_ records: [Record]) throws {
    try JSONEncoder().encode(File(records: records)).write(to: file)
  }

  // MARK: - Records

  /// Stands still in a test that compares days. Otherwise the clock runs.
  @TaskLocal static var clock: Date?

  static func day(_ days: Int, hour: Int = 0) -> Date {
    let now = clock ?? Date()
    let day = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now
    return day.addingTimeInterval(Double(-60 - hour * 3_600))
  }

  private struct Vote: Encodable {
    let sessionID: UUID
    let date: Date
    let bundleID: String
    let excerpt: String
  }

  static func votes(_ values: [(Int, String, String)]) throws -> [Memory.Evidence] {
    let votes = values.map {
      Vote(sessionID: UUID(), date: day($0.0), bundleID: $0.1, excerpt: $0.2)
    }
    return try JSONDecoder().decode([Memory.Evidence].self, from: JSONEncoder().encode(votes))
  }

  static func said(
    _ statement: String, _ kind: Memory.Kind = .style, topic: String,
    in scope: Memory.Scope = .everywhere, days: Int = 14, used: Int? = nil, pinned: Bool = false
  ) -> Record {
    Record(
      id: UUID(), preference: .init(kind, topic: topic, statement: statement), scope: scope,
      origin: .said, status: .active, pinned: pinned, created: day(days), changed: day(days),
      lastUsed: used.map { day($0) }
    )
  }

  static func learnt(
    _ statement: String, _ kind: Memory.Kind = .style, topic: String,
    in scope: Memory.Scope, status: Record.Status = .active, except: String? = nil,
    votes: [(Int, String, String)], used: Int? = nil, saved: Int? = nil
  ) throws -> Record {
    let evidence = try Self.votes(votes)
    let first = evidence.first?.date ?? Date()
    let last = evidence.last?.date ?? Date()
    return Record(
      id: UUID(), preference: .init(kind, topic: topic, statement: statement), scope: scope,
      exceptedApp: except, origin: .learnt, status: status, evidence: evidence, created: first,
      changed: saved.map { day($0) } ?? last, lastUsed: used.map { day($0) },
      beforeDormancy: status == .dormant ? .active : nil,
      activated: status == .candidate ? nil : last
    )
  }

  // One of each kind of row.

  static let kinds: [Memory.Kind] = [.style, .format, .spelling, .vocabulary, .appHabit]

  static let signOff = said(
    "Always sign off with “Thanks”", topic: "sign-off", days: 14, used: 0, pinned: true
  )
  static func spelling() throws -> Record {
    try learnt("Use British spelling", .spelling, topic: "spelling", in: .everywhere, votes: [
      (16, mail, "Change “organize” to “organise”"),
      (15, notes, "Use “colour”, not “color”"),
      (12, mail, "British spelling, please"),
      (12, notes, "Change “center” to “centre”")
    ], used: 1)
  }
  static func excepted() throws -> Record {
    try learnt("Keep it to three sentences", .format, topic: "length", in: .everywhere,
               except: slack, votes: [
      (22, mail, "Shorten this to three sentences"), (20, mail, "Too long, three sentences"),
      (19, notes, "Three sentences at most")
    ])
  }
  static func greeting() throws -> Record {
    try learnt("Start with “Hi” and the first name", topic: "greeting", in: .app(mail), votes: [
      (18, mail, "Start with “Hi Anna”, not “Dear Anna”"),
      (16, mail, "Changed “Dear Mr Lopez” to “Hi Marco”"),
      (12, mail, "Use “Hi” here too")
    ], used: 3)
  }
  static let mailDates = said(
    "Write dates as 14 December", .format, topic: "dates", in: .app(mail), days: 6
  )
  static func dormant() throws -> Record {
    try learnt("Leave out the subject line", .appHabit, topic: "subject", in: .app(mail),
               status: .dormant, votes: [
      (130, mail, "Remove the subject"), (128, mail, "No subject line"),
      (126, mail, "Take out the subject line")
    ], saved: 10)
  }
  static func suspended() throws -> Record {
    try learnt("Use bullet points for lists", .format, topic: "lists", in: .app(notes),
               status: .suspended, votes: [
      (30, notes, "Make this a bulleted list"), (28, notes, "Bullets, please"),
      (24, notes, "Use bullet points")
    ])
  }
  static func candidate() throws -> Record {
    try learnt("Write numbers as figures", .format, topic: "numbers", in: .app(notes),
               status: .candidate, votes: [
      (4, notes, "Change “twelve” to “12”"), (2, notes, "Use 7, not “seven”")
    ])
  }
  static func fullStops() throws -> Record {
    try learnt("No full stop at the end of a message", topic: "full stops", in: .app(slack),
               status: .candidate, votes: [(1, slack, "Remove the last full stop")])
  }

  static func filled() throws -> [Record] {
    [signOff, try spelling(), try greeting(), mailDates, try candidate(), try fullStops()]
  }

  static func everyState() throws -> [Record] {
    [signOff, try excepted(), try greeting(), try dormant(), try suspended(), try candidate()]
  }

  static func many() throws -> [Record] {
    var records = try filled()
    for (index, app) in [mail, notes, slack, safari].enumerated() {
      for row in 0..<14 {
        records.append(said("Sample preference \(row + 1) for this app", topic: "sample \(row)",
                            in: .app(app), days: 20 + index + row))
      }
    }
    return records
  }

  static func long() throws -> [Record] {
    let sentence = "Write the whole message in short, plain sentences and leave out anything "
      + "that the reader already knows from the last message. "
    let word = String(repeating: "Donaudampfschifffahrt", count: 6)
    return [
      said(String(repeating: sentence, count: 3).trimmingCharacters(in: .whitespaces),
           topic: "a rather long topic about how whole messages should be written", days: 400),
      said("Write \(word) as one word", .vocabulary, topic: word.prefix(90).lowercased()),
      try learnt("Use the full name of an app", .vocabulary, topic: "names",
                 in: .app("com.example.an-app-with-a-very-long-identifier.that-is-not-installed"),
                 votes: (0..<12).map {
        (40 - $0, "com.example.an-app-with-a-very-long-identifier.that-is-not-installed",
         String((sentence + sentence).prefix(120)))
      })
    ]
  }
}

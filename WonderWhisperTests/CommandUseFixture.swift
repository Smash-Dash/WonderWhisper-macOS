import Foundation
import Testing
@testable import WonderWhisper

/// Command Mode with a memory and kept sessions, all of it in a scratch folder: the store, its
/// switch, the History folder and the scripted answers of the learning step.
@MainActor
final class CommandUseFixture {
  /// The learning requests as they would leave the Mac, and what comes back.
  final class Model: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [[CommandPrompt.Message]] = []
    private var _answer = "<NONE/>"
    private var _whenAsked: (@MainActor () async -> Void)?

    var requests: [[CommandPrompt.Message]] { lock.withLock { _requests } }
    var answer: String {
      get { lock.withLock { _answer } }
      set { lock.withLock { _answer = newValue } }
    }
    /// What happens while a request is under way.
    var whenAsked: (@MainActor () async -> Void)? {
      get { lock.withLock { _whenAsked } }
      set { lock.withLock { _whenAsked = newValue } }
    }
    func answer(_ messages: [CommandPrompt.Message]) async -> String {
      lock.withLock { _requests.append(messages) }
      await whenAsked?()
      return answer
    }
    /// Everything of the user's that was sent.
    var sent: String {
      requests.flatMap { $0 }.filter { $0.role != .system }.map(\.text).joined(separator: "\n")
    }
  }

  nonisolated static let app = "test.slack"

  let home: CommandMemoryFixture
  let library: CommandMemoryLibrary
  let use: CommandMemoryUse
  let model = Model()
  let archive: CommandSessionArchive
  /// The one everything about kept sessions runs on.
  let queue = DispatchQueue(label: "CommandUseFixture")
  let command: CommandModeFixture
  var controller: CommandModeController { command.controller }
  var world: CommandModeFixture.World { command.world }

  init(
    _ records: [CommandMemory.Record] = [], isOpen: Bool = true, noticeTime: TimeInterval = 4,
    send: CommandMemoryLearner.Send? = nil
  ) async throws {
    home = try CommandMemoryFixture()
    try home.save(records)
    library = home.library()
    if isOpen { await library.open() }
    let model = model
    use = CommandMemoryUse(
      library: library, defaults: home.defaults, apps: { CommandMemoryPlaceTests.apps },
      send: send ?? { messages, _ in await model.answer(messages) }
    )
    archive = CommandSessionArchive(
      historyDirectory: home.root.appendingPathComponent("History", isDirectory: true),
      queue: queue
    )
    command = CommandModeFixture(noticeTime: noticeTime, memory: use, sessions: archive)
  }

  func remove() { home.remove() }

  /// An entry file in History, as far as the kept sessions look at it.
  static func entry(in archive: CommandSessionArchive, id: UUID = UUID()) -> UUID {
    let folder = archive.files.historyDirectory.appendingPathComponent("entries")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? Data("{}".utf8).write(to: folder.appendingPathComponent("\(id.uuidString).json"))
    return id
  }

  static func said(
    _ statement: String, topic: String? = nil, in scope: CommandMemory.Scope = .everywhere
  ) -> CommandMemory.Record {
    let preference = CommandMemoryTopic.preference(statement)
    return CommandMemoryFixture.said(
      statement, preference.kind, topic: topic ?? preference.topic, in: scope
    )
  }

  /// One turn up to its draft.
  func turn(_ words: String, _ draft: String, reading: String = "instruction") async {
    world.answer(draft, reading: reading)
    await command.say(words)
    await command.reach(.ready)
  }

  func paste() async {
    controller.paste()
    await command.reach(.pasted(confirmed: true))
  }

  /// The memories in the last request to the writer.
  var sentMemories: String? {
    let text = world.requests.last?.map(\.text).first { $0.contains("<MEMORIES>\n") }
    return text?.components(separatedBy: "<MEMORIES>\n").last?
      .components(separatedBy: "\n</MEMORIES>").first
  }

  /// The memories on disk, as another start of the app would find them.
  func onDisk() async -> [CommandMemory.Record] {
    await CommandMemoryStore(supportRoot: home.root).memory.records
  }

  func wait(_ what: String, _ isDone: () async -> Bool) async {
    for _ in 0..<150 {
      if await isDone() { return }
      try? await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("Never happened: \(what)")
  }
}

import Foundation
import Testing
@testable import WonderWhisper

@MainActor
struct CommandMemoryStoreTests {
  typealias Memory = CommandMemory
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let files = FileManager.default
  let app = "test.editor"
  let phrase = Memory.Preference(.spelling, topic: "colour", statement: "Use colour")
  let other = Memory.Preference(.appHabit, topic: "heading", statement: "Omit headings")
  var directory: URL { root.appendingPathComponent("CommandMemory") }
  var file: URL { directory.appendingPathComponent("memory.json") }

  func contents() throws -> [URL] {
    try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
  }

  @Test func orderedConfirmedWritesAndUndo() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    let one = store.submit(.say(phrase, .everywhere))
    let two = store.submit(.say(other, .app(app)))
    try await one.value
    try await two.value
    let restored = await CommandMemoryStore(supportRoot: root)
    #expect(restored.memory == store.memory)
    #expect(restored.memory.records.map(\.preference) == [phrase, other])
    for (url, mode) in [(directory, 0o700), (file, 0o600)] {
      let attributes = try files.attributesOfItem(atPath: url.path)
      #expect(attributes[.posixPermissions] as? Int == mode)
    }
    try await store.undo().value
    let undone = await CommandMemoryStore(supportRoot: root)
    #expect(undone.memory.records.map(\.preference) == [phrase])
    try await store.submit(.say(.init(.spelling, topic: "colour", statement: "Use color"),
                                .everywhere)).value
    try await store.undo().value
    #expect(store.memory == undone.memory)
  }

  @Test func ignoredRequestsLeaveTheLastInstructionUndoable() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    let correction = Memory.UserCorrection(preference: phrase, words: "Change the spelling")
    let paste = Memory.PastedCorrection(sessionID: UUID(), bundleID: app, correction: correction)
    try await store.submit(.learn(paste)).value
    let before = store.memory
    let invalid = Memory.Preference(.style, topic: "length", statement: " ")
    let ignored: [Memory.Change] = [.used([]), .learn(paste), .say(invalid, .everywhere)]
    for request in ignored {
      try await store.submit(.say(other, .app(app))).value
      let saved = store.memory
      try await store.submit(request).value
      #expect(store.memory == saved)
      try await store.undo().value
      #expect(store.memory == before)
    }
  }

  @Test func expiryAloneDoesNotReplaceUndo() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    let calendar = Calendar(identifier: .gregorian)
    let start = Date(timeIntervalSince1970: 1_735_689_600)
    let limit = try #require(calendar.date(byAdding: .day, value: 90, to: start))
    try await store.submit(.say(phrase, .everywhere), at: start, calendar: calendar).value
    try await store.submit(.say(other, .everywhere), at: limit - 1, calendar: calendar).value
    try await store.submit(.say(other, .app("")), at: limit, calendar: calendar).value
    try await store.undo().value
    #expect(store.memory.records.map(\.preference) == [phrase])
    #expect(store.memory.records.first?.status == .dormant)
  }

  @Test func dormantOnOpeningWithoutAnotherWrite() async throws {
    defer { try? files.removeItem(at: root) }
    let start = Date(timeIntervalSince1970: 1_735_689_600)
    let calendar = Calendar(identifier: .gregorian)
    let limit = try #require(calendar.date(byAdding: .day, value: 90, to: start))
    let store = await CommandMemoryStore(supportRoot: root, at: start, calendar: calendar)
    try await store.submit(.say(phrase, .everywhere), at: start, calendar: calendar).value
    let next = await CommandMemoryStore(supportRoot: root, at: limit, calendar: calendar)
    #expect(next.memory.records.first?.status == .dormant)
  }

  @Test(arguments: [
    "{", "not JSON",
    #"{"version":1,"records":[],"forgotten":["AA=="]}"#,
    #"{"version":2,"records":[],"forgotten":[]}"#
  ])
  func setAside(_ broken: String) async throws {
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let original = Data(broken.utf8)
    try original.write(to: file)
    let store = await CommandMemoryStore(supportRoot: root)
    #expect(store.loadStatus == .setAside)
    #expect(store.memory.records.isEmpty)
    let saved = try #require(try contents().first)
    #expect(saved.lastPathComponent != file.lastPathComponent)
    try await store.submit(.say(phrase, .everywhere)).value
    #expect(try Data(contentsOf: saved) == original)
    try await store.deleteEverything().value
    #expect(!files.fileExists(atPath: directory.path))
  }

  @Test func unreadableStoreCannotOverwriteTheOriginal() async throws {
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let sibling = root.appendingPathComponent("unrelated")
    let original = Data("unrelated".utf8)
    try original.write(to: sibling)
    try files.createSymbolicLink(at: file, withDestinationURL: sibling)
    let store = await CommandMemoryStore(supportRoot: root)
    #expect(store.loadStatus == .unavailable)
    #expect(store.memory.records.isEmpty)
    await #expect(throws: CocoaError.self) {
      try await store.submit(.say(phrase, .everywhere)).value
    }
    try await store.deleteEverything().value
    #expect(try Data(contentsOf: sibling) == original)
    #expect(!files.fileExists(atPath: directory.path))
  }

  @Test func interruptedReplacementKeepsConfirmedData() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    try await store.submit(.say(phrase, .everywhere)).value
    let failing = await CommandMemoryStore(supportRoot: root) {
      throw CocoaError(.fileWriteOutOfSpace)
    }
    await #expect(throws: CocoaError.self) {
      try await failing.submit(.say(other, .everywhere)).value
    }
    #expect(failing.memory == store.memory)
    let temporary = directory.appendingPathComponent("pending-test")
    try Data("{".utf8).write(to: temporary)
    let next = await CommandMemoryStore(supportRoot: root)
    #expect(next.memory == store.memory)
    #expect(!files.fileExists(atPath: temporary.path))
  }

  @Test func deleteWhileWriting() async throws {
    defer { try? files.removeItem(at: root) }
    let (started, signal) = AsyncStream<Void>.makeStream()
    let (resume, release) = AsyncStream<Void>.makeStream()
    let store = await CommandMemoryStore(supportRoot: root) {
      signal.finish()
      for await _ in resume {}
    }
    let write = store.submit(.say(phrase, .everywhere))
    for await _ in started {}
    #expect(store.memory.records.isEmpty)
    let erase = store.deleteEverything()
    release.finish()
    try await write.value
    try await erase.value
    try await store.undo().value
    #expect(store.memory == Memory())
    #expect(!files.fileExists(atPath: directory.path))
    let next = await CommandMemoryStore(supportRoot: root)
    #expect(next.memory == Memory())
  }

  @Test func deletionSurvivesRelaunchAndErasureForgetsIt() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    let canary = "CANARY-FORGOTTEN"
    let preference = Memory.Preference(.vocabulary, topic: canary, statement: canary)
    let correction = Memory.UserCorrection(preference: preference, words: canary)
    let paste = Memory.PastedCorrection(sessionID: UUID(), bundleID: app, correction: correction)
    try await store.submit(.learn(paste)).value
    let id = try #require(store.memory.records.first?.id)
    try await store.submit(.delete(id)).value
    try await store.undo().value
    #expect(store.memory.records.isEmpty)
    for url in try contents() {
      #expect(try !String(contentsOf: url, encoding: .utf8).contains(canary))
    }
    let reopened = await CommandMemoryStore(supportRoot: root)
    try await reopened.submit(.learn(paste)).value
    #expect(reopened.memory.records.isEmpty)
    try await reopened.submit(.say(preference, .everywhere)).value
    #expect(reopened.memory.records.first?.status == .active)
    try await reopened.undo().value
    try await reopened.submit(.learn(paste)).value
    #expect(reopened.memory.records.isEmpty)
    try Data(canary.utf8).write(to: directory.appendingPathComponent("pending-crash"))
    try await reopened.deleteEverything().value
    #expect(!files.fileExists(atPath: directory.path))
    try await reopened.submit(.learn(paste)).value
    #expect(reopened.memory.records.first?.status == .candidate)
  }

  @Test func onlyUserCorrectionsCrossThePasteBoundary() async throws {
    defer { try? files.removeItem(at: root) }
    // A stand-in for the future adapter. No production API accepts this mixed input.
    enum Input {
      case screen(String), message(String), web(String), dictated(String), acceptance
      case correction(Memory.UserCorrection)
    }
    let canary = "CANARY-CONTEXT"
    let forbidden = Memory.UserCorrection(
      preference: .init(.style, topic: "tone", statement: canary), words: canary)
    let words = "Change the spelling\n# Literal " + String(repeating: "x", count: 150)
    let valid = Memory.UserCorrection(preference: phrase, words: words)
    let store = await CommandMemoryStore(supportRoot: root)
    func finish(pasted: Bool, inputs: [Input]) async throws {
      guard pasted else { return }
      let session = UUID()
      for case .correction(let user) in inputs {
        let paste = Memory.PastedCorrection(sessionID: session, bundleID: app, correction: user)
        try await store.submit(.learn(paste)).value
      }
    }
    try await finish(pasted: false, inputs: [.correction(forbidden)])
    try await finish(pasted: true, inputs: [.acceptance])
    #expect(store.memory.records.isEmpty)
    try await finish(pasted: true, inputs: [.screen(canary), .web(canary), .dictated(canary),
                                          .message(canary), .correction(valid)])
    let record = try #require(store.memory.records.first)
    #expect(record.evidence.map(\.excerpt) == [String(words.prefix(120))])
    #expect(store.memory.records.map(\.preference) == [phrase])
    let markdown = store.memory.markdown()
    #expect(markdown.contains("    # Literal"))
    #expect(markdown.contains(phrase.statement))
    #expect(markdown.contains(app))
    #expect(!markdown.contains(canary))
    for url in try contents() {
      #expect(try !String(contentsOf: url, encoding: .utf8).contains(canary))
    }
  }
}

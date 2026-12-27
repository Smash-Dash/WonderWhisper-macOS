import Foundation
import Observation
import Testing
import os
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

  func learning(_ correction: Memory.UserCorrection) -> Memory.Change {
    Memory.learningChanges(sessionID: UUID(), bundleID: app, pasted: true,
                           inputs: [.correction(correction)])[0]
  }

  func undo(_ store: CommandMemoryStore, _ result: Memory.ChangeResult) async throws {
    let id = try #require(result.changeID)
    #expect(try await store.undo(id).value == .undone)
  }

  func contents() throws -> [URL] {
    try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
  }

  @Test func orderedConfirmedWritesAndUndo() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    let one = store.submit(.say(phrase, .everywhere))
    let two = store.submit(.say(other, .app(app)))
    let firstID = try await one.value
    let secondID = try await two.value
    let restored = await CommandMemoryStore(supportRoot: root)
    #expect(restored.memory == store.memory)
    #expect(restored.memory.records.map(\.preference) == [phrase, other])
    for (url, mode) in [(directory, 0o700), (file, 0o600)] {
      let attributes = try files.attributesOfItem(atPath: url.path)
      #expect(attributes[.posixPermissions] as? Int == mode)
    }
    let stale = try #require(firstID.changeID)
    let latest = try #require(secondID.changeID)
    #expect(try await store.undo(stale).value == .noLongerPossible)
    #expect(try await store.undo(latest).value == .undone)
    #expect(try await store.undo(latest).value == .noLongerPossible)
    let undone = await CommandMemoryStore(supportRoot: root)
    #expect(undone.memory.records.map(\.preference) == [phrase])
    let replacement = try await store.submit(.say(.init(.spelling, topic: "colour", statement: "Use color"),
                                .everywhere)).value
    try await undo(store, replacement)
    #expect(store.memory == undone.memory)
  }

  @Test func ignoredRequestsLeaveTheLastInstructionUndoable() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    let correction = Memory.UserCorrection(preference: phrase, words: "Change the spelling")
    let paste = learning(correction)
    _ = try await store.submit(paste).value
    let before = store.memory
    let invalid = Memory.Preference(.style, topic: "length", statement: " ")
    let ignored: [Memory.Change] = [.used([]), paste, .say(invalid, .everywhere)]
    for request in ignored {
      let id = try await store.submit(.say(other, .app(app))).value
      let saved = store.memory
      _ = try await store.submit(request).value
      #expect(store.memory == saved)
      try await undo(store, id)
      #expect(store.memory == before)
    }
  }

  @Test func expiryAloneDoesNotReplaceUndo() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    let calendar = Calendar(identifier: .gregorian)
    let start = Date(timeIntervalSince1970: 1_735_689_600)
    let limit = try #require(calendar.date(byAdding: .day, value: 90, to: start))
    _ = try await store.submit(.say(phrase, .everywhere), at: start, calendar: calendar).value
    let id = try await store.submit(.say(other, .everywhere), at: limit - 1, calendar: calendar).value
    _ = try await store.submit(.say(other, .app("")), at: limit, calendar: calendar).value
    try await undo(store, id)
    #expect(store.memory.records.map(\.preference) == [phrase])
    #expect(store.memory.records.first?.status == .dormant)
  }

  @Test func dormantOnOpeningWithoutAnotherWrite() async throws {
    defer { try? files.removeItem(at: root) }
    let start = Date(timeIntervalSince1970: 1_735_689_600)
    let calendar = Calendar(identifier: .gregorian)
    let limit = try #require(calendar.date(byAdding: .day, value: 90, to: start))
    let store = await CommandMemoryStore(supportRoot: root, at: start, calendar: calendar)
    _ = try await store.submit(.say(phrase, .everywhere), at: start, calendar: calendar).value
    let next = await CommandMemoryStore(supportRoot: root, at: limit, calendar: calendar)
    #expect(next.memory.records.first?.status == .dormant)
  }

  @Test(arguments: [
    "{", "not JSON",
    #"{"version":1,"records":[],"forgotten":["AA=="]}"#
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
    _ = try await store.submit(.say(phrase, .everywhere)).value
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
      _ = try await store.submit(.say(phrase, .everywhere)).value
    }
    try await store.deleteEverything().value
    #expect(!files.fileExists(atPath: directory.path))
    #expect(try Data(contentsOf: sibling) == original)
  }

  @Test func interruptedReplacementKeepsConfirmedData() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    _ = try await store.submit(.say(phrase, .everywhere)).value
    let failing = await CommandMemoryStore(supportRoot: root, beforeReplace: {
      throw CocoaError(.fileWriteOutOfSpace)
    })
    await #expect(throws: CocoaError.self) {
      _ = try await failing.submit(.say(other, .everywhere)).value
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
    let store = await CommandMemoryStore(supportRoot: root, beforeReplace: {
      signal.finish()
      for await _ in resume {}
    })
    let write = store.submit(.say(phrase, .everywhere))
    Task { _ = await write.result; signal.finish() }
    for await _ in started {}
    #expect(store.memory.records.isEmpty)
    let contender = await CommandMemoryStore(supportRoot: root)
    #expect(contender.loadStatus == .unavailable)
    #expect(try contents().contains { $0.lastPathComponent.hasPrefix("pending-") })
    let erase = store.deleteEverything()
    release.finish()
    let result = try await write.value
    let id = try #require(result.changeID)
    try await erase.value
    #expect(try await store.undo(id).value == .noLongerPossible)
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
    let paste = learning(correction)
    _ = try await store.submit(paste).value
    let id = try #require(store.memory.records.first?.id)
    _ = try await store.submit(.delete(id)).value
    #expect(try await store.undo(UUID()).value == .noLongerPossible)
    #expect(store.memory.records.isEmpty)
    for url in try contents() {
      #expect(try !String(contentsOf: url, encoding: .utf8).contains(canary))
    }
    let reopened = await CommandMemoryStore(supportRoot: root)
    _ = try await reopened.submit(paste).value
    #expect(reopened.memory.records.isEmpty)
    let spoken = try await reopened.submit(.say(preference, .everywhere)).value
    #expect(reopened.memory.records.first?.status == .active)
    try await undo(reopened, spoken)
    _ = try await reopened.submit(paste).value
    #expect(reopened.memory.records.isEmpty)
    try Data(canary.utf8).write(to: directory.appendingPathComponent("pending-crash"))
    try await reopened.deleteEverything().value
    #expect(!files.fileExists(atPath: directory.path))
    _ = try await reopened.submit(paste).value
    #expect(reopened.memory.records.first?.status == .candidate)
  }

  @Test func onlyUserCorrectionsCrossThePasteBoundary() async throws {
    defer { try? files.removeItem(at: root) }
    let canary = "CANARY-CONTEXT"
    let forbidden = Memory.UserCorrection(
      preference: .init(.style, topic: "tone", statement: canary), words: canary)
    let words = "Change the spelling\n# Literal " + String(repeating: "x", count: 150)
    let valid = Memory.UserCorrection(preference: phrase, words: words)
    let store = await CommandMemoryStore(supportRoot: root)
    let abandoned = Memory.learningChanges(sessionID: UUID(), bundleID: app, pasted: false,
                                           inputs: [.correction(forbidden)])
    #expect(abandoned.isEmpty)
    let inputs: [Memory.Input] = [.screen(canary), .web(canary), .dictated(canary),
                                  .message(canary), .acceptance, .correction(valid)]
    let changes = Memory.learningChanges(sessionID: UUID(), bundleID: app, pasted: true,
                                         inputs: inputs)
    #expect(changes.count == 1)
    for change in abandoned + changes {
      _ = try await store.submit(change).value
    }
    let record = try #require(store.memory.records.first)
    #expect(record.evidence.map(\.excerpt) == [String(words.prefix(120))])
    #expect(store.memory.records.map(\.preference) == [phrase])
    let markdown = store.memory.markdown()
    #expect(markdown.contains("    # Literal"))
    #expect(markdown.contains(phrase.statement))
    #expect(markdown.contains(app))
    #expect(markdown.contains("Topic: colour"))
    #expect(!markdown.contains(canary))
    for url in try contents() {
      #expect(try !String(contentsOf: url, encoding: .utf8).contains(canary))
    }
  }
}

extension CommandMemoryStoreTests {
  @Test func explicitEditsClearExceptionsAndUndoRestoresThem() async throws {
    defer { try? files.removeItem(at: root) }
    let rules = CommandMemoryTests()
    var memory = Memory()
    rules.teach(&memory, rules.brief, in: rules.first)
    rules.teach(&memory, rules.brief, in: rules.second)
    let now = rules.start + 2 * rules.day
    let calendar = rules.calendar()
    memory.apply(rules.correction(rules.long, in: app), at: now, calendar: calendar)
    let global = try #require(memory.records.first { $0.scope == .everywhere }?.id)
    let local = try #require(memory.records.first { $0.scope == .app(app) }?.id)
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    try JSONEncoder().encode(memory).write(to: file)
    let store = await CommandMemoryStore(supportRoot: root, at: now, calendar: calendar)
    #expect(store.memory == memory)
    for (id, value, scope) in [(global, rules.brief, Memory.Scope.everywhere),
                               (global, rules.long, .everywhere),
                               (global, rules.brief, .app(rules.first)),
                               (local, rules.brief, .app(app)),
                               (local, rules.brief, .everywhere)] {
      let edit = Memory.Change.edit(id, statement: value.statement, scope: scope)
      let result = try await store.submit(edit, at: now, calendar: calendar).value
      #expect(store.memory.records.allSatisfy { $0.exceptedApp == nil })
      #expect(store.memory.isValid)
      if id == local && scope == .everywhere {
        #expect(store.memory.records.map(\.id) == [global])
      }
      try await undo(store, result)
      #expect(store.memory == memory)
      #expect(store.memory.selected(for: app, types: [.style], at: now, calendar: calendar).isEmpty)
    }
  }

  @Test func farFutureOpenAndUnpinSaveDormancyBeforeRemoval() async throws {
    defer { try? files.removeItem(at: root) }
    let rules = CommandMemoryTests()
    let calendar = rules.calendar()
    let far = rules.start + 400 * rules.day
    var memory = Memory()
    rules.teach(&memory, rules.brief, in: app)
    let id = try #require(memory.records.first?.id)
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    try JSONEncoder().encode(memory).write(to: file)
    let store = await CommandMemoryStore(supportRoot: root, at: far, calendar: calendar)
    func savedStatus() throws -> Memory.Record.Status? {
      try JSONDecoder().decode(Memory.self, from: Data(contentsOf: file)).records.first?.status
    }
    #expect(try savedStatus() == .dormant)
    _ = try await store.reload(at: rules.start + 2 * rules.day, calendar: calendar).value
    #expect(try savedStatus() == .active)
    _ = try await store.submit(.pin(id, true), at: rules.start + 2 * rules.day, calendar: calendar).value
    _ = try await store.submit(.pin(id, false), at: far, calendar: calendar).value
    #expect(try savedStatus() == .dormant)
    _ = try await store.submit(.pin(id, true), at: far, calendar: calendar).value
    #expect(try savedStatus() == .active)
    _ = try await store.submit(.pin(id, false), at: far, calendar: calendar).value
    // Unpinning saved dormancy just now, so the row has 90 more days whatever its age.
    _ = try await store.reload(at: far + 90 * rules.day - 1, calendar: calendar).value
    #expect(try savedStatus() == .dormant)
    _ = try await store.reload(at: far + 90 * rules.day, calendar: calendar).value
    #expect(try savedStatus() == nil)
  }

  @Test(arguments: [false, true])
  func saveWaitsForBusyLockAndRechecksRevision(firstSaveCommits: Bool) async throws {
    defer { try? files.removeItem(at: root) }
    let (started, signal) = AsyncStream<Void>.makeStream()
    let (resume, release) = AsyncStream<Void>.makeStream()
    let (done, finish) = AsyncStream<Void>.makeStream()
    defer { release.finish() }
    let writer = await CommandMemoryStore(supportRoot: root, beforeReplace: {
      signal.finish()
      for await _ in resume {}
      if !firstSaveCommits { throw CocoaError(.fileWriteUnknown) }
    })
    let waiting = await CommandMemoryStore(supportRoot: root, waitForLock: {
      release.finish()
      for await _ in done {}
    })
    let write = writer.submit(.say(phrase, .everywhere))
    Task { _ = await write.result; signal.finish(); finish.finish() }
    for await _ in started {}
    let save = waiting.submit(.say(other, .everywhere))
    if firstSaveCommits {
      await #expect(throws: CocoaError.self) { _ = try await save.value }
      #expect(waiting.loadStatus == .stale)
      _ = try await waiting.reload().value
      #expect(waiting.memory == writer.memory)
    } else {
      _ = try await save.value
      let reopened = await CommandMemoryStore(supportRoot: root)
      #expect(reopened.memory.records.map(\.preference) == [other])
    }
  }

  @Test func newerSchemaIsUntouchedEvenWhenThePayloadIsUnknown() async throws {
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let data = Data(#"{"version":2,"newField":"KEEP"}"#.utf8)
    try data.write(to: file)
    let pending = directory.appendingPathComponent("pending-new")
    try data.write(to: pending)
    let store = await CommandMemoryStore(supportRoot: root)
    #expect(store.loadStatus == .unavailable)
    await #expect(throws: CocoaError.self) { _ = try await store.submit(.say(phrase, .everywhere)).value }
    #expect(try Data(contentsOf: file) == data)
    #expect(try Data(contentsOf: pending) == data)
    try await store.deleteEverything().value
    try await store.deleteEverything().value
    #expect(!files.fileExists(atPath: directory.path))
    #expect(store.loadStatus == .ready)
  }

  @Test func staleWriterCannotBringBackDeletedText() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    _ = try await store.submit(.say(phrase, .everywhere)).value
    let stale = await CommandMemoryStore(supportRoot: root)
    let id = try #require(stale.memory.records.first?.id)
    _ = try await store.submit(.delete(id)).value
    await #expect(throws: CocoaError.self) { _ = try await stale.submit(.say(other, .everywhere)).value }
    for item in try contents() {
      #expect(try !String(contentsOf: item, encoding: .utf8).contains(phrase.statement))
    }
  }

  /// A damaged file can hold other text that the user can still recover.
  @Test func onlyDeleteEverythingRemovesADamagedFile() async throws {
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let damaged = Data("not JSON, but still readable".utf8)
    try damaged.write(to: file)
    let store = await CommandMemoryStore(supportRoot: root)
    let kept = try #require(store.setAsideFiles.first)
    _ = try await store.submit(.say(phrase, .everywhere)).value
    let id = try #require(store.memory.records.first?.id)
    #expect(try await store.submit(.delete(id)).value.changeID != nil)
    #expect(try Data(contentsOf: kept) == damaged)

    let next = await CommandMemoryStore(supportRoot: root)
    #expect(next.loadStatus == .ready && next.setAsideFiles.count == 1, "known after a restart")
    try await next.deleteEverything().value
    #expect(next.setAsideFiles.isEmpty && !files.fileExists(atPath: directory.path))
  }

  @Test func failedEraseDisablesStaleWritesAndRefusesSymlink() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    _ = try await store.submit(.say(phrase, .everywhere)).value
    let moved = root.appendingPathComponent("unrelated")
    try files.moveItem(at: directory, to: moved)
    try files.createSymbolicLink(at: directory, withDestinationURL: moved)
    await #expect(throws: CocoaError.self) { try await store.deleteEverything().value }
    #expect(store.loadStatus == .eraseFailed)
    #expect(store.memory.records.isEmpty)
    #expect(files.fileExists(atPath: moved.appendingPathComponent("memory.json").path))
    try files.removeItem(at: directory)
    try files.moveItem(at: moved, to: directory)
    await #expect(throws: CocoaError.self) { _ = try await store.submit(.say(other, .everywhere)).value }
    #expect(try await store.reload().value == .eraseFailed)
    try await store.deleteEverything().value
    #expect(!files.fileExists(atPath: directory.path))
  }

  @Test func staleCandidateTextIsPrunedOnDiskAtOpen() async throws {
    defer { try? files.removeItem(at: root) }
    let start = Date(timeIntervalSince1970: 1_735_689_600)
    let calendar = Calendar(identifier: .gregorian)
    let limit = try #require(calendar.date(byAdding: .day, value: 90, to: start))
    let store = await CommandMemoryStore(supportRoot: root, at: start, calendar: calendar)
    let vote = learning(.init(preference: phrase, words: "CANARY-EXPIRED"))
    _ = try await store.submit(vote, at: start, calendar: calendar).value
    let reopened = await CommandMemoryStore(supportRoot: root, at: limit, calendar: calendar)
    #expect(reopened.memory.records.isEmpty)
    let saved = try String(contentsOf: file, encoding: .utf8)
    #expect(!saved.contains("CANARY-EXPIRED"))
    #expect(!saved.contains(phrase.statement))
  }

  @Test func editByIDMovesOneRowAndKeepsRelevantEvidence() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    _ = try await store.submit(learning(.init(preference: phrase, words: "Fix spelling"))).value
    let id = try #require(store.memory.records.first?.id)
    _ = try await store.submit(.pin(id, true)).value
    let before = store.memory
    let move = Memory.Change.edit(id, statement: phrase.statement, scope: .everywhere)
    let change = try await store.submit(move).value
    let reloaded = await CommandMemoryStore(supportRoot: root)
    #expect(reloaded.memory.isValid)
    #expect(reloaded.memory.records.map(\.scope) == [.everywhere])
    #expect(reloaded.memory.records.first?.id == id)
    #expect(reloaded.memory.records.first?.evidence == before.records.first?.evidence)
    #expect(reloaded.memory.records.first?.pinned == true)
    try await undo(store, change)
    #expect(store.memory == before)
    let replace = Memory.Change.edit(id, statement: "Use color", scope: .app("test.other"))
    _ = try await store.submit(replace).value
    #expect(store.memory.isValid)
    #expect(store.memory.records.first?.preference.statement == "Use color")
    #expect(store.memory.records.first?.scope == .app("test.other"))
    #expect(store.memory.records.first?.evidence.isEmpty == true)
    #expect(store.memory.records.first?.pinned == true)
    let invalid = try await store.submit(.edit(id, statement: "", scope: .everywhere)).value
    #expect(invalid == .invalid)
    #expect(store.memory.isValid)
  }

  @Test func undoKeepsInterveningBackgroundLearning() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    let spoken = try await store.submit(.say(other, .app(app))).value
    _ = try await store.submit(learning(.init(preference: phrase, words: "Fix spelling"))).value
    try await undo(store, spoken)
    #expect(store.memory.records.map(\.preference) == [phrase])
    #expect(store.memory.records.first?.evidence.count == 1)
    let restored = await CommandMemoryStore(supportRoot: root)
    #expect(restored.memory == store.memory)
  }
}

extension CommandMemoryStoreTests {
  @Test func eraseIgnoresRevisionAndStopsAWriterWithAnOldCopy() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    _ = try await store.submit(.say(phrase, .everywhere)).value
    let writer = await CommandMemoryStore(supportRoot: root)
    _ = try await writer.submit(.say(other, .everywhere)).value
    try await store.deleteEverything().value
    await #expect(throws: CocoaError.self) {
      _ = try await writer.submit(.say(phrase, .app(app))).value
    }
    let reopened = await CommandMemoryStore(supportRoot: root)
    #expect(reopened.memory == Memory())
    #expect(try contents().isEmpty)
  }

  @Test func eraseWaitsForWriterEvenWhenBusyAtLaunch() async throws {
    defer { try? files.removeItem(at: root) }
    let (started, signal) = AsyncStream<Void>.makeStream()
    let (resume, release) = AsyncStream<Void>.makeStream()
    defer { release.finish() }
    let writer = await CommandMemoryStore(supportRoot: root, beforeReplace: {
      signal.finish()
      for await _ in resume {}
    })
    let write = writer.submit(.say(phrase, .everywhere))
    Task { _ = await write.result; signal.finish() }
    for await _ in started {}
    let busy = await CommandMemoryStore(supportRoot: root, waitForLock: {
      release.finish()
      _ = try await write.value
    })
    #expect(busy.loadStatus == .unavailable)
    try await busy.deleteEverything().value
    #expect(!files.fileExists(atPath: directory.path))
    #expect(busy.loadStatus == .ready)
  }

  @Test func observationAndReloadRecoverAStaleWriter() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    let changed = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
      _ = store.memory.records
    } onChange: {
      changed.withLock { $0 = true }
    }
    _ = try await store.submit(learning(.init(preference: phrase, words: "Check spelling"))).value
    #expect(changed.withLock { $0 })
    let writer = await CommandMemoryStore(supportRoot: root)
    _ = try await writer.submit(.say(other, .everywhere)).value
    await #expect(throws: CocoaError.self) {
      _ = try await store.submit(.say(phrase, .everywhere)).value
    }
    #expect(store.loadStatus == .stale)
    #expect(store.memory.records.isEmpty)
    #expect(try await store.reload().value == .ready)
    #expect(store.memory == writer.memory)
    let saved = try await store.submit(.say(phrase, .app(app))).value
    #expect(saved.changeID != nil)
    #expect(store.memory.records.contains { $0.preference == other })
  }

  @Test func editResultsDistinguishConflictsAndMergeMatchingRows() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    _ = try await store.submit(learning(.init(preference: phrase, words: "Use colour"))).value
    let local = try #require(store.memory.records.first?.id)
    _ = try await store.submit(.pin(local, true)).value
    _ = try await store.submit(.say(phrase, .everywhere)).value
    let global = try #require(store.memory.records.first { $0.scope == .everywhere }?.id)
    let before = store.memory
    let cases: [(Memory.Change, Memory.ChangeResult)] = [
      (.edit(local, statement: "Use color", scope: .everywhere), .occupied),
      (.edit(local, statement: phrase.statement, scope: .app(app)), .unchanged),
      (.edit(local, statement: " ", scope: .everywhere), .invalid),
      (.edit(UUID(), statement: phrase.statement, scope: .everywhere), .missing)
    ]
    for (change, expected) in cases {
      #expect(try await store.submit(change).value == expected)
      #expect(store.memory == before)
    }
    let move = Memory.Change.edit(local, statement: " USE  colour ", scope: .everywhere)
    let result = try await store.submit(move).value
    #expect(store.memory.records.map(\.id) == [global])
    #expect(store.memory.records.first?.pinned == true)
    #expect(store.memory.records.first?.evidence.count == 1)
    #expect(store.memory.isValid)
    try await undo(store, result)
    #expect(store.memory == before)
  }

  @Test func undoReplaysCorrectionSuppressedByTheInstruction() async throws {
    defer { try? files.removeItem(at: root) }
    let store = await CommandMemoryStore(supportRoot: root)
    let spoken = try await store.submit(.say(phrase, .app(app))).value
    let opposite = Memory.Preference(.spelling, topic: "colour", statement: "Use color")
    let vote = learning(.init(preference: opposite, words: "Use color here"))
    #expect(try await store.submit(vote).value == .unchanged)
    try await undo(store, spoken)
    #expect(store.memory.records.map(\.preference) == [opposite])
    #expect(store.memory.records.map(\.status) == [.candidate])
  }
}

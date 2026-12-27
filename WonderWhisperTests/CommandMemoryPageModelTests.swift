import Foundation
import Testing
@testable import WonderWhisper

/// The Memory page's rules and wording, without its views.
@MainActor
struct CommandMemoryPageModelTests {
  typealias Copy = CommandMemoryCopy
  typealias Fixture = CommandMemoryFixture

  @Test func groupsAreEverywhereThenAppsByNameThenLearning() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let records = [try Fixture.candidate(), Fixture.said("A", topic: "a", in: .app(Fixture.safari)),
                   try Fixture.dormant(), Fixture.mailDates, try Fixture.greeting(),
                   Fixture.said("B", topic: "b", days: 1), Fixture.signOff]
    let model = try await fixture.model(records)
    #expect(model.groups.map(\.id)
      == [.everywhere, .app(Fixture.mail), .app(Fixture.safari), .learning])
    // Pinned before newer; what is not in use comes last.
    #expect(model.groups[0].records.map(\.id) == [Fixture.signOff.id, records[5].id])
    #expect(model.groups[1].records.map(\.id)
      == [Fixture.mailDates.id, records[4].id, records[2].id])
  }

  @Test func rowsSayWhereTheyComeFromAndWhyTheyAreNotInUse() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model()
    let day = DateComponents(year: 2026, month: 12, day: 14, hour: 12)
    let noon = try #require(Calendar.current.date(from: day))
    try Fixture.$clock.withValue(noon) { try expectTheLines(of: model) }
  }

  private func expectTheLines(of model: CommandMemoryPageModel) throws {
    func line(_ record: CommandMemory.Record) -> String { model.subtitle(of: record) }
    // Not the shared `signOff`, which counts from when the tests began.
    let signOff = Fixture.said("Always sign off with “Thanks”", topic: "sign-off", used: 0)
    #expect(line(signOff).hasPrefix("You asked for this on "))
    #expect(line(signOff).hasSuffix(" · used today"))
    #expect(line(try Fixture.spelling()) == "Learnt in Mail and Notes · used yesterday")
    #expect(line(try Fixture.greeting()).hasPrefix("Learnt from 3 drafts in Mail · used on "))
    #expect(line(try Fixture.excepted()) == "Everywhere except Slack · learnt in Mail and Notes")
    #expect(line(try Fixture.candidate()) == "Seen in 2 pasted drafts in Notes")
    #expect(line(try Fixture.fullStops()) == "Seen in 1 pasted draft in Slack")
    #expect(line(try Fixture.suspended())
      == "Not in use. You asked for something different in Notes.")
    #expect(line(try Fixture.dormant()) == "Not used for at least 90 days")
    #expect(model.removal(of: try Fixture.dormant())?.contains("unless you use or pin it") == true)
    #expect(model.removal(of: try Fixture.greeting()) == nil)
    #expect(Copy.quoted("Use “Hi”") == "“Use ‘Hi’”")
  }

  @Test func aTopicIsOptionalAndThenReplacesNothing() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.signOff])
    model.startAdding()
    model.draft.statement = "  Use short words \n"
    #expect(model.canAdd && model.draftEffects.isEmpty)
    await model.add()
    let added = try #require(model.memory.records.last)
    #expect(added.preference.statement == "Use short words")
    #expect(Copy.facts(added.preference) == "Style")
    #expect(Copy.facts(Fixture.signOff.preference) == "Style · sign-off")
    #expect(model.knownTopics == ["sign-off"])

    model.startAdding()
    model.draft.statement = "Use short words"
    #expect(model.draftProblem == .alreadyHere && !model.canAdd)
    model.draft.statement = String(repeating: "é", count: 257)
    #expect(model.draftProblem == .tooLong && !model.canAdd)
    model.draft.statement = "Use long words"
    model.draft.topic = String(repeating: "a", count: 97)
    #expect(model.draftProblem == .topicTooLong && !model.canAdd)
  }

  @Test func addingOverAMemoryReplacesItAndUndoBringsItBack() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.signOff])
    model.startAdding()
    model.draft.statement = "Always sign off with “Best”"
    model.draft.topic = "Sign-off"
    #expect(model.draftEffects.map(\.id) == [Fixture.signOff.id])
    await model.add()
    #expect(model.memory.records.map(\.preference.statement) == ["Always sign off with “Best”"])
    await model.undo()
    #expect(model.memory.records.map(\.id) == [Fixture.signOff.id])
    #expect(model.notice == .init(text: Copy.undone))
  }

  @Test func nothingIsSubmittedWhenNothingChanged() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.mailDates])
    let id = Fixture.mailDates.id
    let before = try Data(contentsOf: fixture.file)
    model.startEditing(id)
    #expect(!model.canSave(id))
    model.editedText = " Write dates as 14 December "
    #expect(!model.canSave(id), "spaces around the text are no change")
    await model.saveEdit()
    await model.use(id, in: .app(Fixture.mail))
    #expect(model.notice == nil && model.editor == .edit(id))
    #expect(try Data(contentsOf: fixture.file) == before)
  }

  @Test func anExceptionEndsWhenTheMemoryIsUsedEverywhereAgain() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let record = try Fixture.excepted()
    let model = try await fixture.model([record])
    #expect(model.apps(of: record) == [Fixture.mail, Fixture.notes, Fixture.slack])
    await model.use(record.id, in: .everywhere)
    #expect(model.record(record.id)?.exceptedApp == nil)
    #expect(model.notice?.action != nil)
  }

  @Test func deletingEndsUndoAndAGoneMemoryIsReported() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.signOff, Fixture.mailDates])
    await model.use(Fixture.mailDates.id, in: .everywhere)
    #expect(model.notice?.action != nil)
    model.askToDelete(Fixture.signOff.id)
    await model.confirm()
    #expect(model.notice == .init(text: Copy.deleted))
    model.startEditing(Fixture.signOff.id)
    #expect(model.editor == nil && model.notice?.text == Copy.missing)
  }

  @Test func aFullMemoryAndAFailedExportAreExplained() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let records = (0..<256).map { Fixture.said("Preference \($0)", topic: "topic \($0)") }
    let model = try await fixture.model(records)
    model.startAdding()
    model.draft.statement = "One more"
    await model.add()
    #expect(model.notice?.text == Copy.full && model.editor == .add, "the text is still there")
    fixture.exportAnswer = nil
    await model.export()
    #expect(model.notice?.text == Copy.exportFailed)
    model.dismissNotice()
    fixture.exportAnswer = false
    await model.export()
    #expect(model.notice == nil && fixture.exports.isEmpty)
  }

  @Test func aChangeFromElsewhereIsReadAgainByItself() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = try await fixture.model([Fixture.signOff])
    let other = await CommandMemoryStore(supportRoot: fixture.root)
    _ = try await other.submit(.say(Fixture.mailDates.preference, .everywhere)).value
    await model.togglePin(Fixture.signOff.id)
    #expect(model.notice?.text == Copy.changedElsewhere)
    for _ in 0..<100 where model.status != .ready { try await Task.sleep(for: .milliseconds(20)) }
    #expect(model.status == .ready && model.memory.records.count == 2)
  }

  @Test func wordingHasNoEmDashes() {
    let texts = [
      Copy.subtitle, Copy.learningOn, Copy.learningOff, Copy.learningInfo, Copy.setAside,
      Copy.unavailable, Copy.stale, Copy.eraseFailed, Copy.makesRoom,
      Copy.deleteEverythingMessage(keepsDamagedFile: true),
      Copy.deleteMessage("x", keepsDamagedFile: true), Copy.emptyMessage(learns: true), Copy.emptyMessage(learns: false),
      Copy.changedElsewhere, Copy.saveFailed, Copy.full, Copy.occupied(by: nil, in: nil),
      Copy.changedMeanwhile, Copy.finishEdit, Copy.topicInfo, Copy.useHint(hasExamples: true)
    ]
    #expect(texts.allSatisfy { !$0.contains("—") && !$0.contains("Forget") })
  }

  @Test func learningIsOnUntilItIsTurnedOffAndStaysOnThisMac() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    #expect(CommandMemoryLearning.isOn(in: fixture.defaults))
    CommandMemoryLearning.set(false, in: fixture.defaults)
    #expect(!CommandMemoryLearning.isOn(in: fixture.defaults))
    #expect(SettingsSyncRegistry.excluded[CommandMemoryLearning.defaultsKey] != nil)
  }
}

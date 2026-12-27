import Foundation
import Testing
@testable import WonderWhisper

/// "Like the one I sent yesterday": when a turn asks for it, which draft it means, and that it is
/// sent then and never otherwise.
@MainActor
struct CommandEarlierDraftTests {
  private typealias Pasted = CommandStoredSession.Pasted

  @Test(arguments: [
    "like the one I sent yesterday", "Write it like the email I sent Anna on Monday",
    "make it similar to the message I wrote last week", "same as my last reply",
    "Based on my last update to the team", "word it the way I did yesterday"
  ])
  func aTurnThatAsksForOne(_ words: String) {
    #expect(CommandSpokenCue(words).asksForEarlierDraft)
  }

  @Test(arguments: [
    "did you get the email I sent yesterday", "I hope you like the one I sent",
    "thanks for the message you sent", "I sent it yesterday", "make it shorter",
    "I would like the report", "like I said yesterday, we are closed"
  ])
  func aTurnThatOnlySpeaksOfOne(_ words: String) {
    #expect(!CommandSpokenCue(words).asksForEarlierDraft)
  }

  @Test func aTurnGetsOneExtraAtMost() {
    let cue = CommandSpokenCue("like the one I sent yesterday, and use my notes, look up the address")
    #expect(cue.asksForNotes && !cue.asksForEarlierDraft && !cue.asksForLookup)
    let draft = CommandSpokenCue("like the email I sent yesterday, and look up the address")
    #expect(draft.asksForEarlierDraft && !draft.asksForLookup)
  }

  @Test func theDayThenTheWordsThenTheNewestDecide() throws {
    let calendar = Calendar.current
    let now = try #require(calendar.date(from: DateComponents(
      year: 2026, month: 12, day: 23, hour: 15
    ))) // a Wednesday
    func draft(_ text: String, daysAgo: Int, hour: Int = 10, app: String = "Mail") -> Pasted {
      let day = calendar.date(byAdding: .day, value: -daysAgo, to: now) ?? now
      let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
      return Pasted(text: text, date: date, appName: app, bundleID: "test.mail")
    }
    let drafts = [
      draft("Hi Anna, the plan.", daysAgo: 1), draft("Hi Ben, the lunch.", daysAgo: 1, hour: 11),
      draft("Hi Anna, on Monday.", daysAgo: 2), draft("Today.", daysAgo: 0),
      draft("Hi Anna, last week.", daysAgo: 8)
    ]
    func find(_ words: String) -> String? {
      CommandEarlierDraft.find(for: words, in: drafts, now: now)?.text
    }
    #expect(find("like the one I sent yesterday") == "Hi Ben, the lunch.")
    #expect(find("like the one I sent Anna yesterday") == "Hi Anna, the plan.")
    #expect(find("like the one I sent on Monday") == "Hi Anna, on Monday.")
    #expect(find("like the one I sent last week") == "Hi Anna, last week.")
    #expect(find("like the last one I sent") == "Today.")
    #expect(find("like the one I sent on Sunday") == nil)
  }

  private static func pasted(
    _ fixture: CommandUseFixture, _ text: String, in app: String = CommandUseFixture.app,
    from own: String? = nil
  ) throws {
    let session = try CommandSessionTests.written(text)
    fixture.archive.save(
      CommandStoredSession(
        id: UUID(), date: Date(), appName: "Slack", bundleID: own ?? app, session: session.kept,
        pasted: Pasted(text: text, date: Date(), appName: "Slack", bundleID: app), learntVersions: 0
      ), entry: CommandUseFixture.entry(in: fixture.archive)
    )
  }

  @Test func itIsSentOnlyWithTheTurnThatAsksForItInOneRequest() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    try Self.pasted(fixture, "CANARY update.")
    await fixture.turn("did you see the update I sent today", "Did you?", reading: "content")
    #expect(!fixture.world.requests.flatMap { $0 }.contains { $0.text.contains("CANARY") })
    await fixture.turn("make it like the one I sent today", "Update.")
    #expect(fixture.world.requests.count == 2 && fixture.world.searches.isEmpty)
    #expect(fixture.world.requests[1].last?.text
      .contains("<EARLIER_DRAFT>\nCANARY update.\n</EARLIER_DRAFT>") == true)
    #expect(fixture.controller.session?.references.map(\.kind) == [.earlierDraft])
    // Taken out like everything else that was read.
    fixture.controller.removeReference(.earlierDraft)
    await fixture.turn("shorter", "Up.")
    #expect(fixture.world.requests[2].contains { $0.text.contains("CANARY") } == false)
  }

  /// Written there and pasted elsewhere, or the other way round.
  @Test(arguments: [
    ("test.bank", "test.bank"), ("test.bank", "test.slack"), ("test.slack", "test.bank")
  ])
  func draftsOfAnExcludedAppAreNotUsed(from own: String, pastedInto app: String) async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    try Self.pasted(fixture, "CANARY update.", in: app, from: own)
    fixture.command.preferences.excludedApps = ["test.bank"]
    await fixture.turn("write it like the one I sent today", "Update.", reading: "content")
    let text = fixture.world.requests.first?.last?.text ?? ""
    #expect(!text.contains("CANARY") && text.contains("could not be found"))
  }

  /// Something long is ahead of it on History's queue.
  @Test func lookingForItEndsByItself() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let queue = DispatchQueue(label: "busy")
    let archive = CommandSessionArchive(historyDirectory: root, queue: queue)
    let busy = DispatchSemaphore(value: 0)
    queue.async { busy.wait() }
    let start = DictationClock.now()
    // Without a limit of its own it would never come back. The bound leaves room for a Mac that is
    // busy with other tests.
    let text = await archive.earlierDraft(for: "like my last one", preferences: .init())
    #expect(text.isEmpty && DictationClock.now() - start < 15)
    busy.signal()
  }
}

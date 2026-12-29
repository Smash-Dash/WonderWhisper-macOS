import Foundation
import Testing
@testable import WonderWhisper

/// "inserted" (the recording bar's tick) follows the paste that was actually sent, not the text
/// that was ready: a blocked, untrusted or unavailable target reports its notice instead, and
/// empty output stays quiet. Either is sent before the return to idle.
struct DictationPasteOutcomeEventTests {
  private typealias Harness = DictationReplayHarness

  private static let leadIn: [DictationController.Event] = [
    .state(.idle), .state(.recording), .state(.transcribing), .state(.inserting)
  ]

  private static func eventsAfterDictating(
    _ method: DictationPasteMethod, transcript: String = "plain words", expectedEvents: Int = 6
  ) async throws -> (events: [DictationController.Event], timings: DictationStageTimings?) {
    var script = Harness.Script()
    script.transcript = transcript
    script.pasteMethod = method
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let log = await Harness.EventLog.follow(harness.controller)
    let run = await harness.dictate()
    #expect(run.state == .idle)
    await log.waitForCount(expectedEvents)
    // Anything late would have arrived by now; a dictation's events end with idle.
    try await Task.sleep(nanoseconds: 20_000_000)
    return (log.events, run.timings)
  }

  @Test(arguments: [
    DictationPasteMethod.firstResponder, .axValue, .axMenu, .appleScript, .cgEvent
  ])
  func aSentPasteTicksDone(_ method: DictationPasteMethod) async throws {
    let (events, timings) = try await Self.eventsAfterDictating(method)
    #expect(events == Self.leadIn + [.inserted, .state(.idle)])
    #expect(timings?.outcome == "pasteIssued")
    #expect(timings?.pasteIssued != nil)
  }

  @Test(arguments: [
    (DictationPasteMethod.targetUnavailable, "Target unavailable. Use Paste Last.",
     "pasteTargetUnavailable"),
    (.notTrusted, "Allow Accessibility, then Paste Last.", "pasteUntrusted"),
    (.unconfirmed, "Not confirmed. If missing, use Paste Last.", "pasteUnconfirmed"),
  ])
  func aPasteThatWasNotSentShowsItsNoticeInsteadOfDone(
    _ method: DictationPasteMethod, _ notice: String, _ outcome: String
  ) async throws {
    let (events, timings) = try await Self.eventsAfterDictating(method)
    #expect(events == Self.leadIn + [.pasteNotIssued(notice: notice), .state(.idle)])
    #expect(!events.contains(.inserted))
    #expect(timings?.outcome == outcome)
    #expect(timings?.pasteMethod == method)
    #expect(timings?.pasteIssued == nil)
  }

  /// Not pasted again by itself, and not lost: Paste Last still has it.
  @Test func anUnconfirmedPasteIsInsertedOnceAndKeptForPasteLast() async throws {
    var script = Harness.Script()
    script.transcript = "meet at the harbour"
    script.pasteMethod = .unconfirmed
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }

    await harness.dictate()
    #expect(harness.inserter.inserted == ["meet at the harbour "])

    #expect(await harness.controller.pasteLast(savedText: { "meet at the harbour " }))
    #expect(harness.inserter.inserted == ["meet at the harbour ", "meet at the harbour "])
  }

  /// The QA guard and an insertion that sent nothing are quiet: no tick and no notice.
  @Test(arguments: [DictationPasteMethod.qaGuard, .none])
  func aQuietNonPasteNeitherTicksNorNotifies(_ method: DictationPasteMethod) async throws {
    // No tick and no notice: the lead-in, then idle.
    let (events, timings) = try await Self.eventsAfterDictating(method, expectedEvents: 5)
    #expect(events == Self.leadIn + [.state(.idle)])
    #expect(timings?.pasteIssued == nil)
  }

  /// Nothing was said: no insertion step at all, and nothing to report.
  @Test func intentionallyEmptyOutputStaysQuiet() async throws {
    var script = Harness.Script()
    script.transcript = "..."
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let log = await Harness.EventLog.follow(harness.controller)
    await harness.dictate()
    await log.waitForCount(4)
    try await Task.sleep(nanoseconds: 20_000_000)
    #expect(log.events == [.state(.idle), .state(.recording), .state(.transcribing), .state(.idle)])
    #expect(harness.inserter.inserted.isEmpty)
  }

  /// A dictation whose target was unavailable is still saved, newest first, so Paste Last can
  /// paste it straight away.
  @Test func unavailableTargetKeepsTheDictationInHistoryForPasteLast() async throws {
    var script = Harness.Script()
    script.transcript = "meant for the other window"
    script.pasteMethod = .targetUnavailable
    script.keepsHistory = true
    let harness = try await Harness.make(script, pace: .scripted(Harness.ScriptedClock()))
    defer { harness.cleanUp() }
    let history = try #require(harness.history)

    await harness.dictate()

    let deadline = Date().addingTimeInterval(20)
    var newest: HistoryEntry?
    while newest == nil, Date() < deadline {
      newest = await MainActor.run { history.entries.first }
      if newest == nil { try await Task.sleep(nanoseconds: 5_000_000) }
    }
    let entry = try #require(newest)
    #expect(entry.output == "meant for the other window ")
    #expect(entry.transcript == "meant for the other window")
    // Paste Last right after: idle, so it runs, with no target.
    #expect(await harness.controller.insert(entry.output) == true)
    #expect(harness.inserter.inserted.last == "meant for the other window ")
    #expect(harness.inserter.targets.last == .some(nil))
  }
}

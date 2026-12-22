import Foundation
import Testing
@testable import WonderWhisper

/// When copied text counts as copied before a recording. The pasteboard is a stand-in and every
/// look has a scripted time, so nothing here touches the real clipboard.
struct ClipboardContextMonitorTests {
  private typealias Pasteboard = DictationReplayHarness.Pasteboard

  private let start = Date(timeIntervalSince1970: 1_000_000)

  private func monitor(_ pasteboard: Pasteboard) -> ClipboardContextMonitor {
    ClipboardContextMonitor(startsEnabled: false, read: { pasteboard.read($0) })
  }

  /// The copy happened between two polls, just before the hotkey; the look that notices it is
  /// a moment after the recording began. It used to be thrown away for its negative age.
  @Test func aCopyNoticedJustAfterTheStartIsUsed() async {
    let pasteboard = Pasteboard("old")
    let monitor = monitor(pasteboard)
    await monitor.refreshSnapshot(capturedAt: start.addingTimeInterval(-0.8))
    pasteboard.copy("  copied just now \n")
    await monitor.refreshSnapshot(capturedAt: start.addingTimeInterval(0.3))

    let peeked = await monitor.peekClipboardSnapshotIfRecent(referenceDate: start, window: 10)
    #expect(peeked?.text == "copied just now")
    // Never reported as later than the recording, so the Beeper policy accepts it too.
    #expect(peeked?.copiedAt == start)
    #expect(await monitor.consumeClipboardIfRecent(referenceDate: start, window: 10) == "copied just now")
    #expect(await monitor.consumeClipboardIfRecent(referenceDate: start, window: 10) == nil)
  }

  @Test func aCopyThatCanOnlyBeLaterThanTheStartWaitsForTheNextRecording() async {
    let pasteboard = Pasteboard("old")
    let monitor = monitor(pasteboard)
    // Still the old text a moment after the recording began.
    await monitor.refreshSnapshot(capturedAt: start.addingTimeInterval(0.1))
    pasteboard.copy("copied while talking")
    await monitor.refreshSnapshot(capturedAt: start.addingTimeInterval(0.5))

    #expect(await monitor.consumeClipboardIfRecent(referenceDate: start, window: 10) == nil)
    let next = start.addingTimeInterval(5)
    #expect(await monitor.consumeClipboardIfRecent(referenceDate: next, window: 10) == "copied while talking")
  }

  /// Text already there at the first look could be hours old, so it is never attached.
  @Test func textFoundAtTheFirstLookIsNotTakenForANewCopy() async {
    let monitor = monitor(Pasteboard("from this morning"))
    await monitor.refreshSnapshot(capturedAt: start)
    #expect(await monitor.consumeClipboardIfRecent(referenceDate: start, window: 10) == nil)
  }

  @Test func aCopyOlderThanTheWindowIsDropped() async {
    let pasteboard = Pasteboard("old")
    let monitor = monitor(pasteboard)
    await monitor.refreshSnapshot(capturedAt: start.addingTimeInterval(-31))
    pasteboard.copy("half a minute ago")
    await monitor.refreshSnapshot(capturedAt: start.addingTimeInterval(-30))
    #expect(await monitor.consumeClipboardIfRecent(referenceDate: start, window: 10) == nil)
  }

  @Test func aPasteboardThatMovedOnFromTheExpectedCountIsLeftAlone() async {
    let pasteboard = Pasteboard("old")
    let monitor = monitor(pasteboard)
    await monitor.refreshSnapshot(capturedAt: start.addingTimeInterval(-1))
    pasteboard.copy("before")
    pasteboard.copy("after")
    await monitor.refreshSnapshot(capturedAt: start, matchingChangeCount: 2)
    #expect(await monitor.consumeClipboardIfRecent(referenceDate: start, window: 10) == nil)
  }

  @Test func turningMonitoringOffForgetsTheCopy() async {
    let pasteboard = Pasteboard("old")
    let monitor = monitor(pasteboard)
    await monitor.setMonitoringEnabled(true)
    pasteboard.copy("secret")
    await monitor.refreshSnapshot()
    await monitor.setMonitoringEnabled(false)
    #expect(await monitor.consumeClipboardIfRecent(referenceDate: Date(), window: 10) == nil)
  }
}

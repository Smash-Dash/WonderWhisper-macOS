import AppKit
import SwiftUI
import Testing
@testable import WonderWhisper

/// Draws every state of the Command panel off screen to PNG, in both appearances. Opt-in, like
/// `UIRenderSnapshotTests`: `TEST_RUNNER_WW_RENDER_DIR=/path xcodebuild test
/// -only-testing:WonderWhisperTests/CommandPanelRenderTests`. The words are made up.
@MainActor
struct CommandPanelRenderTests {
  private static let outputDirectory = ProcessInfo.processInfo.environment["WW_RENDER_DIR"]

  /// Drawn with a window title that does not fit beside the drafts.
  private static let narrowTitle = "narrow-title"
  private static let first = """
    Hi Priya,

    Thanks for the plan. The second phase looks right to me, but the budget is missing the \
    training costs we agreed in March.

    Best,
    Sam
    """
  private static let second = """
    Hi Priya,

    Thanks for the plan. The second phase looks right to me, but the budget is missing the \
    training costs we agreed in March.

    Could you send me the new total by Thursday?

    Best,
    Sam
    """

  private static func states() throws -> [(String, CommandSession, String)] {
    let spoken = "hi priya thanks for the plan um the second phase looks right to me but the "
      + "budget is missing the training costs we agreed in march"
    var writing = CommandSession()
    let ticket = try need(writing.receiveTranscript(spoken, turn: 1))
    var failed = writing
    failed.writingFailed(ticket: ticket)
    writing.receivePartial(String(first.prefix(110)), ticket: ticket)
    var transcribing = CommandSession()
    transcribing.endRecording(turn: 1)
    var silent = transcribing
    _ = silent.receiveTranscript("", turn: 1)
    var lost = transcribing
    lost.transcriptionFailed(turn: 1, isInHistory: true)
    var unsaved = transcribing
    unsaved.transcriptionFailed(turn: 1, isInHistory: false)

    let ready = try CommandSessionTests.written(first)
    var talking = ready
    check(talking.beginTurn())
    var changed = ready
    let change = try CommandSessionTests.say("ask for the new total by Thursday", in: &changed)
    CommandSessionTests.answer(second, ticket: change, in: &changed)
    var moved = changed
    _ = moved.beginPaste()
    moved.finishPaste(.refused(.otherTitle))
    var sent = changed
    _ = sent.beginPaste()
    sent.finishPaste(.unconfirmed)
    var again = sent
    check(again.reopen())
    var untrusted = changed
    _ = untrusted.beginPaste()
    untrusted.finishPaste(.notSent(CommandPanelCopy.notTrusted))

    var gap = CommandSession()
    let gapTicket = try need(gap.receiveTranscript("add their opening hours", turn: 1))
    let lookup = "opening hours of the library"
    check(gap.receiveAnswer(
      CommandAnswer(
        reading: .content, draft: "The library is open [look up: \(lookup)].", lookup: lookup
      ),
      ticket: gapTicket
    ))
    // Paper frame "Locked words and lookup", then the states around it.
    let kept = "before the film"
    let lena = "Hi Lena,\n\nLet’s meet before the film on Saturday, at the cinema by the river.\n\nSam"
    var locked = try CommandSessionTests.written(lena, said: "write to lena")
    let lockTicket = try CommandSessionTests.say("don’t change before the film", in: &locked)
    check(locked.receiveAnswer(
      CommandAnswer(reading: .instruction, draft: lena, locks: [kept]), ticket: lockTicket
    ))
    var lockedChange = locked
    let changeTicket = try CommandSessionTests.say("ask her to bring the tickets", in: &lockedChange)
    var editing = lockedChange
    let asking = "Could you bring the tickets?"
    editing.receivePartial(
      lena.replacingOccurrences(of: "\n\nSam", with: "\n\nCould you bring\n\nSam"), line: 4,
      ticket: changeTicket
    )
    var refused = lockedChange
    refused.refuseAnswer(.brokenLock([kept], asked: []), ticket: changeTicket)
    var outside = lockedChange
    outside.refuseAnswer(.outsideScope, ticket: changeTicket)
    CommandSessionTests.answer(
      lena.replacingOccurrences(of: "\n\nSam", with: "\n\n\(asking)\n\nSam"), ticket: changeTicket,
      in: &lockedChange
    )
    var lockedTalking = lockedChange
    check(lockedTalking.beginTurn())
    var several = locked
    let severalTicket = try CommandSessionTests.say("keep the greeting and the place", in: &several)
    check(several.receiveAnswer(
      CommandAnswer(
        reading: .instruction, draft: lena,
        locks: ["Hi Lena,", "at the cinema by the river", "on Saturday", "Sam"]
      ),
      ticket: severalTicket
    ))
    var severalRefused = several
    let refusedTicket = try CommandSessionTests.say("make it one line", in: &severalRefused)
    severalRefused.refuseAnswer(.brokenLock([kept, "Hi Lena,"], asked: []), ticket: refusedTicket)

    // Paper artboard "Command Mode · switch drafts, recent sessions", left, and its neighbours.
    let marta = "Hi Marta,\n\nThe tiling looks fantastic, thank you. 3 things to fix from this "
      + "morning's walkthrough:\n\n"
    let faults = [
      "The worktop should be slate, not charcoal.",
      "The extractor fan needs venting outside, as quoted.",
      "The plumber missed Tuesday, so we lost a day."
    ]
    let list = marta + faults.enumerated().map { "\($0.offset + 1). \($0.element)" }
      .joined(separator: "\n")
    var last = try CommandSessionTests.written(
      marta + faults.joined(separator: " "), said: "tell marta what to fix",
      selection: "tiling ok. worktop colour wrong, fan not vented, plumber no show tuesday"
    )
    for (words, draft) in [
      ("Make the 3 things a numbered list", list),
      ("Ask for the date by Friday, leave the rest alone",
       list + "\n\nCould you send me a date for all 3 by Friday?")
    ] {
      let ticket = try CommandSessionTests.say(words, in: &last)
      CommandSessionTests.answer(draft, ticket: ticket, in: &last)
    }
    var middle = last
    middle.undo()
    var firstDraft = middle
    firstDraft.undo()
    var original = firstDraft
    original.undo()
    var fromOlder = middle
    let olderTicket = try CommandSessionTests.say("Say please and thank you", in: &fromOlder)
    var olderWriting = fromOlder
    olderWriting.receivePartial(list + "\n\nThank", ticket: olderTicket)
    CommandSessionTests.answer(
      list + "\n\nPlease let me know when, and thank you.", ticket: olderTicket, in: &fromOlder
    )
    // With nothing selected at the start there is no step before the first draft.
    var firstOfAll = changed
    firstOfAll.undo()
    var olderListening = middle
    check(olderListening.beginTurn())

    let long = (1...30).map { "\($0). A line of the list that is long enough to be read." }
    return [
      ("01-listening", CommandSession(), spoken),
      ("02-listening-again", talking, "ask for the new"),
      ("03-transcribing", transcribing, spoken),
      ("04-writing", writing, ""),
      ("05-ready", ready, ""),
      ("06-ready-changed", changed, ""),
      ("07-ready-long", try CommandSessionTests.written(long.joined(separator: "\n")), ""),
      ("08-ready-gap", gap, ""),
      ("09-place-changed", moved, ""),
      ("10-model-failed", failed, ""),
      ("11-no-speech", silent, ""),
      ("12-transcription-failed", lost, ""),
      ("13-sent-not-confirmed", sent, ""),
      ("14-transcription-failed-not-saved", unsaved, ""),
      ("15-paste-not-allowed", untrusted, ""),
      ("16-paste-attempted-reopened", again, ""),
      ("17-locked", locked, ""),
      ("18-locked-changed", lockedChange, ""),
      ("19-editing-in-place", editing, ""),
      ("20-lock-kept-draft", refused, ""),
      ("21-rest-kept-draft", outside, ""),
      ("22-several-locked", several, ""),
      ("23-locked-listening", lockedTalking, "make it a bit"),
      ("24-locks-kept-draft", severalRefused, ""),
      ("25-draft-middle", middle, ""),
      ("26-draft-first", firstDraft, ""),
      ("27-draft-last", last, ""),
      ("28-draft-original", original, ""),
      ("29-draft-from-an-older-one", fromOlder, ""),
      ("30-draft-\(narrowTitle)", middle, ""),
      ("31-draft-listening", olderListening, "make it a bit"),
      ("32-draft-writing", olderWriting, ""),
      ("33-draft-first-of-all", firstOfAll, "")
    ]
  }

  @Test(.enabled(if: outputDirectory != nil))
  func renderCommandPanel() async throws {
    let directory = URL(fileURLWithPath: try #require(Self.outputDirectory))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Mail.app")
    for scheme in [ColorScheme.dark, .light] {
      let stages = try Self.states().map { name, session, liveText in
        let window = NSWindow(
          contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 700),
          styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: CommandPanelView(
          content: CommandPanelContent(
            session: session, liveText: liveText, shortcut: "Right ⌥"
          ),
          icon: icon, appName: "Mail", windowTitle: name.hasSuffix(Self.narrowTitle)
            ? "Re: Kitchen refit, tiling, worktop and extractor fan: what is left for next week"
            : "Re: Rollout plan",
          maximumHeight: 480,
          onAction: { _ in }, onEdit: { _ in }, onUnlock: { _ in }
        )
        .padding(40)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(scheme))
        window.contentView = host
        window.orderFrontRegardless()
        window.alphaValue = 0.01
        return (name, window, host as NSView)
      }
      try await Task.sleep(nanoseconds: 1_000_000_000)
      for (name, window, host) in stages {
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        window.close()
        let suffix = scheme == .dark ? "dark" : "light"
        try rep.representation(using: .png, properties: [:])?
          .write(to: directory.appendingPathComponent("\(name)-\(suffix).png"))
      }
    }
  }
}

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
      ("16-paste-attempted-reopened", again, "")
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
          icon: icon, appName: "Mail", windowTitle: "Re: Rollout plan", maximumHeight: 480,
          onAction: { _ in }, onEdit: { _ in }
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

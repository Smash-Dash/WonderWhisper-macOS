import AppKit
import SwiftUI
import Testing
@testable import WonderWhisper

struct RecordDeleteConfirmationTests {
  @Test(arguments: [false, true], [false, true])
  func scope(recordsSyncEnabled: Bool, imported: Bool) {
    for kind in [RecordDeleteConfirmation.Kind.entry, .meeting("Weekly sync")] {
      let copy = RecordDeleteConfirmation(
        kind, recordsSyncEnabled: recordsSyncEnabled, isImported: imported
      )
      if recordsSyncEnabled {
        #expect(copy.title == "Delete from all Macs?")
        #expect(copy.message.contains("from all synced Macs"))
        #expect(copy.message.hasSuffix(imported
          ? "The original Mac will move the recording to the Bin."
          : "This Mac will move the recording to the Bin."))
        if case .meeting = kind { #expect(copy.message.contains("Weekly sync")) }
      } else {
        switch kind {
        case .entry: #expect(copy.title == "Delete this entry?")
        case .meeting: #expect(copy.title == "Delete meeting?")
        }
        #expect(copy.message.contains(imported ? "only the copy on this Mac" : "locally stored audio"))
      }
      #expect(copy != RecordDeleteConfirmation(
        kind, recordsSyncEnabled: !recordsSyncEnabled, isImported: imported
      ))
    }
  }

  @Test(arguments: [false, true])
  func aCommandSessionThatGoesTooIsNamed(recordsSyncEnabled: Bool) {
    let copy = RecordDeleteConfirmation(
      .entry, recordsSyncEnabled: recordsSyncEnabled, isImported: false, hasCommandSession: true
    )
    #expect(copy.message.hasSuffix(" This also deletes its Command Mode session with all drafts."))
  }
}

@MainActor
struct TimelineActionsTests {
  @Test(arguments: [false, true])
  func collapsedActionsWithoutHover(recovery: Bool) async throws {
    var entry = PromptDetailsFixture.processed()
    if recovery {
      entry.output = ""
      entry.transcript = ""
      entry.captureOutcome = .transcriptionFailed
      entry.audioFilename = "backup.wav"
    }
    var revealed = 0
    var copies: [String] = []
    var reprocessed = 0
    let row = TimelineEntryRow(
      entry: entry, origin: nil, isImported: false, isExpanded: false, isBusy: false,
      onToggle: { Issue.record("Unexpected expansion") }, onReprocess: { reprocessed += 1 },
      onCompare: {}, onViewPrompt: {}, onShowAudio: { revealed += 1 }, onDelete: {},
      copy: { copies.append($0) }
    )
    let window = NSWindow(
      contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 160),
      styleMask: [.borderless], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    let host = NSHostingView(rootView: row)
    defer { window.orderOut(nil); window.close() }
    await SyntheticClickGate.settle(window, host: host)

    func anchor(_ view: NSView, id: String) -> NSView? {
      if view is HitTestAnchor.AnchorView, view.accessibilityIdentifier() == id { return view }
      for child in view.subviews {
        if let match = anchor(child, id: id) { return match }
      }
      return nil
    }

    let actions = recovery ? ["timeline.retry", "timeline.audio"] : ["timeline.copy", "timeline.reprocess"]
    for id in actions + ["timeline.more"] {
      let target = try #require(anchor(host, id: id), "Missing \(id)")
      #expect(target.bounds.width >= 26, "\(id)")
      #expect(target.bounds.height >= 26, "\(id)")
      let point = target.convert(CGPoint(x: 4, y: target.bounds.midY), to: nil)
      let frame = try #require(host.superview)
      let hit = try #require(frame.hitTest(frame.convert(point, from: nil)))
      #expect(hit === host || hit.isDescendant(of: host))
      // Hit-test the native menu only. Opening it can activate the app and steal focus.
      if id == "timeline.more" {
        #expect(hit is NSControl, "Menu hit reached \(type(of: hit))")
        continue
      }
      await SyntheticClickGate.run {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
          ) else { continue }
          SyntheticClickGate.send(event, to: window)
          try? await Task.sleep(for: .milliseconds(150))
        }
      }
    }
    #expect(copies == (recovery ? [] : [entry.displayText]))
    #expect(revealed == (recovery ? 1 : 0))
    #expect(reprocessed == 1)
    #expect(!window.isKeyWindow)
  }
}

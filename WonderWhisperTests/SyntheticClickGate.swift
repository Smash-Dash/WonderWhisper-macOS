import Foundation
import AppKit

/// Lets one synthetic click at a time run across the off-screen click suites
/// (`MainHeaderClickTests`, `MCPPublicAccessSettingsClickTests`, `IntegrationsSettingsClickTests`,
/// `UpdateSidebarClickTests`, `PromptDetailsClickTests`, `TimelineActionsTests`,
/// `ModelsSettingsClickTests`, `TranscriptionSettingsClickTests`, `CommandPanelClickTests`,
/// `CommandMemoryPageClickTests`, `CommandMemoryPageKeyboardTests`).
/// Each click is a mouse-down, a short wait and a mouse-up. Suites run in parallel on the main
/// actor, so without the gate one suite's mouse-down could land between another's down and up,
/// and SwiftUI would drop the first press.
@MainActor
enum SyntheticClickGate {
  private static var isBusy = false

  private static var waiting: [CheckedContinuation<Void, Never>] = []

  /// Space out the expensive first layouts across turns of the main loop. Subsequent layouts
  /// can be inside an input sequence already and must not try to take the gate again.
  static func settle(_ window: NSWindow, host: NSView, seconds: Double = 0.4) async {
    func layout() async {
      host.layoutSubtreeIfNeeded()
      try? await Task.sleep(for: .seconds(seconds))
      host.layoutSubtreeIfNeeded()
    }
    if window.contentView === host {
      await layout()
    } else {
      await run {
        window.contentView = host
        window.orderFrontRegardless()
        await layout()
      }
    }
  }

  /// Sends a mouse event to its window by way of this app's own queue, as one from a real mouse
  /// comes. AppKit counts the buttons there: 2 seconds after the last mouse-up it saw, it cancels
  /// every press in the app, unless it saw the button go down again. A press sent straight to a
  /// window is lost when that timer, late on a busy main thread, runs right after it.
  static func send(_ event: NSEvent, to window: NSWindow) {
    NSApp.postEvent(event, atStart: true)
    let next = NSApp.nextEvent(
      matching: .init(type: event.type), until: .distantPast, inMode: .eventTracking,
      dequeue: true
    )
    window.sendEvent(next ?? event)
  }

  /// Hand ownership directly to the oldest waiter. No polling on the main actor.
  static func run(_ action: () async -> Void) async {
    if isBusy {
      await withCheckedContinuation { waiting.append($0) }
    } else {
      isBusy = true
    }
    await action()
    if waiting.isEmpty {
      isBusy = false
    } else {
      waiting.removeFirst().resume()
    }
  }
}

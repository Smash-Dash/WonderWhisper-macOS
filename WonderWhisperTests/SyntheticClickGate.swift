import Foundation
import AppKit

/// Lets one synthetic click at a time run across the off-screen click suites
/// (`MainHeaderClickTests`, `MCPPublicAccessSettingsClickTests`, `IntegrationsSettingsClickTests`,
/// `UpdateSidebarClickTests`, `PromptDetailsClickTests`, `TimelineActionsTests`,
/// `ModelsSettingsClickTests`).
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

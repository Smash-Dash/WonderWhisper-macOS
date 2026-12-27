import AppKit
import SwiftUI
import Testing
@testable import WonderWhisper

/// On macOS 26 the thin border of a surface can take the clicks meant for the buttons inside it
/// (Undo and Dismiss on the Memory page were dead). Later systems don't, so here the border is
/// wide enough to lie over the button itself.
@MainActor
@Suite(.serialized)
struct SurfaceOutlineTests {
  @Test func theOutlineOfASurfaceTakesNoClicks() async {
    let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
    #expect(await clicks { $0.surfaceOutline(shape, .gray, lineWidth: 40) } == 1)
    // The same border as a plain overlay takes the click, so this test can tell the two apart.
    #expect(await clicks { $0.overlay(shape.strokeBorder(.gray, lineWidth: 40)) } == 0)
  }

  private func clicks(_ outlined: (AnyView) -> some View) async -> Int {
    var count = 0
    let button = Button { count += 1 } label: {
      Color.gray.frame(width: 160, height: 40).contentShape(Rectangle())
    }
    let size = CGSize(width: 160, height: 40)
    let host = NSHostingView(rootView: outlined(AnyView(button.buttonStyle(.plain))))
    let window = NSWindow(
      contentRect: NSRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
      styleMask: [.borderless], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    defer { window.close() }
    await SyntheticClickGate.settle(window, host: host)
    await SyntheticClickGate.run {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = NSEvent.mouseEvent(
          with: type, location: CGPoint(x: 80, y: 20), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
        )
        if let event { SyntheticClickGate.send(event, to: window) }
        await SyntheticClickGate.settle(window, host: host, seconds: 0.1)
      }
    }
    return count
  }
}

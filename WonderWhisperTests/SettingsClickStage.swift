import AppKit
import SwiftUI
import Testing
@testable import WonderWhisper

/// Shows a Settings page to the click tests: a borderless, transparent window far off every display
/// that is never made key, the page's width, and tall enough that the grouped form lays out every
/// row.
@MainActor
final class SettingsClickStage {
  let window: NSWindow
  private let host: NSView

  init(_ view: some View) {
    let size = CGSize(
      width: DesignTokens.Width.settingsWindow - DesignTokens.Width.settingsSidebar, height: 2_400
    )
    window = NSWindow(
      contentRect: NSRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
      styleMask: [.borderless], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    window.orderFrontRegardless()
  }

  func close() {
    window.orderOut(nil)
    window.close()
  }

  func settle(seconds: Double = 0.4) async {
    host.layoutSubtreeIfNeeded()
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    host.layoutSubtreeIfNeeded()
  }

  // MARK: Finding controls

  private func views<T: NSView>(_ type: T.Type) -> [T] {
    var found: [T] = []
    func walk(_ view: NSView) {
      if let match = view as? T, !view.isHiddenOrHasHiddenAncestor { found.append(match) }
      view.subviews.forEach(walk)
    }
    walk(host)
    return found
  }

  private func frame(_ view: NSView) -> CGRect { view.convert(view.bounds, to: nil) }

  private func anchorFrame(_ id: String) throws -> CGRect {
    let anchor = views(HitTestAnchor.AnchorView.self).first { $0.accessibilityIdentifier() == id }
    return frame(try #require(anchor, "No control \(id)"))
  }

  /// What the text boxes hold.
  var texts: [String] { views(NSTextView.self).map(\.string) }

  /// Types over everything in the text box that holds `text`.
  func replace(_ text: String, with typed: String) async throws {
    let box = try #require(views(NSTextView.self).first { $0.string == text }, "No box with \(text)")
    box.insertText(typed, replacementRange: NSRange(location: 0, length: (text as NSString).length))
    await settle()
  }

  var segmentedControls: Int { views(NSSegmentedControl.self).count }

  func has(_ id: String) -> Bool {
    views(HitTestAnchor.AnchorView.self).contains { $0.accessibilityIdentifier() == id }
  }

  func centre(ofSegment index: Int, in id: String) throws -> CGPoint {
    let control = try control(NSSegmentedControl.self, in: id)
    let width = frame(control).width / CGFloat(control.segmentCount)
    return CGPoint(x: frame(control).minX + width * (CGFloat(index) + 0.5), y: frame(control).midY)
  }

  func centre(of id: String) throws -> CGPoint {
    let frame = try anchorFrame(id)
    return CGPoint(x: frame.midX, y: frame.midY)
  }

  /// The AppKit control on the row marked `id`, which a click at its centre must reach.
  func control<T: NSControl>(_ type: T.Type, in id: String) throws -> T {
    let row = try anchorFrame(id)
    let control = try #require(
      views(type).first { row.insetBy(dx: -2, dy: -2).contains(CGPoint(x: row.midX, y: frame($0).midY)) },
      "No \(type) in \(id)"
    )
    let centre = CGPoint(x: frame(control).midX, y: frame(control).midY)
    let root = window.contentView?.superview ?? host
    let hit = root.hitTest(root.convert(centre, from: nil))
    #expect(hit === control || hit?.isDescendant(of: control) == true,
            "\(id): the hit test reached \(hit.map { String(describing: Swift.type(of: $0)) } ?? "nil")")
    return control
  }

  // MARK: Using them

  /// Clicks the pop-up on the row marked `id` and hands `use` the menu it asks AppKit to show.
  private func openMenu<T>(_ id: String, _ use: @escaping (NSMenu) throws -> T) async throws -> T {
    let row = try anchorFrame(id)
    // The pop-up ends at the row's trailing edge.
    let point = CGPoint(x: row.maxX - 24, y: row.midY)
    let result = try await MenuCatcher.menu(after: { await click(point) }, use)
    await settle()
    return try #require(result, "A click on \(id) opened no menu")
  }

  /// The choices a pop-up offers, without section titles.
  func choices(_ id: String) async throws -> [String] {
    try await openMenu(id) { menu in
      menu.items.filter { !$0.isSeparatorItem && $0.action != nil }.map(\.title)
    }
  }

  /// The choice with the tick.
  func selected(_ id: String) async throws -> String? {
    try await openMenu(id) { menu in menu.items.first { $0.state == .on }?.title }
  }

  func choose(_ title: String, in id: String) async throws {
    try await openMenu(id) { menu in
      let index = try #require(
        menu.items.firstIndex { $0.title == title && $0.action != nil }, "\(id) has no \(title)"
      )
      #expect(menu.items[index].isEnabled)
      menu.performActionForItem(at: index)
    }
  }

  func clickSegment(_ index: Int, in id: String) async throws {
    await click(try centre(ofSegment: index, in: id))
  }

  func clickStepper(up: Bool, in id: String) async throws {
    let frame = frame(try control(NSStepper.self, in: id))
    await click(CGPoint(x: frame.midX, y: frame.midY + (up ? 1 : -1) * frame.height / 4))
  }

  /// AppKit controls track the mouse in a loop of their own inside the mouse-down, so the
  /// mouse-up is queued in this app first; SwiftUI buttons take it from the queue afterwards.
  func click(_ point: CGPoint) async {
    await SyntheticClickGate.run {
      func event(_ type: NSEvent.EventType) -> NSEvent? {
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
        )
      }
      guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
      NSApp.postEvent(up, atStart: false)
      SyntheticClickGate.send(down, to: window)
      await settle()
    }
  }
}

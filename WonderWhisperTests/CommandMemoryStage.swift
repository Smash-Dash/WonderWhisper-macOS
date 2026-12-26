import AppKit
import Foundation
import SwiftUI
import Testing
@testable import WonderWhisper

/// The Memory page in a borderless, transparent window far off every display that is never made
/// key. Controls are found by their `hitTestAnchor`; clicks and keys go to this window only, never
/// to the system event stream. Menus and popovers are caught before AppKit shows them.
@MainActor
final class CommandMemoryStage {
  typealias ID = CommandMemoryPage.ControlID

  let window: NSWindow
  let model: CommandMemoryPageModel
  private let host: NSView

  init(
    _ model: CommandMemoryPageModel, size: CGSize = CGSize(width: 880, height: 1_100),
    scheme: ColorScheme = .dark, looksActive: Bool = false
  ) {
    PopoverCatcher.install()
    self.model = model
    window = (looksActive ? ActiveLookWindow.self : NSWindow.self).init(
      contentRect: NSRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
      styleMask: [.borderless], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    host = NSHostingView(rootView: CommandMemoryPage(model: model).preferredColorScheme(scheme))
    host.frame = NSRect(origin: .zero, size: size)
  }

  func close() {
    #expect(NSApp.keyWindow !== window && !NSApp.isActive)
    window.orderOut(nil)
    window.close()
  }

  func settle(seconds: Double = 0.4) async {
    await SyntheticClickGate.settle(window, host: host, seconds: seconds)
  }

  /// Waits for work a control started, instead of a fixed time.
  func until(_ what: String, _ isDone: () -> Bool) async {
    for _ in 0..<100 where !isDone() { try? await Task.sleep(for: .milliseconds(30)) }
    #expect(isDone(), "\(what)")
    await settle(seconds: 0.2)
  }

  // MARK: - Finding controls

  func views<T: NSView>(_ type: T.Type) -> [T] {
    var found: [T] = []
    func walk(_ view: NSView) {
      if let match = view as? T, !view.isHiddenOrHasHiddenAncestor { found.append(match) }
      view.subviews.forEach(walk)
    }
    walk(host)
    return found
  }

  private func anchor(_ id: String) -> NSView? {
    views(HitTestAnchor.AnchorView.self).first { $0.accessibilityIdentifier() == id }
  }

  func has(_ id: String) -> Bool { anchor(id) != nil }

  func frame(_ id: String) throws -> CGRect {
    let view = try #require(anchor(id), "No control \(id)")
    return view.convert(view.bounds, to: nil)
  }

  /// The view a click at this point goes to.
  func hit(_ point: CGPoint) -> NSView? {
    let root = window.contentView?.superview ?? host
    return root.hitTest(root.convert(point, from: nil))
  }

  // MARK: - Mouse

  /// Clicks the control's centre, after a hit test there that must reach this page.
  func click(_ id: String, at x: CGFloat = 0.5) async throws {
    let frame = try frame(id)
    let point = CGPoint(x: frame.minX + frame.width * x, y: frame.midY)
    #expect(host.bounds.contains(host.convert(point, from: nil)), "\(id) is outside the window")
    let hit = hit(point)
    #expect(hit != nil && !(hit is HitTestAnchor.AnchorView), "\(id): nothing takes the click")
    await click(point)
  }

  func click(_ point: CGPoint, button: NSEvent.EventType = .leftMouseDown) async {
    await SyntheticClickGate.run {
      let isLeft = button == .leftMouseDown
      let number = window.windowNumber
      func event(_ type: NSEvent.EventType) -> NSEvent? {
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number,
          context: nil, eventNumber: 0, clickCount: 1, pressure: type == button ? 1 : 0
        )
      }
      guard let down = event(button), let up = event(isLeft ? .leftMouseUp : .rightMouseUp)
      else { return }
      // AppKit controls track the mouse inside the mouse-down, so the mouse-up waits in the queue.
      NSApp.postEvent(up, atStart: false)
      SyntheticClickGate.send(down, to: window)
      await settle(seconds: 0.3)
    }
  }

  // MARK: - Menus

  /// Clicks a menu's button (or right-clicks a row) and hands `use` the menu it would show.
  @discardableResult
  func menu<T>(
    _ id: String, rightClick: Bool = false, _ use: @escaping (NSMenu) throws -> T
  ) async throws -> T {
    let frame = try frame(id)
    let point = CGPoint(x: rightClick ? frame.midX : frame.maxX - 12, y: frame.midY)
    #expect(hit(point) != nil, "\(id): nothing takes the click")
    let result = try await MenuCatcher.menu(
      after: { await click(point, button: rightClick ? .rightMouseDown : .leftMouseDown) }, use
    )
    await settle(seconds: 0.2)
    return try #require(result, "A click on \(id) opened no menu")
  }

  func titles(_ id: String, rightClick: Bool = false) async throws -> [String] {
    try await menu(id, rightClick: rightClick) { menu in
      // A pull-down keeps an item for its own title at the top, which AppKit never shows.
      let hasTitle = menu.items.first?.isSeparatorItem == true
      return menu.items.dropFirst(hasTitle ? 1 : 0).map { $0.isSeparatorItem ? "-" : $0.title }
    }
  }

  func choose(_ path: String..., in id: String, rightClick: Bool = false) async throws {
    try await menu(id, rightClick: rightClick) { menu in
      var menu = menu
      for title in path.dropLast() {
        let item = try #require(menu.items.first { $0.title == title }, "No \(title) in \(id)")
        menu = try #require(item.submenu)
        menu.delegate?.menuNeedsUpdate?(menu)
      }
      let title = try #require(path.last)
      let index = try #require(
        menu.items.firstIndex { $0.title == title }, "\(id) has no \(title)"
      )
      #expect(menu.items[index].isEnabled, "\(title) is disabled")
      menu.performActionForItem(at: index)
    }
  }

  // MARK: - Keyboard

  enum Key {
    case character(String), tab, returnKey, escape, space, delete, up, down

    var event: (characters: String, code: UInt16) {
      func function(_ key: Int) -> String {
        UnicodeScalar(UInt32(key)).map { String(Character($0)) } ?? ""
      }
      switch self {
      case .character(let value):
        let codes: [String: UInt16] = ["e": 14, "p": 35, "u": 32, "z": 6]
        return (value, codes[value] ?? 0)
      case .tab: return ("\t", 48)
      case .returnKey: return ("\r", 36)
      case .escape: return ("\u{1B}", 53)
      case .space: return (" ", 49)
      case .delete: return ("\u{7F}", 51)
      case .up: return (function(NSUpArrowFunctionKey), 126)
      case .down: return (function(NSDownArrowFunctionKey), 125)
      }
    }
  }

  /// A key as the app routes it: key equivalents first, then the first responder.
  func press(_ key: Key, _ modifiers: NSEvent.ModifierFlags = []) async {
    await SyntheticClickGate.run {
      let (characters, code) = key.event
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        guard let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: modifiers,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: false, keyCode: code
        ) else { continue }
        if type == .keyDown, window.performKeyEquivalent(with: event) { continue }
        window.sendEvent(event)
      }
      await settle(seconds: 0.3)
    }
  }

  /// Clicks into the field and replaces its text through the field editor.
  func type(_ text: String, into id: String) async throws {
    try await click(id)
    let editor = try #require(window.firstResponder as? NSTextView, "\(id) didn’t take the focus")
    editor.selectAll(nil)
    editor.insertText(text, replacementRange: editor.selectedRange())
    await settle(seconds: 0.2)
  }

  // MARK: - Capture

  /// One control as it is drawn now, to compare with itself later.
  func image(of id: String) throws -> Data {
    let area = host.convert(try frame(id), from: nil)
    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: area))
    host.cacheDisplay(in: area, to: rep)
    return try #require(rep.tiffRepresentation)
  }

  func capture(to directory: String, name: String) throws {
    host.layoutSubtreeIfNeeded()
    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
    try rep.representation(using: .png, properties: [:])?.write(to: url)
  }
}

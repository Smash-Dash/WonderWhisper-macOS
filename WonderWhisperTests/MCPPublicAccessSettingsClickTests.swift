import AppKit
import Foundation
import SwiftUI
import Testing
@testable import WonderWhisper

/// Settings › Integrations › MCP server's public access controls, clicked off screen. Each
/// control is found in the real form by its `hitTestAnchor`; a hit test at the anchor's centre
/// must reach the SwiftUI hosting view there (no AppKit view covers it); then a synthetic
/// mouse-down and mouse-up at that point are sent to the hosting window (never the system event
/// stream). These buttons are drawn by SwiftUI, so no AppKit tracking loop runs. The window is
/// borderless, transparent, far off every display and never key, and the app never activates.
/// Tailscale is made up.
///
/// Exercised: Turn Off Public Access (click turns Funnel off), Clear (click empties the access
/// log), and Make Publicly Reachable… while the server is off (click does nothing: disabled).
/// Not clicked while enabled: Make Publicly Reachable…, whose confirmation would open a sheet;
/// the controller tests cover the action it confirms. Check Again is not clicked.
@MainActor
@Suite(.serialized)
struct MCPPublicAccessSettingsClickTests {
  private typealias ID = MCPServerSettingsForm.ControlID

  @Test func turnOffPublicAccessTakesTheClickAndClosesPublicAccess() async throws {
    let fake = FakeTailscale()
    let (controller, cleanUp) = try makeController(fake: fake)
    defer { cleanUp() }
    controller.setEnabled(true)
    for _ in 0..<300 where controller.status != .running(port: controller.port) {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    await controller.waitForPublicAccessWork()
    controller.turnOnPublicAccess()
    await controller.waitForPublicAccessWork()
    #expect(controller.publicAccess.isOn)

    let stage = Stage(MCPServerSettingsForm(controller: controller))
    defer { stage.close() }
    await stage.settle()

    let turnOff = try #require(stage.control(id: ID.turnOffPublic))
    #expect(turnOff.hitLands, "The hit test reached \(turnOff.hitClass)")
    await stage.click(turnOff.centre)
    await controller.waitForPublicAccessWork()
    #expect(controller.publicAccess == .off)
    #expect(fake.process == nil)

    // The warning and its button are gone; the turn-on button is offered in its place.
    await stage.settle()
    #expect(stage.anchorCentre(id: ID.turnOffPublic) == nil)
    let turnOn = try #require(stage.control(id: ID.turnOnPublic))
    #expect(turnOn.hitLands, "The hit test reached \(turnOn.hitClass)")
    #expect(stage.window.attachedSheet == nil)
  }

  @Test func makePubliclyReachableIgnoresClicksWhileTheServerIsOff() async throws {
    let fake = FakeTailscale()
    let (controller, cleanUp) = try makeController(fake: fake)
    defer { cleanUp() }
    let stage = Stage(MCPServerSettingsForm(controller: controller))
    defer { stage.close() }
    await stage.settle()
    #expect(controller.publicAccessBlocker != nil)
    let turnOn = try #require(stage.control(id: ID.turnOnPublic))
    #expect(turnOn.hitLands, "The hit test reached \(turnOn.hitClass)")
    await stage.click(turnOn.centre)
    // Disabled: no confirmation sheet, no Tailscale command, nothing turned on.
    #expect(stage.window.attachedSheet == nil)
    #expect(fake.calls.isEmpty)
    #expect(!controller.publicAccess.isOn)
  }

  @Test func clearTakesTheClickAndEmptiesTheAccessLog() async throws {
    let fake = FakeTailscale()
    let (controller, cleanUp) = try makeController(fake: fake)
    defer { cleanUp() }
    controller.setEnabled(true)
    for _ in 0..<300 where controller.status != .running(port: controller.port) {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    await controller.waitForPublicAccessWork()
    let port = controller.port
    _ = await MCPRawHTTP.exchange(port: port, raw: MCPRawHTTP.request(
      port: port, headers: MCPTestServer.jsonHeaders, body: MCPTestServer.initialize
    ))
    for _ in 0..<300 where controller.accessLog.isEmpty {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(controller.accessLog.count == 1)

    let stage = Stage(MCPServerSettingsForm(controller: controller))
    defer { stage.close() }
    await stage.settle()
    let clear = try #require(stage.control(id: ID.clearLog))
    #expect(clear.hitLands, "The hit test reached \(clear.hitClass)")
    await stage.click(clear.centre)
    for _ in 0..<300 where !controller.accessLog.isEmpty {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(controller.accessLog.isEmpty)
  }

  // MARK: - Private Serve beside other apps

  /// The server behind a private 9443 while other apps use 443 and 8443.
  private func startBesideOtherApps(
    hostname: String
  ) async throws -> (MCPServerController, ScriptedTailscaleApp, () -> Void) {
    let app = try ScriptedTailscaleApp()
    let (controller, cleanUp) = try makeController(funnel: app.funnel)
    controller.setTailscaleHostname(hostname)
    controller.setEnabled(true)
    for _ in 0..<300 where controller.status != .running(port: controller.port) {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    await controller.waitForPublicAccessWork()
    app.answerServeStatus(with: ScriptedTailscaleApp.serveConfig(mcpPort: controller.port))
    controller.refreshPublicAccess()
    await controller.waitForPublicAccessWork()
    return (controller, app, cleanUp)
  }

  @Test func makePubliclyReachableIsNotOfferedWhileAnotherAppUses443() async throws {
    let (controller, app, cleanUp) = try await startBesideOtherApps(
      hostname: "\(FakeTailscale.hostname):9443"
    )
    defer { cleanUp() }
    let stage = Stage(MCPServerSettingsForm(controller: controller))
    defer { stage.close() }
    await stage.settle()
    #expect(controller.publicAccessBlocker == nil)
    let turnOn = try #require(stage.control(id: ID.turnOnPublic))
    #expect(turnOn.hitLands, "The hit test reached \(turnOn.hitClass)")
    await stage.click(turnOn.centre)
    #expect(stage.window.attachedSheet == nil)
    #expect(stage.anchorCentre(id: ID.turnOffPublic) == nil)

    // Check Again reads the routes afresh: 443 is free now, so the button is offered.
    app.answerServeStatus(with: "{}")
    let check = try #require(stage.control(id: ID.checkPublic))
    #expect(check.hitLands, "The hit test reached \(check.hitClass)")
    await stage.click(check.centre)
    await controller.waitForPublicAccessWork()
    #expect(controller.publicAccess == .off)
    #expect(app.commandsThatChangeThings.isEmpty)
  }

  @Test(.usesTextFields) func aHostnameWithAPortCanBeTyped() async throws {
    let (controller, _, cleanUp) = try await startBesideOtherApps(hostname: "")
    defer { cleanUp() }
    let stage = Stage(MCPServerSettingsForm(controller: controller))
    defer { stage.close() }
    await stage.settle()
    try await stage.enter("https://my-mac.tail1234.ts.net:9443/mcp", inFieldAbout: "ts.net")
    #expect(!controller.tailscaleHostnameIsInvalid)
    #expect(controller.remoteURL == "https://my-mac.tail1234.ts.net:9443/mcp")
    try await stage.enter("my-mac.tail1234.ts.net:99999", inFieldAbout: "ts.net")
    #expect(controller.tailscaleHostnameIsInvalid)
    #expect(controller.remoteURL == nil)
  }

  /// Captures of the page beside other apps, with made-up names:
  /// `TEST_RUNNER_WW_RENDER_DIR=/path ... -only-testing:` this suite.
  @Test(.enabled(if: Stage.renderDirectory != nil))
  func capturesBesideOtherApps() async throws {
    let directory = try #require(Stage.renderDirectory)
    let hostnames = [("private-port", "\(FakeTailscale.hostname):9443"),
                     ("no-hostname", ""),
                     ("invalid-port", "\(FakeTailscale.hostname):99999")]
    for scheme in [ColorScheme.dark, .light] {
      for (name, hostname) in hostnames {
        let (controller, _, cleanUp) = try await startBesideOtherApps(hostname: hostname)
        defer { cleanUp() }
        let stage = Stage(MCPServerSettingsForm(controller: controller)
          .preferredColorScheme(scheme), scheme: scheme, height: 1_250)
        defer { stage.close() }
        await stage.settle(seconds: 0.8)
        try stage.capture(to: directory,
                          name: "mcp-\(name)-\(scheme == .dark ? "dark" : "light")")
      }
    }
  }

  private func makeController(fake: FakeTailscale) throws
    -> (MCPServerController, () -> Void) {
    try makeController(funnel: fake.funnel)
  }

  private func makeController(funnel: MCPTailscaleFunnel) throws
    -> (MCPServerController, () -> Void) {
    let suite = "WonderWhisperTests.MCPPublicUI.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = try MCPTestMeetingStore()
    let controller = MCPServerController(defaults: defaults,
                                         tokenStore: MCPInMemoryTokenStore(),
                                         meetingsDirectory: { store.meetingsDirectory },
                                         funnel: funnel, useEphemeralPort: true)
    return (controller, {
      controller.shutdown()
      _ = store
      UserDefaults().removePersistentDomain(forName: suite)
    })
  }
}

// MARK: - Stage

/// Where a control is and what a click there reaches.
@MainActor
private struct FoundControl {
  /// The anchor's centre in window coordinates.
  let centre: CGPoint
  /// Whether AppKit's hit test there reaches the SwiftUI hosting view, not some AppKit view
  /// drawn over the control.
  let hitLands: Bool
  /// The class the hit test returned, for failure messages.
  let hitClass: String
}

/// A borderless, transparent window far off every display that is never made key. Like
/// `MainHeaderClickTests`, it is ordered in (off screen) so SwiftUI lays out and handles events.
@MainActor
private final class Stage {
  static let renderDirectory = ProcessInfo.processInfo.environment["WW_RENDER_DIR"]

  let window: NSWindow
  let host: NSView

  init(_ view: some View, scheme: ColorScheme? = nil, height: CGFloat = 3_200) {
    let size = CGSize(width: DesignTokens.Width.settingsContent, height: height)
    window = NSWindow(
      contentRect: NSRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    if let scheme {
      window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    }
    let host = NSHostingView(rootView: AnyView(view))
    host.frame = NSRect(origin: .zero, size: size)
    self.host = host
  }

  func close() {
    window.orderOut(nil)
    window.close()
  }

  func settle(seconds: Double = 0.4) async {
    await SyntheticClickGate.settle(window, host: host, seconds: seconds)
  }

  /// The anchor's centre in window coordinates, or nil when the control isn't shown.
  func anchorCentre(id: String) -> CGPoint? {
    guard let anchor = views(HitTestAnchor.AnchorView.self)
      .first(where: { $0.accessibilityIdentifier() == id }) else { return nil }
    return anchor.convert(CGPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: nil)
  }

  func control(id: String) -> FoundControl? {
    guard let centre = anchorCentre(id: id) else {
      Issue.record("No control \(id) in the form")
      return nil
    }
    let frameView = window.contentView?.superview ?? host
    let hit = frameView.hitTest(frameView.convert(centre, from: nil))
    // SwiftUI-drawn buttons have no view of their own: the click must reach the hosting view
    // (or a container of it), not an AppKit control or text view placed over the button.
    let lands = hit.map { hit in
      (hit === host || hit.isDescendant(of: host)) && !(hit is NSControl)
        && !(hit is NSTextView) && !(hit is HitTestAnchor.AnchorView)
    } ?? false
    return FoundControl(centre: centre, hitLands: lands,
                        hitClass: hit.map { String(describing: type(of: $0)) } ?? "nil")
  }

  /// A mouse-down and mouse-up at a window point, sent to this window only.
  func click(_ point: CGPoint) async {
    await SyntheticClickGate.run {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        guard let event = NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
        ) else { continue }
        SyntheticClickGate.send(event, to: window)
        await settle(seconds: 0.15)
      }
      await settle()
    }
  }

  /// Replaces the text of the field whose placeholder contains these words.
  func enter(_ text: String, inFieldAbout words: String) async throws {
    let field = try #require(views(NSTextField.self).first {
      $0.placeholderString?.contains(words) == true
        || $0.placeholderAttributedString?.string.contains(words) == true
    }, "No field about \(words)")
    let centre = field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
    await SyntheticClickGate.run {
      func event(_ type: NSEvent.EventType) -> NSEvent? {
        NSEvent.mouseEvent(
          with: type, location: centre, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
        )
      }
      guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
      // A text field tracks the mouse inside the mouse-down, so the mouse-up waits in the queue.
      NSApp.postEvent(up, atStart: false)
      SyntheticClickGate.send(down, to: window)
      await settle(seconds: 0.3)
    }
    let editor = try #require(window.firstResponder as? NSTextView, "The field took no focus")
    editor.selectAll(nil)
    editor.insertText(text, replacementRange: editor.selectedRange())
    await settle()
  }

  func capture(to directory: String, name: String) throws {
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    host.layoutSubtreeIfNeeded()
    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])?
      .write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
  }

  private func views<T: NSView>(_ type: T.Type) -> [T] {
    var found: [T] = []
    func walk(_ view: NSView) {
      if let match = view as? T, !view.isHiddenOrHasHiddenAncestor { found.append(match) }
      view.subviews.forEach(walk)
    }
    walk(host)
    return found
  }
}

import Combine
import Foundation
import Testing
@testable import WonderWhisper

/// Private Tailscale Serve on a port other than 443, and reading the state of Tailscale's Mac app
/// (issue #258). Tailscale is made up and nothing here changes a network setting.
struct MCPPrivateServeTests {
  private static let host = FakeTailscale.hostname

  // MARK: - Running the tailscale command

  @Test func theMacAppsBinaryIsRunAsTheCommandLine() async throws {
    let app = try ScriptedTailscaleApp()
    app.answerServeStatus(with: ScriptedTailscaleApp.serveConfig(mcpPort: 7373))
    #expect(await app.funnel.status(port: 7373) == .conflict(hostname: Self.host))
    #expect(app.commandsThatChangeThings.isEmpty)
  }

  @Test func aLongRunningCommandIsRunAsTheCommandLineToo() async throws {
    let process = try #require(MCPWatchedProcess(
      executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: []
    ))
    for _ in 0..<600 where process.isRunning || !process.output.contains("PATH=") {
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    let lines = process.output.split(separator: "\n")
    #expect(lines.contains("TAILSCALE_BE_CLI=1"))
    // The rest of the app's environment is still there.
    #expect(lines.contains { $0.hasPrefix("PATH=") })
  }

  @Test func onlyAStoppedTailscaleIsCalledNotConnected() async throws {
    let app = try ScriptedTailscaleApp()
    func reason() async -> String {
      guard case let .unavailable(reason) = await app.funnel.status(port: 7373) else {
        Issue.record("Expected unavailable")
        return ""
      }
      return reason
    }
    for text in [#"{"BackendState":"Stopped"}"#, #"{"BackendState":"NeedsLogin"}"#,
                 "failed to connect to local Tailscale service; is Tailscale running?"] {
      app.answerStatus(with: text)
      #expect(await reason().contains("isn't connected"), "\(text)")
    }
    for text in [ScriptedTailscaleApp.guiFailure, "", "{}", #"{"BackendState":"Runn"#] {
      app.answerStatus(with: text)
      let reason = await reason()
      #expect(reason.contains("unexpected answer"), "\(text)")
      #expect(!reason.contains("isn't connected"), "\(text)")
    }
  }

  @Test func routesThatCannotBeReadAreNotCalledOffOrForgotten() async throws {
    let routes = MCPFunnelRouteTracker()
    routes.note(.external(hostname: Self.host), port: 7373)
    for text in [ScriptedTailscaleApp.guiFailure, #"{"TCP":{"443":{"HTTPS":tr"#] {
      let state = MCPTailscaleFunnel.state(serveConfig: text, hostname: Self.host, port: 7373)
      guard case .unavailable = state else {
        Issue.record("Unreadable routes were read as \(state)")
        continue
      }
      routes.note(state, port: 7373)
      #expect(routes.mayHaveRoute(to: 7373))
    }
    // No routes at all is an answer.
    for text in ["", "{}", "null"] {
      #expect(MCPTailscaleFunnel.state(serveConfig: text, hostname: Self.host, port: 7373)
        == .off(hostname: Self.host))
    }
    let app = try ScriptedTailscaleApp()
    app.answerServeStatus(with: ScriptedTailscaleApp.guiFailure)
    guard case .failure(.unavailable) = await app.funnel.start(port: 7373) else {
      Issue.record("Funnel must not start while the routes can't be read")
      return
    }
    guard case .failure(.unavailable) = await app.funnel.disable(port: 7373) else {
      Issue.record("Unreadable routes must not count as removed")
      return
    }
    #expect(app.commandsThatChangeThings.isEmpty)
  }

  // MARK: - Other routes

  @Test func port443InAnyUseIsLeftAlone() async throws {
    let app = try ScriptedTailscaleApp()
    let inUse = [
      ScriptedTailscaleApp.serveConfig(mcpPort: 7373),
      // Another program's foreground `tailscale serve`.
      #"{"Foreground":{"s1":{"TCP":{"443":{"HTTPS":true}},"Web":{"my-mac.tail1234.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:4100"}}}}}}}"#,
      // Kept under the name this Mac had before.
      #"{"TCP":{"443":{"HTTPS":true}},"Web":{"old-name.tail1234.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:4100"}}}}}"#,
      #"{"TCP":{"443":{"TCPForward":"127.0.0.1:4100"}}}"#
    ]
    for config in inUse {
      app.answerServeStatus(with: config)
      #expect(await app.funnel.status(port: 7373) == .conflict(hostname: Self.host), "\(config)")
      guard case .failure(.conflict) = await app.funnel.start(port: 7373) else {
        Issue.record("Funnel must not start while 443 is in use: \(config)")
        continue
      }
      guard case .success = await app.funnel.disable(port: 7373) else {
        Issue.record("There is nothing of ours to remove: \(config)")
        continue
      }
    }
    #expect(app.commandsThatChangeThings.isEmpty)
  }

  @Test func aPrivateRouteOnAnotherPortIsNeitherPublicNorInTheWay() {
    let config = #"{"TCP":{"9443":{"HTTPS":true}},"Web":{"my-mac.tail1234.ts.net:9443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:7373"}}}}}"#
    #expect(MCPTailscaleFunnel.state(serveConfig: config, hostname: Self.host, port: 7373)
      == .off(hostname: Self.host))
    // The same route opened to the internet is found.
    let opened = config.dropLast() + #","AllowFunnel":{"my-mac.tail1234.ts.net:9443":true}}"#
    #expect(MCPTailscaleFunnel.state(serveConfig: String(opened), hostname: Self.host, port: 7373)
      == .external(hostname: Self.host))
  }

  // MARK: - Host and Origin

  @Test func aNameWithAPortIsAcceptedOnExactlyThatPort() {
    for typed in ["my-mac.tail1234.ts.net:9443", " My-Mac.tail1234.ts.net.:9443 ",
                  "https://my-mac.tail1234.ts.net:9443",
                  "https://my-mac.tail1234.ts.net:9443/mcp"] {
      let policy = MCPHostPolicy(port: 7373, tailscaleHostname: typed)
      #expect(policy.allowsHost("my-mac.tail1234.ts.net:9443"), "\(typed)")
      #expect(policy.allowsHost("MY-MAC.tail1234.ts.net:9443"), "\(typed)")
      #expect(policy.allowsOrigin("https://my-mac.tail1234.ts.net:9443"), "\(typed)")
      for host in ["my-mac.tail1234.ts.net", "my-mac.tail1234.ts.net:443",
                   "my-mac.tail1234.ts.net:8443", "my-mac.tail1234.ts.net:7373",
                   "my-mac.tail1234.ts.net:94430", "my-mac.tail1234.ts.net:944",
                   "my-mac.tail1234.ts.net:+9443", "my-mac.tail1234.ts.net:09443",
                   "my-mac.tail1234.ts.net:", "my-mac.tail1234.ts.net:9443:9443",
                   "other.tail1234.ts.net:9443", "x.my-mac.tail1234.ts.net:9443",
                   "127.0.0.1:9443", "localhost:9443"] {
        #expect(!policy.allowsHost(host), "\(typed) must not let in \(host)")
      }
      for origin in ["https://my-mac.tail1234.ts.net", "https://my-mac.tail1234.ts.net:443",
                     "https://my-mac.tail1234.ts.net:8443",
                     "http://my-mac.tail1234.ts.net:9443",
                     "https://my-mac.tail1234.ts.net:9443/", "my-mac.tail1234.ts.net:9443",
                     "https://other.tail1234.ts.net:9443", "null"] {
        #expect(!policy.allowsOrigin(origin), "\(typed) must not let in \(origin)")
      }
      #expect(policy.allowsHost("127.0.0.1:7373"))
    }
  }

  @Test func aNameWithoutAPortMeans443AsBefore() {
    for typed in ["my-mac.tail1234.ts.net", "https://My-Mac.tail1234.ts.net/",
                  "http://my-mac.tail1234.ts.net", "my-mac.tail1234.ts.net/mcp",
                  "my-mac.tail1234.ts.net."] {
      let policy = MCPHostPolicy(port: 7373, tailscaleHostname: typed)
      for host in ["my-mac.tail1234.ts.net", "my-mac.tail1234.ts.net:443"] {
        #expect(policy.allowsHost(host), "\(typed)")
        #expect(policy.allowsOrigin("https://\(host)"), "\(typed)")
      }
      for port in [9443, 8443, 7373, 80] {
        #expect(!policy.allowsHost("my-mac.tail1234.ts.net:\(port)"), "\(typed) \(port)")
        #expect(!policy.allowsOrigin("https://my-mac.tail1234.ts.net:\(port)"),
                "\(typed) \(port)")
      }
    }
  }

  @Test func aPortThatIsNotOneIsInvalid() {
    for typed in ["my-mac.tail1234.ts.net:", "my-mac.tail1234.ts.net:0",
                  "my-mac.tail1234.ts.net:65536", "my-mac.tail1234.ts.net:94 43",
                  "my-mac.tail1234.ts.net:+9443", "my-mac.tail1234.ts.net:-1",
                  "my-mac.tail1234.ts.net:09443", "my-mac.tail1234.ts.net:*",
                  "my-mac.tail1234.ts.net:9443:1", "my-mac.tail1234.ts.net:９４４３",
                  // Serve has no https there, so the address shown would not work.
                  "http://my-mac.tail1234.ts.net:9443",
                  "localhost:9443", "127.0.0.1:9443x", "[::1]:9443", ":9443", "x:9443",
                  "me@my-mac.tail1234.ts.net:9443"] {
      let policy = MCPHostPolicy(port: 7373, tailscaleHostname: typed)
      #expect(policy == MCPHostPolicy(port: 7373, tailscaleHostname: nil), "\(typed)")
      #expect(!policy.allowsHost("my-mac.tail1234.ts.net:9443"), "\(typed)")
      #expect(!policy.allowsHost("my-mac.tail1234.ts.net"), "\(typed)")
    }
  }

  @Test func requestsThroughAPrivatePortStillNeedTheTokenAndNeverPassAsPublic() async throws {
    let server = try await MCPTestServer(tailscaleHostname: "\(Self.host):9443")
    let body = MCPTestServer.initialize
    let own = "\(Self.host):9443"
    #expect(await server.post(body, host: own)?.status == 200)
    #expect(await server.post(body, headers: [("Origin", "https://\(own)")], host: own)?
      .status == 200)
    #expect(await server.post(body, token: nil, host: own)?.status == 401)
    #expect(await server.post(body, token: "wwmcp_wrong", host: own)?.status == 401)
    #expect(await server.post(body, host: Self.host)?.status == 403)
    #expect(await server.post(body, headers: [("Origin", "https://\(Self.host)")], host: own)?
      .status == 403)
    let funnel = [(MCPRequestGate.funnelHeader, "?1")]
    #expect(await server.post(body, headers: funnel, host: own)?.status == 403)
    #expect(await server.post(body, headers: funnel, host: Self.host)?.status == 403)
  }
}

/// The same from Settings' controller.
@MainActor
struct MCPPrivateServeControllerTests {
  private static let host = FakeTailscale.hostname

  private func makeController(
    funnel: MCPTailscaleFunnel, savedHostname: String? = nil
  ) throws -> (MCPServerController, UserDefaults, () -> Void) {
    let suite = "WonderWhisperTests.MCPPrivateServe.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    if let savedHostname {
      defaults.set(savedHostname, forKey: MCPServerController.DefaultsKey.tailscaleHostname)
    }
    let store = try MCPTestMeetingStore()
    let controller = MCPServerController(defaults: defaults,
                                         tokenStore: MCPInMemoryTokenStore(),
                                         meetingsDirectory: { store.meetingsDirectory },
                                         funnel: funnel, useEphemeralPort: true)
    return (controller, defaults, {
      controller.shutdown()
      _ = store
      UserDefaults().removePersistentDomain(forName: suite)
    })
  }

  private func start(_ controller: MCPServerController) async {
    controller.setEnabled(true)
    for _ in 0..<300 where controller.status == .starting {
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(controller.status == .running(port: controller.port))
    await controller.waitForPublicAccessWork()
  }

  private func status(
    _ controller: MCPServerController, host: String, isPublic: Bool = false
  ) async -> Int? {
    let port = controller.port
    var headers = MCPTestServer.jsonHeaders
      + [("Authorization", "Bearer \(controller.token ?? "")")]
    if isPublic { headers.append((MCPRequestGate.funnelHeader, "?1")) }
    let raw = MCPRawHTTP.request(port: port, host: host, headers: headers,
                                 body: MCPTestServer.initialize)
    return await MCPRawHTTP.exchange(port: port, raw: raw)?.status
  }

  @Test func theAddressToCopyIncludesThePort() throws {
    let (controller, defaults, cleanUp) = try makeController(funnel: .disabled)
    defer { cleanUp() }
    let urls = [
      ("my-mac.tail1234.ts.net:9443", "https://my-mac.tail1234.ts.net:9443/mcp"),
      ("https://My-Mac.tail1234.ts.net:9443/mcp", "https://my-mac.tail1234.ts.net:9443/mcp"),
      ("my-mac.tail1234.ts.net", "https://my-mac.tail1234.ts.net/mcp"),
      ("my-mac.tail1234.ts.net:443", "https://my-mac.tail1234.ts.net/mcp")
    ]
    for (typed, url) in urls {
      controller.setTailscaleHostname(typed)
      #expect(controller.remoteURL == url)
      #expect(!controller.tailscaleHostnameIsInvalid)
      // Kept as typed, so an older version reads the same setting.
      #expect(defaults.string(forKey: MCPServerController.DefaultsKey.tailscaleHostname) == typed)
    }
    controller.setTailscaleHostname("my-mac.tail1234.ts.net:99999")
    #expect(controller.tailscaleHostnameIsInvalid)
    #expect(controller.remoteURL == nil)
  }

  @Test func aHostnameSavedByAnOlderVersionStillWorks() async throws {
    let app = try ScriptedTailscaleApp()
    let (controller, _, cleanUp) = try makeController(
      funnel: app.funnel, savedHostname: "https://My-Mac.tail1234.ts.net/"
    )
    defer { cleanUp() }
    await start(controller)
    #expect(controller.remoteURL == "https://my-mac.tail1234.ts.net/mcp")
    #expect(await status(controller, host: Self.host) == 200)
    #expect(await status(controller, host: "\(Self.host):443") == 200)
    #expect(await status(controller, host: "\(Self.host):9443") == 403)
  }

  @Test func aPrivateRouteBesideOtherAppsIsServedAndNothingIsChanged() async throws {
    let app = try ScriptedTailscaleApp()
    let (controller, _, cleanUp) = try makeController(funnel: app.funnel,
                                                      savedHostname: "\(Self.host):9443")
    defer { cleanUp() }
    // The route is there before the first check, as at a launch.
    let route = controller.$port.dropFirst().first().sink {
      app.answerServeStatus(with: ScriptedTailscaleApp.serveConfig(mcpPort: $0))
    }
    defer { route.cancel() }
    await start(controller)
    #expect(controller.publicAccess == .conflict(hostname: Self.host))
    #expect(controller.publicURL == nil)
    #expect(await status(controller, host: "\(Self.host):9443") == 200)
    #expect(await status(controller, host: Self.host) == 403)
    #expect(await status(controller, host: "\(Self.host):9443", isPublic: true) == 403)

    // Everything a user can do here leaves the routes as they are.
    controller.turnOnPublicAccess()
    await controller.waitForPublicAccessWork()
    #expect(controller.publicAccess == .conflict(hostname: Self.host))
    controller.turnOffPublicAccess()
    await controller.waitForPublicAccessWork()
    controller.refreshPublicAccess()
    await controller.waitForPublicAccessWork()
    #expect(controller.publicAccess == .conflict(hostname: Self.host))
    controller.restart()
    for _ in 0..<300 where controller.status != .running(port: controller.port) {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    await controller.waitForPublicAccessWork()
    #expect(await status(controller, host: "\(Self.host):9443") == 200)
    // Quitting has nothing to wait for or to warn about.
    #expect(controller.beginQuitShutdown() == nil)
    controller.setEnabled(false)
    await controller.waitForPublicAccessWork()
    #expect(app.commandsThatChangeThings.isEmpty)
  }

  @Test func publicAccessKeepsThePrivatePortWorking() async throws {
    let fake = FakeTailscale()
    let (controller, _, cleanUp) = try makeController(funnel: fake.funnel,
                                                      savedHostname: "\(Self.host):9443")
    defer { cleanUp() }
    await start(controller)
    controller.turnOnPublicAccess()
    await controller.waitForPublicAccessWork()
    #expect(controller.publicAccess == .on(hostname: Self.host))
    // Funnel is on 443; the private address keeps its own port.
    #expect(controller.tailscaleHostname == "\(Self.host):9443")
    #expect(controller.publicURL == "https://\(Self.host)/mcp")
    #expect(controller.remoteURL == "https://\(Self.host):9443/mcp")
    #expect(await status(controller, host: "\(Self.host):9443") == 200)
    #expect(await status(controller, host: Self.host, isPublic: true) == 200)
    // Only Funnel comes in on 443.
    #expect(await status(controller, host: Self.host) == 403)

    controller.turnOffPublicAccess()
    await controller.waitForPublicAccessWork()
    #expect(await status(controller, host: Self.host, isPublic: true) == 403)
    #expect(await status(controller, host: "\(Self.host):9443") == 200)
  }
}

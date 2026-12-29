import Foundation
@testable import WonderWhisper

/// A stand-in for the binary inside Tailscale's Mac app, run for real as a shell script by the
/// app's own process code. Like the real one it only acts as the command line when
/// `TAILSCALE_BE_CLI` is set; without it, it reports that the GUI failed to start. It answers
/// the status commands from two files, writes down every other command and changes nothing.
final class ScriptedTailscaleApp: MCPProcessRunning, @unchecked Sendable {
  static let guiFailure = "The Tailscale GUI failed to start: Cannot run Tailscale GUI. "
    + "Another instance is already running."

  private let folder: URL
  private var script: URL { folder.appendingPathComponent("Tailscale") }
  private var statusFile: URL { folder.appendingPathComponent("status") }
  private var serveFile: URL { folder.appendingPathComponent("serve") }
  private var otherCommands: URL { folder.appendingPathComponent("other-commands") }

  init() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("WW-Tailscale-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("""
      #!/bin/sh
      here=$(dirname "$0")
      if [ -z "$TAILSCALE_BE_CLI" ]; then
        echo "\(Self.guiFailure)"
        exit 0
      fi
      case "$*" in
        "status --json"*) cat "$here/status" ;;
        "funnel status --json") cat "$here/serve" ;;
        *) echo "$*" >> "$here/other-commands"; echo "not in this test"; exit 1 ;;
      esac
      """.utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    answerStatus(with: """
      {"BackendState":"Running","Self":{"DNSName":"\(FakeTailscale.hostname)."}}
      """)
    answerServeStatus(with: "{}")
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  var funnel: MCPTailscaleFunnel {
    MCPTailscaleFunnel(runner: self, startTimeout: 2,
                       isExecutable: { $0 == FakeTailscale.path })
  }

  func answerStatus(with text: String) { try? Data(text.utf8).write(to: statusFile) }
  func answerServeStatus(with text: String) { try? Data(text.utf8).write(to: serveFile) }

  /// Every command that wasn't a status check.
  var commandsThatChangeThings: [String] {
    ((try? String(contentsOf: otherCommands, encoding: .utf8)) ?? "")
      .split(separator: "\n").map(String.init)
  }

  func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval) async
    -> MCPProcessResult {
    await MCPSystemProcessRunner().run(script, arguments, timeout: timeout)
  }

  func launch(_ executable: URL, _ arguments: [String]) -> (any MCPRunningProcess)? {
    MCPSystemProcessRunner().launch(script, arguments)
  }

  /// Port 443 serves another app at `/mcp`, 8443 is in use, and a tailnet-only 9443 is the
  /// private way to the MCP server.
  static func serveConfig(mcpPort: Int) -> String {
    let host = FakeTailscale.hostname
    return """
      {
        "TCP": {"443": {"HTTPS": true}, "8443": {"HTTPS": true}, "9443": {"HTTPS": true}},
        "Web": {
          "\(host):443": {"Handlers": {"/mcp": {"Proxy": "http://127.0.0.1:4100"}}},
          "\(host):8443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:4200"}}},
          "\(host):9443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:\(mcpPort)"}}}
        }
      }
      """
  }
}

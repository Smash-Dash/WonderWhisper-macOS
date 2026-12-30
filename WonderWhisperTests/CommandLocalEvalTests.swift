import Foundation
import Testing
@testable import WonderWhisper

/// The scripted Command Mode sessions with the model inside the app. Free, and nothing leaves the
/// Mac, but it needs the real model.
struct CommandLocalEvalTests {
  private typealias Eval = CommandSessionEval
  private static let env = ProcessInfo.processInfo.environment

  @Test(
    .enabled(if: env["CLEANUP_MODEL_DIR"] != nil && env["WW_COMMAND_LOCAL_OUT"] != nil),
    .timeLimit(.minutes(60)))
  func runsTheScriptedSessionsOnThisMac() async throws {
    let model = URL(fileURLWithPath: try #require(Self.env["CLEANUP_MODEL_DIR"]))
    let folder = URL(fileURLWithPath: try #require(Self.env["WW_COMMAND_LOCAL_OUT"]))
    let runtime = LocalCleanupRuntime(directory: { model }, idleSeconds: { nil })
    let writer = CommandWriter(
      client: { _ in OpenRouterHTTPClient(apiKeyProvider: { nil }) }, runtime: runtime)
    let settings = CommandLLMSettings.resolve(
      CommandLLMPreferences(model: LocalCleanupModel.gemma.settingID, timeout: 120),
      dictationModel: "", dictationTimeout: 0)
    let write: Eval.Write = { try await writer.write($0, settings: settings, onText: $1) }
    let known = Eval.cases + Eval.instructionCases + Eval.memoryCases + Eval.contextCases
    let chosen = Self.env["WW_COMMAND_LOCAL_SET"] == "fresh" ? Eval.freshCases : known
    var turns: [Eval.Turn] = []
    for script in chosen {
      turns += await Eval.run(
        script, arm: .edits, model: "gemma-4-e4b", search: Eval.cannedSearch, write: write)
    }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(turns).write(to: folder.appendingPathComponent("turns.json"))
    try Eval.report(turns).write(
      to: folder.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
  }
}

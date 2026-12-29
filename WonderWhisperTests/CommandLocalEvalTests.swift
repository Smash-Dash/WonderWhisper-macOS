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
    let rules = try Self.env["WW_COMMAND_LOCAL_RULES"].map { try TrialRules(file: $0) }
    let runtime = LocalCleanupRuntime(directory: { model }, idleSeconds: { nil })
    let write: Eval.Write = { messages, onText in
      let sent = rules?.applied(to: messages) ?? messages
      let text = try await runtime.answer(CommandLocalPrompt.text(sent), timeout: 120).text
      let whole = rules?.completed(text, to: messages) ?? text
      onText(whole)
      return whole
    }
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

/// Rules under trial, read from a file: the system text, then hints that go after the turn.
private struct TrialRules: Sendable {
  private let parts: [String: String]

  init(file: String) throws {
    var parts: [String: String] = [:]
    let text = try String(contentsOfFile: file, encoding: .utf8)
    for part in text.components(separatedBy: "\n=== ").dropFirst() {
      guard let end = part.firstIndex(of: "\n") else { continue }
      parts[String(part[..<end])] = String(part[part.index(after: end)...])
        .trimmingCharacters(in: .newlines)
    }
    self.parts = parts
  }

  func applied(to messages: [CommandPrompt.Message]) -> [CommandPrompt.Message] {
    var sent = messages
    let full = CommandPrompt.messages(
      context: CommandContext(), customRules: nil, exchanges: []
    ).first?.text ?? ""
    sent[0] = .init(role: .system, text: (parts["system"] ?? "") + messages[0].text.dropFirst(full.count))
    guard let index = messages.lastIndex(where: { $0.role == .user && $0.text.contains("<TURN>") }) else {
      return sent
    }
    let cue = CommandSpokenCue(turns: [Self.turn(in: messages[index].text)])
    var hints = [messages[index].text.contains("<CURRENT_DRAFT") ? "draft" : "nodraft"]
    let said = CommandSpokenCue.plain(Self.turn(in: messages[index].text))
    let all = messages.map(\.text).joined()
    let isNew = hints == ["nodraft"]
    if isNew, all.contains("<MEMORIES>\n") || isNew && all.contains("<USER_RULES>\n") { hints.append("rules") }
    let isSpellingSet = messages.contains {
      $0.text.contains("<MEMORIES>\n") && $0.text.range(of: "spelling", options: .caseInsensitive) != nil
    }
    if !isSpellingSet {
      hints.append("spelling")
    } else if all.range(of: "American spelling") != nil {
      hints.append("american")
    }
    if cue.asksForLookup { hints.append("lookup") } else if said.contains(" gap ") { hints.append("gap") }
    if cue.asksForLookup, [" my ", " our "].contains(where: said.contains) { hints.append("private") }
    if !cue.asksForLookup, Self.isLater(cue) { hints.append("remember") }
    if messages[index].text.contains("<LOCKED_PHRASES>\n"), cue.allowsChange {
      hints.append("unlock")
    } else if cue.mayAskToKeep, messages[index].text.contains("<CURRENT_DRAFT") {
      hints.append("lock")
    }
    let turn = Self.turn(in: messages[index].text)
    let lines = Self.named(turn, in: Self.draft(in: messages[index].text))
      + hints.compactMap { parts[$0] }.filter { !$0.isEmpty }
    var asked = messages[index].text
    if cue.allowsChange {
      asked = asked.replacing(#/<LOCKED_PHRASES>\n(?:.*\n)+?</LOCKED_PHRASES>\n/#, with: "")
    }
    sent[index] = .init(role: .user, text: ([asked] + lines).joined(separator: "\n"))
    return sent
  }

  func completed(_ answer: String, to messages: [CommandPrompt.Message]) -> String {
    let last = messages.last { $0.role == .user && $0.text.contains("<TURN>") }?.text ?? ""
    return CommandLocalAnswer(draft: Self.draft(in: last), spoken: Self.turn(in: last), locks: Self.locks(in: last)).repaired(answer)
  }

  private static func locks(in text: String) -> [String] {
    guard let match = text.firstMatch(of: #/<LOCKED_PHRASES>\n((?:.*\n)+?)</LOCKED_PHRASES>/#) else {
      return []
    }
    return match.output.1.split(separator: "\n").map(String.init)
  }

  /// The labelled draft of a message, without its labels.
  private static func draft(in text: String) -> String? {
    guard let tag = text.range(of: #"<CURRENT_DRAFT[^>]*>\n"#, options: .regularExpression),
          let end = text.range(of: "\n</CURRENT_DRAFT>", range: tag.upperBound..<text.endIndex)
    else { return nil }
    return CommandPrompt.tags.unescaping(String(text[tag.upperBound..<end.lowerBound]))
      .replacingOccurrences(of: #"(?m)^\[b\d+\] "#, with: "", options: .regularExpression)
  }

  /// "Step two" with the label of that line, which the model mixes up with the number.
  private static func named(_ turn: String, in draft: String?) -> [String] {
    guard let draft else { return [] }
    let lines = CommandDraftBlocks(draft).blocks.map(\.text)
    let steps = lines.indices.filter {
      lines[$0].range(of: #"^\s*(\d+[.)]|[-*•])\s"#, options: .regularExpression) != nil
    }
    let words = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
    let order = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
    let plain = CommandSpokenCue.plain(turn)
    var found: [String] = []
    for index in words.indices {
      let number = "(?:\(words[index])|\(index + 1))"
      for (kind, places) in [("(?:step|point|item|bullet|one|task)", steps), ("(?:line|paragraph)", Array(lines.indices))]
      where index < places.count {
        let said = "(?:\(kind) \(number)|\(order[index]) \(kind))"
        if let match = plain.range(of: " \(said) ", options: .regularExpression) {
          found.append("\"\(plain[match].trimmingCharacters(in: .whitespaces))\" is block b\(places[index] + 1).")
        }
      }
    }
    return found
  }

  private static func isLater(_ cue: CommandSpokenCue) -> Bool {
    ["always", "never", "remember", "from now on"].contains(where: cue.names)
  }

  private static func turn(in text: String) -> String {
    guard let start = text.range(of: "<TURN>\n", options: .backwards),
          let end = text.range(of: "\n</TURN>", range: start.upperBound..<text.endIndex)
    else { return "" }
    return String(text[start.upperBound..<end.lowerBound])
  }
}

enum CommandLocalPrompt {
  static func text(_ messages: [CommandPrompt.Message]) -> LocalCleanupPromptText {
    let turns = messages.map { message in
      let role = message.role == .assistant ? "model" : message.role.rawValue
      return "<|turn>\(role)\n\(message.text)<turn|>\n"
    }
    return LocalCleanupPromptText(
      conversation: "<bos>" + turns.joined() + "<|turn>model\n",
      dictation: messages.last { $0.role == .user }?.text ?? "", maxTokens: 2_000)
  }
}

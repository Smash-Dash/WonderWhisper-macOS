import Foundation
import os
@testable import WonderWhisper

/// Runs scripted sessions through the real prompt, session and resolver, with any writer. Each
/// case runs twice: once as the app works (edits to blocks), once asking for the whole text with
/// every turn and using it as it comes, which is what Command Mode did before block edits.
enum CommandSessionEval {
  enum Arm: String, CaseIterable, Codable, Sendable {
    case edits
    case whole
  }

  struct Check: Sendable {
    let name: String
    let passes: @Sendable (_ before: String, _ after: String, _ session: CommandSession) -> Bool
  }

  enum Step: Sendable {
    case says(String, [Check])
    case goesBack
    case types(@Sendable (String) -> String)
  }

  struct Case: Sendable {
    let name: String
    var context = CommandContext()
    var selection: String?
    let steps: [Step]
  }

  struct Turn: Codable, Sendable {
    let model: String
    let arm: Arm
    let name: String
    let turn: Int
    let run: Int
    /// Characters of the draft the turn started from.
    let draftSize: Int
    var firstText: Double?
    var ready: Double?
    /// Characters the model wrote, over all tries.
    var written = 0
    var tries = 0
    var form: String?
    var problem: String?
    var failedChecks: [String] = []
    var draft = ""

    var passes: Bool { problem == nil && failedChecks.isEmpty }
  }

  typealias Write = @Sendable (
    [CommandPrompt.Message], @escaping @Sendable (String) -> Void
  ) async throws -> String

  static func run(
    _ script: Case, arm: Arm, model: String = "", run: Int = 0, write: Write
  ) async -> [Turn] {
    var session = CommandSession()
    if let selection = script.selection { session.setSelection(selection) }
    var results: [Turn] = []
    for step in script.steps {
      switch step {
      case .goesBack: session.undo()
      case .types(let change): session.edit(change(session.draft ?? ""))
      case .says(let words, let checks):
        if session.state != .listening { _ = session.beginTurn() }
        let before = session.draft ?? ""
        var turn = Turn(
          model: model, arm: arm, name: script.name, turn: results.count + 1, run: run,
          draftSize: before.count
        )
        if let ticket = session.receiveTranscript(words, turn: session.currentTurn) {
          await answer(
            ticket, in: &session, context: script.context, arm: arm, result: &turn, write: write
          )
        } else {
          turn.problem = "the session took no words"
        }
        turn.draft = session.draft ?? ""
        turn.failedChecks = checks
          .filter { !$0.passes(before, turn.draft, session) }.map(\.name)
        results.append(turn)
      }
    }
    return results
  }

  private static func answer(
    _ ticket: CommandTicket, in session: inout CommandSession, context: CommandContext, arm: Arm,
    result: inout Turn, write: Write
  ) async {
    guard let exchange = session.exchanges.last else { return }
    let resolver = CommandAnswerResolver(exchange)
    var messages = CommandPrompt.messages(
      context: context, customRules: nil, exchanges: session.exchanges
    )
    if arm == .whole, exchange.start != nil, let last = messages.popLast() {
      messages.append(CommandPrompt.Message(
        role: last.role, text: last.text + "\n" + CommandPrompt.wholeTextHint
      ))
    }
    let started = DictationClock.now()
    let firstText = OSAllocatedUnfairLock<Double?>(initialState: nil)
    func ask(_ messages: [CommandPrompt.Message]) async throws -> String {
      result.tries += 1
      let raw = try await write(messages) { text in
        guard firstText.withLock({ $0 == nil }), hasText(text, arm: arm, resolver: resolver) else {
          return
        }
        let now = DictationClock.now()
        firstText.withLock { $0 = $0 ?? now - started }
      }
      result.written += raw.count
      return raw
    }
    do {
      let raw = try await ask(messages)
      let answer: CommandAnswer
      switch arm {
      case .whole: answer = try asWritten(raw, exchange: exchange, resolver: resolver)
      case .edits:
        do {
          answer = try resolver.answer(in: raw)
        } catch let refusal as CommandAnswerResolver.Refusal {
          guard let second = resolver.forSecondTry(after: refusal, to: raw),
                session.writeAgain(ticket: ticket) else { throw refusal }
          answer = try second.answer(
            in: try await ask(CommandPrompt.correcting(
              raw, refused: refusal, hasDraft: second.hasDraft, in: messages
            ))
          )
        }
      }
      if case .edits = answer.form { result.form = "edits" } else { result.form = "whole" }
      session.receiveAnswer(answer, ticket: ticket)
      result.ready = DictationClock.now() - started
    } catch let refusal as CommandAnswerResolver.Refusal {
      result.problem = refusal.name
      session.refuseAnswer(refusal, ticket: ticket)
    } catch {
      // The type only: an error of the connection may quote the request.
      result.problem = "request failed (\(type(of: error)))"
      session.writingFailed(ticket: ticket)
    }
    result.firstText = firstText.withLock { $0 }
  }

  private static func hasText(
    _ raw: String, arm: Arm, resolver: CommandAnswerResolver
  ) -> Bool {
    switch arm {
    case .edits: return resolver.partial(of: raw)?.text.isEmpty == false
    case .whole: return CommandAnswerParser.parts(of: raw).draft?.isEmpty == false
    }
  }

  /// The model's own text with nothing put back or refused.
  private static func asWritten(
    _ raw: String, exchange: CommandExchange, resolver: CommandAnswerResolver
  ) throws -> CommandAnswer {
    let parts = CommandAnswerParser.parts(of: raw)
    guard let draft = parts.draft ?? parts.plainText else {
      throw CommandAnswerResolver.Refusal.unusable
    }
    let checked = try? resolver.answer(in: raw)
    return CommandAnswer(
      reading: parts.reading,
      draft: CommandDraftBlocks(exchange.start ?? "").withoutNumbers(draft),
      lookup: parts.lookup, locks: checked?.locks ?? [], releases: checked?.releases ?? []
    )
  }

  // MARK: - Report

  static func report(_ turns: [Turn]) -> String {
    var lines = ["# Command Mode session eval", ""]
    for model in Set(turns.map(\.model)).sorted() {
      lines += [
        "## \(model)", "",
        "| Turns | Arm | Passed | First text (median) | Ready (median) | Characters written |",
        "|---|---|---|---|---|---|"
      ]
      let groups: [(String, (Turn) -> Bool)] = [
        ("First draft", { $0.draftSize == 0 }),
        ("Short draft", { (1..<longDraft).contains($0.draftSize) }),
        ("Long draft", { $0.draftSize >= longDraft })
      ]
      for (title, belongs) in groups {
        for arm in Arm.allCases {
          let group = turns.filter { $0.model == model && $0.arm == arm && belongs($0) }
          guard !group.isEmpty else { continue }
          let written = median(group.map { Double($0.written) }).map { String(Int($0)) } ?? "-"
          lines.append(
            "| \(title) | \(arm.rawValue) | \(group.filter(\.passes).count)/\(group.count) | "
              + "\(seconds(group.compactMap(\.firstText))) | "
              + "\(seconds(group.compactMap(\.ready))) | \(written) |"
          )
        }
      }
      lines.append("")
      for turn in turns where turn.model == model && !turn.passes {
        let reasons = [turn.problem].compactMap { $0 } + turn.failedChecks
        lines.append(
          "- \(turn.arm.rawValue), \(turn.name), turn \(turn.turn), run \(turn.run + 1): "
            + reasons.joined(separator: "; ")
        )
      }
      lines.append("")
    }
    return lines.joined(separator: "\n")
  }

  /// From here on a draft counts as long.
  static let longDraft = 1_000

  private static func seconds(_ values: [Double]) -> String {
    median(values).map { String(format: "%.2f s", $0) } ?? "-"
  }

  private static func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let middle = sorted.count / 2
    return sorted.count.isMultiple(of: 2)
      ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
  }
}

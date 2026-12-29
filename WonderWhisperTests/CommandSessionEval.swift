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
    /// What was read around the field, as the app would have added it.
    var references: [CommandReference] = []
    var memories: [String] = []
    /// The user's own Command rules.
    var customRules: String?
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
    /// Characters sent to it, over all tries.
    var sent = 0
    var tries = 0
    /// Its answers as they came, one for each try.
    var raw: [String] = []
    /// Why it was asked again.
    var askedAgain: String?
    var form: String?
    var problem: String?
    var failedChecks: [String] = []
    var draft = ""
    /// The facts the answer left open, in the words of the model.
    var gaps: [String] = []
    /// The words a search was made with, how long it took, and when the draft had its fact, both
    /// from the moment the request was sent.
    var searched: String?
    var search: Double?
    var filled: Double?
    var sources: [String] = []

    var passes: Bool { problem == nil && failedChecks.isEmpty }
  }

  typealias Write = @Sendable (
    [CommandPrompt.Message], @escaping @Sendable (String) -> Void
  ) async throws -> String

  typealias Search = @Sendable (_ words: String) async throws -> CommandLookupOutcome

  static func run(
    _ script: Case, arm: Arm, model: String = "", run: Int = 0,
    search: @escaping Search = { _ in .notFound }, write: Write
  ) async -> [Turn] {
    var session = CommandSession()
    if let selection = script.selection { session.setSelection(selection) }
    script.references.forEach { session.add($0) }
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
            ticket, in: &session, script: script, arm: arm, result: &turn, search: search,
            write: write
          )
        } else {
          turn.problem = "the session took no words"
        }
        turn.draft = session.draft ?? ""
        turn.failedChecks = checks
          .filter { !$0.passes(before, turn.draft, session) }.map(\.name)
        if turn.draft.contains(#/\[b\d+\] /#) { turn.failedChecks.append("has no block labels") }
        results.append(turn)
      }
    }
    return results
  }

  private static func answer(
    _ ticket: CommandTicket, in session: inout CommandSession, script: Case, arm: Arm,
    result: inout Turn, search: @escaping Search, write: Write
  ) async {
    guard let exchange = session.exchanges.last else { return }
    let resolver = CommandAnswerResolver(exchange)
    var messages = CommandPrompt.messages(
      context: script.context, customRules: script.customRules, memories: script.memories,
      references: session.references, exchanges: session.exchanges
    )
    let lookup = OSAllocatedUnfairLock<Lookup?>(initialState: nil)
    /// Like the app: as soon as the gap is there, and once.
    @Sendable func lookUp(_ gap: String?) {
      guard let gap else { return }
      let words = CommandLookupQuery.words(of: gap)
      lookup.withLock { running in
        if let search = running {
          guard search.isCarriedOver else { return }
          if CommandGap.isSame(search.words, as: words) {
            running?.isCarriedOver = false
            return
          }
          search.task.cancel()
        }
        running = Lookup(gap: gap, words: words, task: Task {
          let started = DictationClock.now()
          let outcome = (try? await search(words)) ?? .failed
          return (outcome, DictationClock.now() - started)
        })
      }
    }
    if arm == .whole, exchange.start != nil, let last = messages.popLast() {
      messages.append(CommandPrompt.Message(
        role: last.role, text: last.text + "\n" + CommandPrompt.wholeTextHint
      ))
    }
    let started = DictationClock.now()
    let firstText = OSAllocatedUnfairLock<Double?>(initialState: nil)
    func ask(_ messages: [CommandPrompt.Message]) async throws -> String {
      result.tries += 1
      result.sent += messages.reduce(0) { $0 + $1.text.count }
      let raw = try await write(messages) { text in
        lookUp(resolver.gapToSearch(in: text))
        guard firstText.withLock({ $0 == nil }), hasText(text, arm: arm, resolver: resolver) else {
          return
        }
        let now = DictationClock.now()
        firstText.withLock { $0 = $0 ?? now - started }
      }
      result.written += raw.count
      result.raw.append(raw)
      lookUp(resolver.gapToSearch(in: raw))
      return raw
    }
    do {
      let raw = try await ask(messages)
      let answer: CommandAnswer
      switch arm {
      case .whole: answer = try asWritten(raw, exchange: exchange, resolver: resolver)
      case .edits:
        // As `CommandModeController` does it.
        let slips = CommandAnswerCheck(exchange, messages: messages)
        do {
          let first = try resolver.answer(in: raw)
          try slips.check(first)
          answer = first
        } catch where error is CommandAnswerResolver.Refusal || error is CommandAnswerSlip {
          let refusal = error as? CommandAnswerResolver.Refusal ?? .unusable
          let slip = error as? CommandAnswerSlip
          result.askedAgain = slip?.name ?? refusal.name
          let next = slip.map {
            resolver.forSecondTry(afterSlipIn: raw, isScopeInDoubt: $0.isScopeInDoubt)
          } ?? resolver.forSecondTry(after: refusal, to: raw)
          guard let second = next, session.writeAgain(ticket: ticket) else { throw refusal }
          lookup.withLock { $0?.isCarriedOver = true }
          answer = try second.answer(in: try await ask(
            slip?.correcting(raw, in: messages) ?? CommandPrompt.correcting(
              raw, refused: refusal, hasDraft: second.hasDraft, in: messages
            )
          ))
        }
      }
      if case .edits = answer.form { result.form = "edits" } else { result.form = "whole" }
      if let running = lookup.withLock({ $0 }) {
        _ = session.beginLookup(for: ticket, gap: running.gap)
      }
      session.receiveAnswer(answer, ticket: ticket)
      result.ready = DictationClock.now() - started
      result.gaps = CommandGap.allNew(in: session.draft ?? "", since: exchange.start)
        .map(CommandLookupQuery.words(of:))
      if session.lookup == nil,
         let gap = session.writtenGaps.first(where: { resolver.startsByItself($0.text) }) {
        lookup.withLock { $0?.isCarriedOver = true }
        lookUp(gap.text)
        _ = session.beginLookup(for: gap)
      }
      if let begun = session.lookup, let running = lookup.withLock({ $0 }) {
        result.searched = running.words
        let (outcome, seconds) = await running.task.value
        session.finishLookup(outcome, id: begun.id)
        result.search = seconds
        if case .found = session.lookup?.state { result.filled = DictationClock.now() - started }
        result.sources = session.sources.map(\.url.absoluteString)
      }
    } catch let refusal as CommandAnswerResolver.Refusal {
      result.problem = refusal.name
      if arm == .whole, result.raw.last?.contains("<EDIT") == true {
        // Says nothing about writing the whole text: the model did not do it.
        result.problem = "answered with edits"
      }
      session.refuseAnswer(refusal, ticket: ticket)
    } catch let slip as CommandAnswerSlip {
      result.problem = slip.name
      session.refuseAnswer(.unusable, ticket: ticket)
    } catch {
      // The kind only, with the status: an error of the connection may quote the request.
      let kind = (error as? ProviderError)?.logCategory ?? "\(type(of: error))"
      result.problem = "request failed (\(kind))"
      session.writingFailed(ticket: ticket)
    }
    result.firstText = firstText.withLock { $0 }
  }

  private struct Lookup: Sendable {
    let gap: String
    let words: String
    let task: Task<(CommandLookupOutcome, Double), Never>
    var isCarriedOver = false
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
      draft: CommandDraftBlocks(exchange.start ?? "").withoutLabels(draft),
      locks: checked?.locks ?? [], releases: checked?.releases ?? []
    )
  }

  // MARK: - Report

  static func report(_ turns: [Turn]) -> String {
    var lines = ["# Command Mode session eval", ""]
    for model in Set(turns.map(\.model)).sorted() {
      lines += [
        "## \(model)", "",
        "| Turns | Arm | Passed | First text (median, 95%) | Ready (median, 95%) | "
          + "Characters written |",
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
              + "\(range(group.compactMap(\.firstText))) | "
              + "\(range(group.compactMap(\.ready))) | \(written) |"
          )
        }
      }
      let all = turns.filter { $0.model == model }
      lines += [
        "", "Requests: \(all.reduce(0) { $0 + $1.tries }), of them "
          + "\(all.filter { $0.tries > 1 }.count) second tries. Characters sent "
          + "\(all.reduce(0) { $0 + $1.sent }), written \(all.reduce(0) { $0 + $1.written }).", ""
      ]
      for turn in all where turn.askedAgain != nil {
        lines.append(
          "- asked again (\(turn.askedAgain ?? "")): \(turn.name), turn \(turn.turn), "
            + "run \(turn.run + 1), \(turn.passes ? "passed" : "failed")"
        )
      }
      if all.contains(where: { $0.askedAgain != nil }) { lines.append("") }
      let open = all.filter { !$0.gaps.isEmpty }
      if !open.isEmpty {
        lines.append(
          "Turns that lacked a fact: \(open.count), of them "
            + "\(open.filter { $0.searched != nil }.count) searched by themselves. The others wait "
            + "for a click:"
        )
        for turn in open where turn.searched == nil {
          lines.append(
            "- \(turn.name), run \(turn.run + 1): “\(turn.gaps.joined(separator: "”, “"))”"
          )
        }
        lines.append("")
      }
      let searches = turns.filter { $0.model == model && $0.searched != nil }
      if !searches.isEmpty {
        lines.append(
          "Lookups: \(searches.filter { $0.filled != nil }.count)/\(searches.count) filled, "
            + "search \(seconds(searches.compactMap(\.search))), "
            + "draft filled \(seconds(searches.compactMap(\.filled))) (medians)"
        )
        for turn in searches {
          lines.append(
            "- \(turn.name), run \(turn.run + 1): searched “\(turn.searched ?? "")”, sources "
              + (turn.sources.isEmpty ? "none" : turn.sources.joined(separator: ", "))
          )
        }
        lines.append("")
      }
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

  /// The median, and what 95 of 100 stay under.
  private static func range(_ values: [Double]) -> String {
    guard !values.isEmpty else { return "-" }
    let sorted = values.sorted()
    let high = sorted[Int((Double(sorted.count) * 0.95).rounded(.up)) - 1]
    return seconds(values) + String(format: ", %.2f s", high)
  }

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

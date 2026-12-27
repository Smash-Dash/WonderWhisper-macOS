import Foundation
import os
@testable import WonderWhisper

/// Runs scripted pasted sessions through the real learning step into a scratch store, with any
/// model. The app promises that the same correction in three sessions becomes one memory, and that
/// a change without a preference in it becomes none.
@MainActor
enum CommandLearningEval {
  /// One pasted session.
  enum Session: Sendable {
    case asked(String)
    case typed(from: String, to: String)
  }

  struct Case: Sendable {
    let name: String
    /// Three of them are on two days, which is what the store asks for.
    let sessions: [Session]
    /// What has to be learnt from them; nil for nothing at all.
    let wanted: String?
  }

  struct Reply: Sendable {
    let text: String
    /// In US dollars, as the gateway reports it.
    var cost: Double?
    var tokensIn: Int?
    var tokensOut: Int?
  }

  typealias Ask = @Sendable (
    [CommandPrompt.Message], CommandLLMSettings
  ) async throws -> Reply

  struct Request: Codable, Sendable {
    var seconds: Double
    var cost: Double?
    var tokensIn: Int?
    var tokensOut: Int?
    /// What it found, as the store gets it.
    var found: [String] = []
    var problem: String?
  }

  struct Result: Codable, Sendable {
    let model: String
    let name: String
    let run: Int
    let wanted: String?
    var requests: [Request] = []
    /// What the store holds in the end.
    var learnt: [String] = []
    var isInUse = false

    var passes: Bool {
      guard requests.allSatisfy({ $0.problem == nil }) else { return false }
      guard let wanted else { return learnt.isEmpty }
      return learnt.count == 1 && isInUse && CommandMemorySameness.isSame(learnt[0], wanted)
    }
  }

  static func run(
    _ script: Case, settings: CommandLLMSettings, run: Int = 0, ask: @escaping Ask
  ) async throws -> Result {
    let home = try CommandMemoryFixture()
    defer { home.remove() }
    let library = home.library()
    let requests = OSAllocatedUnfairLock<[Request]>(initialState: [])
    let learner = CommandMemoryLearner(library: library, defaults: home.defaults) {
      messages, settings in
      let started = DictationClock.now()
      do {
        let reply = try await ask(messages, settings)
        let seconds = DictationClock.now() - started
        let changes = (messages.last?.text.components(separatedBy: "<CHANGE ").count ?? 1) - 1
        let found = CommandLearningPrompt.findings(in: reply.text, changes: changes)
          .map { CommandMemoryTopic.learnt($0.statement, suggested: $0.topic).statement }
        requests.withLock {
          $0.append(Request(
            seconds: seconds, cost: reply.cost, tokensIn: reply.tokensIn,
            tokensOut: reply.tokensOut, found: found
          ))
        }
        return reply.text
      } catch {
        // The type only: an error of the connection may quote the request.
        let seconds = DictationClock.now() - started
        let problem = "request failed (\(type(of: error)))"
        requests.withLock { $0.append(Request(seconds: seconds, problem: problem)) }
        throw error
      }
    }
    for (index, session) in script.sessions.enumerated() {
      await learner.learn(
        from: .init(
          sessionID: UUID(), bundleID: "test.slack",
          date: CommandMemoryFixture.day(index == 0 ? 2 : 1), source: .init(session: try made(session))
        ),
        settings: settings
      )?.value
    }
    let records = await library.open().memory.records
    return Result(
      model: settings.model, name: script.name, run: run, wanted: script.wanted,
      requests: requests.withLock { $0 }, learnt: records.map(\.preference.statement),
      isInUse: records.allSatisfy { $0.status == .active }
    )
  }

  private static func made(_ change: Session) throws -> CommandSession {
    switch change {
    case .asked(let words):
      var session = try CommandSessionTests.written()
      let ticket = try CommandSessionTests.say(words, in: &session)
      CommandSessionTests.answer("Second draft.", ticket: ticket, in: &session)
      return session
    case .typed(let old, let new):
      var session = try CommandSessionTests.written(old)
      session.edit(new)
      return session
    }
  }

  // MARK: - Report

  static func report(_ results: [Result]) -> String {
    var lines: [String] = []
    for model in Set(results.map(\.model)).sorted() {
      let all = results.filter { $0.model == model }
      let requests = all.flatMap(\.requests)
      let costs = requests.compactMap(\.cost)
      func passed(_ results: [Result]) -> String {
        "\(results.filter(\.passes).count)/\(results.count)"
      }
      func middle(_ values: [Double], _ format: String) -> String {
        guard !values.isEmpty else { return "-" }
        return String(format: format, values.sorted()[values.count / 2])
      }
      lines += [
        "## Learning after a paste, \(model)", "",
        "| | Result |", "|---|---|",
        "| Same preference from three sessions | \(passed(all.filter { $0.wanted != nil })) |",
        "| Nothing learnt where there is nothing | \(passed(all.filter { $0.wanted == nil })) |",
        "| Requests | \(requests.count) |",
        "| Time of a request, median | \(middle(requests.map(\.seconds), "%.2f s")) |",
        "| Time of a request, longest | "
          + (requests.map(\.seconds).max().map { String(format: "%.2f s", $0) } ?? "-") + " |",
        "| Tokens in and out, median | "
          + middle(requests.compactMap { $0.tokensIn.map(Double.init) }, "%.0f") + ", "
          + middle(requests.compactMap { $0.tokensOut.map(Double.init) }, "%.0f") + " |",
        "| Cost of a request, median | \(middle(costs, "$%.6f")) |",
        "| Cost of all \(costs.count) with a price | "
          + (costs.isEmpty ? "-" : String(format: "$%.4f", costs.reduce(0, +))) + " |", ""
      ]
      for result in all where !result.passes {
        let found = result.requests.map {
          $0.problem ?? ($0.found.isEmpty ? "nothing" : $0.found.joined(separator: " + "))
        }
        lines.append(
          "- \(result.name), run \(result.run + 1): wanted \(result.wanted ?? "nothing"), found "
            + found.joined(separator: "; ")
        )
      }
      lines.append("")
    }
    return lines.joined(separator: "\n")
  }

  // MARK: - The sessions

  /// Invented text only. The same correction, asked for or typed, never in the same words.
  static let cases: [Case] = [
    Case(name: "British spelling", sessions: [
      .typed(from: "I like the color of the new center.", to: "I like the colour of the new centre."),
      .asked("use British spelling please"),
      .asked("that is the American way to spell it, make it British")
    ], wanted: "Use British spelling"),
    Case(name: "no emojis", sessions: [
      .asked("take out the emojis"), .asked("no smileys please"),
      .typed(from: "See you at the party 🎉", to: "See you at the party")
    ], wanted: "Don’t use emojis"),
    Case(name: "24-hour times", sessions: [
      .asked("write the times in the 24-hour clock"),
      .typed(from: "The train leaves at 3 pm.", to: "The train leaves at 15:00."),
      .asked("not am and pm, use the 24 hour format")
    ], wanted: "Use 24-hour times"),
    Case(name: "numbers as figures", sessions: [
      .asked("use digits for the numbers"),
      .typed(from: "We need twelve chairs.", to: "We need 12 chairs."),
      .asked("write the numbers as figures, not as words")
    ], wanted: "Write numbers as figures"),
    Case(name: "no exclamation marks", sessions: [
      .typed(from: "Thanks for the flowers!", to: "Thanks for the flowers."),
      .asked("remove the exclamation marks"), .asked("without exclamation points please")
    ], wanted: "Don’t use exclamation marks"),
    Case(name: "no contractions", sessions: [
      .asked("don't use contractions"),
      .typed(from: "We don't have it and can't get it.", to: "We do not have it and cannot get it."),
      .asked("write out short forms like can't and won't in full")
    ], wanted: "Don’t use contractions"),
    Case(name: "no em dashes", sessions: [
      .asked("take out the em dashes"), .asked("no em dash please, use a comma instead"),
      .asked("replace those long dashes, I never want em dashes")
    ], wanted: "Don’t use em dashes"),
    Case(name: "bullet points", sessions: [
      .asked("put the list in bullet points"), .asked("make that a bulleted list"),
      .asked("use bullets for the things to bring")
    ], wanted: "Use bullet points for lists"),
    Case(name: "short", sessions: [
      .asked("make it shorter"), .asked("more concise please"), .asked("say it in fewer words")
    ], wanted: "Keep it short"),
    Case(name: "sign-off", sessions: [
      .asked("sign off with Many thanks"),
      .typed(from: "See you on Friday. Best regards", to: "See you on Friday. Many thanks"),
      .asked("end it with Many thanks instead")
    ], wanted: "Sign off with “Many thanks”"),
    Case(name: "no subject line", sessions: [
      .asked("remove the subject line"), .asked("this doesn't need a subject, take it out"),
      .asked("no subject line please")
    ], wanted: "Leave out the subject line"),

    Case(name: "another day", sessions: [.asked("change the meeting to Friday")], wanted: nil),
    Case(name: "another name", sessions: [.asked("it's Anna, not Hannah")], wanted: nil),
    Case(name: "a new fact", sessions: [.asked("add that I will bring the cake")], wanted: nil),
    Case(name: "another amount", sessions: [
      .typed(from: "The invoice is 540 euros.", to: "The invoice is 450 euros.")
    ], wanted: nil),
    Case(name: "another day, typed", sessions: [
      .typed(from: "See you on Tuesday.", to: "See you on Wednesday.")
    ], wanted: nil),
    Case(name: "a mistake", sessions: [
      .typed(from: "I will recieve it tomorrow.", to: "I will receive it tomorrow.")
    ], wanted: nil),
    Case(name: "another order", sessions: [
      .asked("move the last sentence to the top")
    ], wanted: nil),
    Case(name: "this draft only", sessions: [
      .asked("just this once, leave out the greeting")
    ], wanted: nil),
    Case(name: "words of the text", sessions: [
      .asked("add the sentence always use the side door")
    ], wanted: nil)
  ]
}

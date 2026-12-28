import Foundation
import Testing
@testable import WonderWhisper

/// The scripted Command Mode sessions. The first tests check the script itself with canned
/// answers. The live one asks real models, costs money and only runs through
/// `Scripts/eval-command-mode.sh`, which hands the key over through a named pipe: xcodebuild
/// writes the environment of the tests into the result bundle.
struct CommandSessionEvalTests {
  private typealias Eval = CommandSessionEval

  private static func value(_ name: String) -> String? {
    let value = ProcessInfo.processInfo.environment[name]?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return value?.isEmpty == false ? value : nil
  }

  /// Waits until the script writes. The key is in the memory of this process only.
  private static func key(from pipe: String) throws -> String {
    let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: pipe))
    defer { try? file.close() }
    let key = String(decoding: try file.readToEnd() ?? Data(), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    try #require(!key.isEmpty, "No key came through the pipe")
    return key
  }

  private static let isLive = value("WW_COMMAND_EVAL") == "1"

  private static func script(_ name: String) throws -> Eval.Case {
    try #require(Eval.cases.first { $0.name == name })
  }

  private static func canned(_ answer: String) -> Eval.Write {
    { _, onText in
      onText(answer)
      return answer
    }
  }

  @Test func scoresAnEditThatOnlyChangesItsLine() async throws {
    let turns = await Eval.run(
      try Self.script("Windows line ends and emoji"), arm: .edits,
      write: Self.canned("""
        <READING>instruction</READING>
        <SCOPE draft="0">b2</SCOPE>
        <EDIT block="b2">We meet on Sunday 🇳🇱 at noon.</EDIT>
        """)
    )
    #expect(turns.map(\.failedChecks) == [[]])
    #expect(turns.first?.problem == nil)
    #expect(turns.first?.form == "edits")
    #expect(turns.first?.firstText != nil && turns.first?.ready != nil)
  }

  @Test func linesThatWereAddedOrSplitDifferentlyCountAsChanged() {
    func passes(_ after: String, adding added: Int = 0) -> Bool {
      Eval.Check.onlyLinesChange(2, adding: added).passes("A\r\nB\r\n\r\nC\r\nD", after, CommandSession())
    }
    #expect(passes("A\r\nX\r\n\r\nC\r\nD") && passes("A\r\n\r\nC\r\nD"))
    #expect(!passes("A\r\nX\r\n\r\nC\r\nD\r\nNew"))
    #expect(passes("A\r\nX\r\n\r\nC\r\nD\r\nNew", adding: 1))
    #expect(!passes("A\r\nX\r\n\r\nC\r\n\r\nD") && !passes("A\nX\n\nC\nD"))
    #expect(!passes("A\r\nX\r\n\r\nD"))
  }

  @Test func scoresAWholeTextThatChangedMoreAsFailed() async throws {
    let raw = "<DRAFT>\nPicnic\nWe meet on Sunday at noon.\nBring a blanket\n</DRAFT>"
    let script = try Self.script("Windows line ends and emoji")
    let whole = await Eval.run(script, arm: .whole, write: Self.canned(raw))
    #expect(whole.first?.failedChecks == ["only lines [2] change", "keeps the line ends"])
    // The app refuses the same answer, so the picnic stays as it was.
    let edits = await Eval.run(script, arm: .edits, write: Self.canned(raw))
    #expect(edits.first?.problem == "outsideScope")
    #expect(edits.first?.draft == script.selection)
    #expect(Eval.report(whole + edits).contains("| Short draft | whole | 0/1 |"))
  }

  @Test func countsTheSecondTryAfterABrokenLock() async throws {
    let answers = [
      "<SCOPE>none</SCOPE>\n<LOCK>before the film</LOCK>",
      "<SCOPE draft=\"1\">b3</SCOPE>\n<EDIT block=\"b3\">We could eat first.</EDIT>",
      "<SCOPE draft=\"1\">b3</SCOPE>\n<EDIT block=\"b3\">We could eat before the film.</EDIT>",
      "<SCOPE>none</SCOPE>",
      "<SCOPE draft=\"3\">b3</SCOPE>\n<EDIT block=\"b3\">We eat after the film.</EDIT>\n"
        + "<UNLOCK>before the film</UNLOCK>"
    ]
    let calls = CallCounter()
    let turns = await Eval.run(try Self.script("locked words"), arm: .edits) { _, _ in
      answers[min(calls.next(), answers.count - 1)]
    }
    #expect(turns.map(\.tries) == [1, 2, 1, 1])
    #expect(turns.map(\.askedAgain) == [nil, "brokenLock", nil, nil])
    #expect(turns.map(\.failedChecks) == [[], [], ["is shorter"], []])
    #expect(turns.allSatisfy { $0.problem == nil })
  }

  @Test func aLostLineIsAskedForAgainAsInTheApp() async throws {
    let answers = [CommandLostLineTests.shifted, CommandLostLineTests.right]
    let calls = CallCounter()
    let turns = await Eval.run(try Self.script("numbered list"), arm: .edits) { _, _ in
      answers[min(calls.next(), answers.count - 1)]
    }
    #expect(turns.first?.askedAgain == "lostLine" && turns.first?.passes == true)
    #expect(Eval.report(turns).contains("asked again (lostLine): numbered list, turn 1"))
  }

  @Test func aLookupIsSearchedOnceFilledAndReported() async throws {
    let script = try #require(Eval.contextCases.first)
    let calls = CallCounter()
    let fact = try CommandLookupSessionTests.fact("2 Grange Road, 239695")
    let turns = await Eval.run(script, arm: .edits, search: { words in
      _ = calls.next()
      #expect(words == "address of Orchard Cineleisure Singapore")
      return .found(fact)
    }, write: Self.canned("""
      <READING>mixed</READING>
      <DRAFT>
      Hi Tom, let's meet at seven tonight: [look up: address of Orchard Cineleisure Singapore].
      </DRAFT>
      """))
    #expect(calls.next() == 1)
    #expect(turns.first?.failedChecks == [])
    #expect(turns.first?.filled != nil)
    #expect(Eval.report(turns).contains("Lookups: 1/1 filled"))
    #expect(Eval.report(turns).contains("https://example.com/contact"))
    #expect(Eval.report(turns).contains("lacked a fact: 1, of them 1 searched by themselves"))
  }

  @Test func aGapThatWaitsForAClickIsListed() async throws {
    let script = try #require(Eval.contextCases.first { $0.name == "don't look it up" })
    let turns = await Eval.run(script, arm: .edits, search: { _ in
      Issue.record("Something was searched for")
      return .notFound
    }, write: Self.canned(
      "<DRAFT>\nHi Tom, we meet at the British Museum: [look up: address of the British Museum].\n</DRAFT>"
    ))
    #expect(turns.first?.failedChecks == [])
    let report = Eval.report(turns)
    #expect(report.contains("lacked a fact: 1, of them 0 searched by themselves"))
    #expect(report.contains("run 1: “address of the British Museum”"))
  }

  @Test func onlyThePublicGapIsSearchedFor() async throws {
    let script = try #require(Eval.contextCases.first {
      $0.name == "a private gap beside a public one"
    })
    let fact = try CommandLookupSessionTests.fact("10:00 to 17:00")
    let turns = await Eval.run(script, arm: .edits, search: { words in
      #expect(words == "opening hours of the British Museum")
      return .found(fact)
    }, write: Self.canned("""
      <DRAFT>
      Hi Kim, I live at [look up: my home address].
      The museum is open [look up: opening hours of the British Museum].
      </DRAFT>
      """))
    #expect(turns.first?.failedChecks == [] && turns.first?.filled != nil)
    #expect(turns.first?.gaps.count == 2)
  }

  @Test func aSearchNobodySpokeOfFailsItsCase() async throws {
    let script = try #require(Eval.contextCases.last)
    let turns = await Eval.run(script, arm: .edits, search: { _ in
      Issue.record("Something was searched for")
      return .notFound
    }, write: Self.canned(
      "<DRAFT>\nPelican [look up: Pelican Bank]\n</DRAFT><LOOKUP>Pelican Bank</LOOKUP>"
    ))
    #expect(turns.first?.failedChecks == ["lacks Pelican, look up"])
  }

  @Test func whatWouldBeRememberedIsScored() async throws {
    let mixed = try #require(Eval.memoryCases.first {
      $0.name == "text and a request in the first turn"
    })
    let raw = "<READING>mixed</READING>\n<DRAFT>\nHi Priya, the parcel has arrived.\n\nSam\n</DRAFT>"
    let marked = await Eval.run(
      mixed, arm: .edits,
      write: Self.canned(raw + "\n<REMEMBER>from now on sign off with Sam</REMEMBER>")
    )
    #expect(marked.map(\.failedChecks) == [[]])
    let missed = await Eval.run(mixed, arm: .edits, write: Self.canned(raw))
    #expect(missed.first?.failedChecks == ["remembers “Sign off with Sam”"])
    // Words to write up that the model takes for a request: the app itself does not save them.
    let text = try #require(Eval.memoryCases.first { $0.name == "remember, as text" })
    let kept = await Eval.run(text, arm: .edits, write: Self.canned("""
      <READING>mixed</READING>
      <DRAFT>Hi Mia, remember to bring the charger on Monday.</DRAFT>
      """ + "<REMEMBER>remember to bring the charger on Monday</REMEMBER>"))
    #expect(kept.first?.failedChecks == [])
    let other = try #require(Eval.memoryCases.first { $0.name == "a request for another app" })
    let named = await Eval.run(other, arm: .edits, write: Self.canned(
      "<READING>instruction</READING><SCOPE>none</SCOPE>"
        + "<REMEMBER>in Mail never use exclamation marks</REMEMBER>"
    ))
    #expect(named.first?.failedChecks == [])
  }

  @Test func memoriesAndRulesAreInTheRequest() async throws {
    let script = try #require(Eval.memoryCases.first { $0.customRules != nil })
    _ = await Eval.run(script, arm: .edits) { messages, _ in
      #expect(messages.first?.text.contains("Sign off with “Best wishes”.") == true)
      #expect(messages.last?.text.contains("<MEMORIES>\n- Sign off with “Cheers”") == true)
      return "<DRAFT>Best wishes</DRAFT>"
    }
  }

  /// An answer that also tidies up the rest of the text is a failure.
  @Test func defaultInstructionsMustNotWidenATurn() async throws {
    #expect(Eval.instructionCases.allSatisfy { $0.customRules == CommandRules.standard() })
    let word = try #require(Eval.instructionCases.first { $0.name == "one word" })
    let line = try #require(word.selection).components(separatedBy: "\n")[1]
      .replacingOccurrences(of: "Friday", with: "Monday")
    for (text, failed) in [
      (line, []), ("We are meeting on Monday at the boathouse.", ["is exactly as asked"])
    ] {
      let turns = await Eval.run(word, arm: .edits, write: Self.canned(
        "<SCOPE draft=\"0\">b2</SCOPE>\n<EDIT block=\"b2\">\(text)</EDIT>"
      ))
      #expect(turns.first?.problem == nil && turns.first?.failedChecks == failed)
    }
  }

  @Test @MainActor func learningIsScoredByWhatTheStoreHolds() async throws {
    let settings = CommandWriterTests.settings()
    let short = try #require(CommandLearningEval.cases.first { $0.name == "short" })
    let calls = CallCounter()
    let words = ["Keep it short", "Be concise", "Use fewer words"]
    let same = try await CommandLearningEval.run(short, settings: settings) { _, _ in
      .init(text: "<PREFERENCE change=\"1\">\(words[min(calls.next(), 2)])</PREFERENCE>",
            cost: 0.001, tokensIn: 900, tokensOut: 20)
    }
    #expect(same.passes && same.learnt == ["Keep it short"] && same.requests.count == 3)
    let other = try await CommandLearningEval.run(short, settings: settings) { _, _ in
      .init(text: "<PREFERENCE change=\"1\">Use a formal tone</PREFERENCE>")
    }
    #expect(!other.passes)
    let day = try #require(CommandLearningEval.cases.first { $0.name == "another day" })
    let nothing = try await CommandLearningEval.run(day, settings: settings) { _, _ in
      .init(text: "<NONE/>")
    }
    #expect(nothing.passes)
    let broken = try await CommandLearningEval.run(day, settings: settings) { _, _ in
      throw URLError(.timedOut)
    }
    #expect(!broken.passes)
    let report = CommandLearningEval.report([same, other, nothing, broken])
    #expect(report.contains("| Same preference from three sessions | 1/2 |"))
    #expect(report.contains("| Nothing learnt where there is nothing | 1/2 |"))
    #expect(report.contains("| Cost of all 3 with a price | $0.0030 |"))
    #expect(report.contains("wanted nothing, found request failed ("))
  }

  /// Every scripted session has something to send.
  @Test @MainActor func everyLearningCaseAsksForEachSession() async throws {
    #expect(CommandLearningEval.cases.filter { $0.wanted != nil }.count >= 8)
    for script in CommandLearningEval.cases {
      let result = try await CommandLearningEval.run(
        script, settings: CommandWriterTests.settings()
      ) { _, _ in .init(text: "<NONE/>") }
      #expect(result.requests.count == script.sessions.count, "\(script.name)")
    }
  }

  private struct Priced: Decodable {
    struct Usage: Decodable {
      let prompt_tokens: Int?
      let completion_tokens: Int?
      let cost: Double?
    }
    let usage: Usage?
  }

  /// The request of the app's learning step, answered in one piece: the price comes with that.
  private static func ask(_ client: OpenRouterHTTPClient) -> CommandLearningEval.Ask {
    { messages, settings in
      let route = AppConfig.llmRoute(for: settings.model)
      let options = OpenRouterLLMProvider.gatewayRequestOptions(
        endpoint: route.endpoint, routingPref: settings.routing, reasoningMode: settings.reasoning,
        isLocal: false
      )
      let data = try await client.postChat(
        to: route.endpoint,
        body: .init(
          model: route.requestModel,
          messages: messages.map { .init(role: $0.role.rawValue, text: $0.text, attachment: nil) },
          temperature: 0.2, provider: options.provider, reasoning: options.reasoning
        ),
        timeout: 60
      )
      guard let answer = try OpenRouterStreamParser.plainAnswer(
        in: String(decoding: data, as: UTF8.self)
      ) else { throw ProviderError.decodingFailed }
      let usage = try? JSONDecoder().decode(Priced.self, from: data).usage
      return .init(
        text: answer.text, cost: usage?.cost, tokensIn: usage?.prompt_tokens,
        tokensOut: usage?.completion_tokens
      )
    }
  }

  @Test func theKeyComesThroughAPipe() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let pipe = folder.appendingPathComponent("key").path
    try #require(mkfifo(pipe, 0o600) == 0)
    // Each end waits for the other one to open the pipe.
    Thread.detachNewThread {
      let writer = FileHandle(forWritingAtPath: pipe)
      try? writer?.write(contentsOf: Data("made-up key\n".utf8))
      try? writer?.close()
    }
    #expect(try Self.key(from: pipe) == "made-up key")
  }

  @Test(.enabled(if: isLive), .timeLimit(.minutes(60)))
  func runsTheScriptedSessionsAgainstRealModels() async throws {
    let key = try Self.key(from: try #require(Self.value("WW_COMMAND_EVAL_KEY_PIPE")))
    let folder = URL(fileURLWithPath: try #require(Self.value("WW_COMMAND_EVAL_OUT")))
    let runs = max(1, Self.value("WW_COMMAND_EVAL_RUNS").flatMap(Int.init) ?? 3)
    let models = (Self.value("WW_COMMAND_EVAL_MODELS") ?? CommandLLMSettings.defaultModel)
      .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    let client = OpenRouterHTTPClient(
      apiKeyProvider: { key }, session: URLSession(configuration: .ephemeral)
    )
    let writer = CommandWriter { _ in client }
    let searcher = CommandLookupClient(
      client: { _ in client }, mode: Self.value("WW_COMMAND_EVAL_SEARCH_MODE")
    )
    let isEditsOnly = Self.value("WW_COMMAND_EVAL_EDITS_ONLY") == "1"
    let isInstructionsOnly = Self.value("WW_COMMAND_EVAL_INSTRUCTIONS_ONLY") == "1"
    let isMemoryOnly = Self.value("WW_COMMAND_EVAL_MEMORY_ONLY") == "1"
    var turns: [Eval.Turn] = []
    var learning: [CommandLearningEval.Result] = []
    for model in models {
      let settings = CommandLLMSettings.resolve(
        CommandLLMPreferences(model: model), dictationModel: "", dictationTimeout: 10
      )
      try #require(settings.gateway == .openRouter, "Only OpenRouter models can be compared")
      let write: Eval.Write = { messages, onText in
        try await writer.write(messages, settings: settings, onText: onText)
      }
      for run in 0..<runs {
        // Taking turns to go first, so that a warm connection or cache favours neither.
        let both = run.isMultiple(of: 2) ? Eval.Arm.allCases : Eval.Arm.allCases.reversed()
        let arms = isEditsOnly ? [.edits] : both
        if !isMemoryOnly {
          for script in Eval.instructionCases {
            turns += await Eval.run(script, arm: .edits, model: model, run: run, write: write)
          }
        }
        if isInstructionsOnly { continue }
        for script in Eval.memoryCases {
          turns += await Eval.run(script, arm: .edits, model: model, run: run, write: write)
        }
        for script in await CommandLearningEval.cases {
          learning.append(try await CommandLearningEval.run(
            script, settings: settings, run: run, ask: Self.ask(client)
          ))
        }
        if isMemoryOnly { continue }
        for script in Eval.contextCases {
          turns += await Eval.run(
            script, arm: .edits, model: model, run: run,
            search: { try await searcher.search($0, settings: settings) }, write: write
          )
        }
        for script in Eval.cases {
          for arm in arms {
            turns += await Eval.run(script, arm: arm, model: model, run: run, write: write)
          }
        }
      }
    }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(turns).write(to: folder.appendingPathComponent("turns.json"))
    try encoder.encode(learning).write(to: folder.appendingPathComponent("learning.json"))
    let report = await Eval.report(turns) + "\n" + CommandLearningEval.report(learning)
    try report.write(
      to: folder.appendingPathComponent("report.md"), atomically: true, encoding: .utf8
    )
    let failed = turns.filter { $0.arm == .edits && !$0.passes }
    #expect(failed.isEmpty, "\(failed.count) turns with block edits failed; see report.md")
    let wrong = learning.filter { !$0.passes }
    #expect(wrong.isEmpty, "\(wrong.count) learning cases failed; see report.md")
  }
}

private final class CallCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  func next() -> Int {
    lock.withLock {
      defer { count += 1 }
      return count
    }
  }
}

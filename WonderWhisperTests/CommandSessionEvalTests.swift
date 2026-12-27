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
      <LOOKUP>address of Orchard Cineleisure Singapore</LOOKUP>
      """))
    #expect(calls.next() == 1)
    #expect(turns.first?.failedChecks == [])
    #expect(turns.first?.filled != nil)
    #expect(Eval.report(turns).contains("Lookups: 1/1 filled"))
    #expect(Eval.report(turns).contains("https://example.com/contact"))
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
    var turns: [Eval.Turn] = []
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
        let arms = run.isMultiple(of: 2) ? Eval.Arm.allCases : Eval.Arm.allCases.reversed()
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
    try Eval.report(turns).write(
      to: folder.appendingPathComponent("report.md"), atomically: true, encoding: .utf8
    )
    let failed = turns.filter { $0.arm == .edits && !$0.passes }
    #expect(failed.isEmpty, "\(failed.count) turns with block edits failed; see report.md")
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

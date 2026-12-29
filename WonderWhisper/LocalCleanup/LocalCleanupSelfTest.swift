import Foundation

/// Hidden CLI: `WonderWhisper --cleanup-self-test <model dir> <requests.jsonl> <answers.jsonl>`
///
/// Cleans invented dictations up the way a real one is: the model loads and reads the start of the
/// prompt as if a recording had begun, then the finished text is answered and checked. Used to
/// verify a notarized build, and to run the quality texts. Writes one line per request and exits
/// before any window opens.
///
/// Exit codes: 0 ok, 1 a request without an answer from the model, 2 usage.
enum LocalCleanupSelfTest {
  static let argument = "--cleanup-self-test"

  private struct Request: Decodable {
    let id: String
    let text: String
    /// The rules between the standard header and footer; the default ones when left out.
    var instructions: String?
    var app: String?
    var vocabulary: String?
    var field: String?
  }

  private struct Answer: Encodable {
    let id: String
    /// Everything the model read.
    let message: String
    /// The answer as the model wrote it, and why it would not be pasted.
    var raw = ""
    var text: String?
    var error: String?
    var ms = 0.0
    var firstMs = 0.0
    var outputTokens = 0
    var reusedTokens = 0
    var promptTokens = 0
    var footprintMB = 0
    var peakMB = 0
  }

  static func runIfRequested() {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: argument) else { return }
    guard args.indices.contains(index + 3) else {
      fputs("usage: WonderWhisper --cleanup-self-test <model dir> <requests> <answers>\n", stderr)
      exit(2)
    }
    let paths = args[(index + 1)...(index + 3)].map { URL(fileURLWithPath: $0) }
    Task.detached {
      do {
        exit(try await run(model: paths[0], requests: paths[1], answers: paths[2]) ? 0 : 1)
      } catch {
        fputs("CLEANUP_SELF_TEST_ERROR=\(error.localizedDescription)\n", stderr)
        exit(1)
      }
    }
    // Keeps the app from starting; the task above ends the process.
    DispatchSemaphore(value: 0).wait()
  }

  private static func run(model: URL, requests: URL, answers: URL) async throws -> Bool {
    let lines = try String(contentsOf: requests, encoding: .utf8).split(separator: "\n")
    let decoder = JSONDecoder()
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    let runtime = LocalCleanupRuntime(directory: { model }, idleSeconds: { nil })
    var output = Data()
    var isComplete = true
    for line in lines {
      let request = try decoder.decode(Request.self, from: Data(line.utf8))
      let answer = await self.answer(request, from: runtime)
      isComplete = isComplete && !answer.raw.isEmpty
      output += try encoder.encode(answer) + Data("\n".utf8)
    }
    try output.write(to: answers)
    return isComplete
  }

  private static func answer(_ request: Request, from runtime: LocalCleanupRuntime) async -> Answer {
    var prompt = SimpleModeDefaults.settings(for: .dictation)
    if let instructions = request.instructions { prompt.rules = instructions }
    let settings = LLMSettings(
      endpoint: URL(fileURLWithPath: "/dev/null"), model: LocalCleanupModel.gemma.settingID,
      systemPrompt: SimplePromptComposer.systemPrompt(
        settings: SimpleModeDefaults.effectiveSettings(prompt, for: .dictation)))
    let message = PromptBuilder.buildUserMessage(
      transcription: request.text, selectedText: nil, activeTextField: request.field,
      activeTextFieldCursor: request.field?.utf16.count, appName: request.app, screenContents: nil,
      customVocabulary: request.vocabulary)
    let cleanup = LocalCleanupRequest(
      transcript: request.text, text: message, userPrompt: "", settings: settings)
    var answer = Answer(id: request.id, message: cleanup.prompt.conversation)
    do {
      try await runtime.warmUp(reading: LocalCleanupRequest.start(settings: settings))
      let started = ContinuousClock.now
      let output = try await runtime.answer(cleanup.prompt, timeout: cleanup.timeout)
      answer.ms = Double((ContinuousClock.now - started) / .microseconds(1)) / 1_000
      answer.raw = output.text
      answer.firstMs = output.timings.firstTokenMilliseconds
      answer.outputTokens = output.timings.outputTokens
      answer.reusedTokens = output.timings.reusedTokens
      answer.promptTokens = output.timings.promptTokens
      answer.text = try cleanup.checked(output.text)
    } catch {
      answer.error = error.localizedDescription
    }
    (answer.footprintMB, answer.peakMB) = memory()
    return answer
  }

  /// Megabytes of this process.
  static func memory() -> (now: Int, peak: Int) {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
      }
    }
    guard result == 0 else { return (0, 0) }
    return (Int(info.ri_phys_footprint >> 20), Int(info.ri_lifetime_max_phys_footprint >> 20))
  }
}

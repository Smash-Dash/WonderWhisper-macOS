import Foundation
import Testing
@testable import WonderWhisper

/// The controller's work during the release tail: used only when the finished recording and the
/// finished request prove it right, done again otherwise, and never before the key is released.
struct DictationReleaseOverlapTests {
  private typealias Harness = DictationReplayHarness
  private typealias Session = DictationSegmentSessionTests

  /// 2 s of speech that ends in quiet, then 300 ms more of the same room.
  private func script(
    releaseTail: TimeInterval = 5,
    spoken: [Float] = Session.audio([(true, 2), (false, 0.3)]),
    tail: [Float] = Session.audio([(false, 0.3)], seed: 9),
    reply: @escaping @Sendable (Int, [Float]) throws -> DictationSegmentText = { index, _ in
      .init(text: "piece \(index)")
    }
  ) -> Harness.Script {
    var script = Harness.Script()
    script.transcript = "the whole file"
    script.llmAnswer = "Cleaned."
    // The early work has to finish inside it, also while the whole suite keeps the Mac busy.
    script.releaseTail = releaseTail
    script.segments = .init(spoken: spoken, tail: tail, reply: reply)
    return script
  }

  private func engine(_ harness: Harness) throws -> Harness.SegmentTranscriber {
    try #require(harness.transcriber as? Harness.SegmentTranscriber)
  }

  private func waitUntil(_ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if await condition() { return true }
      try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return false
  }

  @Test func quietTailUsesTheEarlyTranscriptAndCleanup() async throws {
    let harness = try await Harness.make(script())
    defer { harness.cleanUp() }
    let run = await harness.dictate()

    #expect(run.inserted == ["Cleaned. "])
    #expect(harness.chat.requestBodies.count == 1, "one request, the early one")
    #expect(harness.chat.userMessages.first?.first?.contains("piece 0") == true)
    #expect(try engine(harness).segments.count == 1)
    #expect(harness.transcriber.transcribedFiles.isEmpty)
    let timings = try #require(run.timings)
    #expect(timings.overlap.text == .used && timings.overlap.llm == .used)
    #expect(timings.overlap.reason == nil)
    #expect(timings.overlap.start != nil && timings.overlap.asr != nil)
    #expect(timings.overlap.llmRequest != nil)
    // The stages hold only what was waited for, so they still add up to the total.
    #expect(try #require(timings.unaccounted) > -0.001)
    let line = timings.logLine()
    #expect(line.contains(" overlapText=used overlapLlm=used overlapReason=- "))
    #expect(!line.contains("piece") && !line.contains("Cleaned"))
  }

  @Test func aWordInTheTailIsTranscribedAndSentAgain() async throws {
    let word = Session.audio([(true, 0.15), (false, 0.15)])
    let harness = try await Harness.make(script(tail: word))
    defer { harness.cleanUp() }
    let run = await harness.dictate()

    #expect(run.inserted == ["Cleaned. "])
    #expect(harness.chat.requestBodies.count == 2)
    // Nothing was cut, so the second transcript is today's: the whole file.
    #expect(harness.transcriber.transcribedFiles.count == 1)
    #expect(harness.chat.userMessages.last?.first?.contains("the whole file") == true)
    let overlap = try #require(run.timings).overlap
    #expect(overlap.text == .redone && overlap.llm == .redone && overlap.reason == .sound)
  }

  /// Too soft for speech and too loud for quiet: it could be the end of a word.
  @Test func aSoftSoundInTheTailIsTranscribedAgain() async throws {
    let soft = Session.audio([(false, 0.3)]).map { $0 * 2.5 }
    let harness = try await Harness.make(script(tail: soft))
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(run.timings?.overlap.reason == .sound)
    #expect(harness.chat.userMessages.last?.first?.contains("the whole file") == true)
  }

  @Test func aTailThatNeverFallsQuietStartsNothing() async throws {
    let harness = try await Harness.make(script(releaseTail: 0.3, spoken: Session.audio([(false, 0.3), (true, 2)])))
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(harness.chat.requestBodies.count == 1)
    #expect(try engine(harness).segments.isEmpty)
    #expect(harness.transcriber.transcribedFiles.count == 1)
    #expect(run.timings?.overlap.reason == .noQuiet)
    #expect(run.timings?.overlap.text == nil)
  }

  /// After a cut only the open segment is decoded again, never the whole file.
  @Test func withCutsOnlyTheOpenSegmentIsDoneAgain() async throws {
    let spoken = Session.audio([(true, 9), (false, 0.8), (true, 2), (false, 0.3)])
    let word = Session.audio([(true, 0.15), (false, 0.15)])
    let harness = try await Harness.make(script(spoken: spoken, tail: word))
    defer { harness.cleanUp() }
    let run = await harness.dictate()

    let segments = try engine(harness).segments
    #expect(segments.count == 3)
    #expect(segments[0].count + segments[2].count == spoken.count + word.count)
    #expect(harness.transcriber.transcribedFiles.isEmpty)
    #expect(harness.chat.userMessages.last?.first?.contains("piece 0 piece 2") == true)
    #expect(run.timings?.overlap.segments == 1)
    #expect(run.timings?.logLine().contains(" segments=1 segmentFallback=- ") == true)
  }

  @Test func aFailedSegmentTranscribesTheWholeFile() async throws {
    let spoken = Session.audio([(true, 9), (false, 0.8), (true, 2), (false, 0.3)])
    let harness = try await Harness.make(script(spoken: spoken) { index, _ in
      if index == 0 { throw URLError(.unknown) }
      return .init(text: "piece \(index)")
    })
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(run.inserted == ["Cleaned. "])
    #expect(harness.transcriber.transcribedFiles.count == 1)
    #expect(harness.chat.userMessages.map { $0.first?.contains("the whole file") } == [true])
    #expect(run.timings?.overlap.segmentFallback == .engineError)
  }

  @Test func samplesMissingFromTheSegmentsTranscribeTheWholeFile() async throws {
    var script = script()
    script.segments?.lostSamples = 1
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(harness.transcriber.transcribedFiles.count == 1)
    #expect(harness.chat.userMessages.last?.first?.contains("the whole file") == true)
    #expect(run.timings?.overlap.segmentFallback == .sampleMismatch)
    #expect(run.timings?.overlap.llm == .redone)
  }

  /// Screen terms that arrive after the early request make it a different request.
  @Test func aRequestThatChangedIsSentAgain() async throws {
    let gate = Harness.Gate()
    var script = script()
    script.screen.enabled = true
    script.screen.terms = ["Quarterly Roadmap", "Tamsin"]
    script.screen.captureGate = gate
    let harness = try await Harness.make(script)
    defer {
      gate.open()
      harness.cleanUp()
    }
    let run = Task { await harness.dictate() }
    #expect(await waitUntil { harness.chat.requestBodies.count == 1 })
    harness.chat.setAnswer("With terms.")
    gate.open()
    let result = await run.value

    #expect(harness.chat.requestBodies.count == 2)
    #expect(harness.chat.userMessages.first?.first?.contains("Quarterly Roadmap") == false)
    #expect(harness.chat.userMessages.last?.first?.contains("Quarterly Roadmap") == true)
    #expect(result.inserted == ["With terms. "], "the early answer is never used")
    #expect(result.timings?.overlap.text == .used)
    #expect(result.timings?.overlap.llm == .redone && result.timings?.overlap.reason == .request)
  }

  // MARK: - What is never sent

  @Test func nothingIsSentBeforeTheKeyIsReleased() async throws {
    let spoken = Session.audio([(true, 9), (false, 0.8), (true, 9), (false, 0.8)])
    let harness = try await Harness.make(script(spoken: spoken))
    defer { harness.cleanUp() }
    await harness.startRecording()
    let engine = try engine(harness)
    #expect(await waitUntil { engine.segments.count == 2 })
    try await Task.sleep(nanoseconds: 100_000_000)
    #expect(harness.chat.requestBodies.isEmpty)
    await harness.controller.finish(userPrompt: "")
    #expect(harness.chat.requestBodies.count == 1)
  }

  @Test func escapeDuringTheTailCancelsTheRequestAndPastesNothing() async throws {
    let answer = Harness.BlockingGate()
    var script = script()
    script.releaseTail = 30
    script.llmGate = answer
    let harness = try await Harness.make(script)
    defer {
      answer.open()
      harness.cleanUp()
    }
    let run = Task { await harness.dictate() }
    #expect(await waitUntil { harness.chat.requestBodies.count == 1 })
    await harness.controller.cancel()
    answer.open()
    let result = await run.value
    #expect(result.inserted.isEmpty)
    #expect(result.state == .idle)
    #expect(harness.chat.requestBodies.count == 1)
    #expect(harness.transcriber.transcribedFiles.isEmpty)
  }

  /// A clip the silence gate would throw away has no transcript, so nothing may leave the Mac.
  @Test func aClipBelowTheSilenceGateIsNeverSent() async throws {
    let murmur = Session.audio([(true, 2), (false, 0.3)]).map { $0 * 0.005 }
    let harness = try await Harness.make(script(spoken: murmur, tail: Array(murmur.suffix(4_800))))
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(harness.chat.requestBodies.isEmpty)
    #expect(run.inserted.isEmpty)
  }

  /// Speech so soft that the gate needs the whole recording to tell: it waits for that.
  @Test func softSpeechIsSentOnlyOnceTheGateHasPassedIt() async throws {
    let soft = Session.audio([(true, 2), (false, 0.3)]).map { $0 * 0.03 }
    let harness = try await Harness.make(script(spoken: soft, tail: Array(soft.suffix(4_800))))
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(run.inserted == ["Cleaned. "])
    #expect(harness.chat.requestBodies.count == 1)
    #expect(run.timings?.overlap.llm == nil, "not sent early")
  }

  @Test func anEmptyEarlyTranscriptIsNotSent() async throws {
    var script = script { _, _ in .init(text: "...") }
    script.transcript = ""
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(harness.chat.requestBodies.isEmpty)
    #expect(run.inserted.isEmpty)
  }

  @Test func withCleanupOffTheEarlyTranscriptIsPastedAndNothingIsSent() async throws {
    var script = script()
    script.llmAnswer = nil
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(run.inserted == ["piece 0 "])
    #expect(harness.chat.requestBodies.isEmpty)
  }

  // MARK: - What stays as it was

  @Test func aConversationWaitsForTheFinishedRecording() async throws {
    let harness = try await Harness.make(script(releaseTail: 0.3))
    defer { harness.cleanUp() }
    let prompt = PromptConfiguration(
      name: "Chat", systemPrompt: "", userPrompt: "", conversationModeEnabled: true
    )
    await harness.controller.toggle(userPrompt: "", activePrompt: prompt)
    await harness.controller.finish(userPrompt: "", activePrompt: prompt)
    #expect(harness.chat.requestBodies.count == 1)
    #expect(try engine(harness).segments.isEmpty)
    #expect(harness.transcriber.transcribedFiles.count == 1)
    let overlap = try #require(harness.reports.stageTimings.last).overlap
    #expect(overlap.text == nil && overlap.llm == nil && overlap.reason == nil)
  }

  @Test func anEngineWithoutSegmentsWorksAsBefore() async throws {
    var script = Harness.Script()
    script.llmAnswer = "Hello world."
    script.releaseTail = DictationController.defaultReleaseTail
    let harness = try await Harness.make(script)
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(run.inserted == ["Hello world. "])
    #expect(harness.transcriber.transcribedFiles.count == 1)
    #expect(harness.chat.requestBodies.count == 1)
    #expect(run.timings?.overlap == DictationOverlapTimings())
    #expect(run.timings?.logLine().contains(" segments=- segmentFallback=- overlapText=- ") == true)
  }

  // MARK: - The same request

  @Test func requestsAreComparedByteForByte() {
    let llm = OpenRouterLLMProvider(client: OpenRouterHTTPClient(apiKeyProvider: { nil }))
    func call(
      _ text: String = "caf\u{E9}", system: String? = "Clean.", model: String = "a/b",
      routing: String = "auto", only: String? = nil, session: Int = 1, dictated: String? = nil,
      by provider: OpenRouterLLMProvider? = nil
    ) -> DictationCleanupCall {
      DictationCleanupCall(
        llm: provider ?? llm, text: text, userPrompt: "",
        settings: LLMSettings(
          endpoint: AppConfig.openrouterChatCompletions, model: model, systemPrompt: system
        ),
        dictation: dictated.map { DictationCleanupRequest(transcript: $0) },
        destination: .init(routing: routing, provider: only), sessionEpoch: session
      )
    }
    #expect(call().isIdentical(to: call()))
    // Swift's == takes these two spellings as equal; their bytes differ.
    #expect("caf\u{E9}" == "cafe\u{301}")
    #expect(!call().isIdentical(to: call("cafe\u{301}")))
    #expect(!call().isIdentical(to: call(system: nil)))
    #expect(!call().isIdentical(to: call(model: "a/c")))
    #expect(!call().isIdentical(to: call(routing: "throughput")))
    #expect(!call().isIdentical(to: call(only: "chosen")))
    #expect(!call().isIdentical(to: call(session: 2)))
    #expect(!call().isIdentical(to: call(dictated: "x")))
    let other = OpenRouterLLMProvider(client: OpenRouterHTTPClient(apiKeyProvider: { nil }))
    #expect(!call().isIdentical(to: call(by: other)))
  }
}

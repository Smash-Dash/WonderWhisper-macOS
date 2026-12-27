import Foundation
import os
import Testing
@testable import WonderWhisper

/// The controller's work during the release tail: used only when the finished recording and the
/// finished request prove it right, done again otherwise, and never before the key is released.
///
/// Nothing here looks at a clock. The tail ends when its script returns, audio is as old as the
/// samples before it, and a test waits for what has to happen first, however long that takes.
struct DictationReleaseOverlapTests {
  private typealias Harness = DictationReplayHarness
  private typealias Session = DictationSegmentSessionTests

  /// 2 s of speech and a pause in which the key is released; then 100 ms more of the same room,
  /// and 300 ms as the capture stops.
  private func script(
    spoken: [Float] = Session.audio([(true, 2), (false, 0.3)]),
    tail: [Float] = Session.audio([(false, 0.3)], seed: 9),
    duringTail: @escaping @Sendable (DictationReplayHarness.ReleaseTail) async throws -> Void = {
      $0.recorder.hear(Session.audio([(false, 0.1)], seed: 5))
      await $0.earlyWorkEnds()
    },
    reply: @escaping @Sendable (Int, [Float]) throws -> DictationSegmentText = { index, _ in
      .init(text: "piece \(index)")
    }
  ) -> Harness.Script {
    var script = Harness.Script()
    script.transcript = "the whole file"
    script.llmAnswer = "Cleaned."
    script.releaseTail = 1
    script.segments = .init(spoken: spoken, duringTail: duringTail, tail: tail, reply: reply)
    return script
  }

  private func engine(_ harness: Harness) throws -> Harness.SegmentTranscriber {
    try #require(harness.transcriber as? Harness.SegmentTranscriber)
  }

  private func finalRequestIsTheWholeFile(_ harness: Harness) -> Bool {
    harness.chat.userMessages.last?.first?.contains("the whole file") == true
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

  /// The second press of a toggle ends the dictation as the release of a held key does: the work
  /// starts at that press, although the key is still down and no key-up has been seen.
  @Test func theSecondPressOfAToggleStartsTheEarlyWork() async throws {
    let harness = try await Harness.make(script())
    defer { harness.cleanUp() }
    await harness.startRecording()
    let press = DictationClock.now()
    await harness.controller.finish(
      userPrompt: "", trigger: DictationTriggerTimes(keyEvent: press, callback: press)
    )
    #expect(harness.inserter.inserted == ["Cleaned. "])
    #expect(harness.reports.stageTimings.last?.overlap.llm == .used)
    #expect(harness.chat.requestBodies.count == 1)
  }

  @Test func aWordInTheTailIsTranscribedAndSentAgain() async throws {
    let word = Session.audio([(true, 0.15), (false, 0.15)])
    let harness = try await Harness.make(script(tail: word) {
      $0.recorder.hear(Session.audio([(false, 0.1)], seed: 5))
      await $0.chat.arrivals.reaches(1)
    })
    defer { harness.cleanUp() }
    let run = await harness.dictate()

    #expect(run.inserted == ["Cleaned. "])
    #expect(harness.chat.requestBodies.count == 2)
    // Nothing was cut, so the second transcript is today's: the whole file.
    #expect(harness.transcriber.transcribedFiles.count == 1)
    #expect(finalRequestIsTheWholeFile(harness))
    let overlap = try #require(run.timings).overlap
    #expect(overlap.text == .redone && overlap.llm == .redone && overlap.reason == .sound)
  }

  /// Too soft for speech and too loud for quiet: it could be the end of a word.
  @Test func aSoftSoundInTheTailIsTranscribedAgain() async throws {
    let soft = Session.audio([(false, 0.3)]).map { $0 * 1.6 }  // +4 dB
    let harness = try await Harness.make(script(tail: soft))
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(run.timings?.overlap.reason == .sound)
    #expect(finalRequestIsTheWholeFile(harness))
  }

  /// The user talks on for 120 ms: an early transcript would come too late to be of use.
  @Test func aTailThatIsQuietTooLateStartsNothing() async throws {
    let harness = try await Harness.make(script(
      spoken: Session.audio([(false, 0.3), (true, 2)]),
      duringTail: {
        $0.recorder.hear(Session.audio([(true, 0.12), (false, 0.2)]))
        await $0.earlyWorkEnds()
      }
    ))
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(harness.chat.requestBodies.count == 1)
    #expect(try engine(harness).segments.isEmpty)
    #expect(harness.transcriber.transcribedFiles.count == 1)
    #expect(run.timings?.overlap.reason == .noQuiet)
    #expect(run.timings?.overlap.text == nil)
  }

  /// A voice from the first sample to the release: nothing says how quiet the room is.
  @Test func withoutAProvenRoomNothingStartsEarly() async throws {
    let harness = try await Harness.make(script(spoken: Session.audio([(true, 2), (false, 0.08)])))
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(try engine(harness).segments.isEmpty)
    #expect(harness.transcriber.transcribedFiles.count == 1)
    #expect(run.timings?.overlap.reason == .noRoom)
    #expect(run.inserted == ["Cleaned. "])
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
    #expect(segments[0].count + segments[2].count == spoken.count + 1_600 + word.count)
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
    #expect(finalRequestIsTheWholeFile(harness))
    #expect(run.timings?.overlap.segmentFallback == .sampleMismatch)
    #expect(run.timings?.overlap.llm == .redone)
  }

  /// The start is so soft that a silence gate over it alone would throw it away; the finished
  /// recording passes. Whatever the early work made of it, the words are pasted.
  @Test func aSoftRecordingThatPassesAsAWholeIsTranscribed() async throws {
    let harness = try await Harness.make(script(
      spoken: Session.square(58, 2) + Session.square(3, 0.06), tail: Session.square(3, 0.1),
      duringTail: {
        $0.recorder.hear(Session.square(3, 0.1))
        await $0.earlyWorkEnds()
      }
    ))
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(run.inserted == ["Cleaned. "])
    #expect(finalRequestIsTheWholeFile(harness))
  }

  /// Screen terms that arrive after the early request make it a different request.
  @Test func aRequestThatChangedIsSentAgain() async throws {
    let gate = Harness.Gate()
    var script = script(duringTail: {
      $0.recorder.hear(Session.audio([(false, 0.1)], seed: 5))
      await $0.chat.arrivals.reaches(1)
      $0.chat.setAnswer("With terms.")
      gate.open()
      await $0.controller.screenContextCapture?.value
    })
    script.screen.enabled = true
    script.screen.terms = ["Quarterly Roadmap", "Tamsin"]
    script.screen.captureGate = gate
    let harness = try await Harness.make(script)
    defer {
      gate.open()
      harness.cleanUp()
    }
    let result = await harness.dictate()

    #expect(harness.chat.requestBodies.count == 2)
    #expect(harness.chat.userMessages.first?.first?.contains("Quarterly Roadmap") == false)
    #expect(harness.chat.userMessages.last?.first?.contains("Quarterly Roadmap") == true)
    #expect(result.inserted == ["With terms. "], "the early answer is never used")
    #expect(result.timings?.overlap.text == .used)
    #expect(result.timings?.overlap.llm == .redone && result.timings?.overlap.reason == .request)
  }

  // MARK: - What is never sent

  /// Two segments are decoded while the user talks, and not one request leaves the Mac.
  @Test func nothingIsSentBeforeTheKeyIsReleased() async throws {
    let sentAtRelease = Harness.Counter()
    let decoded = Harness.Counter()
    let spoken = Session.audio([(true, 9), (false, 0.8), (true, 9), (false, 0.8)])
    let harness = try await Harness.make(script(spoken: spoken, duringTail: {
      for _ in $0.chat.requestBodies { sentAtRelease.add() }
      $0.recorder.hear(Session.audio([(false, 0.1)], seed: 5))
      await $0.earlyWorkEnds()
    }) { index, _ in
      decoded.add()
      return .init(text: "piece \(index)")
    })
    defer { harness.cleanUp() }
    await harness.startRecording()
    await decoded.reaches(2)
    await harness.controller.finish(userPrompt: "")
    #expect(sentAtRelease.count == 0)
    #expect(harness.chat.requestBodies.count == 1)
  }

  /// 300 ms of quiet before the release and 40 ms after it: the room of before says nothing
  /// about what the user goes on to say.
  @Test func quietBeforeTheReleaseStartsNothing() async throws {
    let harness = try await Harness.make(script(
      tail: Session.audio([(true, 0.3)]),
      duringTail: { $0.recorder.hear(Session.audio([(false, 0.04)], seed: 5)) }
    ))
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(try engine(harness).segments.isEmpty)
    #expect(harness.chat.requestBodies.count == 1)
    #expect(finalRequestIsTheWholeFile(harness))
    #expect(run.timings?.overlap.reason == .noQuiet)
  }

  /// The user went on after a pause: the text of before is out of date when it is ready.
  @Test func anEarlyTranscriptThatIsOutOfDateIsNotSent() async throws {
    let decoding = Harness.Counter()
    let decoded = Harness.BlockingGate()
    let harness = try await Harness.make(script(duringTail: {
      $0.recorder.hear(Session.audio([(false, 0.1)], seed: 5))
      await decoding.reaches(1)
      $0.recorder.hear(Session.audio([(true, 0.3), (false, 0.2)]))
      decoded.open()
      await $0.earlyWorkEnds()
    }) { index, _ in
      decoding.add()
      if index == 0 { decoded.wait() }
      return .init(text: "piece \(index)")
    })
    defer { harness.cleanUp() }
    let result = await harness.dictate()
    #expect(result.inserted == ["Cleaned. "])
    #expect(harness.chat.userMessages.map { $0.first?.contains("the whole file") } == [true])
    #expect(result.timings?.overlap.reason == .sound && result.timings?.overlap.llm == nil)
  }

  @Test func escapeDuringTheTailCancelsTheRequestAndPastesNothing() async throws {
    let answer = Harness.BlockingGate()
    let sent = Harness.Counter()
    var script = script(duringTail: {
      $0.recorder.hear(Session.audio([(false, 0.1)], seed: 5))
      await $0.chat.arrivals.reaches(1)
      sent.add()
      await Harness.untilCancelled()
    })
    script.llmGate = answer
    let harness = try await Harness.make(script)
    defer {
      answer.open()
      harness.cleanUp()
    }
    let run = Task { await harness.dictate() }
    await sent.reaches(1)
    await harness.controller.cancel()
    answer.open()
    let result = await run.value
    #expect(result.inserted.isEmpty)
    #expect(result.state == .idle)
    #expect(harness.chat.requestBodies.count == 1)
    #expect(harness.transcriber.transcribedFiles.isEmpty)
  }

  /// Escape while the early transcript is being made: its text comes back, and is not sent.
  @Test func escapeBeforeTheRequestSendsNothing() async throws {
    let decoding = Harness.Counter()
    let decoded = Harness.BlockingGate()
    let harness = try await Harness.make(script(duringTail: {
      $0.recorder.hear(Session.audio([(false, 0.1)], seed: 5))
      await Harness.untilCancelled()
    }) { index, _ in
      decoding.add()
      decoded.wait()
      return .init(text: "piece \(index)")
    })
    defer { harness.cleanUp() }
    let run = Task { await harness.dictate() }
    await decoding.reaches(1)
    let early = await harness.controller.earlyWork
    await harness.controller.cancel()
    decoded.open()
    await early?.value
    #expect(await run.value.inserted.isEmpty)
    #expect(harness.chat.requestBodies.isEmpty)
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

  /// Speech so soft that the gate needs the whole recording to tell: it waits for that, although
  /// the early transcript is there.
  @Test func softSpeechIsSentOnlyOnceTheGateHasPassedIt() async throws {
    let soft = Session.square(58, 2) + Session.square(3, 0.3)
    let harness = try await Harness.make(script(
      spoken: soft, tail: Session.square(3, 0.3),
      duringTail: {
        $0.recorder.hear(Session.square(3, 0.1))
        await $0.earlyWorkEnds()
      }
    ))
    defer { harness.cleanUp() }
    let run = await harness.dictate()
    #expect(run.inserted == ["Cleaned. "])
    #expect(harness.chat.requestBodies.count == 1)
    #expect(run.timings?.overlap.text == .used, "the transcript was early")
    #expect(run.timings?.overlap.llm == nil, "the request was not")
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

  /// Long enough for a segment, with a pause to cut it at.
  private static let long = Session.audio([(true, 9), (false, 0.8), (true, 2), (false, 0.3)])

  /// Command Mode's prompt keeps a conversation, as any other prompt can.
  @Test func aConversationIsTranscribedWhole() async throws {
    let harness = try await Harness.make(script(spoken: Self.long, duringTail: {
      $0.recorder.hear(Session.audio([(false, 0.1)], seed: 5))
    }))
    defer { harness.cleanUp() }
    let prompt = PromptConfiguration(
      name: "Chat", systemPrompt: "", userPrompt: "", conversationModeEnabled: true
    )
    await harness.startRecording(prompt: prompt)
    await harness.controller.finish(userPrompt: "", activePrompt: prompt)
    #expect(harness.chat.requestBodies.count == 1)
    #expect(try engine(harness).segments.isEmpty)
    #expect(harness.transcriber.transcribedFiles.count == 1)
    #expect(harness.reports.stageTimings.last?.overlap == DictationOverlapTimings())
  }

  /// Command Mode and Beeper want the text only. Known at the start, nothing is cut at all; not
  /// known, what was cut is not used.
  @Test(arguments: [true, false])
  func aRecordingForItsTextAloneIsTranscribedWhole(isKnownAtStart: Bool) async throws {
    let harness = try await Harness.make(script(spoken: Self.long, duringTail: {
      $0.recorder.hear(Session.audio([(false, 0.1)], seed: 5))
    }))
    defer { harness.cleanUp() }
    var configuration = Self.configuration(harness)
    configuration.isTranscriptionOnly = isKnownAtStart
    await harness.startRecording(configuration: configuration)
    let result = try await harness.controller.finishTranscriptionOnly()
    #expect(result?.transcript == "the whole file")
    #expect(harness.transcriber.transcribedFiles.count == 1)
    #expect(harness.reports.stageTimings.last?.overlap == DictationOverlapTimings())
    if isKnownAtStart { #expect(try engine(harness).segments.isEmpty) }
  }

  @Test func aCommandTurnIsForItsTextAlone() async throws {
    let harness = try await Harness.make(script())
    defer { harness.cleanUp() }
    let configuration = Self.configuration(harness)
    #expect(!configuration.isTranscriptionOnly)
    #expect(configuration.forCommandTurn(.first).isTranscriptionOnly)
    #expect(configuration.forCommandTurn(.next).isTranscriptionOnly)
  }

  private static func configuration(_ harness: Harness) -> DictationConfiguration {
    DictationConfiguration(
      transcriber: harness.transcriber,
      transcriberSettings: TranscriptionSettings(endpoint: harness.chat.url, model: "replay-file-engine"),
      llm: provider(), llmSettings: LLMSettings(endpoint: harness.chat.url, model: "a/b"),
      llmEnabled: true, screenContextEnabled: false, screenContextCaptureMode: .text,
      clipboardContextEnabled: false, selectedTextEnabled: true, activeTextFieldEnabled: true,
      autoMuteEnabled: false
    )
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

  private static func provider(
    routing: String = "auto", only: String? = nil
  ) -> OpenRouterLLMProvider {
    OpenRouterLLMProvider(
      client: OpenRouterHTTPClient(apiKeyProvider: { nil }), routingPrefProvider: { routing },
      providerChoice: { _ in only }
    )
  }

  private static func call(
    _ text: String = "caf\u{E9}", system: String? = "Clean.", model: String = "a/b",
    session: Int = 1, dictated: String? = nil, by provider: OpenRouterLLMProvider
  ) -> DictationCleanupCall {
    DictationCleanupCall(
      llm: provider, text: text, userPrompt: "",
      settings: LLMSettings(
        endpoint: AppConfig.openrouterChatCompletions, model: model, systemPrompt: system
      ),
      dictation: dictated.map { DictationCleanupRequest(transcript: $0) }, sessionEpoch: session
    )
  }

  @Test func requestsAreComparedByteForByte() {
    let llm = Self.provider()
    let call = Self.call(by: llm)
    #expect(call.isIdentical(to: Self.call(by: llm)))
    // Swift's == takes these two spellings as equal; their bytes differ.
    #expect("caf\u{E9}" == "cafe\u{301}")
    #expect(!call.isIdentical(to: Self.call("cafe\u{301}", by: llm)))
    #expect(!call.isIdentical(to: Self.call(system: nil, by: llm)))
    #expect(!call.isIdentical(to: Self.call(model: "a/c", by: llm)))
    #expect(!call.isIdentical(to: Self.call(session: 2, by: llm)))
    #expect(!call.isIdentical(to: Self.call(dictated: "x", by: llm)))
    #expect(!call.isIdentical(to: Self.call(by: Self.provider())))
  }

  /// The user's routing and own provider are read when the request is made.
  @Test func aChangedRoutingOrProviderIsAnotherRequest() {
    let routing = OSAllocatedUnfairLock(initialState: "auto")
    let only = OSAllocatedUnfairLock<String?>(initialState: nil)
    let llm = OpenRouterLLMProvider(
      client: OpenRouterHTTPClient(apiKeyProvider: { nil }),
      routingPrefProvider: { routing.withLock { $0 } }, providerChoice: { _ in only.withLock { $0 } }
    )
    let call = Self.call(by: llm)
    routing.withLock { $0 = "throughput" }
    #expect(!call.isIdentical(to: Self.call(by: llm)))
    routing.withLock { $0 = "auto" }
    #expect(call.isIdentical(to: Self.call(by: llm)))
    only.withLock { $0 = "chosen" }
    #expect(!call.isIdentical(to: Self.call(by: llm)))
  }
}

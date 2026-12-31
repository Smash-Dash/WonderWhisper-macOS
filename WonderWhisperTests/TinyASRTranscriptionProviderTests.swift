import Foundation
import Testing
@testable import WonderWhisper

/// The TinyASR engine: live and saved audio, vocabulary, packs in memory, cancelling and
/// failures, with a scripted engine in place of the C library and its models.
@Suite(.serialized)
struct TinyASRTranscriptionProviderTests {
  private typealias Box = ParakeetUnifiedLiveTests.Box
  private typealias Clock = CohereNanoTranscriptionProviderTests.FakeClock
  private struct Broken: Error {}

  private func installedStore(_ language: String...) throws -> TinyASRModelStore {
    let store = TinyASRFixture.store()
    for code in language.isEmpty ? ["en"] : language {
      try TinyASRFixture.fill(try #require(TinyASRLanguage.resolve(code)).pack.files, in: store)
    }
    return store
  }

  private func remove(_ store: TinyASRModelStore) {
    try? FileManager.default.removeItem(at: store.directory)
  }

  private func recording(_ samples: [Float]) throws -> URL {
    try DictationAudioFixtures.writeWAV(samples, to: DictationAudioFixtures.temporaryURL())
  }

  private func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<2_000 {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
  }

  // MARK: - Live

  @Test func aDictationIsDecodedInOrderWhileItIsRecorded() async throws {
    let (engine, store, loads) = (FakeTinyASREngine(), try installedStore(), Box<String>())
    defer { remove(store) }
    let provider = TinyASRFixture.provider(engine, store: store, loads: loads)
    let previews = Box<String>()
    await provider.setOnLivePreview { previews.add($0) }

    #expect(await provider.beginLiveStream(settings: TinyASRFixture.settings))
    for seconds in [0.1, 0.2, 0.3] { provider.enqueuePCM16(TinyASRFixture.pcm16(seconds: seconds)) }
    provider.enqueuePCM16(Data())
    #expect(try await provider.endLiveStream() == "live text.")
    await provider.endLiveDictation()

    let session = try #require(engine.liveSessions.first)
    #expect(session.pushedSamples == [1_600, 3_200, 4_800], "in order, waiting for the load included")
    #expect(session.language == "en" && session.finished)
    #expect(previews.all == ["", "partial 1", "partial 2", "partial 3"])
    #expect(loads.all == ["en-ru-uk"] && engine.fileCalls.isEmpty)
    #expect(!engine.usedTheMainThread)
  }

  @Test func anUnchangedPreviewIsNotSentAgain() async throws {
    let (engine, store) = (FakeTinyASREngine(), try installedStore())
    defer { remove(store) }
    engine.onPush = { $0 == 1 ? [.partial([TinyASRWord("same")])] : [] }
    let provider = TinyASRFixture.provider(engine, store: store)
    let previews = Box<String>()
    await provider.setOnLivePreview { previews.add($0) }
    #expect(await provider.beginLiveStream(settings: TinyASRFixture.settings))
    for _ in 0..<3 { provider.enqueuePCM16(TinyASRFixture.pcm16(seconds: 0.1)) }
    _ = try await provider.endLiveStream()
    #expect(previews.all == ["", "same"])
  }

  /// The session's last pass leaves out a sentence: that part of the recording is decoded again.
  @Test func speechTheLiveSessionLeftOutIsFilledIn() async throws {
    let (engine, store) = (FakeTinyASREngine(), try installedStore())
    defer { remove(store) }
    engine.onPush = { _ in [] }
    engine.onFinish = { [.commit([TinyASRWord("Second.", start: 4, end: 6)])] }
    engine.onFile = { _ in [TinyASRWord("First.", start: 1, end: 3)] }
    let provider = TinyASRFixture.provider(engine, store: store)
    let sound = DictationAudioFixtures.sine(seconds: 2, rmsDBFS: -22)
    let quiet = DictationAudioFixtures.sine(seconds: 1, rmsDBFS: -70)
    #expect(await provider.beginLiveStream(settings: TinyASRFixture.settings(vocabulary: ["Priya"])))
    provider.enqueuePCM16(TinyASRFixture.pcm16(quiet + sound + quiet + sound + quiet))
    #expect(try await provider.endLiveStream() == "First. Second.")
    let call = try #require(engine.fileCalls.first)
    #expect(engine.fileCalls.count == 1 && call.samples == 62_400)
    #expect(call.bias.vocabulary == ["Priya"])
  }

  @Test func nothingStreamsWithoutThePackOrTheLanguage() async throws {
    let (engine, store, loads) = (FakeTinyASREngine(), try installedStore(), Box<String>())
    defer { remove(store) }
    let provider = TinyASRFixture.provider(engine, store: store, loads: loads)
    for language in ["de", "fil"] {
      #expect(await provider.beginLiveStream(settings: TinyASRFixture.settings(language: language)) == false)
      await provider.warmUp(settings: TinyASRFixture.settings(language: language))
    }
    #expect(loads.all.isEmpty)
  }

  @Test func aFailedStreamThrowsAndTheRecordingStillWorks() async throws {
    let (engine, store) = (FakeTinyASREngine(), try installedStore())
    defer { remove(store) }
    engine.onPush = { _ in throw TinyASRError.badOutput }
    let provider = TinyASRFixture.provider(engine, store: store)
    #expect(await provider.beginLiveStream(settings: TinyASRFixture.settings))
    provider.enqueuePCM16(TinyASRFixture.pcm16(seconds: 0.1))
    await #expect(throws: TinyASRError.badOutput) { try await provider.endLiveStream() }
    let url = try recording(DictationAudioFixtures.sine(seconds: 1, rmsDBFS: -25))
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(try await provider.transcribe(fileURL: url, settings: TinyASRFixture.settings) == "from file.")
  }

  /// Escape, and at once the next dictation: the first one's text and preview go nowhere.
  @Test func aCancelledDictationLeavesTheNextOneAlone() async throws {
    let (engine, store) = (FakeTinyASREngine(), try installedStore())
    defer { remove(store) }
    let gate = DictationReplayHarness.BlockingGate()
    defer { gate.open() }
    let pushes = Box<Int>()
    engine.onPush = { count in
      pushes.add(count)
      if pushes.all.count == 1 { gate.wait() }
      return [.partial([TinyASRWord("push \(pushes.all.count)")])]
    }
    let provider = TinyASRFixture.provider(engine, store: store)
    let previews = Box<String>()
    await provider.setOnLivePreview { previews.add($0) }
    #expect(await provider.beginLiveStream(settings: TinyASRFixture.settings))
    provider.enqueuePCM16(TinyASRFixture.pcm16(seconds: 0.1))
    #expect(await eventually { pushes.all.count == 1 }, "the first one is in the library")
    await provider.abortLiveStream()
    await provider.endLiveDictation()

    #expect(await provider.beginLiveStream(settings: TinyASRFixture.settings))
    provider.enqueuePCM16(TinyASRFixture.pcm16(seconds: 0.2))
    #expect(try await provider.endLiveStream() == "live text.")
    gate.open()
    #expect(engine.liveSessions.count == 2)
    #expect(!engine.liveSessions[0].finished && engine.liveSessions[1].pushedSamples == [3_200])
    try? await Task.sleep(for: .milliseconds(50))
    #expect(previews.all == ["", "", "push 2"])
  }

  // MARK: - Vocabulary and screen terms

  @Test func termsReachTheLiveSessionAlsoOnesReadWhileSpeaking() async throws {
    let (engine, store) = (FakeTinyASREngine(), try installedStore())
    defer { remove(store) }
    let provider = TinyASRFixture.provider(engine, store: store)
    await provider.updateScreenTerms(["nobody dictates"])
    #expect(await provider.beginLiveStream(settings: TinyASRFixture.settings(vocabulary: ["Priya"])))
    provider.enqueuePCM16(TinyASRFixture.pcm16(seconds: 0.1))
    #expect(await eventually { engine.liveSessions.first?.pushedSamples.count == 1 })
    await provider.updateScreenTerms(["Quarterly Roadmap"])
    _ = try await provider.endLiveStream()
    #expect(engine.liveSessions.first?.usedBiases == [
      TinyASRBias(vocabulary: ["Priya"]),
      TinyASRBias(vocabulary: ["Priya"], screenTerms: ["Quarterly Roadmap"])
    ])
  }

  // MARK: - Saved recordings

  @Test func aRecordingIsDecodedInItsLanguageWithItsTerms() async throws {
    let (engine, store, loads) = (FakeTinyASREngine(), try installedStore("de"), Box<String>())
    defer { remove(store) }
    let provider = TinyASRFixture.provider(engine, store: store, loads: loads)
    let url = try recording(DictationAudioFixtures.sine(seconds: 0.5, rmsDBFS: -25))
    defer { try? FileManager.default.removeItem(at: url) }
    let settings = TinyASRFixture.settings(
      language: "de-DE", vocabulary: ["Müller"], screenTerms: ["Angebot"])
    #expect(try await provider.transcribe(fileURL: url, settings: settings) == "from file.")
    #expect(loads.all == ["fr-de"])
    #expect(engine.fileCalls == [.init(
      samples: 8_000, language: "de",
      bias: TinyASRBias(vocabulary: ["Müller"], screenTerms: ["Angebot"]), isGreedy: false)])
    #expect(!engine.usedTheMainThread)
  }

  @Test func whatIsMissingIsSaid() async throws {
    let (engine, store) = (FakeTinyASREngine(), try installedStore())
    defer { remove(store) }
    let provider = TinyASRFixture.provider(engine, store: store)
    let url = try recording(DictationAudioFixtures.sine(seconds: 0.5, rmsDBFS: -25))
    defer { try? FileManager.default.removeItem(at: url) }
    let german = try #require(TinyASRLanguage.resolve("de")).pack
    await #expect(throws: TinyASRError.packMissing(german)) {
      try await provider.transcribe(fileURL: url, settings: TinyASRFixture.settings(language: "de"))
    }
    await #expect(throws: TinyASRError.unsupportedLanguage("fil")) {
      try await provider.transcribe(fileURL: url, settings: TinyASRFixture.settings(language: "fil"))
    }
    #expect(TinyASRError.packMissing(german).errorDescription?.contains("French and German") == true)
  }

  @Test func aCancelledTranscriptionStopsInTheDecoder() async throws {
    let (engine, store) = (FakeTinyASREngine(), try installedStore())
    defer { remove(store) }
    let gate = DictationReplayHarness.BlockingGate()
    defer { gate.open() }
    engine.beforeFile = { gate.wait() }
    let provider = TinyASRFixture.provider(engine, store: store)
    let url = try recording(DictationAudioFixtures.sine(seconds: 0.5, rmsDBFS: -25))
    defer { try? FileManager.default.removeItem(at: url) }
    let task = Task { try await provider.transcribe(fileURL: url, settings: TinyASRFixture.settings) }
    #expect(await eventually { engine.fileCalls.count == 1 })
    task.cancel()
    gate.open()
    await #expect(throws: CancellationError.self) { try await task.value }
  }

  // MARK: - Packs in memory

  @Test func onePackIsInMemoryAndAnotherLanguageTakesItsPlace() async throws {
    let (engine, store, loads) = (FakeTinyASREngine(), try installedStore("en", "de"), Box<String>())
    defer { remove(store) }
    let provider = TinyASRFixture.provider(engine, store: store, loads: loads)
    await provider.warmUp(settings: TinyASRFixture.settings)
    await provider.warmUp(settings: TinyASRFixture.settings(language: "uk"))
    #expect(loads.all == ["en-ru-uk"], "the same pack knows both")
    #expect(await provider.statusSnapshot().loaded == .english)
    await provider.warmUp(settings: TinyASRFixture.settings(language: "fr"))
    #expect(loads.all == ["en-ru-uk", "fr-de"])
    #expect(await provider.statusSnapshot().loaded?.id == "fr-de")
  }

  @Test func thePackIsReleasedWhenIdleButNotWhileTheAppIsBusy() async throws {
    let (engine, store, clock) = (FakeTinyASREngine(), try installedStore(), Clock())
    defer { remove(store) }
    let busy = CohereNanoTranscriptionProviderTests.Recorder()
    await busy.setBusy(true)
    let provider = TinyASRFixture.provider(engine, store: store, keep: 600, clock: clock)
    await provider.setBusyCheck { await busy.busy }
    await provider.warmUp(settings: TinyASRFixture.settings)
    #expect(await eventually { await clock.requested == [600] })
    await clock.elapse()
    #expect(await eventually { await clock.requested == [600, 600] }, "busy: another period")
    #expect(await provider.statusSnapshot().loaded == .english)
    await busy.setBusy(false)
    await clock.elapse()
    #expect(await eventually { await provider.statusSnapshot().loaded == nil })
  }

  @Test func alwaysKeepsThePack() async throws {
    let (engine, store, clock) = (FakeTinyASREngine(), try installedStore(), Clock())
    defer { remove(store) }
    let provider = TinyASRFixture.provider(engine, store: store, keep: nil, clock: clock)
    await provider.warmUp(settings: TinyASRFixture.settings)
    #expect(await clock.requested.isEmpty)
    #expect(await provider.statusSnapshot().loaded == .english)
  }

  @Test func aFailedLoadIsReportedAndTheNextOneTriesAgain() async throws {
    let (engine, store, attempts) = (FakeTinyASREngine(), try installedStore(), Box<Int>())
    defer { remove(store) }
    let provider = TinyASRTranscriptionProvider(
      store: store,
      loader: { _, _ in
        attempts.add(1)
        if attempts.all.count == 1 { throw TinyASRError.loadFailed("bad file") }
        return engine
      }, keepResidentSeconds: { nil }, log: SpeechEngineLog { _, _ in })
    await provider.warmUp(settings: TinyASRFixture.settings)
    let failed = await provider.statusSnapshot()
    #expect(failed.loaded == nil && failed.loading == nil)
    #expect(failed.failures[.english]?.contains("bad file") == true)
    await provider.warmUp(settings: TinyASRFixture.settings)
    #expect(await provider.statusSnapshot() == TinyASRRuntimeSnapshot(loaded: .english))
  }

  /// Deleting the files during a dictation takes nothing from it.
  @Test func deletingLetsGoOfThePackAndItsFiles() async throws {
    let (engine, store) = (FakeTinyASREngine(), try installedStore())
    defer { remove(store) }
    let provider = TinyASRFixture.provider(engine, store: store)
    #expect(await provider.beginLiveStream(settings: TinyASRFixture.settings))
    provider.enqueuePCM16(TinyASRFixture.pcm16(seconds: 0.1))
    #expect(await eventually { engine.liveSessions.first?.pushedSamples.count == 1 })
    try await provider.delete(.english)
    #expect(await provider.statusSnapshot() == TinyASRRuntimeSnapshot())
    #expect(!store.isInstalled(.english))
    provider.enqueuePCM16(TinyASRFixture.pcm16(seconds: 0.1))
    #expect(try await provider.endLiveStream() == "live text.")
    #expect(await provider.beginLiveStream(settings: TinyASRFixture.settings) == false)
  }
}

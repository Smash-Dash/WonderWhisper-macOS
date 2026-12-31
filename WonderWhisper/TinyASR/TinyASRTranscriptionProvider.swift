import Foundation

/// What the shared TinyASR provider has in memory, read by Settings.
struct TinyASRRuntimeSnapshot: Equatable, Sendable {
  var loaded: TinyASRPack?
  var loading: TinyASRPack?
  /// The last load failure of each pack, until it loads or is downloaded again.
  var failures: [TinyASRPack: String] = [:]
}

/// On-device TinyASR (Telegram's Zipformer models, about 35 MB for a few languages) on the CPU.
/// Decodes a dictation while it is recorded, and saved recordings in one go. The dictation
/// language decides the pack; one pack is in memory at a time, released like the other local
/// models under "Keep model in memory".
actor TinyASRTranscriptionProvider: LocalLiveTranscribing {
  static let shared = TinyASRTranscriptionProvider()
  static let transcriptionModel = "tinyasr-local"

  typealias Loader = @Sendable (
    _ pack: TinyASRPack, _ store: TinyASRModelStore
  ) throws -> any TinyASREngine

  private let store: TinyASRModelStore
  private let loader: Loader
  private let keepResidentSeconds: @Sendable () -> TimeInterval?
  private let idleSleep: @Sendable (TimeInterval) async -> Void
  private let log: SpeechEngineLog

  private var loaded: (pack: TinyASRPack, engine: any TinyASREngine)?
  private var loading: (id: UUID, pack: TinyASRPack, task: Task<any TinyASREngine, Error>)?
  private var failures: [TinyASRPack: String] = [:]
  private var busyCheck: (@Sendable () async -> Bool)?
  private var idleUnloadTask: Task<Void, Never>?
  /// Bumped on every restart or cancel of the idle clock, so a stale timer never unloads.
  private var idleToken = 0

  private var onLivePreview: (@Sendable (String) -> Void)?
  /// The dictation being decoded while it is recorded.
  private var live: LiveDictation?
  private nonisolated let liveAudio = LiveAudio()

  init(
    store: TinyASRModelStore = .shared,
    loader: @escaping Loader = { try TinyASRModels(pack: $0, store: $1) },
    keepResidentSeconds: @escaping @Sendable () -> TimeInterval? = {
      ParakeetKeepInMemory.current().idleSeconds
    },
    idleSleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
      try? await Task.sleep(for: .seconds(seconds))
    },
    log: SpeechEngineLog = .engine(category: "TinyASR")
  ) {
    self.store = store
    self.loader = loader
    self.keepResidentSeconds = keepResidentSeconds
    self.idleSleep = idleSleep
    self.log = log
  }

  static func isTinyASRModel(_ model: String) -> Bool {
    model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == transcriptionModel
  }

  // MARK: - State

  func setBusyCheck(_ check: @escaping @Sendable () async -> Bool) {
    busyCheck = check
  }

  func statusSnapshot() -> TinyASRRuntimeSnapshot {
    TinyASRRuntimeSnapshot(loaded: loaded?.pack, loading: loading?.pack, failures: failures)
  }

  // MARK: - Files

  /// Downloads the pack. `replacing` fetches it again although it is there: it did not load.
  func install(
    _ pack: TinyASRPack, replacing: Bool, progress: @escaping @Sendable (Double) -> Void
  ) async throws {
    try await store.download(pack, replacing: replacing, progress: progress)
    if replacing { unload(pack, reason: "files replaced") }
    failures[pack] = nil
  }

  func delete(_ pack: TinyASRPack) throws {
    unload(pack, reason: "files deleted")
    failures[pack] = nil
    try store.delete(pack)
  }

  // MARK: - Load and unload

  /// A dictation is starting: load its pack in the background while the user speaks. Does nothing
  /// when it is not downloaded.
  func warmUp(settings: TranscriptionSettings) async {
    guard let language = TinyASRLanguage.resolve(settings.language),
          store.isInstalled(language.pack) else { return }
    cancelIdleUnload()
    do {
      _ = try await readyEngine(language.pack)
      // A key-down that never transcribes (a cancelled dictation) must still unload later.
      scheduleIdleUnload()
    } catch {
      log.error("[TinyASR] warm-up failed \(SpeechEngineLog.describe(error))")
    }
  }

  private func readyEngine(_ pack: TinyASRPack) async throws -> any TinyASREngine {
    if let loaded, loaded.pack == pack { return loaded.engine }
    if let loading, loading.pack == pack { return try await loading.task.value }
    guard store.isInstalled(pack) else { throw TinyASRError.packMissing(pack) }
    let (id, loader, store) = (UUID(), loader, store)
    let started = DictationClock.now()
    let task = Task { try await TinyASRWork().run { try loader(pack, store) } }
    loading = (id, pack, task)
    do {
      let engine = try await task.value
      // Another pack was asked for, or this one deleted, meanwhile: serve this caller, keep nothing.
      guard loading?.id == id else { return engine }
      loading = nil
      loaded = (pack, engine)
      failures[pack] = nil
      let ms = Int((DictationClock.now() - started) * 1000)
      log.log("[TinyASR] load done pack=\(pack.id) loadMs=\(ms)")
      return engine
    } catch {
      if loading?.id == id {
        loading = nil
        failures[pack] = error.localizedDescription
      }
      throw error
    }
  }

  /// Restarts the idle clock under "Keep model in memory" (never unloads when that is Always).
  func scheduleIdleUnload() {
    cancelIdleUnload()
    guard loaded != nil, let seconds = keepResidentSeconds() else { return }
    let token = idleToken
    idleUnloadTask = Task { [weak self, idleSleep] in
      await idleSleep(seconds)
      guard !Task.isCancelled else { return }
      await self?.performIdleUnload(after: seconds, token: token)
    }
  }

  private func cancelIdleUnload() {
    idleToken += 1
    idleUnloadTask?.cancel()
    idleUnloadTask = nil
  }

  private func performIdleUnload(after seconds: TimeInterval, token: Int) async {
    guard loaded != nil, token == idleToken else { return }
    // Never during a recording, meeting or transcription: wait another idle period.
    if let busyCheck, await busyCheck() {
      if token == idleToken { scheduleIdleUnload() }
      return
    }
    // A warm-up or transcription restarted the clock while the busy check ran.
    guard token == idleToken else { return }
    unload(reason: "idle timeout \(Int(seconds))s")
  }

  /// Lets go of the pack. A recognition that still runs keeps it until it is done.
  func unload(reason: String) {
    cancelIdleUnload()
    loading = nil
    guard let pack = loaded?.pack else { return }
    loaded = nil
    log.log("[TinyASR] unload pack=\(pack.id) reason=\(reason)")
  }

  private func unload(_ pack: TinyASRPack, reason: String) {
    if loaded?.pack == pack || loading?.pack == pack { unload(reason: reason) }
  }

  // MARK: - Saved recordings

  func transcribe(fileURL: URL, settings: TranscriptionSettings) async throws -> String {
    guard let language = TinyASRLanguage.resolve(settings.language) else {
      throw TinyASRError.unsupportedLanguage(settings.language ?? "")
    }
    cancelIdleUnload()
    defer { scheduleIdleUnload() }
    // Not on the actor: a dictation that starts meanwhile must not wait for a long file.
    let samples = try await TinyASRWork().run {
      try QwenAudioDecoder.decode16kMonoFloat(from: fileURL)
    }
    guard !samples.isEmpty else { return "" }
    let engine = try await readyEngine(language.pack)
    let bias = Self.bias(for: settings)
    let started = DictationClock.now()
    let cancellation = Cancellation()
    let result = try await withTaskCancellationHandler {
      try await TinyASRWork().run {
        func words(_ samples: [Float], _ isGreedy: Bool) throws -> [TinyASRWord] {
          try engine.words(
            in: samples, language: language.code, bias: bias, isGreedy: isGreedy,
            isCancelled: { cancellation.isCancelled })
        }
        return try TinyASRRepair.fill(words(samples, false), samples: samples, decode: words)
      }
    } onCancel: {
      cancellation.cancel()
    }
    let text = TinyASRTranscript.finalText(of: result.words)
    let ms = Int((DictationClock.now() - started) * 1000)
    log.log(
      "[TinyASR] transcribe samples=\(samples.count) language=\(language.code) "
        + "vocabulary=\(bias.vocabulary.count) screenTerms=\(bias.screenTerms.count) ms=\(ms) "
        + "repaired=\(result.repaired) chars=\(text.count)")
    return text
  }

  private static func bias(for settings: TranscriptionSettings) -> TinyASRBias {
    TinyASRBias(vocabulary: settings.vocabularyTerms, screenTerms: settings.onDeviceScreenTerms)
  }

  // MARK: - Live dictation

  /// Receives the live text of a dictation ("" when one starts).
  func setOnLivePreview(_ callback: (@Sendable (String) -> Void)?) {
    onLivePreview = callback
  }

  /// Starts decoding when the language's pack is downloaded; audio then goes to `enqueuePCM16` and
  /// waits there while the pack loads. Returns whether it started.
  func beginLiveStream(settings: TranscriptionSettings) -> Bool {
    guard let language = TinyASRLanguage.resolve(settings.language),
          store.isInstalled(language.pack) else { return false }
    abortLiveStream()
    cancelIdleUnload()
    let audio = liveAudio.open()
    let dictation = LiveDictation(bias: Self.bias(for: settings))
    dictation.task = Task { try await self.decode(audio, of: dictation, in: language) }
    live = dictation
    onLivePreview?("")
    return true
  }

  /// 16 kHz mono PCM16 from the recorder, in order. Only hands it over: safe on the audio queue.
  nonisolated func enqueuePCM16(_ data: Data) { liveAudio.add(data) }

  /// Terms of the window dictated into, read while the user is already speaking.
  func updateScreenTerms(_ terms: [String]) {
    guard let live else { return }
    live.bias.screenTerms = terms
    live.stream?.setBias(live.bias)
  }

  /// Final text after the recorder stopped; throws when decoding failed (the caller then
  /// transcribes the recording).
  func endLiveStream() async throws -> String {
    liveAudio.close()
    guard let task = live?.task else { return "" }
    defer { scheduleIdleUnload() }
    return try await task.value
  }

  /// Drops a live dictation (silent clip, cancel, failed start) and its text.
  func abortLiveStream() {
    liveAudio.close()
    live?.task?.cancel()
  }

  func endLiveDictation() async {
    abortLiveStream()
    live = nil
    scheduleIdleUnload()
  }

  private func decode(
    _ audio: AsyncStream<Data>, of dictation: LiveDictation, in language: TinyASRLanguage
  ) async throws -> String {
    let engine = try await readyEngine(language.pack)
    let stream = TinyASRStream(engine: engine, language: language.code, bias: dictation.bias)
    dictation.stream = stream
    for await chunk in audio {
      guard let text = try await stream.push(chunk), !Task.isCancelled else { continue }
      onLivePreview?(text)
    }
    try Task.checkCancellation()
    let started = DictationClock.now()
    let cancellation = Cancellation()
    let result = try await withTaskCancellationHandler {
      try await stream.finish(isCancelled: { cancellation.isCancelled })
    } onCancel: {
      cancellation.cancel()
    }
    let ms = Int((DictationClock.now() - started) * 1000)
    log.log(
      "[TinyASR] live done language=\(language.code) "
        + "audioSeconds=\(String(format: "%.1f", result.audioSeconds)) finishMs=\(ms) "
        + "vocabulary=\(dictation.bias.vocabulary.count) "
        + "screenTerms=\(dictation.bias.screenTerms.count) "
        + "repaired=\(result.repairedSpans) chars=\(result.text.count)")
    return result.text
  }

  /// One live dictation. Only the actor touches it.
  private final class LiveDictation {
    var bias: TinyASRBias
    var task: Task<String, Error>?
    var stream: TinyASRStream?
    init(bias: TinyASRBias) { self.bias = bias }
  }

  /// The recorder's audio on its way to the decoder.
  private final class LiveAudio: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<Data>.Continuation?

    func open() -> AsyncStream<Data> {
      let (audio, continuation) = AsyncStream.makeStream(of: Data.self)
      lock.withLock { self.continuation = continuation }
      return audio
    }

    func add(_ data: Data) {
      guard !data.isEmpty else { return }
      lock.withLock { continuation }?.yield(data)
    }

    func close() {
      lock.withLock {
        continuation?.finish()
        continuation = nil
      }
    }
  }

  /// A flag the decoding thread can read.
  private final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isCancelled: Bool { lock.withLock { value } }
    func cancel() { lock.withLock { value = true } }
  }
}

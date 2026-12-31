import CryptoKit
import Foundation
@testable import WonderWhisper

/// Stands in for a loaded TinyASR pack: answers from a script and notes what it was asked. No
/// model files, no C library.
final class FakeTinyASREngine: TinyASREngine, @unchecked Sendable {
  struct FileCall: Equatable {
    let samples: Int
    let language: String
    let bias: TinyASRBias
    let isGreedy: Bool
  }

  private let lock = NSLock()
  private var calls: [FileCall] = []
  private var sessions: [FakeTinyASRSession] = []
  private var ranOnMain = false

  /// The session's answer to its nth push (from 1), and to the end of the audio.
  var onPush: @Sendable (_ count: Int) throws -> [TinyASREvent] = { count in
    [.partial([TinyASRWord("partial"), TinyASRWord("\(count)")])]
  }
  var onFinish: @Sendable () throws -> [TinyASREvent] = {
    [.commit([TinyASRWord("live", start: 0, end: 60), TinyASRWord("text.", start: 60, end: 120)])]
  }
  /// The words of finished audio.
  var onFile: @Sendable (FileCall) throws -> [TinyASRWord] = { _ in
    [TinyASRWord("from", start: 0, end: 60), TinyASRWord("file.", start: 60, end: 120)]
  }
  /// Runs before each answer for finished audio, on the decoding thread.
  var beforeFile: @Sendable () -> Void = {}

  var fileCalls: [FileCall] { lock.withLock { calls } }
  var liveSessions: [FakeTinyASRSession] { lock.withLock { sessions } }
  var usedTheMainThread: Bool { lock.withLock { ranOnMain } }

  func noteThread() {
    let isMain = Thread.isMainThread
    lock.withLock { ranOnMain = ranOnMain || isMain }
  }

  func makeSession(language: String, bias: TinyASRBias) throws -> any TinyASRLiveSession {
    noteThread()
    let session = FakeTinyASRSession(engine: self, language: language, bias: bias)
    lock.withLock { sessions.append(session) }
    return session
  }

  func words(
    in samples: [Float], language: String, bias: TinyASRBias, isGreedy: Bool,
    isCancelled: () -> Bool
  ) throws -> [TinyASRWord] {
    noteThread()
    let call = FileCall(samples: samples.count, language: language, bias: bias, isGreedy: isGreedy)
    lock.withLock { calls.append(call) }
    beforeFile()
    if isCancelled() { throw CancellationError() }
    return try onFile(call)
  }
}

final class FakeTinyASRSession: TinyASRLiveSession, @unchecked Sendable {
  let language: String
  private let engine: FakeTinyASREngine
  private let lock = NSLock()
  private var pushes: [Int] = []
  private var biases: [TinyASRBias]
  private var isFinished = false

  init(engine: FakeTinyASREngine, language: String, bias: TinyASRBias) {
    self.engine = engine
    self.language = language
    biases = [bias]
  }

  var pushedSamples: [Int] { lock.withLock { pushes } }
  /// The bias it was opened with, then every later one.
  var usedBiases: [TinyASRBias] { lock.withLock { biases } }
  var finished: Bool { lock.withLock { isFinished } }

  func setBias(_ bias: TinyASRBias) { lock.withLock { biases.append(bias) } }

  func push(_ samples: [Float]) throws -> [TinyASREvent] {
    engine.noteThread()
    let count = lock.withLock {
      pushes.append(samples.count)
      return pushes.count
    }
    return try engine.onPush(count)
  }

  func finish() throws -> [TinyASREvent] {
    engine.noteThread()
    lock.withLock { isFinished = true }
    return try engine.onFinish()
  }
}

/// A pack folder in the temporary directory, removed by the test that made it.
enum TinyASRFixture {
  static let settings = settings()

  static func settings(
    language: String? = "en", vocabulary: [String] = [], screenTerms: [String] = []
  ) -> TranscriptionSettings {
    var settings = TranscriptionSettings(
      endpoint: AppConfig.groqAudioTranscriptions,
      model: TinyASRTranscriptionProvider.transcriptionModel, language: language,
      vocabularyTerms: vocabulary)
    settings.onDeviceScreenTerms = screenTerms
    return settings
  }

  static func store(
    fetch: @escaping TinyASRModelStore.Fetch = { _, _, _ in throw URLError(.notConnectedToInternet) },
    free: Int64? = nil
  ) -> TinyASRModelStore {
    TinyASRModelStore(
      directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("ww-tinyasr-\(UUID().uuidString)", isDirectory: true),
      fetch: fetch, capacity: { _ in free })
  }

  /// Files of the right names and sizes (sparse, so they take no space): what a finished download
  /// looks like to the store.
  static func fill(_ files: [TinyASRModelFile], in store: TinyASRModelStore) throws {
    try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
    for file in files {
      let url = store.url(of: file)
      try Data().write(to: url)
      let handle = try FileHandle(forWritingTo: url)
      try handle.truncate(atOffset: UInt64(file.bytes))
      try handle.close()
    }
  }

  static func provider(
    _ engine: FakeTinyASREngine, store: TinyASRModelStore,
    keep: TimeInterval? = nil, clock: CohereNanoTranscriptionProviderTests.FakeClock? = nil,
    log: SpeechEngineLog = SpeechEngineLog { _, _ in },
    loads: ParakeetUnifiedLiveTests.Box<String>? = nil
  ) -> TinyASRTranscriptionProvider {
    TinyASRTranscriptionProvider(
      store: store,
      loader: { pack, _ in
        loads?.add(pack.id)
        return engine
      },
      keepResidentSeconds: { keep },
      idleSleep: { seconds in await clock?.sleep(seconds) },
      log: log)
  }

  /// A published file with this content, and its description.
  static func published(_ name: String, _ content: Data) throws -> (file: TinyASRModelFile, gzip: Data) {
    let gzip = try gzip(content)
    let hash = SHA256.hash(data: gzip).map { String(format: "%02x", $0) }.joined()
    return (
      TinyASRModelFile(
        name: name, downloadBytes: Int64(gzip.count), sha256: hash, bytes: Int64(content.count)),
      gzip)
  }

  /// `name` and `comment` go into the header, as `gzip` writes the file's name.
  static func gzip(_ content: Data, name: String? = nil, comment: String? = nil) throws -> Data {
    var data = Data([0x1f, 0x8b, 8, (name == nil ? 0 : 0x08) | (comment == nil ? 0 : 0x10),
                     0, 0, 0, 0, 0, 3])
    for text in [name, comment].compactMap({ $0 }) { data += Data(text.utf8) + [0] }
    data += try (content as NSData).compressed(using: .zlib) as Data
    data += [0, 0, 0, 0]
    let size = UInt32(content.count)
    data += (0..<4).map { UInt8(truncatingIfNeeded: size >> ($0 * 8)) }
    return data
  }

  static func pcm16(seconds: Double) -> Data { Data(count: Int(seconds * 16_000) * 2) }

  static func pcm16(_ samples: [Float]) -> Data {
    samples.reduce(into: Data(capacity: samples.count * 2)) { data, sample in
      withUnsafeBytes(of: Int16(max(-1, min(1, sample)) * 32_767).littleEndian) {
        data.append(contentsOf: $0)
      }
    }
  }
}

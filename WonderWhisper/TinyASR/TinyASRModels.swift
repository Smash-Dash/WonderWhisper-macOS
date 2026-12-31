import Foundation
import CTinyASR

/// A pack in memory: the C library's models. They can serve several recognitions at once, each on
/// a thread of its own. Sessions and files hold on to them, so they are freed after the last one.
final class TinyASRModels: TinyASREngine, @unchecked Sendable {
  // Set up here and only read afterwards.
  private let models: OpaquePointer

  /// Reads the pack from disk: about 0.1 s.
  init(pack: TinyASRPack, store: TinyASRModelStore) throws {
    var reason = [CChar](repeating: 0, count: Self.reasonLength)
    guard let models = tinyasr_load_file(
      store.url(of: pack.recognizer).path, store.url(of: .voiceActivity).path,
      &reason, reason.count
    ) else { throw TinyASRError.loadFailed(Self.text(reason)) }
    guard tinyasr_set_para_file(
      models, store.url(of: .paragraphs).path, &reason, reason.count
    ) == 1 else {
      tinyasr_free(models)
      throw TinyASRError.loadFailed(Self.text(reason))
    }
    _ = tinyasr_use_gcd(models)
    self.models = models
  }

  deinit { tinyasr_free(models) }

  func makeSession(language: String, bias: TinyASRBias) throws -> any TinyASRLiveSession {
    try TinyASRSession(models: self, language: language, bias: bias)
  }

  func words(
    in samples: [Float], language: String, bias: TinyASRBias, isGreedy: Bool,
    isCancelled: () -> Bool
  ) throws -> [TinyASRWord] {
    var reason = [CChar](repeating: 0, count: Self.reasonLength)
    guard let file = tinyasr_file_new(
      models, language, isGreedy ? 1 : 0, &reason, reason.count
    ) else {
      throw TinyASRError.sessionFailed(Self.text(reason))
    }
    defer { tinyasr_file_free(file) }
    if !bias.isEmpty {
      tinyasr_file_set_context(file, bias.title, nil, bias.caption, TinyASRBias.score)
    }
    var words: [TinyASRWord] = []
    func drain() throws {
      while let json = tinyasr_file_next(file) {
        if isCancelled() { throw CancellationError() }
        words += try TinyASRWord.parse(String(cString: json))
      }
    }
    // Fed in parts, so a long recording can be cancelled and needs little memory on top.
    for start in stride(from: 0, to: samples.count, by: Self.partSamples) {
      if isCancelled() { throw CancellationError() }
      let part = samples[start..<min(start + Self.partSamples, samples.count)]
      part.withUnsafeBufferPointer { tinyasr_file_push(file, $0.baseAddress, $0.count) }
      try drain()
    }
    tinyasr_file_finish(file)
    try drain()
    return words
  }

  /// Ten seconds.
  private static let partSamples = 160_000
  private static let reasonLength = 512

  private static func text(_ reason: [CChar]) -> String {
    reason.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } ?? "" }
  }

  /// `tinyasr_session`: live audio.
  private final class TinyASRSession: TinyASRLiveSession {
    private let session: OpaquePointer
    private let models: TinyASRModels

    init(models: TinyASRModels, language: String, bias: TinyASRBias) throws {
      var reason = [CChar](repeating: 0, count: reasonLength)
      guard let session = tinyasr_session_new(
        models.models, language, nil, 0, 0, &reason, reason.count
      ) else { throw TinyASRError.sessionFailed(text(reason)) }
      self.session = session
      self.models = models
      if !bias.isEmpty { setBias(bias) }
    }

    deinit {
      // The models are freed after the last session that uses them.
      withExtendedLifetime(models) { tinyasr_session_free(session) }
    }

    func setBias(_ bias: TinyASRBias) {
      tinyasr_session_set_context(session, bias.title, nil, bias.caption, TinyASRBias.score)
    }

    func push(_ samples: [Float]) throws -> [TinyASREvent] {
      try events(samples.withUnsafeBufferPointer {
        tinyasr_session_push(session, $0.baseAddress, $0.count)
      })
    }

    func finish() throws -> [TinyASREvent] {
      try events(tinyasr_session_finish(session))
    }

    /// The library's answer lives until its next call, so it is read at once.
    private func events(_ json: UnsafePointer<CChar>?) throws -> [TinyASREvent] {
      guard let json else { return [] }
      return try TinyASREvent.parse(String(cString: json))
    }
  }
}

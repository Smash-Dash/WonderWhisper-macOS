import Accelerate
import Foundation

/// One dictation decoded while it is recorded: feeds the session on its own queue, keeps the
/// transcript, and at the end fills in what the session missed.
final class TinyASRStream: @unchecked Sendable {
  // Everything below `work` is touched on its queue only.
  private let work = TinyASRWork()
  private let engine: any TinyASREngine
  private let language: String
  private var bias: TinyASRBias
  private var session: (any TinyASRLiveSession)?
  private var transcript = TinyASRTranscript()
  private var shown = ""
  private var recorded: [Int16] = []

  struct Result: Sendable {
    let text: String
    let audioSeconds: Double
    let repairedSpans: Int
  }

  init(engine: any TinyASREngine, language: String, bias: TinyASRBias) {
    self.engine = engine
    self.language = language
    self.bias = bias
  }

  func setBias(_ bias: TinyASRBias) {
    work.post {
      self.bias = bias
      self.session?.setBias(bias)
    }
  }

  /// 16 kHz mono PCM16. Returns the text so far when it changed.
  func push(_ pcm16: Data) async throws -> String? {
    try await work.run {
      let samples = Self.samples(pcm16)
      self.recorded += samples
      self.transcript.apply(try self.openSession().push(Self.floats(samples)))
      let text = TinyASRTranscript.text(of: self.transcript.words)
      guard text != self.shown else { return nil }
      self.shown = text
      return text
    }
  }

  func finish(isCancelled: @escaping @Sendable () -> Bool) async throws -> Result {
    try await work.run {
      self.transcript.apply(try self.openSession().finish())
      self.session = nil
      let samples = Self.floats(self.recorded)
      // Every final word is committed now; a preview left over is not one.
      let words = self.transcript.committed
      let filled = try TinyASRRepair.fill(words, samples: samples) { part, isGreedy in
        try self.engine.words(
          in: part, language: self.language, bias: self.bias, isGreedy: isGreedy,
          isCancelled: isCancelled)
      }
      return Result(
        text: TinyASRTranscript.finalText(of: filled.words),
        audioSeconds: Double(samples.count) / Double(TinyASRCoverage.sampleRate),
        repairedSpans: filled.repaired)
    }
  }

  private func openSession() throws -> any TinyASRLiveSession {
    if let session { return session }
    let opened = try engine.makeSession(language: language, bias: bias)
    session = opened
    return opened
  }

  private static func samples(_ pcm16: Data) -> [Int16] {
    pcm16.withUnsafeBytes { raw in
      (0..<raw.count / MemoryLayout<Int16>.size).map {
        Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))
      }
    }
  }

  private static func floats(_ samples: [Int16]) -> [Float] {
    vDSP.multiply(1 / 32_768, vDSP.integerToFloatingPoint(samples, floatingPointType: Float.self))
  }
}

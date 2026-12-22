import Foundation

#if canImport(Qwen3ASR)

/// File-based Qwen3-ASR-0.6B. Records finish, then one offline decode.
/// No live streaming. Inference and load verification live on `QwenASRRuntime`.
///
/// Throws `QwenASRError.unhealthy` / `.degenerateTranscript` instead of ever
/// returning garbage; `DictationController` falls back to another engine on
/// those (`QwenASRError.shouldFallBack`).
final class QwenASRTranscriptionProvider: TranscriptionProvider {
  private let log: SpeechEngineLog
  private let runtime: QwenASRRuntime

  /// `runtime` is injectable so tests can point at a scratch model directory
  /// instead of the user's real Qwen/HuggingFace cache.
  init(runtime: QwenASRRuntime = .shared, log: SpeechEngineLog = .engine(category: "QwenASR")) {
    self.runtime = runtime
    self.log = log
  }

  func warmUp() async {
    do {
      try await runtime.warmUp()
    } catch {
      log.error("[QwenASR] warmUp failed: \(SpeechEngineLog.describe(error))")
    }
  }

  func transcribe(fileURL: URL, settings: TranscriptionSettings) async throws -> String {
    let samples = try QwenAudioDecoder.decode16kMonoFloat(from: fileURL)
    guard !samples.isEmpty else { return "" }
    let language = QwenASRManager.languageHint(for: settings.language)
    let context = QwenASRManager.decoderContext(from: settings.vocabularyTerms)
    let chunks = QwenASRManager.transcriptionChunkRanges(sampleCount: samples.count)
    log.log(
      "[QwenASR] transcribe samples=\(samples.count) chunks=\(chunks.count) context=\(context != nil)"
    )
    let text = try await runtime.transcribe(
      samples: samples,
      language: language,
      context: context
    )
    log.log("[QwenASR] result length=\(text.count)")
    return text
  }
}
#else
final class QwenASRTranscriptionProvider: TranscriptionProvider {
  init(runtime: QwenASRRuntime = .shared) {}
  func warmUp() async {}
  func transcribe(fileURL: URL, settings: TranscriptionSettings) async throws -> String {
    throw QwenASRError.frameworkMissing
  }
}
#endif

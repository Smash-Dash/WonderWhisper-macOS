import Foundation

/// One file of a TinyASR download. It is published compressed (gzip) and kept uncompressed.
struct TinyASRModelFile: Hashable, Sendable {
  /// The name on disk; the repository has it as `models/<name>.gz`.
  let name: String
  /// Size of the published `.gz`.
  let downloadBytes: Int64
  /// SHA-256 of the published `.gz`.
  let sha256: String
  /// Size once unpacked.
  let bytes: Int64

  var repositoryPath: String { "models/\(name).gz" }

  /// Hugging Face repository of the TinyASR models and the one commit the app downloads.
  static let repository = "TelegramMessenger/TinyASR"
  static let revision = "0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239"

  /// Finds speech in the audio (Silero VAD). Every pack needs it.
  static let voiceActivity = TinyASRModelFile(
    name: "silero_vad.onnx", downloadBytes: 1_936_861,
    sha256: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13", bytes: 2_204_103)
  /// Sets paragraphs in longer dictations (tinypar), for every language.
  static let paragraphs = TinyASRModelFile(
    name: "tinypar.tpar", downloadBytes: 714_826,
    sha256: "cc84c450dd4e4fd84932e09f1e4154cced22ce2026a2e949d26ceeca072a4d50", bytes: 809_036)
  /// Downloaded once, with the first pack, and used by all of them.
  static let shared = [voiceActivity, paragraphs]
}

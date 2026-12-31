import Foundation
import OSLog

/// Where the speech engines write their log lines. Every line is written in full (`.public`), so
/// a line may carry counts, fixed categories, model names and numeric codes only: never
/// transcript text, vocabulary, a payload, server text, an error description or a file path.
/// Tests pass their own `write` and read exactly what would be logged, before the system could
/// redact any of it.
struct SpeechEngineLog: Sendable {
  private let write: @Sendable (_ line: String, _ isError: Bool) -> Void

  init(write: @escaping @Sendable (_ line: String, _ isError: Bool) -> Void) {
    self.write = write
  }

  /// The shared dictation category only.
  static let dictation = SpeechEngineLog { line, isError in
    if isError {
      AppLog.dictation.error("\(line, privacy: .public)")
    } else {
      AppLog.dictation.log("\(line, privacy: .public)")
    }
  }

  /// The engine's own category and the shared dictation one.
  static func engine(category: String) -> SpeechEngineLog {
    let own = Logger(subsystem: AppConfig.bundleIdentifier, category: category)
    return SpeechEngineLog { line, isError in
      own.notice("\(line, privacy: .public)")
      dictation.write(line, isError)
    }
  }

  func log(_ line: String) { write(line, false) }
  func error(_ line: String) { write(line, true) }

  /// What failed, without anything the error carries: the error's kind and its numeric code.
  /// Descriptions and `userInfo` can hold server text, transcript text or local paths.
  static func describe(_ error: Error) -> String {
    switch error {
    case let error as ProviderError: return "provider=\(error.logCategory)"
    case let error as QwenASRError: return "qwen=\(error.logCategory)"
    case let error as TinyASRError: return "tinyASR=\(error.logCategory)"
    default:
      let error = error as NSError
      return "domain=\(error.domain) code=\(error.code)"
    }
  }
}

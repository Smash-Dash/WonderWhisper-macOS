import Foundation

enum TinyASRError: LocalizedError, Equatable {
  case packMissing(TinyASRPack)
  case unsupportedLanguage(String)
  case damagedDownload(String)
  /// The library's own reason, for Settings. Never logged: it can name a file path.
  case loadFailed(String)
  case sessionFailed(String)
  case badOutput

  var errorDescription: String? {
    switch self {
    case .packMissing(let pack):
      return "TinyASR for \(pack.languageNames) isn't downloaded yet. Download it in "
        + "Settings → Transcription."
    case .unsupportedLanguage(let code):
      return "TinyASR doesn't know \(TinyASRLanguage.name(of: code)). Choose another language or "
        + "model in Settings → Transcription."
    case .damagedDownload(let file):
      return "The downloaded file \(file) is damaged. Download the model again."
    case .loadFailed(let reason): return "TinyASR's files could not be read (\(reason))."
    case .sessionFailed(let reason): return "TinyASR could not start (\(reason))."
    case .badOutput: return "TinyASR returned an answer the app can't read."
    }
  }

  /// The kind of failure for logs, without anything it carries.
  var logCategory: String {
    switch self {
    case .packMissing: return "packMissing"
    case .unsupportedLanguage: return "unsupportedLanguage"
    case .damagedDownload: return "damagedDownload"
    case .loadFailed: return "loadFailed"
    case .sessionFailed: return "sessionFailed"
    case .badOutput: return "badOutput"
    }
  }
}

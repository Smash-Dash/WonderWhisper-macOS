import Foundation

enum LocalCleanupError: LocalizedError, Equatable {
  case notDownloaded
  case unsupported
  case dictationOnly
  case unfinished
  case emptyAnswer
  case timedOut
  case damagedDownload(String)
  case doubtful(LocalCleanupGuard.Finding)

  var errorDescription: String? {
    switch self {
    case .notDownloaded:
      return "The private clean-up model isn't downloaded yet. Download it in Settings → Models."
    case .unsupported: return "This Mac can't run the private clean-up model."
    case .dictationOnly: return "The private clean-up model works for dictation only."
    case .unfinished: return "The private clean-up model did not finish its answer."
    case .emptyAnswer: return "The private clean-up model returned no text."
    case .timedOut: return "The private clean-up model took too long."
    case .damagedDownload(let file):
      return "The downloaded file \(file) is damaged. Download the model again."
    case .doubtful(let finding):
      return "The private clean-up answer looked wrong (\(finding.rawValue))."
    }
  }
}

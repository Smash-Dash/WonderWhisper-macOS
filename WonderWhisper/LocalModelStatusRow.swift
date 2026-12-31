import AppKit
import SwiftUI

/// Status, Download / Retry and Show in Finder for the selected on-device model, beside the
/// transcription picker. Everything shown comes from `TranscriptionModelStatusCenter`, which
/// outlives the Settings window.
struct LocalModelStatusRow: View {
  let model: LocalTranscriptionModel
  @ObservedObject var status: TranscriptionModelStatusCenter
  /// The dictation language, which decides Qwen's fallback.
  var language: String?
  /// Private clean-up is chosen, so a recording is never handed to a cloud engine.
  var keepsAudioOnMac = false
  @State private var confirmsDelete = false

  var body: some View {
    let current = status.status(for: model)
    LabeledContent {
      HStack(spacing: DesignTokens.Spacing.xSmall) {
        // Short, settled states sit beside the buttons; progress and errors get their own row.
        if isInline(current) {
          badge(for: current)
        }
        if current.offersDownload {
          Button(current.isRetry ? "Retry" : "Download") {
            status.download(model)
          }
          .hitTestAnchor(ControlID.download)
        }
        if model == .cohereNano, case .loadFailed = current {
          // Retry only reloads; replacing the files is always the user's choice.
          Button("Download again") { status.download(model, replacing: true) }
        }
        if model.isDeletable, hasFiles(current) {
          Button("Delete…") { confirmsDelete = true }
            .hitTestAnchor(ControlID.delete)
        }
        Button("Show in Finder") {
          NSWorkspace.shared.selectFile(finderPath, inFileViewerRootedAtPath: "")
        }
      }
    } label: {
      SettingsRowLabel(title: "Status", subtitle: sizeDetail, info: statusInfo)
    }
    .confirmationDialog("Delete \(model.displayName)?", isPresented: $confirmsDelete) {
      Button("Delete", role: .destructive) { Task { await status.delete(model) } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("You can download it again at any time.")
    }

    if !isInline(current) {
      badge(for: current)
    }

    if let message = status.deleteFailures[model] {
      StatusBadge(.error, "Couldn't delete \(model.displayName): \(message)")
    }

    if case .parakeet(let kind) = model, let fallback = status.fallback(for: kind) {
      StatusBadge(.warning, "Dictation uses \(fallback.shortName) until \(kind.shortName) is downloaded.")
    }
    if model == .qwen, case .loadFailed = current {
      StatusBadge(.warning, qwenFallbackNote)
    }
  }

  @ViewBuilder private func badge(for current: LocalModelStatus) -> some View {
    switch current {
    case .frameworkMissing:
      StatusBadge(.error, "Framework missing")
    case .unsupported(let reason):
      StatusBadge(.error, reason)
    case .notDownloaded:
      StatusBadge(.neutral, notDownloadedText)
    case .downloading(let progress):
      if let progress {
        ProgressView(value: progress, total: 1) {
          Text("Downloading \(model.displayName)… \(Int((progress * 100).rounded()))%")
            .settingsFootnote()
        }
        .tint(DesignTokens.Palette.controlTint)
      } else {
        HStack(spacing: DesignTokens.Spacing.xSmall) {
          ProgressView().controlSize(.small)
          Text("Downloading \(model.displayName)…").settingsFootnote()
        }
      }
    case .downloadFailed(let message):
      StatusBadge(.error, "Download failed: \(message)")
    case .downloaded:
      StatusBadge(.neutral, downloadedText)
    case .loading:
      HStack(spacing: DesignTokens.Spacing.xSmall) {
        ProgressView().controlSize(.small)
        Text("Loading \(model.displayName)…").settingsFootnote()
      }
    case .ready:
      StatusBadge(.ok, "Ready")
    case .loadFailed(let message):
      StatusBadge(.error, "Couldn't load \(model.displayName): \(message)")
    }
  }

  /// What Qwen's fallback does for this language (`QwenASRFallback`).
  private var qwenFallbackNote: String {
    switch QwenASRFallback.choice(language: language) {
    case .parakeet(let kind): return "Until Qwen loads, dictation falls back to \(kind.shortName)."
    case .groq where keepsAudioOnMac:
      return "Until Qwen loads, dictations are only kept in History: private clean-up sends no "
        + "recording to the cloud."
    case .groq: return "Until Qwen loads, dictation falls back to Groq Whisper (cloud)."
    }
  }

  private func hasFiles(_ current: LocalModelStatus) -> Bool {
    switch current {
    case .downloaded, .loading, .ready, .loadFailed, .downloadFailed: return true
    case .frameworkMissing, .unsupported, .notDownloaded, .downloading: return false
    }
  }

  private func isInline(_ current: LocalModelStatus) -> Bool {
    switch current {
    case .notDownloaded, .downloaded, .ready: return true
    default: return false
    }
  }

  private var notDownloadedText: String { "Not downloaded" }

  private var downloadedText: String { "Downloaded" }

  /// What the short badges leave out. With a downloaded stand-in, the fallback line below the
  /// row says what dictation runs instead.
  private var statusInfo: String {
    switch model {
    case .parakeet(let kind):
      if status.fallback(for: kind) != nil {
        return "Downloaded models load when you dictate."
      }
      return "If you don't download it now, it downloads on your first dictation. Downloaded "
        + "models load when you dictate."
    case .qwen, .cohereNano: return "Downloaded models load when you dictate."
    case .tinyASR:
      return "The language below decides which model is used. TinyASR can't detect the language: "
        + "Auto-detect means English. Downloaded models load when you dictate."
    }
  }

  private var sizeDetail: String {
    switch model {
    case .parakeet(let kind): return "\(kind.approximateDownloadSize), then fully offline."
    case .qwen: return "About 1 GB from Hugging Face, then fully offline."
    case .cohereNano:
      return "\(CohereNanoTranscriptionProvider.approximateDownloadSize) from Hugging Face, then fully offline."
    case .tinyASR(let pack):
      guard let pack else { return "Choose another language below, or another model." }
      let bytes = pack.files.reduce(0) { $0 + $1.downloadBytes }
      let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
      return "\(pack.languageNames): \(size) from Hugging Face, then fully offline."
    }
  }

  private var finderPath: String {
    switch model {
    case .parakeet(let kind): return ParakeetManager.effectiveModelsDirectory(for: kind).path
    case .qwen: return QwenASRManager.effectiveCacheDirectory().path
    case .cohereNano:
      return CohereNanoTranscriptionProvider.modelsPresent()
        ? CohereNanoTranscriptionProvider.modelDirectory.path : ParakeetManager.modelsDirectory.path
    case .tinyASR:
      let folder = TinyASRModelStore.shared.directory
      return FileManager.default.fileExists(atPath: folder.path)
        ? folder.path : AppStoragePaths.appSupportRoot().path
    }
  }

  enum ControlID {
    static let download = "transcription.localModel.download"
    static let delete = "transcription.localModel.delete"
  }
}

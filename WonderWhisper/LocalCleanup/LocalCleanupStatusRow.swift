import AppKit
import SwiftUI

/// Status, download and delete for the private clean-up model, below the Dictation model menu.
/// Follows `LocalModelStatusRow`, the row of the on-device speech models.
struct LocalCleanupStatusRow: View {
  @ObservedObject var center: LocalCleanupCenter
  @State private var confirmsDelete = false

  var body: some View {
    LabeledContent {
      HStack(spacing: DesignTokens.Spacing.xSmall) {
        if let badge { badge }
        buttons
      }
    } label: {
      SettingsRowLabel(
        title: "Private clean-up",
        subtitle: "\(size), then fully offline.",
        info: "\(center.model.name) cleans up your dictation on this Mac and follows your own "
          + "instructions. It uses about 4 GB of memory while it works. If it fails or its answer "
          + "looks wrong, the raw transcript is inserted. Command Mode has a choice of its own."
      )
    }
    .task {
      while !Task.isCancelled {
        await center.refresh()
        try? await Task.sleep(for: .seconds(1))
      }
    }
    .confirmationDialog("Delete the private clean-up model?", isPresented: $confirmsDelete) {
      Button("Delete", role: .destructive) { Task { await center.delete() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This frees \(size). You can download it again at any time.")
    }

    details
  }

  private var size: String {
    ByteCountFormatter.string(fromByteCount: center.model.downloadBytes, countStyle: .file)
  }

  private var badge: StatusBadge? {
    switch center.status {
    case .notDownloaded: return StatusBadge(.neutral, "Not downloaded")
    case .paused: return StatusBadge(.neutral, "Download stopped")
    case .downloaded: return StatusBadge(.neutral, "Downloaded")
    case .ready: return StatusBadge(.ok, "Ready")
    case .unsupported, .downloading, .downloadFailed, .loading, .loadFailed: return nil
    }
  }

  @ViewBuilder private var buttons: some View {
    switch center.status {
    case .unsupported: EmptyView()
    case .notDownloaded: downloadButton("Download")
    case .paused:
      downloadButton("Resume")
      deleteButton
    case .downloading:
      Button("Stop") { center.stopDownload() }
        .hitTestAnchor(ControlID.stop)
    case .downloadFailed:
      downloadButton("Retry")
      deleteButton
    case .downloaded, .loading, .ready, .loadFailed: deleteButton
    }
  }

  private func downloadButton(_ title: String) -> some View {
    Button(title) { center.startDownload() }
      .hitTestAnchor(ControlID.download)
  }

  private var deleteButton: some View {
    Button("Delete…") { confirmsDelete = true }
      .hitTestAnchor(ControlID.delete)
  }

  /// Progress and errors, on a row of their own.
  @ViewBuilder private var details: some View {
    switch center.status {
    case .unsupported(let reason): StatusBadge(.neutral, reason)
    case .downloading(let progress?) where progress < 1:
      ProgressView(value: progress, total: 1) {
        Text("Downloading \(center.model.name)… \(Int(progress * 100))%").settingsFootnote()
      }
      .tint(DesignTokens.Palette.controlTint)
    case .downloading(let progress):
      spinner(progress == nil ? "Downloading \(center.model.name)…" : "Checking the download…")
    case .downloadFailed(let message): StatusBadge(.error, "Download failed: \(message)")
    case .loading: spinner("Loading \(center.model.name)…")
    case .loadFailed(let message):
      StatusBadge(.error, "Couldn't load \(center.model.name): \(message)")
    case .notDownloaded, .paused, .downloaded, .ready: EmptyView()
    }
  }

  private func spinner(_ text: String) -> some View {
    HStack(spacing: DesignTokens.Spacing.xSmall) {
      ProgressView().controlSize(.small)
      Text(text).settingsFootnote()
    }
  }

  enum ControlID {
    static let download = "models.localCleanup.download"
    static let stop = "models.localCleanup.stop"
    static let delete = "models.localCleanup.delete"
  }
}

/// What to know about the model where it is the choice.
struct LocalCleanupNotes: View {
  enum Use {
    case dictation, command
  }

  @ObservedObject var center: LocalCleanupCenter
  let use: Use
  /// The name of the speech model when that is a cloud one.
  let cloudSpeechModel: String?
  /// History sync copies the text of everything in History to the user's iCloud.
  let syncsHistory: Bool

  var body: some View {
    if needsDownload {
      StatusBadge(
        .warning,
        use == .dictation
          ? "Until it is downloaded, the raw transcript is inserted."
          : "Download it under Dictation first. Until then, Command Mode cannot write.")
    }
    if use == .command {
      StatusBadge(
        .info,
        "Good for short messages and simple edits, but slower than a cloud model: check detailed "
          + "edits.")
      StatusBadge(.info, "This model cannot look up facts on the web. It leaves a gap for them.")
    }
    if let cloudSpeechModel {
      StatusBadge(
        .warning,
        "Your audio still leaves this Mac: \(cloudSpeechModel) is a cloud speech model. Choose an "
          + "on-device one in Settings → Transcription.")
    }
    if syncsHistory {
      StatusBadge(
        .warning,
        "Sync history and meetings (Settings → General) copies your \(what), their prompts and any "
          + "selected or other text read with them to your iCloud.")
    }
  }

  private var what: String { use == .dictation ? "dictations" : "commands" }

  private var needsDownload: Bool {
    switch center.status {
    case .notDownloaded, .paused, .downloading, .downloadFailed: return true
    case .unsupported, .downloaded, .loading, .ready, .loadFailed: return false
    }
  }
}

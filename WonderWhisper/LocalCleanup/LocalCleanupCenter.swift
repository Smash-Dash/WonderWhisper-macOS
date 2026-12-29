import Combine
import Foundation

/// The clean-up model as Settings shows it: its download, and what it has in memory. Owned by
/// `DictationViewModel`, so a download goes on when the Settings window closes.
@MainActor
final class LocalCleanupCenter: ObservableObject {
  enum Status: Equatable {
    case unsupported(String)
    case notDownloaded
    /// A download was stopped; the next one goes on from there.
    case paused
    /// `progress` is nil until the first part has arrived, and 1 while the files are checked.
    case downloading(progress: Double?)
    case downloadFailed(String)
    case downloaded
    case loading
    case ready
    case loadFailed(String)
  }

  @Published private(set) var status: Status
  private(set) var model: LocalCleanupModel

  private let store: LocalCleanupStore
  private let runtime: LocalCleanupRuntime
  private let support: LocalCleanupSupport
  private var download: Task<Void, Never>?
  private var progress: Double?
  private var downloadFailure: String?
  private var memory = LocalCleanupRuntimeSnapshot()

  init(
    store: LocalCleanupStore = .shared, runtime: LocalCleanupRuntime = .shared,
    support: LocalCleanupSupport = .resolve()
  ) {
    self.store = store
    self.runtime = runtime
    self.support = support
    model = store.model
    status = .notDownloaded
    update()
  }

  var isOffered: Bool { support == .supported }

  private func update() {
    let new = resolved()
    if new != status { status = new }
  }

  private func resolved() -> Status {
    if let reason = support.reason { return .unsupported(reason) }
    if download != nil { return .downloading(progress: progress) }
    if let downloadFailure { return .downloadFailed(downloadFailure) }
    guard store.installedDirectory != nil else {
      return store.hasPartialDownload ? .paused : .notDownloaded
    }
    if memory.loading { return .loading }
    if memory.loaded { return .ready }
    return memory.failure.map(Status.loadFailed) ?? .downloaded
  }

  /// Reads what the model has in memory now, while Settings shows it.
  func refresh() async {
    memory = await runtime.snapshot()
    update()
  }

  func startDownload() {
    guard isOffered, download == nil else { return }
    downloadFailure = nil
    progress = nil
    download = Task {
      do {
        try await store.download { fraction in
          Task { @MainActor in self.noteProgress(fraction) }
        }
      } catch {
        if !Task.isCancelled { downloadFailure = (error as NSError).localizedDescription }
      }
      download = nil
      await refresh()
    }
    update()
  }

  private func noteProgress(_ fraction: Double) {
    guard download != nil else { return }
    progress = max(progress ?? 0, min(1, fraction))
    update()
  }

  /// Keeps what has been downloaded.
  func stopDownload() { download?.cancel() }

  func delete() async {
    download?.cancel()
    await download?.value
    await runtime.unload()
    downloadFailure = nil
    do { try store.delete() } catch { downloadFailure = (error as NSError).localizedDescription }
    await refresh()
  }
}

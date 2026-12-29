import CryptoKit
import Foundation
import os
import Testing
@testable import WonderWhisper

/// The clean-up model's files: fetched, checked, resumed and deleted, with a tiny made-up model.
@MainActor
struct LocalCleanupStoreTests {
  /// Writes the model's files, or part of them, instead of downloading.
  private final class Source: @unchecked Sendable {
    enum Step { case complete, damaged, waitsForCancel, offline }
    private let lock = NSLock()
    private var steps: [Step]
    private var count = 0

    init(_ steps: Step...) { self.steps = steps }

    var fetches: Int { lock.withLock { count } }

    func fetch(_ model: LocalCleanupModel, _ folder: URL, _ progress: @Sendable (Double) -> Void) async throws {
      let step = lock.withLock {
        count += 1
        return steps.removeFirst()
      }
      if step == .offline { throw URLError(.notConnectedToInternet) }
      try Data("config".utf8).write(to: folder.appendingPathComponent("config.json"))
      progress(0.5)
      if step == .waitsForCancel { try await Task.sleep(for: .seconds(600)) }
      try Data((step == .damaged ? "WEIGHTS" : "weights").utf8)
        .write(to: folder.appendingPathComponent("model.safetensors"))
      progress(1)
    }
  }

  private static func file(_ name: String, _ content: String) -> LocalCleanupModel.File {
    let hash = SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()
    return .init(name: name, bytes: Int64(content.utf8.count), sha256: hash)
  }

  private static let model = LocalCleanupModel(
    id: "test", name: "Test model", repository: "none/none", revision: "abc", stopTokens: [],
    files: [file("config.json", "config"), file("model.safetensors", "weights")])

  private func store(_ source: Source, free: Int64 = 50 << 30) -> LocalCleanupStore {
    LocalCleanupStore(
      model: Self.model,
      root: FileManager.default.temporaryDirectory
        .appendingPathComponent("LocalCleanupStoreTests-\(UUID().uuidString)", isDirectory: true),
      fetch: { try await source.fetch($0, $1, $2) }, capacity: { _ in free })
  }

  private func center(_ store: LocalCleanupStore, _ engine: FakeCleanupEngine = .init()) -> LocalCleanupCenter {
    LocalCleanupCenter(
      store: store, runtime: LocalCleanupFixture.runtime(engine), support: .supported)
  }

  private func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(300)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }

  @Test func aCompleteDownloadIsCheckedThenUsable() async throws {
    let store = store(Source(.complete))
    defer { try? store.delete() }
    #expect(store.installedDirectory == nil && !store.hasPartialDownload)
    try await store.download { _ in }
    #expect(store.installedDirectory == store.directory)
    try store.delete()
    #expect(store.installedDirectory == nil && !store.hasPartialDownload)
  }

  /// Same size, other bytes: only the checksum tells. The bad file goes, the good one stays.
  @Test func aDamagedFileIsNeverUsed() async throws {
    let store = store(Source(.damaged, .complete))
    defer { try? store.delete() }
    await #expect(throws: LocalCleanupError.damagedDownload("model.safetensors")) {
      try await store.download { _ in }
    }
    #expect(store.installedDirectory == nil && store.hasPartialDownload)
    let left = try FileManager.default.contentsOfDirectory(atPath: store.directory.path)
    #expect(left == ["config.json"])
    try await store.download { _ in }
    #expect(store.installedDirectory != nil)
  }

  @Test func filesOfAnotherRevisionAreNotUsed() async throws {
    let store = store(Source(.complete))
    defer { try? store.delete() }
    try await store.download { _ in }
    try Data("older".utf8).write(to: store.directory.appendingPathComponent(".verified"))
    #expect(store.installedDirectory == nil)
  }

  @Test func tooLittleSpaceIsSaidBeforeAnythingIsFetched() async {
    let source = Source(.complete)
    let store = store(source, free: 1 << 20)
    await #expect(throws: ModelDownloadPreflight.InsufficientSpace.self) {
      try await store.download { _ in }
    }
    #expect(source.fetches == 0 && !store.hasPartialDownload)
  }

  @Test func settingsFollowsADownloadThatIsStoppedAndResumed() async throws {
    let store = store(Source(.waitsForCancel, .offline, .complete))
    let engine = FakeCleanupEngine()
    let center = center(store, engine)
    defer { try? store.delete() }
    #expect(center.status == .notDownloaded && center.isOffered)

    center.startDownload()
    #expect(await eventually { center.status == .downloading(progress: 0.5) })
    center.stopDownload()
    #expect(await eventually { center.status == .paused })

    center.startDownload()
    #expect(await eventually {
      if case .downloadFailed = center.status { return true }
      return false
    })
    center.startDownload()
    #expect(await eventually { center.status == .downloaded })
    await center.delete()
    #expect(center.status == .notDownloaded)
  }

  @Test func aSmallMacIsToldWhyAndOffersNoDownload() {
    let source = Source(.complete)
    let center = LocalCleanupCenter(
      store: store(source), runtime: LocalCleanupFixture.runtime(.init()), support: .needsMemory)
    #expect(center.status == .unsupported("Needs a Mac with at least 16 GB of memory."))
    #expect(!center.isOffered)
    center.startDownload()
    #expect(source.fetches == 0)
  }

  @Test func theModelIsPinned() {
    let model = LocalCleanupModel.gemma
    #expect(model.revision.count == 40 && model.files.allSatisfy { $0.sha256.count == 64 })
    #expect(model.downloadBytes == 3_204_876_490)
    // Older versions of the app take this name for a model on this Mac's own server.
    #expect(model.settingID == "local:wonderwhisper-builtin/gemma-4-e4b")
    #expect(LocalCleanupModel.isBuiltIn(" Local:WonderWhisper-builtin/a-later-model "))
    #expect(!LocalCleanupModel.isBuiltIn("local:gemma-4-e4b"))
    #expect(LocalCleanupModel.named("local:wonderwhisper-builtin/a-later-model") == nil)
  }
}

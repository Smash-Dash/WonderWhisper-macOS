import CryptoKit
import Foundation
#if canImport(Qwen3ASR)
import AudioCommon
#endif

/// Where the clean-up model lives on this Mac, its download and its integrity check.
struct LocalCleanupStore: Sendable {
  /// Fetches what is missing of the model's files into the folder, resuming a stopped download.
  typealias Fetch = @Sendable (
    _ model: LocalCleanupModel, _ directory: URL, _ progress: @escaping @Sendable (Double) -> Void
  ) async throws -> Void

  let model: LocalCleanupModel
  let directory: URL
  private let fetch: Fetch
  private let capacity: ModelDownloadPreflight.CapacityReader

  static let shared = LocalCleanupStore()

  init(
    model: LocalCleanupModel = .gemma,
    root: URL = AppStoragePaths.appSupportRoot()
      .appendingPathComponent("CleanupModels", isDirectory: true),
    fetch: @escaping Fetch = LocalCleanupStore.liveFetch,
    capacity: @escaping ModelDownloadPreflight.CapacityReader = ModelDownloadPreflight.volumeCapacity
  ) {
    self.model = model
    directory = root.appendingPathComponent(model.id, isDirectory: true)
    self.fetch = fetch
    self.capacity = capacity
  }

  /// Written once every file has passed its checksum. Without it nothing is loaded.
  private static let verifiedMark = ".verified"

  /// The folder of a complete, checked download, else nil. Reads no file contents of the model.
  var installedDirectory: URL? {
    let mark = try? String(
      contentsOf: directory.appendingPathComponent(Self.verifiedMark), encoding: .utf8)
    return mark == model.revision && hasEveryFile ? directory : nil
  }

  private var hasEveryFile: Bool {
    model.files.allSatisfy { size(of: $0.name) == $0.bytes }
  }

  /// Part of a download is here: the next one goes on from it.
  var hasPartialDownload: Bool {
    installedDirectory == nil && FileManager.default.fileExists(atPath: directory.path)
  }

  private func size(of file: String) -> Int64? {
    let path = directory.appendingPathComponent(file).path
    let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber
    return size?.int64Value
  }

  /// `progress` is 0 to 1. A cancelled download keeps what it has.
  func download(progress: @escaping @Sendable (Double) -> Void) async throws {
    if !hasPartialDownload {
      try ModelDownloadPreflight.ensureSpace(
        forDownloadOf: model.downloadBytes, spare: 1 << 30, into: directory, capacity: capacity)
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try await fetch(model, directory, progress)
    try Task.checkCancellation()
    try verify()
    try Data(model.revision.utf8)
      .write(to: directory.appendingPathComponent(Self.verifiedMark), options: .atomic)
  }

  /// Removes the model, or what there is of it, for good: 3 GB in the Bin would free nothing.
  func delete() throws {
    guard FileManager.default.fileExists(atPath: directory.path) else { return }
    try FileManager.default.removeItem(at: directory)
  }

  /// Compares every file with its published checksum. A file that differs is removed, so the next
  /// download fetches it again.
  func verify() throws {
    for file in model.files {
      let url = directory.appendingPathComponent(file.name)
      guard size(of: file.name) == file.bytes, try Self.sha256(of: url) == file.sha256 else {
        try? FileManager.default.removeItem(at: url)
        throw LocalCleanupError.damagedDownload(file.name)
      }
    }
  }

  private static func sha256(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hash = SHA256()
    while let part = try autoreleasepool(invoking: { try handle.read(upToCount: 8 << 20) }),
          !part.isEmpty {
      try Task.checkCancellation()
      hash.update(data: part)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }

  static let liveFetch: Fetch = { model, directory, progress in
    #if canImport(Qwen3ASR)
    try await HuggingFaceDownloader.downloadFilesByteWeighted(
      modelId: model.repository, revision: model.revision, to: directory,
      files: model.files.map(\.name)
    ) { fraction, _, _, _ in progress(fraction) }
    #else
    throw LocalCleanupError.unsupported
    #endif
  }
}

import CryptoKit
import Foundation
#if canImport(Qwen3ASR)
import AudioCommon
#endif

/// Where TinyASR's packs live on this Mac: their download, integrity check and deletion.
struct TinyASRModelStore: Sendable {
  /// Fetches the files' published `.gz` into the folder (at `repositoryPath`), going on from a
  /// download that stopped.
  typealias Fetch = @Sendable (
    _ files: [TinyASRModelFile], _ directory: URL, _ progress: @escaping @Sendable (Double) -> Void
  ) async throws -> Void

  let directory: URL
  private let fetch: Fetch
  private let capacity: ModelDownloadPreflight.CapacityReader

  static let shared = TinyASRModelStore()

  init(
    directory: URL = AppStoragePaths.appSupportRoot()
      .appendingPathComponent("SpeechModels/TinyASR", isDirectory: true),
    fetch: @escaping Fetch = TinyASRModelStore.liveFetch,
    capacity: @escaping ModelDownloadPreflight.CapacityReader = ModelDownloadPreflight.volumeCapacity
  ) {
    self.directory = directory
    self.fetch = fetch
    self.capacity = capacity
  }

  func url(of file: TinyASRModelFile) -> URL { directory.appendingPathComponent(file.name) }

  /// Every file is there at its full size. A file only gets its name after its checksum matched, so
  /// nothing is hashed here.
  func isInstalled(_ pack: TinyASRPack) -> Bool { pack.files.allSatisfy(isInstalled) }

  private func isInstalled(_ file: TinyASRModelFile) -> Bool {
    let size = try? FileManager.default
      .attributesOfItem(atPath: url(of: file).path)[.size] as? NSNumber
    return size?.int64Value == file.bytes
  }

  /// Downloads what is missing of the pack, or all of it when `replacing`. `progress` is 0 to 1.
  /// Files in use stay as they are until their replacement has been checked.
  func download(
    _ pack: TinyASRPack, replacing: Bool, progress: @escaping @Sendable (Double) -> Void
  ) async throws {
    let files = pack.files.filter { replacing || !isInstalled($0) }
    guard !files.isEmpty else { return }
    try ModelDownloadPreflight.ensureSpace(
      forDownloadOf: files.reduce(0) { $0 + $1.downloadBytes },
      spare: files.reduce(ModelDownloadPreflight.headroomBytes) { $0 + $1.bytes },
      into: directory, capacity: capacity)
    let partial = partialDownload(of: pack)
    try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
    try await fetch(files, partial, progress)
    for file in files {
      try Task.checkCancellation()
      try install(file, from: partial)
    }
    try? FileManager.default.removeItem(at: partial)
  }

  /// Removes the pack for good, and the shared files with the last one. One that is still being
  /// downloaded counts: it found the shared files there and did not fetch them.
  func delete(_ pack: TinyASRPack) throws {
    let others = TinyASRPack.all.contains { other in
      other != pack && [url(of: other.recognizer), partialDownload(of: other)]
        .contains { FileManager.default.fileExists(atPath: $0.path) }
    }
    let files = others ? [pack.recognizer] : pack.files
    for item in files.map(url(of:)) + [partialDownload(of: pack)]
    where FileManager.default.fileExists(atPath: item.path) {
      try FileManager.default.removeItem(at: item)
    }
  }

  private func partialDownload(of pack: TinyASRPack) -> URL {
    directory.appendingPathComponent(".download-\(pack.id)", isDirectory: true)
  }

  /// Checks the published file, unpacks it and moves it into place in one step. A damaged file is
  /// removed, so the next download fetches it again.
  private func install(_ file: TinyASRModelFile, from folder: URL) throws {
    let source = folder.appendingPathComponent(file.repositoryPath)
    let packed = try Data(contentsOf: source, options: .mappedIfSafe)
    let hash = SHA256.hash(data: packed).map { String(format: "%02x", $0) }.joined()
    guard hash == file.sha256, let content = GzipArchive.unpack(packed),
          content.count == file.bytes else {
      try? FileManager.default.removeItem(at: source)
      throw TinyASRError.damagedDownload(file.name)
    }
    try content.write(to: url(of: file), options: .atomic)
  }

  static let liveFetch: Fetch = { files, directory, progress in
    #if canImport(Qwen3ASR)
    try await HuggingFaceDownloader.downloadFilesByteWeighted(
      modelId: TinyASRModelFile.repository, revision: TinyASRModelFile.revision, to: directory,
      files: files.map(\.repositoryPath)
    ) { fraction, _, _, _ in progress(fraction) }
    #else
    throw ProviderError.notImplemented
    #endif
  }
}

import Foundation
import Testing
@testable import WonderWhisper

/// TinyASR's packs: what they know, which one a language uses, and their download, check and
/// deletion, with made-up files in place of the published ones.
struct TinyASRModelStoreTests {
  // MARK: - Packs and languages

  @Test func everyPackIsDescribedCompletelyAndOnce() {
    let packs = TinyASRPack.all
    #expect(packs.count == 16)
    #expect(Set(packs.map(\.id)).count == packs.count)
    let languages = packs.flatMap(\.languages)
    #expect(Set(languages).count == languages.count, "one pack for each language")
    for file in packs.map(\.recognizer) + TinyASRModelFile.shared {
      #expect(file.sha256.count == 64 && file.sha256.allSatisfy(\.isHexDigit), "\(file.name)")
      #expect(file.downloadBytes > 0 && file.bytes > file.downloadBytes, "\(file.name)")
      #expect(file.repositoryPath == "models/\(file.name).gz")
    }
    #expect(TinyASRModelFile.revision.count == 40, "one commit, never a branch")
    #expect(TinyASRPack.english.languageNames == "English, Russian and Ukrainian")
    for pack in packs {
      #expect(pack.files == [pack.recognizer, .voiceActivity, .paragraphs])
      #expect(pack.languages.allSatisfy { TinyASRLanguage.name(of: $0) != $0 }, "\(pack.id)")
    }
  }

  @Test(arguments: [
    (nil, "en", "en-ru-uk"), ("", "en", "en-ru-uk"), ("auto", "en", "en-ru-uk"),
    ("en", "en", "en-ru-uk"), ("en-GB", "en", "en-ru-uk"), (" EN ", "en", "en-ru-uk"),
    ("de", "de", "fr-de"), ("pt_BR", "pt", "en-es-it-pt"), ("ja", "ja", "ja")
  ] as [(String?, String, String)])
  func theDictationLanguageDecidesThePack(setting: String?, code: String, pack: String) throws {
    let language = try #require(TinyASRLanguage.resolve(setting))
    #expect(language.code == code && language.pack.id == pack)
  }

  @Test func everyLanguageOfThePacksCanBeChosenWithTinyASRAndOnlyThere() {
    func codes(_ choice: TranscriptionChoice, _ selected: String) -> [String] {
      TranscriptionLanguageOption.offered(for: choice, selected: selected).map(\.code)
    }
    let known = TranscriptionLanguageOption.options.map(\.code)
    let withTinyASR = codes(.engine(.tinyASRLocal), "en")
    #expect(Set(withTinyASR) == Set(known).union(TinyASRPack.all.flatMap(\.languages)))
    #expect(Set(withTinyASR).count == withTinyASR.count && withTinyASR.prefix(2) == ["auto", "en"])
    #expect(codes(.engine(.qwenLocal), "en").sorted() == known.sorted())
    #expect(Set(codes(.engine(.qwenLocal), "uk")) == Set(known).union(["uk"]), "still selected")
    #expect(TranscriptionLanguageOption.offered(for: .engine(.tinyASRLocal), selected: "en")
      .contains { $0.displayName == "Ukrainian (uk)" })
  }

  @Test func aLanguageNoPackKnowsHasNone() {
    #expect(TinyASRLanguage.resolve("fil") == nil)
    #expect(TinyASRLanguage.resolve("tlh") == nil)
    #expect(TinyASRError.unsupportedLanguage("fil").errorDescription?.contains("Filipino") == true)
  }

  // MARK: - Files

  /// A recognizer small enough for a test; the shared files are there already.
  private struct Sample {
    let pack: TinyASRPack
    let gzip: Data
    let content = Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0 / 7) })

    init() throws {
      let (file, gzip) = try TinyASRFixture.published("test.tzf", content)
      pack = TinyASRPack(id: "test", languages: ["en"], recognizer: file)
      self.gzip = gzip
    }
  }

  private static func write(_ data: Data, for file: TinyASRModelFile, in folder: URL) throws {
    let url = folder.appendingPathComponent(file.repositoryPath)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
  }

  private static func contents(_ store: TinyASRModelStore) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: store.directory.path).sorted()) ?? []
  }

  @Test func aDownloadIsCheckedUnpackedAndLeavesNothingElse() async throws {
    let sample = try Sample()
    let asked = ParakeetUnifiedLiveTests.Box<[TinyASRModelFile]>()
    let progress = ParakeetUnifiedLiveTests.Box<Double>()
    let store = TinyASRFixture.store { files, folder, report in
      asked.add(files)
      report(0.5)
      for file in files { try Self.write(sample.gzip, for: file, in: folder) }
      report(1)
    }
    defer { try? FileManager.default.removeItem(at: store.directory) }
    try TinyASRFixture.fill(TinyASRModelFile.shared, in: store)
    #expect(!store.isInstalled(sample.pack))

    try await store.download(sample.pack, replacing: false) { progress.add($0) }
    #expect(asked.all == [[sample.pack.recognizer]], "the shared files are not fetched again")
    #expect(progress.all == [0.5, 1])
    #expect(store.isInstalled(sample.pack))
    #expect(try Data(contentsOf: store.url(of: sample.pack.recognizer)) == sample.content)
    #expect(Self.contents(store) == ["silero_vad.onnx", "test.tzf", "tinypar.tpar"])

    try await store.download(sample.pack, replacing: false) { _ in }
    #expect(asked.all.count == 1, "nothing is missing")
  }

  /// The right size and a valid gzip, but other content: only the checksum tells.
  @Test func aDamagedDownloadIsNeverInstalledAndIsFetchedAgain() async throws {
    let sample = try Sample()
    var other = sample.content
    other[7] ^= 1
    let damaged = try TinyASRFixture.gzip(other)
    let attempts = ParakeetUnifiedLiveTests.Box<Bool>()
    let store = TinyASRFixture.store { files, folder, _ in
      let url = folder.appendingPathComponent(files[0].repositoryPath)
      attempts.add(FileManager.default.fileExists(atPath: url.path))
      try Self.write(attempts.all.count == 1 ? damaged : sample.gzip, for: files[0], in: folder)
    }
    defer { try? FileManager.default.removeItem(at: store.directory) }
    try TinyASRFixture.fill(TinyASRModelFile.shared, in: store)

    await #expect(throws: TinyASRError.damagedDownload("test.tzf")) {
      try await store.download(sample.pack, replacing: false) { _ in }
    }
    #expect(!store.isInstalled(sample.pack))
    #expect(!FileManager.default.fileExists(atPath: store.url(of: sample.pack.recognizer).path))
    try await store.download(sample.pack, replacing: false) { _ in }
    #expect(attempts.all == [false, false], "the damaged file was not kept to go on from")
    #expect(store.isInstalled(sample.pack))
  }

  /// A stopped download goes on from what it has; the pack is not there until it is whole.
  @Test func aStoppedDownloadKeepsItsPartAndDeleteRemovesIt() async throws {
    let sample = try Sample()
    let store = TinyASRFixture.store { files, folder, _ in
      try Self.write(Data(sample.gzip.prefix(100)), for: files[0], in: folder)
      throw URLError(.networkConnectionLost)
    }
    defer { try? FileManager.default.removeItem(at: store.directory) }
    try TinyASRFixture.fill(TinyASRModelFile.shared, in: store)
    await #expect(throws: URLError.self) {
      try await store.download(sample.pack, replacing: false) { _ in }
    }
    #expect(!store.isInstalled(sample.pack))
    #expect(Self.contents(store).contains(".download-test"))
    try store.delete(sample.pack)
    #expect(!Self.contents(store).contains(".download-test"))
  }

  @Test func aFullDiskIsSaidBeforeAnythingIsFetched() async throws {
    let fetched = ParakeetUnifiedLiveTests.Box<Bool>()
    let store = TinyASRFixture.store(fetch: { _, _, _ in fetched.add(true) }, free: 1_000_000)
    await #expect(throws: (any Error).self) {
      try await store.download(.english, replacing: false) { _ in }
    }
    #expect(fetched.all.isEmpty)
  }

  /// Files that are in use stay until their replacement has been checked.
  @Test func aFailedReplacementKeepsTheFilesThatAreThere() async throws {
    let store = TinyASRFixture.store { files, folder, _ in
      #expect(files == TinyASRPack.english.files)
      for file in files { try Self.write(Data("not gzip".utf8), for: file, in: folder) }
    }
    defer { try? FileManager.default.removeItem(at: store.directory) }
    try TinyASRFixture.fill(TinyASRPack.english.files, in: store)
    await #expect(throws: TinyASRError.self) {
      try await store.download(.english, replacing: true) { _ in }
    }
    #expect(store.isInstalled(.english))
  }

  @Test func aMissingOrCutOffFileMeansNotDownloaded() throws {
    let store = TinyASRFixture.store()
    defer { try? FileManager.default.removeItem(at: store.directory) }
    try TinyASRFixture.fill(TinyASRPack.english.files, in: store)
    #expect(store.isInstalled(.english))
    try Data("short".utf8).write(to: store.url(of: .paragraphs))
    #expect(!store.isInstalled(.english))
    try FileManager.default.removeItem(at: store.url(of: .paragraphs))
    #expect(!store.isInstalled(.english))
  }

  @Test func deletingAPackKeepsWhatAnotherOneNeeds() throws {
    let german = try #require(TinyASRLanguage.resolve("de")).pack
    let store = TinyASRFixture.store()
    defer { try? FileManager.default.removeItem(at: store.directory) }
    try TinyASRFixture.fill(TinyASRPack.english.files + [german.recognizer], in: store)
    try store.delete(.english)
    #expect(!store.isInstalled(.english) && store.isInstalled(german))
    try store.delete(german)
    #expect(Self.contents(store).isEmpty)
    try store.delete(german)
  }

  @Test func deletingTheLastPackKeepsTheSharedFilesOfADownloadThatRuns() async throws {
    let german = try #require(TinyASRLanguage.resolve("de")).pack
    let gate = DictationReplayHarness.Gate()
    let store = TinyASRFixture.store { files, _, _ in
      #expect(files == [german.recognizer])
      await gate.wait()
      throw URLError(.networkConnectionLost)
    }
    defer { try? FileManager.default.removeItem(at: store.directory) }
    try TinyASRFixture.fill(TinyASRPack.english.files, in: store)
    let download = Task { try await store.download(german, replacing: false) { _ in } }
    while gate.arrivalCount == 0 { await Task.yield() }
    try store.delete(.english)
    #expect(Self.contents(store) == [".download-fr-de", "silero_vad.onnx", "tinypar.tpar"])
    gate.open()
    await #expect(throws: URLError.self) { try await download.value }
    try store.delete(german)
    #expect(Self.contents(store).isEmpty)
  }

  // MARK: - gzip

  @Test func gzipIsUnpackedWithAndWithoutANameInItsHeader() throws {
    let content = Data("TinyASR ".utf8) + Data(repeating: 7, count: 5_000)
    #expect(GzipArchive.unpack(try TinyASRFixture.gzip(content)) == content)
    #expect(GzipArchive.unpack(try TinyASRFixture.gzip(content, name: "a.tzf", comment: "c")) == content)
    // A slice does not start at index 0.
    let shifted = Data([1, 2, 3]) + (try TinyASRFixture.gzip(content, name: "a.tzf"))
    #expect(GzipArchive.unpack(shifted.dropFirst(3)) == content)
  }

  @Test func brokenGzipIsRefused() throws {
    let whole = try TinyASRFixture.gzip(Data(repeating: 7, count: 5_000), name: "a.tzf")
    var wrongSize = whole
    wrongSize[whole.count - 4] ^= 1
    let cases = [
      Data(), Data("plain text, long enough for a header".utf8), whole.prefix(12), whole.dropLast(20),
      wrongSize, Data([0x1f, 0x8b, 8, 0x04] + [UInt8](repeating: 0xff, count: 16)),
      Data([0x1f, 0x8b, 8, 0x08] + [UInt8](repeating: 0xff, count: 16))
    ]
    for data in cases { #expect(GzipArchive.unpack(data) == nil, "\(data.count) bytes") }
  }
}

import AVFoundation
import Foundation
import Testing
@testable import WonderWhisper

/// Opt-in check of TinyASR with the real library and models: downloads the English pack the way
/// Settings does (about 36 MB, into a temporary folder that is removed again), then dictates every
/// clip at speaking pace and transcribes it from its file.
///
/// `TEST_RUNNER_WW_TINYASR_CLIPS=<folder>` with `-only-testing:WonderWhisperTests/TinyASRModelE2ETests`.
/// The folder has 16 kHz mono `<name>.wav` files, each with its words in `<name>.txt` and, to check
/// vocabulary, terms in `<name>.terms` (one a line); `Scripts/make_dictation_clips.py` makes some.
/// One JSON line per clip goes to `WW_TINYASR_OUT` (default `/tmp/ww-tinyasr.jsonl`).
@Suite(.serialized)
struct TinyASRModelE2ETests {
  private static let environment = ProcessInfo.processInfo.environment
  private static let clips = environment["WW_TINYASR_CLIPS"]
  private static let output = environment["WW_TINYASR_OUT"] ?? "/tmp/ww-tinyasr.jsonl"

  private struct Clip {
    let name: String
    let url: URL
    let samples: [Int16]
    let words: String
    let terms: [String]
    var seconds: Double { Double(samples.count) / 16_000 }
  }

  private static func load(_ folder: URL) throws -> [Clip] {
    let files = try FileManager.default
      .contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "wav" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
    return try files.map { url in
      func text(_ kind: String) throws -> String {
        try String(contentsOf: url.deletingPathExtension().appendingPathExtension(kind), encoding: .utf8)
      }
      return Clip(
        name: url.deletingPathExtension().lastPathComponent, url: url,
        samples: try #require(AVAudioFile(forReading: url).int16Samples()),
        words: try text("txt"),
        terms: ((try? text("terms")) ?? "").split(separator: "\n").map(String.init))
    }
  }

  @Test(.enabled(if: clips != nil))
  func downloadsThePackThenDictatesAndTranscribes() async throws {
    let clips = try Self.load(URL(fileURLWithPath: try #require(Self.clips)))
    try #require(!clips.isEmpty)
    let store = TinyASRModelStore(
      directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("ww-tinyasr-e2e-\(UUID().uuidString)", isDirectory: true))
    defer { try? FileManager.default.removeItem(at: store.directory) }
    let provider = TinyASRTranscriptionProvider(store: store, keepResidentSeconds: { nil })

    let progress = ParakeetUnifiedLiveTests.Box<Double>()
    var began = DictationClock.now()
    try await provider.install(.english, replacing: false) { progress.add($0) }
    let downloadSeconds = DictationClock.now() - began
    #expect(store.isInstalled(.english) && progress.all.last ?? 0 > 0.99)
    began = DictationClock.now()
    await provider.warmUp(settings: TinyASRFixture.settings)
    let loadSeconds = DictationClock.now() - began
    #expect(await provider.statusSnapshot() == TinyASRRuntimeSnapshot(loaded: .english))
    var lines = [try Self.line([
      "downloadSeconds": downloadSeconds, "loadSeconds": loadSeconds,
      "progressReports": progress.all.count
    ])]

    for clip in clips {
      let settings = TinyASRFixture.settings(vocabulary: clip.terms)
      let live = try await Self.dictate(clip, with: provider, settings: settings)
      began = DictationClock.now()
      let batch = try await provider.transcribe(fileURL: clip.url, settings: settings)
      let batchSeconds = DictationClock.now() - began
      var fields: [String: Any] = [
        "clip": clip.name, "seconds": clip.seconds,
        "firstTextSeconds": live.firstText, "previews": live.previews,
        "stopToTextSeconds": live.stopToText,
        "liveErrors": Self.errorRate(live.text, clip.words), "live": live.text,
        "batchSeconds": batchSeconds, "batchRTF": batchSeconds / clip.seconds,
        "batchErrors": Self.errorRate(batch, clip.words), "batch": batch
      ]
      if !clip.terms.isEmpty {
        fields["withoutTerms"] = try await provider
          .transcribe(fileURL: clip.url, settings: TinyASRFixture.settings)
        for term in clip.terms {
          #expect(live.text.contains(term) && batch.contains(term), "\(clip.name): \(term)")
        }
      }
      lines.append(try Self.line(fields))
      #expect(Self.errorRate(live.text, clip.words) < 0.25, "\(clip.name) live: \(live.text)")
      #expect(Self.errorRate(batch, clip.words) < 0.25, "\(clip.name) batch: \(batch)")
      #expect(live.previews > 1 && live.stopToText < 2, "\(clip.name)")
      #expect(batchSeconds < clip.seconds)
    }
    try lines.joined(separator: "\n").write(toFile: Self.output, atomically: true, encoding: .utf8)

    try await provider.delete(.english)
    #expect(!store.isInstalled(.english))
    #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).isEmpty)
  }

  /// Hands over the clip in the recorder's 20 ms pieces, each when it would have been spoken.
  private static func dictate(
    _ clip: Clip, with provider: TinyASRTranscriptionProvider, settings: TranscriptionSettings
  ) async throws -> (text: String, previews: Int, firstText: Double, stopToText: Double) {
    let shown = ParakeetUnifiedLiveTests.Box<TimeInterval>()
    await provider.setOnLivePreview { if !$0.isEmpty { shown.add(DictationClock.now()) } }
    try #require(await provider.beginLiveStream(settings: settings))
    let began = DictationClock.now()
    for start in stride(from: 0, to: clip.samples.count, by: 320) {
      let due = began + Double(start) / 16_000 - DictationClock.now()
      if due > 0 { try await Task.sleep(for: .seconds(due)) }
      let part = clip.samples[start..<min(start + 320, clip.samples.count)]
      provider.enqueuePCM16(part.withUnsafeBytes { Data($0) })
    }
    let stopped = DictationClock.now()
    let text = try await provider.endLiveStream()
    let done = DictationClock.now()
    await provider.endLiveDictation()
    return (text, shown.all.count, (shown.all.first ?? done) - began, done - stopped)
  }

  /// Word errors per spoken word, without case and punctuation.
  private static func errorRate(_ text: String, _ reference: String) -> Double {
    func words(_ text: String) -> [String] {
      text.lowercased().replacingOccurrences(of: "’", with: "'")
        .components(separatedBy: CharacterSet.alphanumerics.union(["'"]).inverted)
        .filter { !$0.isEmpty }
    }
    let (heard, said) = (words(text), words(reference))
    var row = Array(0...said.count)
    for (i, word) in heard.enumerated() {
      var diagonal = row[0]
      row[0] = i + 1
      for j in said.indices {
        let cost = diagonal + (word == said[j] ? 0 : 1)
        diagonal = row[j + 1]
        row[j + 1] = min(cost, row[j] + 1, diagonal + 1)
      }
    }
    return Double(row[said.count]) / Double(max(1, said.count))
  }

  private static func line(_ fields: [String: Any]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
  }
}

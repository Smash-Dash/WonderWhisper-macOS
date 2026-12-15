import Foundation
import Testing
@testable import WonderWhisper

/// The exported Obsidian note and its filename, with the shared (built once) formatters.
struct MeetingObsidianExporterTests {
  private static let start = Date(timeIntervalSince1970: 1_796_000_000) // 2026-11-30T00:53:20Z

  private static func session(title: String = "Weekly sync") -> MeetingSession {
    MeetingSession(
      title: title,
      startedAt: start,
      endedAt: start.addingTimeInterval(1_800),
      recordedDuration: 1_800,
      detectedApp: "Zoom",
      status: .completed,
      notesMarkdown: "## Summary\n\n- Done."
    )
  }

  @Test func rendersTranscriptOnceAndPreservesExactBytes() {
    var session = Self.session()
    session.manualNotesMarkdown = "  Notes 📝  "
    session.transcriptTokens = [
      MeetingTranscriptToken(source: .microphone, startTime: 3, endTime: 4, text: "Ship it.")
    ]
    let expected = """
    ---
    title: "Weekly sync"
    date: 2026-11-30T00:53:20Z
    source: "Zoom"
    duration_minutes: 30
    tags:
      - meeting
    ---

    # Weekly sync

    ## Summary

    - Done.

    ## Manual notes

    Notes 📝

    ## Transcript

    \(session.transcriptMarkdown)
    """
    var calls = 0
    let document = MeetingObsidianExporter.document(for: session) {
      calls += 1
      return session.transcriptMarkdown
    }
    #expect(calls == 1)
    #expect(Data(document.utf8) == Data(expected.utf8))
    #expect(Data(MeetingMarkdownSnapshot(session: session).render().utf8) == Data(expected.utf8))
  }

  @Test func concurrentExportsCreateDistinctCopies() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let snapshot = MeetingMarkdownSnapshot(session: Self.session())
    async let first = MeetingMarkdownWriter.shared.export(snapshot, to: folder)
    async let second = MeetingMarkdownWriter.shared.export(snapshot, to: folder)
    let urls = try await [first, second]
    #expect(Set(urls).count == 2)
    for url in urls {
      #expect(try Data(contentsOf: url) == Data(snapshot.render().utf8))
    }
  }

  @Test func frontMatterDateIsTheUTCInternetDateTime() {
    let document = MeetingObsidianExporter.document(for: Self.session())
    #expect(document.contains("2026-11-30T00:53:20Z"))
    // Repeated exports reuse the same formatter and give identical text.
    #expect(MeetingObsidianExporter.document(for: Self.session()) == document)
  }

  @Test func exportedFilenameUsesTheLocalStartTimeAndNeverOverwrites() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("MeetingObsidianExporterTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    var session = Self.session()
    #expect(session.exportActionTitle == "Export to Obsidian")
    let first = try await MeetingMarkdownWriter.shared.export(.init(session: session), to: folder)
    session.exportedMarkdownPath = first.path
    #expect(session.exportActionTitle == "Export New Copy")
    try "Hand edits".write(to: first, atomically: true, encoding: .utf8)
    session.notesMarkdown = "Regenerated summary"
    let second = try await MeetingMarkdownWriter.shared.export(.init(session: session), to: folder)
    session.exportedMarkdownPath = second.path
    #expect(session.exportedNoteURL?.lastPathComponent == second.lastPathComponent)
    #expect(try String(contentsOf: first, encoding: .utf8) == "Hand edits")

    let expected = DateFormatter()
    expected.dateFormat = "yyyy-MM-dd HHmm"
    let stamp = expected.string(from: Self.start)
    #expect(first.lastPathComponent == "\(stamp) — Weekly sync.md")
    #expect(second.lastPathComponent == "\(stamp) — Weekly sync 2.md")
    #expect(try String(contentsOf: second, encoding: .utf8) == MeetingObsidianExporter.document(for: session))
  }
}

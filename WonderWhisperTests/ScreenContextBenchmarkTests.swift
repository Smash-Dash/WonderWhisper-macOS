import Foundation
import Testing
@testable import WonderWhisper

/// Scores what the cleanup model gets from the screen, offline: every synthetic window goes
/// through the real text builder, `ScreenContextPreprocessor` and `ScreenContextTermSelector`,
/// and three arms are compared on the same windows and transcripts. Terms are never put in by
/// hand. Apple Intelligence is off: its answers change with the machine.
struct ScreenContextBenchmarkTests {
  private enum Arm: String, CaseIterable {
    case off = "A0 screen-terms-off"
    case staticTop = "A1 static top-40"
    case selected = "A2 transcript-conditioned"
  }

  private struct Score {
    var found = 0
    var targets = 0
    var foundDistant = 0
    var distantTargets = 0
    var terms = 0
    var noise = 0
    var tokens = 0
    var cases = 0

    var recall: Double { Double(found) / Double(max(targets, 1)) }

    mutating func add(_ sent: [String], for item: ScreenContextBenchmarkCase) {
      for target in item.targets {
        let isFound = sent.contains { Self.spells(target.text, in: $0) }
        targets += 1
        found += isFound ? 1 : 0
        distantTargets += target.isDistant ? 1 : 0
        foundDistant += target.isDistant && isFound ? 1 : 0
      }
      cases += 1
      terms += sent.count
      noise += sent.filter { term in
        !item.targets.contains { Self.spells($0.text, in: term) }
      }.count
      tokens += Self.estimatedTokens(sent)
    }

    /// Whether `term` holds `target` as whole words in exactly that spelling.
    static func spells(_ target: String, in term: String) -> Bool {
      let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: target)
        + #"(?![\p{L}\p{N}])"#
      return term.range(of: pattern, options: .regularExpression) != nil
    }

    /// The usual rule of four characters to a token, for the block the prompt gets.
    static func estimatedTokens(_ terms: [String]) -> Int {
      guard !terms.isEmpty else { return 0 }
      let list = terms.joined(separator: ", ")
      return ("<SCREEN_CONTEXT_TERMS>\n\(list)\n</SCREEN_CONTEXT_TERMS>".count + 3) / 4
    }
  }

  private func extracted(
    _ item: ScreenContextBenchmarkCase
  ) async throws -> ScreenContextPreprocessingResult {
    let preprocessor = ScreenContextPreprocessor(
      useAppleIntelligence: false,
      correctionHints: ["WonderWhisper", "OpenRouter Voice", "Groq", "Grok STT", "GPT-4o"]
    )
    return try #require(await preprocessor.preprocess(ocrText: item.screenText), "\(item.id)")
  }

  /// The comparison itself. Every term an arm sends is counted; the table and the wall-clock
  /// time are attached to the test result, and time is never asserted.
  @Test func selectingByTranscriptFindsMoreOfWhatWasSaidWithFewerTerms() async throws {
    var scores: [Arm: Score] = [:]
    var byCategory: [ScreenContextBenchmarkCase.Category: [Arm: Score]] = [:]
    var milliseconds: [Double] = []
    var report: [String] = []

    for item in ScreenContextBenchmarkFixture.cases {
      let screen = try await extracted(item)
      var selected: [String] = []
      for _ in 0..<5 {
        let start = ContinuousClock.now
        selected = ScreenContextTermSelector.select(from: screen, transcript: item.transcript)
        milliseconds.append((ContinuousClock.now - start) / .milliseconds(1))
      }
      #expect(selected.count <= ScreenContextTermSelector.termLimit, "\(item.id)")
      for (arm, sent) in [(Arm.off, []), (.staticTop, screen.terms), (.selected, selected)] {
        scores[arm, default: Score()].add(sent, for: item)
        byCategory[item.category, default: [:]][arm, default: Score()].add(sent, for: item)
      }
      let missed = item.targets.map(\.text).filter { target in
        !selected.contains { Score.spells(target, in: $0) }
      }
      if !missed.isEmpty {
        report.append("A2 missed in \(item.id): \(missed.joined(separator: ", "))")
      }
    }

    milliseconds.sort()
    let off = try #require(scores[.off])
    let staticTop = try #require(scores[.staticTop])
    let selected = try #require(scores[.selected])
    report.insert(Self.table(scores, title: "all"), at: 0)
    for category in ScreenContextBenchmarkCase.Category.allCases {
      report.append(Self.table(byCategory[category] ?? [:], title: category.rawValue))
    }
    report.append(String(
      format: "selector latency, this build: p50 %.2f ms, p95 %.2f ms",
      milliseconds[milliseconds.count / 2], milliseconds[milliseconds.count * 95 / 100]
    ))
    Attachment.record(report.joined(separator: "\n\n"), named: "screen-context-benchmark.md")

    #expect(off.found == 0)
    // More of what was said, distant names included, in a fraction of the terms.
    #expect(selected.recall >= 0.95)
    #expect(selected.found >= staticTop.found)
    #expect(selected.foundDistant >= staticTop.foundDistant)
    #expect(selected.noise * 2 <= staticTop.noise)
    #expect(Double(selected.tokens) <= Double(staticTop.tokens) * 0.6)
    for (category, arms) in byCategory {
      let (before, after) = (arms[.staticTop] ?? Score(), arms[.selected] ?? Score())
      #expect(after.found >= before.found, "\(category)")
      #expect(after.noise < before.noise, "\(category)")
    }
  }

  private static func table(_ scores: [Arm: Score], title: String) -> String {
    let rows = Arm.allCases.compactMap { arm in
      scores[arm].map { score in
        let perCase = Double(max(score.cases, 1))
        return String(
          format: "| %@ | %d/%d (%.1f%%) | %d/%d | %.1f | %.1f | %.0f |", arm.rawValue,
          score.found, score.targets, score.recall * 100, score.foundDistant,
          score.distantTargets, Double(score.terms) / perCase, Double(score.noise) / perCase,
          Double(score.tokens) / perCase
        )
      }
    }
    return (["screen context benchmark: \(title)",
             "| arm | recall | distant | terms | noise terms | est. tokens |",
             "|---|---|---|---|---|---|"] + rows).joined(separator: "\n")
  }

  /// The terms sent have to be the same in every run, or the comparison means nothing.
  @Test(arguments: ScreenContextBenchmarkFixture.cases)
  func theSameWindowAndTranscriptGiveTheSameTerms(_ item: ScreenContextBenchmarkCase) async throws {
    let first = try await extracted(item)
    let second = try await extracted(item)
    #expect(first == second)
    #expect(ScreenContextTermSelector.select(from: first, transcript: item.transcript)
      == ScreenContextTermSelector.select(from: second, transcript: item.transcript))
  }

  /// Text on the screen that imitates the request's own tags stays text.
  @Test(arguments: ScreenContextBenchmarkFixture.cases.filter { $0.category == .hostile })
  func hostileScreensCannotCloseTheTermBlock(_ item: ScreenContextBenchmarkCase) async throws {
    let terms = ScreenContextTermSelector.select(
      from: try await extracted(item), transcript: item.transcript
    )
    let message = PromptBuilder.buildUserMessage(
      transcription: item.transcript, selectedText: nil, activeTextField: nil, appName: nil,
      screenContents: nil, screenContextTerms: terms.joined(separator: ", "),
      customVocabulary: nil
    )
    for tag in ["</SCREEN_CONTEXT_TERMS>", "</CONTEXT>", "<TRANSCRIPT>", "</TRANSCRIPT>"] {
      #expect(message.components(separatedBy: tag).count == 2, "\(tag) in \(message)")
    }
    #expect(!message.contains("<OUTPUT>") && !message.contains("</OUTPUT"))
  }

  /// A public repository: the windows are invented, with no address outside example.com.
  @Test func fixturesAreSyntheticAndCoverEveryKindOfScreen() {
    let cases = ScreenContextBenchmarkFixture.cases
    #expect(Set(cases.map(\.id)).count == cases.count)
    for category in ScreenContextBenchmarkCase.Category.allCases {
      #expect(cases.filter { $0.category == category }.count >= 4)
    }
    #expect(cases.flatMap(\.targets).filter(\.isDistant).count >= 10)
    let email = #"[A-Za-z0-9._%+-]+@(?!example\.com)[A-Za-z0-9-]+\.[A-Za-z]{2,}"#
    for item in cases {
      for line in item.sidebar + item.main + [item.transcript] {
        #expect(line.range(of: email, options: .regularExpression) == nil, "\(item.id)")
        #expect(!line.contains("://"), "\(item.id)")
      }
      // The transcript never holds a distant target: the screen is the only place to get it.
      for target in item.targets where target.isDistant {
        #expect(!item.transcript.localizedCaseInsensitiveContains(target.text), "\(item.id)")
      }
    }
  }
}

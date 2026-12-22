import CoreGraphics
import Foundation
import Testing
@testable import WonderWhisper

/// The screen terms are the words on the screen: acronyms, model names and identifiers are
/// kept as written, noise is left out, and nothing is added that was not there.
struct ScreenContextTermFidelityTests {
  private static let hints = [
    "Groq", "GPT-4o", "GPT-4o-mini-transcribe", "OpenRouter Voice", "Marc", "Nell", "Series S"
  ]

  private func extract(_ text: String, hints: [String] = Self.hints) -> [String] {
    ScreenContextTermExtractor.extract(from: text, limit: 60, correctionHints: hints)
  }

  // MARK: - Roman numerals

  @Test(arguments: [
    "LLM", "CLI", "XML", "CI", "CD", "VM", "DM", "MVC", "LCD", "MD", "ID", "ML", "DL", "DI",
    "UI", "UX", "CICD", "MLX", "MIDI", "DCIM"
  ])
  func acronymsMadeOfNumeralLettersAreKept(acronym: String) {
    #expect(ScreenContextTermExtractor.normalizedTerm(acronym) == acronym)
    #expect(extract("we moved the \(acronym) over today").contains(acronym))
  }

  @Test func wordsAndNamesMadeOfNumeralLettersAreKept() {
    for word in ["civil", "vivid", "Xi", "Vi"] {
      #expect(ScreenContextTermExtractor.normalizedTerm(word) == word)
    }
  }

  @Test(arguments: ["II", "iv", "VI", "XII", "XIV", "IVII", "X I", "XLII", "MMXXV", "mcmxc"])
  func realNumeralsAreStillLeftOut(numeral: String) {
    #expect(ScreenContextTermExtractor.normalizedTerm(numeral) == nil)
  }

  // MARK: - Correction hints

  @Test(arguments: [
    "Grok", "Grow", "GPT-4", "GPT-5o", "GPT-4.1", "Mark", "Neil", "Series 5", "@marc", "groq.swift"
  ])
  func anotherWordIsNeverRewrittenIntoAHint(term: String) {
    #expect(ScreenContextTermExtractor.normalizedTerm(term, correctionHints: Self.hints) == term)
  }

  @Test func theWordsOnTheScreenSurviveExtractionWithHints() {
    let terms = extract("Mark asked Grok and GPT-5o to compare GPT-4 with Groq.")
    for term in ["Grok", "GPT-5o", "GPT-4", "Groq"] {
      #expect(terms.contains(term), "\(term) in \(terms)")
    }
    #expect(!terms.contains("GPT-4o"), "Terms: \(terms)")
    #expect(!terms.contains { $0.contains("Marc") }, "Terms: \(terms)")
  }

  @Test func onlyAMisreadSpellingOfAHintIsRepaired() {
    let repaired = [
      "OpenR0uter Voice": "OpenRouter Voice", "openrouter voice": "OpenRouter Voice",
      "0penRouter Voice": "OpenRouter Voice", "GPT-40": "GPT-4o", "GPT 4o": "GPT-4o",
      "GROQ": "Groq"
    ]
    for (read, known) in repaired {
      #expect(ScreenContextTermExtractor.normalizedTerm(read, correctionHints: Self.hints) == known)
    }
  }

  // MARK: - Identifiers

  @Test func developerIdentifiersAreKept() {
    let terms = extract(
      """
      The p95 is fine with utf16 offsets, Qwen3 and OAuth2 on iOS18 use sha256 in k8s.
      Edit src/package.json and Node.js, then ask @eloise in #general about snake_case_var.
      """
    )
    for term in [
      "p95", "utf16", "Qwen3", "OAuth2", "iOS18", "sha256", "k8s", "package.json", "Node.js",
      "@eloise", "#general", "snake_case_var"
    ] {
      #expect(terms.contains(term), "\(term) in \(terms)")
    }
  }

  @Test func machineTextDoesNotFloodTheTerms() {
    let terms = extract(
      """
      id 550e8400-e29b-41d4-a716-446655440000 commit bfece358 and 1ad4ed3d at 0x7ffee4
      logged 2026-12-20T14:03:22.118Z and 2026-12-21 10:42PM colour #ff8800 #fff
      mail someone@example.com see https://example.com/docs#install Saturnix
      """
    )
    #expect(terms.contains { $0.contains("Saturnix") }, "Terms: \(terms)")
    for noise in [
      "550e", "e29b", "4466", "bfece358", "1ad4ed3d", "7ffee4", "2026", "118Z", "42PM", "ff8800",
      "#fff", "@example", "#install"
    ] {
      #expect(!terms.contains { $0.contains(noise) }, "\(noise) in \(terms)")
    }
  }

  @Test func misreadWordsAreStillLeftOut() {
    for noise in ["thi5", "gener31", "Typic311y", "c13rification", "y0u", "50AM", "13m", "order12345"] {
      #expect(ScreenContextTermExtractor.normalizedTerm(noise) == nil, "\(noise)")
    }
  }

  @Test func aLongFileListDoesNotPushThePeopleOut() {
    let files = (0..<80).map { "module_part\(Character(UnicodeScalar(97 + $0 % 26)!))_\($0).swift" }
    let terms = ScreenContextTermExtractor.extract(
      from: files.joined(separator: "\n") + "\nreviewed by Tamsin Okafor", limit: 10
    )
    #expect(terms.contains { $0.contains("Tamsin Okafor") }, "Terms: \(terms)")
  }

  @Test func theNumberOfAListItemIsStrippedAndADecimalIsNot() {
    let terms = ScreenContextTermExtractor.normalizeCommaSeparated(
      "1. Saturnix, 2) Velmora, - Orbitron, 1.2 Beta, 4o-mini", limit: 10
    )
    #expect(terms == ["Saturnix", "Velmora", "Orbitron", "1.2 Beta", "4o-mini"])
  }

  // MARK: - Screen text

  private func screenText(_ lines: [String]) -> String {
    let blocks = lines.enumerated().map { index, line in
      ScreenTextBlock(
        text: line,
        boundingBox: CGRect(x: 0.1, y: 0.9 - Double(index) * 0.05, width: 0.6, height: 0.04)
      )
    }
    return StructuredScreenTextBuilder(blocks: blocks).build() ?? ""
  }

  @Test(arguments: ["1.2 is the current build", "2.0.1 fixes the crash", "1.x stays supported",
                    "e.g. the settings page", "U.S. market report"])
  func numbersAndAbbreviationsAreNotListMarkers(line: String) {
    #expect(screenText([line]) == line)
  }

  @Test func listMarkersAreStillReplacedByBullets() {
    let text = screenText(["1. Install the app", "2) Open settings", "3.Restart", "a. Done"])
    #expect(text == "• Install the app\n• Open settings\n• Restart\n• Done")
  }

  @Test func nothingOnTheScreenIsRepeatedOrLabelled() async throws {
    let text = screenText(["Tamsin Okafor reviewed the Saturnix plan", "with Velmora on Friday"])
    #expect(text == "Tamsin Okafor reviewed the Saturnix plan with Velmora on Friday")
    let result = try #require(
      await ScreenContextPreprocessor(useAppleIntelligence: false).preprocess(ocrText: text)
    )
    #expect(!result.terms.contains { $0.contains("Key Terms") }, "Terms: \(result.terms)")
  }

  // MARK: - Refinement

  @Test func aTermTheRefinerLeftOutIsNotAddedBack() async throws {
    let ocr = "Tamsin Okafor opened Sidebar Toggle in Velmora"
    let preprocessor = ScreenContextPreprocessor(
      correctionHints: [],
      refiner: { _, local in
        #expect(local.contains { $0.contains("Sidebar") })
        return ["Tamsin Okafor", "Velmora", "velmora"]
      }
    )
    let result = try #require(await preprocessor.preprocess(ocrText: ocr))
    #expect(result.method == .appleIntelligence)
    #expect(result.terms == ["Tamsin Okafor", "Velmora"])
  }

  @Test func aRefinementOfOnlyNoiseKeepsTheLocalTerms() async throws {
    let preprocessor = ScreenContextPreprocessor(correctionHints: [], refiner: { _, _ in ["the", "XII"] })
    let result = try #require(await preprocessor.preprocess(ocrText: "Tamsin Okafor uses Velmora"))
    #expect(result.method == .localKeywords)
  }
}

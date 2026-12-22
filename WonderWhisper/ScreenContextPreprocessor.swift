import Foundation
import NaturalLanguage

#if canImport(FoundationModels)
import FoundationModels
#endif

enum ScreenContextPreprocessingMethod: String, Codable, Equatable, Sendable {
  case appleIntelligence = "AppleIntelligenceTerms"
  case localKeywords = "LocalKeywordTerms"
}

struct ScreenContextPreprocessingResult: Equatable, Sendable {
  /// The best terms of the window, highest-ranked first.
  let terms: [String]
  let method: ScreenContextPreprocessingMethod
  /// Everything extracted from the window, `terms` or not: where `ScreenContextTermSelector`
  /// looks for what the transcript says.
  var candidates: [String] = []

  var contextText: String {
    terms.joined(separator: ", ")
  }

  /// What History keeps: the terms that were sent, then the window's other best ones, so that
  /// Reprocess can choose again for a new transcript. Never more terms than the window's list.
  func historyText(sent: [String]) -> String {
    let isSent = Set(sent.map { $0.lowercased() })
    return (sent + terms.filter { !isSent.contains($0.lowercased()) })
      .prefix(max(terms.count, sent.count))
      .joined(separator: ", ")
  }
}

final class ScreenContextPreprocessor {
  /// Refines the locally extracted terms (OCR text, local terms); nil or empty keeps them.
  typealias Refiner = @Sendable (_ ocrText: String, _ localTerms: [String]) async -> [String]?

  private let useAppleIntelligence: Bool
  private let maxTerms: Int
  /// A dense window has a few hundred terms. More would cost time after the transcript.
  private let maxCandidates = 240
  private let correctionHints: [String]
  private let maxInputCharacters = 10_000
  /// Stands in for Apple Intelligence in tests.
  private let refiner: Refiner?

  init(useAppleIntelligence: Bool = true,
       maxTerms: Int = 40,
       correctionHints: [String] = ScreenContextPreprocessor.defaultCorrectionHints(),
       refiner: Refiner? = nil) {
    self.useAppleIntelligence = useAppleIntelligence
    self.refiner = refiner
    self.maxTerms = max(1, maxTerms)
    self.correctionHints = ScreenContextTermExtractor.normalizeCommaSeparated(
      correctionHints.joined(separator: ","),
      limit: 120
    )
  }

  static func defaultCorrectionHints() -> [String] {
    var hints = [
      "WonderWhisper",
      "Wonder Whisper",
      "OpenRouter",
      "OpenRouter Voice",
      "Soniox",
      "Soniox V6",
      "Parakeet",
      "Parakeet V3",
      "Groq",
      "Groq Whisper",
      "Grok STT",
      "xAI",
      "GPT-4o",
      "GPT-4o-mini-transcribe"
    ]

    if let custom = AppConfig.defaults.string(forKey: "vocab.custom"),
       !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      hints.append(contentsOf: ScreenContextTermExtractor.normalizeCommaSeparated(custom, limit: 80))
    }

    return ScreenContextTermExtractor.normalizeCommaSeparated(hints.joined(separator: ","), limit: 120)
  }

  /// Turns OCR text into spelling terms in two tiers. The locally extracted terms are ready
  /// at once and are handed to `onLocalTerms` before the slower Apple Intelligence pass
  /// starts, so a caller that cannot wait already has them. The return value is the best
  /// result: the refined terms when that pass succeeds, otherwise the local ones.
  /// A cancelled task skips or abandons the refinement and returns the local terms.
  func preprocess(
    ocrText: String,
    onLocalTerms: ((ScreenContextPreprocessingResult) -> Void)? = nil
  ) async -> ScreenContextPreprocessingResult? {
    let trimmed = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let candidates = ScreenContextTermExtractor.extract(
      from: trimmed,
      limit: max(maxTerms, maxCandidates),
      correctionHints: correctionHints
    )
    let localTerms = Array(candidates.prefix(maxTerms))
    let localResult = localTerms.isEmpty ? nil : ScreenContextPreprocessingResult(
      terms: localTerms, method: .localKeywords, candidates: candidates
    )
    if let localResult { onLocalTerms?(localResult) }

    if useAppleIntelligence, !Task.isCancelled,
       let appleTerms = await refine(ocrText: trimmed, localTerms: localTerms),
       !Task.isCancelled {
      let refined = normalizedRefinement(appleTerms)
      if !refined.isEmpty {
        return ScreenContextPreprocessingResult(
          terms: refined, method: .appleIntelligence, candidates: candidates
        )
      }
    }

    return localResult
  }

  private func refine(ocrText: String, localTerms: [String]) async -> [String]? {
    if let refiner { return await refiner(ocrText, localTerms) }
    return await refineWithAppleIntelligence(ocrText: ocrText, localTerms: localTerms)
  }

  /// The refiner's own terms, cleaned and without duplicates. It was shown the local terms, so
  /// one it left out was rejected as noise and is not added back.
  private func normalizedRefinement(_ terms: [String]) -> [String] {
    var seen = Set<String>()
    return Array(
      terms
        .compactMap {
          ScreenContextTermExtractor.normalizedTerm($0, correctionHints: correctionHints)
        }
        .filter { seen.insert($0.lowercased()).inserted }
        .prefix(maxTerms)
    )
  }

  private func truncatedInput(_ text: String) -> String {
    guard text.count > maxInputCharacters else { return text }

    let headCount = Int(Double(maxInputCharacters) * 0.75)
    let tailCount = maxInputCharacters - headCount
    let head = text.prefix(headCount)
    let tail = text.suffix(tailCount)
    return "\(head)\n...\n\(tail)"
  }

  private func refineWithAppleIntelligence(ocrText: String, localTerms: [String]) async -> [String]? {
    #if canImport(FoundationModels)
    if #available(macOS 26.0, *) {
      return await AppleIntelligenceScreenContextRefiner.refine(
        ocrText: truncatedInput(ocrText),
        localTerms: localTerms,
        correctionHints: correctionHints,
        limit: maxTerms
      )
    }
    #endif

    return nil
  }
}

enum ScreenContextTermExtractor {
  static func extract(from text: String,
                      limit: Int = 40,
                      correctionHints: [String] = []) -> [String] {
    let trimmed = maskingMachineText(in: text.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !trimmed.isEmpty, limit > 0 else { return [] }

    var candidates: [String: Candidate] = [:]

    func add(_ rawTerm: String, score: Int, location: Int) {
      guard let term = normalizedTerm(rawTerm, correctionHints: correctionHints) else { return }
      let key = term.lowercased()
      if var existing = candidates[key] {
        existing.score += score
        existing.count += 1
        candidates[key] = existing
      } else {
        candidates[key] = Candidate(text: term, score: score, count: 1, location: location)
      }
    }

    addNamedEntities(from: trimmed, add: add)
    addCapitalizedPhrases(from: trimmed, add: add)
    addRegexTerms(from: trimmed, add: add)

    return candidates.values
      .sorted { lhs, rhs in
        if lhs.score == rhs.score {
          if lhs.count == rhs.count {
            // Terms can start at the same place, and a dictionary has no order of its own.
            return (lhs.location, lhs.text) < (rhs.location, rhs.text)
          }
          return lhs.count > rhs.count
        }
        return lhs.score > rhs.score
      }
      .prefix(limit)
      .map(\.text)
  }

  static func normalizeCommaSeparated(_ text: String,
                                      limit: Int,
                                      correctionHints: [String] = []) -> [String] {
    guard limit > 0 else { return [] }

    let unified = text
      .replacingOccurrences(of: "\n", with: ",")
      .replacingOccurrences(of: ";", with: ",")

    var terms: [String] = []
    var seen = Set<String>()

    for piece in unified.split(separator: ",") {
      var raw = String(piece).trimmingCharacters(in: .whitespacesAndNewlines)
      if let marker = raw.range(of: listMarkerPattern, options: .regularExpression) {
        raw.removeSubrange(marker)
      }

      let lower = raw.lowercased()
      for prefix in ["terms:", "keywords:", "screen context terms:", "context terms:"] {
        if lower.hasPrefix(prefix) {
          raw = String(raw.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
          break
        }
      }

      guard let normalized = normalizedTerm(raw, correctionHints: correctionHints) else { continue }
      let key = normalized.lowercased()
      guard seen.insert(key).inserted else { continue }
      terms.append(normalized)
      if terms.count >= limit { break }
    }

    return terms
  }

  static func normalizedTerm(_ raw: String, correctionHints: [String] = []) -> String? {
    guard var trimmed = basicNormalizedTerm(raw) else { return nil }

    if let corrected = correctedByHint(trimmed, correctionHints: correctionHints) {
      trimmed = corrected
    }

    guard firstMatch(machineTextRegex, trimmed) == nil else { return nil }
    guard !containsRejectedOCRNoise(in: trimmed) else { return nil }
    guard !isRomanNumeralNoise(trimmed) else { return nil }

    let lower = trimmed.lowercased()
    guard !stopWords.contains(lower) else { return nil }
    guard trimmed.contains(where: { $0.isLetter }) else { return nil }
    guard !trimmed.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," }) else { return nil }

    return trimmed
  }

  private static func basicNormalizedTerm(_ raw: String) -> String? {
    let trimmed = raw
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`[]{}()<>"))
      .trimmingCharacters(in: CharacterSet(charactersIn: ".,:;!?"))
      .collapsingWhitespaceForScreenContext()

    guard trimmed.count >= 2, trimmed.count <= 80 else { return nil }
    return trimmed
  }

  private static func containsRejectedOCRNoise(in term: String) -> Bool {
    let separators = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-")).inverted
    let tokens = term.components(separatedBy: separators).filter { !$0.isEmpty }
    return tokens.contains(where: isRejectedNoisyToken)
  }

  /// Whether a token mixing letters and digits looks like a misread word (`gener31`, `thi5`),
  /// an amount with its unit (`50AM`, `13m`) or an ID, rather than a real name.
  private static func isRejectedNoisyToken(_ token: String) -> Bool {
    let hasLetter = token.contains(where: { $0.isLetter })
    let hasDigit = token.contains(where: { $0.isNumber })
    guard hasLetter && hasDigit else { return false }

    if token.contains("-") { return false }
    if matchesWhole(versionTokenRegex, token) { return false }
    if matchesWhole(acronymVersionRegex, token) { return false }
    return !isNameWithNumber(token)
  }

  /// A word, then a number of at most 4 digits, then at most one letter: `Qwen3`, `OAuth2`,
  /// `iOS18`, `p95`, `utf16`, `sha256`, `k8s`, `neo4j`. What tells one from a misread word is
  /// the digits: OCR writes 0, 1, 3, 5 and 8 for letters. In a longer lowercase word, or in
  /// the middle of one, only a digit that stands for no letter makes the number real.
  private static func isNameWithNumber(_ token: String) -> Bool {
    guard matchesWhole(nameWithNumberRegex, token),
          !stopWords.contains(String(token.lowercased().map { misreadDigits[$0] ?? $0 })) else {
      return false
    }
    if token.contains(where: { $0.isNumber && misreadDigits[$0] == nil }) { return true }
    let stem = token.prefix { $0.isLetter }
    guard token.last?.isNumber == true else { return stem.count == 1 }
    return stem.count <= 3 || stem.contains(where: \.isUppercase)
  }

  private static let misreadDigits: [Character: Character] = [
    "0": "o", "1": "i", "3": "e", "5": "s", "8": "b"
  ]

  /// Whether the term is a Roman numeral (`XII`, `MMXXV`) or a misread one (`IVII`).
  /// `CD`, `CI`, `MD` and `MIX` are also well-formed numerals, so letters above X count only in
  /// a well-formed numeral of 4 or more letters. Mixed case (`Xi`, `Vi`) is a name.
  private static func isRomanNumeralNoise(_ term: String) -> Bool {
    guard term == term.uppercased() || term == term.lowercased() else { return false }
    let compact = term.replacingOccurrences(of: " ", with: "")
    if matchesWhole(smallRomanNumeralRegex, compact) { return true }
    return term.count >= 4 && matchesWhole(romanNumeralRegex, term)
  }

  /// The known spelling of `term`, when it is that spelling: the same letters in another case
  /// or spacing, or with characters OCR cannot tell apart (`OpenR0uter`, `GPT-40`). A term one
  /// letter away from a hint is another word (`Grok`, `Mark`, `GPT-5o`) and is never rewritten.
  /// Nor is an identifier, whose punctuation is part of it (`@marc`, `groq.swift`).
  private static func correctedByHint(_ term: String, correctionHints: [String]) -> String? {
    guard term.count >= 4, !correctionHints.isEmpty, !hasIdentifierMark(term) else { return nil }
    let hints = correctionHints.compactMap(basicNormalizedTerm)
      .filter { $0.count >= 4 && !hasIdentifierMark($0) }
    return hints.first { $0.caseInsensitiveCompare(term) == .orderedSame }
      ?? hints.first { isSameSpelling(term, $0) }
  }

  private static func hasIdentifierMark(_ term: String) -> Bool {
    term.contains(where: { "@#_./".contains($0) })
  }

  private static func isSameSpelling(_ term: String, _ hint: String) -> Bool {
    let read = spelledCharacters(of: term)
    let known = spelledCharacters(of: hint)
    guard read.count >= 4, read.count == known.count else { return false }
    return zip(read, known).allSatisfy { read, known in
      let (lhs, rhs) = (read.character, known.character)
      if lhs.lowercased() == rhs.lowercased() { return true }
      // Capital I and small l are the same stroke; a small i is not.
      if (lhs == "I" && rhs == "l") || (lhs == "l" && rhs == "I") { return true }
      // A digit read for a letter or the reverse, next to letters: "Series 5" is not "Series S".
      guard lhs.isNumber != rhs.isNumber,
            read.isInMixedToken || known.isInMixedToken else { return false }
      let (digit, letter) = lhs.isNumber ? (lhs, rhs) : (rhs, lhs)
      return misreadDigits[digit].map(String.init) == letter.lowercased()
        || (digit == "1" && letter == "l")
    }
  }

  /// The letters and digits of `text`, each with whether its token mixes both.
  private static func spelledCharacters(
    of text: String
  ) -> [(character: Character, isInMixedToken: Bool)] {
    text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).flatMap { token in
      let isMixed = token.contains(where: \.isLetter) && token.contains(where: \.isNumber)
      return token.map { (character: $0, isInMixedToken: isMixed) }
    }
  }

  private static func addNamedEntities(from text: String, add: (String, Int, Int) -> Void) {
    let tagger = NLTagger(tagSchemes: [.nameType])
    tagger.string = text
    let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .omitOther, .joinNames]

    tagger.enumerateTags(
      in: text.startIndex..<text.endIndex,
      unit: .word,
      scheme: .nameType,
      options: options
    ) { tag, range in
      guard let tag, tag == .personalName || tag == .placeName || tag == .organizationName else { return true }
      let term = String(text[range])
      add(term, 60, utf16Offset(of: range.lowerBound, in: text))
      return true
    }
  }

  private static func addCapitalizedPhrases(from text: String, add: (String, Int, Int) -> Void) {
    var phrase: [String] = []
    var phraseLocation = 0

    func flush() {
      guard !phrase.isEmpty else { return }
      let term = phrase.joined(separator: " ")
      add(term, phrase.count > 1 ? 45 : 20, phraseLocation)
      phrase.removeAll()
    }

    let tokens = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
    // Each token is a slice of `text`, so its start index is its position: walk the UTF-16
    // offset forward token by token instead of searching for (and measuring to) every token
    // from the start of the text, which made dense screens quadratic.
    var lastIndex = text.startIndex
    var lastOffset = 0

    for rawToken in tokens {
      lastOffset += text.utf16.distance(from: lastIndex, to: rawToken.startIndex)
      lastIndex = rawToken.startIndex
      let location = lastOffset

      let raw = String(rawToken)
      let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`[]{}()<>"))
        .trimmingCharacters(in: CharacterSet(charactersIn: ".,:;!?"))

      if isNotableToken(cleaned) {
        if phrase.isEmpty { phraseLocation = location }
        phrase.append(cleaned)
        if phrase.count >= 5 || raw.hasSuffix(",") || raw.hasSuffix(".") || raw.hasSuffix(":") {
          flush()
        }
      } else {
        flush()
      }
    }

    flush()
  }

  /// Term-shaped patterns (ticket keys, hyphenated names, acronyms, words with digits),
  /// compiled once: `NSRegularExpression` is immutable and safe to share across threads.
  private static let termRegexes: [NSRegularExpression] = [
    #"\b[A-Z]{2,}-\d+\b"#,
    #"\b[A-Za-z]+(?:-[A-Za-z0-9]+)+\b"#,
    #"\b[A-Z]{2,}[A-Z0-9]*\b"#,
    #"\b[A-Za-z]*\d[A-Za-z0-9-]*\b"#
  ].compactMap { try? NSRegularExpression(pattern: $0) }

  /// Written identifiers: handles, channels, snake_case names and file names. An email address
  /// and a link's `#fragment` are not. Long random parts (keys) do not fit the lengths.
  private static let identifierRegexes: [NSRegularExpression] = [
    #"(?<![\w.@/])@[A-Za-z][\w.-]{1,38}\b"#,
    #"(?<![\w#&/])#[A-Za-z][\w-]{1,38}\b"#,
    #"\b[A-Za-z][A-Za-z0-9]{0,23}(?:_[A-Za-z0-9]{1,24}){1,5}\b"#,
    #"(?<![\w@.-])[A-Za-z_][\w-]{1,39}(?:\.[A-Za-z][\w-]{0,23}){0,2}\.(?:"#
      + "swift|js|jsx|mjs|ts|tsx|json|jsonl|md|mdx|py|ipynb|rb|go|rs|java|kt|kts|c|h|cc|cpp|hpp|cs|mm"
      + "|sh|zsh|yml|yaml|toml|xml|html|css|scss|sql|txt|csv|tsv|pdf|png|jpg|jpeg|gif|svg|plist|lock"
      + #"|env|log|ini|cfg|conf|db|vue|docx|xlsx|pptx|zip|dmg|mp3|mp4|wav|mov)\b(?![/@])"#
  ].compactMap { try? NSRegularExpression(pattern: $0) }

  /// Text no one dictates: UUIDs, hex hashes and addresses, colours, dates and timestamps.
  private static let machineTextRegex = try? NSRegularExpression(
    pattern: [
      #"\b[0-9A-Fa-f]{8}-(?:[0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}\b"#,
      #"\b0x[0-9A-Fa-f]+\b"#,
      #"(?<![\w#&/])#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})\b"#,
      #"\b(?=[A-Fa-f]*\d)(?=\d*[A-Fa-f])[0-9A-Fa-f]{7,}\b"#,
      #"\b\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:?\d{2}(?::?\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?\b"#
    ].joined(separator: "|")
  )

  private static let versionTokenRegex =
    try? NSRegularExpression(pattern: #"^[vV]\d+(?:\.\d+)*$"#)
  private static let acronymVersionRegex =
    try? NSRegularExpression(pattern: #"^[A-Z][A-Z0-9]{1,9}$"#)
  private static let nameWithNumberRegex =
    try? NSRegularExpression(pattern: #"^[A-Za-z]+\d{1,4}[A-Za-z]?$"#)
  private static let smallRomanNumeralRegex =
    try? NSRegularExpression(pattern: #"^[IVXivx]{2,7}$"#)
  private static let romanNumeralRegex = try? NSRegularExpression(
    pattern: #"^M{0,3}(?:CM|CD|D?C{0,3})(?:XC|XL|L?X{0,3})(?:IX|IV|V?I{0,3})$"#,
    options: .caseInsensitive
  )
  /// Bullets, then a list number: "1. Name", "2) Name", never the start of "1.2" or "3D".
  private static let listMarkerPattern = #"^(?:[-•*]\s*)*(?:\d+[.)](?!\d)\s*)?"#

  /// `text` with machine text blanked out by as many spaces, so every other term keeps its
  /// place.
  private static func maskingMachineText(in text: String) -> String {
    guard let machineTextRegex else { return text }
    let masked = NSMutableString(string: text)
    let matches = machineTextRegex.matches(
      in: text, range: NSRange(location: 0, length: masked.length)
    )
    guard !matches.isEmpty else { return text }
    for match in matches {
      masked.replaceCharacters(
        in: match.range, with: String(repeating: " ", count: match.range.length)
      )
    }
    // Native storage keeps the offset walks below linear.
    var result = masked as String
    result.makeContiguousUTF8()
    return result
  }

  private static func firstMatch(
    _ regex: NSRegularExpression?, _ text: String
  ) -> NSTextCheckingResult? {
    regex?.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
  }

  private static func matchesWhole(_ regex: NSRegularExpression?, _ text: String) -> Bool {
    firstMatch(regex, text) != nil
  }

  /// The UTF-16 offset of `index`, the unit `NSRegularExpression` match locations use, so
  /// every candidate's first-seen location is comparable. O(1) amortised on native strings
  /// (UTF-16 breadcrumbs), unlike `String.distance`, which walks every Character from the start.
  private static func utf16Offset(of index: String.Index, in text: String) -> Int {
    text.utf16.distance(from: text.startIndex, to: index)
  }

  private static func addRegexTerms(from text: String, add: (String, Int, Int) -> Void) {
    let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
    // Identifiers rank below names and phrases: a file list must not push the people out.
    for (regexes, score) in [(termRegexes, 40), (identifierRegexes, 25)] {
      for regex in regexes {
        regex.enumerateMatches(in: text, range: nsRange) { match, _, _ in
          guard let match,
                let range = Range(match.range, in: text) else { return }
          add(String(text[range]), score, match.range.location)
        }
      }
    }
  }

  private static func isNotableToken(_ token: String) -> Bool {
    guard let normalized = normalizedTerm(token) else { return false }
    let lower = normalized.lowercased()
    guard !stopWords.contains(lower) else { return false }

    let letters = normalized.filter(\.isLetter)
    guard !letters.isEmpty else { return false }

    if normalized.contains("-") { return true }
    if normalized.contains(where: \.isNumber) { return true }
    if normalized.count >= 2 && normalized.allSatisfy({ $0.isUppercase || $0.isNumber }) { return true }
    if let first = normalized.first, first.isUppercase, normalized.count >= 3 { return true }

    let upperAfterFirst = normalized.dropFirst().contains { $0.isUppercase }
    return upperAfterFirst
  }

  private struct Candidate {
    let text: String
    var score: Int
    var count: Int
    let location: Int
  }

  private static let stopWords: Set<String> = [
    "a", "all", "am", "an", "and", "are", "as", "at", "back", "be", "by",
    "can", "cancel", "check", "click", "close", "copy", "delete", "did", "do",
    "does", "done", "double", "edit", "for", "from", "go", "going", "got",
    "had", "has", "have", "help", "i", "in", "is", "it", "just", "let", "me",
    "menu", "my", "new", "next", "no", "not", "of", "ok", "on", "open", "or",
    "please", "previous", "save", "search", "send", "settings", "share", "team",
    "thank", "that", "the", "them", "then", "there", "they", "this", "to", "us",
    "view", "we", "with", "yes", "you"
  ]
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
private enum AppleIntelligenceScreenContextRefiner {
  static func refine(ocrText: String,
                     localTerms: [String],
                     correctionHints: [String],
                     limit: Int) async -> [String]? {
    let model = SystemLanguageModel(useCase: .contentTagging)
    switch model.availability {
    case .available:
      break
    case .unavailable(let reason):
      AppLog.screen.log("Apple Intelligence screen context unavailable: \(String(describing: reason), privacy: .public)")
      return nil
    }

    let session = LanguageModelSession(
      model: model,
      instructions: """
      Extract spelling context from OCR text captured locally from the user's screen.
      OCR may contain visual character errors. Correct obvious OCR mistakes before output.
      Return only a comma-delimited list. Do not explain the list.
      """
    )

    let hints = localTerms.prefix(limit).joined(separator: ", ")
    let correctionHintText = correctionHints.prefix(80).joined(separator: ", ")
    let prompt = """
      Build a concise spelling context list for dictation correction.

      Include:
      - people names
      - company, product, project, and app names
      - acronyms, model names, ticket IDs, code identifiers, and filenames
      - unusual terms that affect spelling

      Exclude:
      - generic UI words such as Send, Cancel, Edit, Search, Settings
      - long sentences or paragraph text
      - values that are only plain numbers
      - common words that are not useful spelling hints
      - corrupted OCR tokens unless they can be confidently repaired into a name, product, code term, or acronym

      OCR cleanup rules:
      - Treat digits inside words as possible OCR substitutions: 5 -> s/S, 3 -> e/a, 1/I -> l/i, 0 -> o/O, 8 -> B.
      - If the corrected result is only a generic word, omit it instead of outputting it.
      - Prefer correction hints only when the OCR text is a close visual or spelling match.
      - Do not invent hinted terms that are not supported by the OCR text.

      Maximum \(limit) terms.
      Local extraction hints: \(hints)
      Correction hints: \(correctionHintText)

      OCR text:
      \(ocrText)
      """

    do {
      let response = try await session.respond(
        to: prompt,
        options: GenerationOptions(
          sampling: .greedy,
          temperature: 0,
          maximumResponseTokens: 220
        )
      )
      let terms = ScreenContextTermExtractor.normalizeCommaSeparated(
        response.content,
        limit: limit,
        correctionHints: correctionHints
      )
      return terms.isEmpty ? nil : terms
    } catch {
      AppLog.screen.error("Apple Intelligence screen context failed: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }
}
#endif

private extension String {
  func collapsingWhitespaceForScreenContext() -> String {
    components(separatedBy: CharacterSet.whitespacesAndNewlines)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }
}

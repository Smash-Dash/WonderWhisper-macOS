import Foundation
import NaturalLanguage

/// Which language a dictation is in, and the line about it in the prompt. Without that line the
/// model answers most other languages in English.
enum LocalCleanupLanguage {
  /// The dictation's language when it is surely not English, else nil.
  static func detected(in dictation: String) -> NLLanguage? {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(dictation)
    guard let best = recognizer.languageHypotheses(withMaximum: 1).first,
          best.key != .english, best.key != .undetermined else { return nil }
    // A language with letters of its own is known from a word or two.
    let isLatin = !dictation.unicodeScalars.contains { $0.properties.isAlphabetic && $0.value > 0x24F }
    guard isLatin else { return best.key }
    let words = LocalCleanupGuard.words(dictation)
    guard words.count >= 3, best.value >= 0.8, !isMostlyEnglish(words) else { return nil }
    return best.key
  }

  /// None of them is a word of another European language too, as "a" and "is" are.
  private static let commonEnglish: Set<String> = [
    "the", "and", "to", "you", "it", "can", "my", "that", "this", "with", "have", "please", "are",
    "they", "from", "what", "has", "would"
  ]

  static func isMostlyEnglish(_ words: [String]) -> Bool {
    Double(words.filter(commonEnglish.contains).count) >= 0.1 * Double(words.count)
  }

  /// The line for the prompt; empty for English.
  static func line(for language: NLLanguage?, instructions: String) -> String {
    guard let language, let name = name(of: language) else { return "" }
    // Instructions that name a language decide: "Always write in Spanish".
    if namesLanguage(instructions) {
      return "The dictation is in \(name). Keep it in \(name), unless the instructions ask for "
        + "another language."
    }
    return "The dictation is in \(name). Do not translate it: write the finished text in \(name)."
  }

  private static func name(of language: NLLanguage) -> String? {
    switch language {
    case .simplifiedChinese, .traditionalChinese: return "Chinese"
    default: return Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue)
    }
  }

  private static let named = LocalCleanupPattern(
    #"\btranslat|\b(?:arabic|bengali|cantonese|catalan|chinese|croatian|czech|danish|dutch|english"#
      + #"|finnish|french|german|greek|hebrew|hindi|hungarian|indonesian|italian|japanese|korean"#
      + #"|malay|mandarin|norwegian|persian|polish|portuguese|punjabi|romanian|russian|serbian"#
      + #"|slovak|spanish|swedish|tagalog|tamil|thai|turkish|ukrainian|urdu|vietnamese|welsh)\b"#
      + #"|\bauf deutsch\b|\ben (?:español|français)\b|\bin italiano\b"#)
  private static let spelling = LocalCleanupPattern(
    #"\b(?:american|australian|british|canadian|irish|uk|us) english\b|\benglish spelling\b"#)

  /// Whether the instructions may ask for another language. "British English" is about spelling.
  static func namesLanguage(_ instructions: String) -> Bool {
    named.matches(spelling.replacing(in: instructions) { _ in "" })
  }
}

import Foundation

/// Plain checks of an answer against what was said. An answer that fails one is not pasted, the
/// raw transcript is. They catch some wrong answers, not all, and are made to leave good ones alone.
enum LocalCleanupGuard {
  enum Finding: String, Equatable, Sendable {
    case time, number, currency, placeholder, newWords, longer, shorter, question, lostNumber
  }

  private static let word = LocalCleanupPattern(#"\w+"#)
  private static let listNumber = LocalCleanupPattern(#"^[ \t]*\d+[.)]\s"#)
  private static let clockTime = LocalCleanupPattern(#"(?<![\d.,])(\d{1,2})[:.](\d\d)(?!\d)"#)
  private static let number = LocalCleanupPattern(#"\d[\d,]*(?:\.\d+)?"#)
  private static let digits = LocalCleanupPattern(#"\d+"#)
  private static let bracketed = LocalCleanupPattern(#"\[([^\]\n]{2,40})\]"#)
  private static let correction = LocalCleanupPattern(
    #"\b(?:no|sorry|actually|i mean|wait|make that|or rather|scratch that|not)\b"#)
  private static let openingQuestion = LocalCleanupPattern(
    #"\A(?:how|what|when|where|who|why|which|can|could|do|does|is|are|should|will|would) "#
      + #"(?!not\b|n't)"#)
  private static let asksToSay = LocalCleanupPattern(#"\bcan you (?:reply|tell)"#)
  private static let shortening = LocalCleanupPattern(
    #"\bsummar|\bshorten|\bkey points\b|\btl;?dr\b|\b(?:one|a single) (?:line|sentence)\b"#)

  private static let standardLines = Set(lines([
    SimpleModeDefaults.systemHeader(for: .dictation), SimpleModeDefaults.systemFooter(for: .dictation),
    DefaultInstructions.text(americanSpelling: false), DefaultInstructions.text(americanSpelling: true)
  ].joined(separator: "\n")))

  private static func lines(_ text: String) -> [String] {
    text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
  }

  /// What the user wrote into a system prompt: the checks allow what it asks for. The app's own
  /// text names summaries, translations and "£" only to explain them.
  static func ownInstructions(in systemPrompt: String) -> String {
    lines(systemPrompt).filter { !standardLines.contains($0) }.joined(separator: "\n")
  }

  static func words(_ text: String) -> [String] { word.all(in: text.lowercased()).map(\.text) }

  /// `heard` is what was said with its times in digits as well.
  static func finding(
    said: String, heard: String, instructions: String, answer: String
  ) -> Finding? {
    let saidWords = words(said)
    let answerWords = words(answer)
    let mayTranslate = LocalCleanupLanguage.namesLanguage(instructions)
    let mayShorten = shortening.matches(instructions)

    // Numbers are only heard in English.
    if LocalCleanupLanguage.isMostlyEnglish(saidWords)
        || (LocalCleanupNumbers.isNamed(in: said) && LocalCleanupLanguage.detected(in: said) == nil),
       let finding = numberFinding(said: heard, instructions: instructions, answer: answer) {
      return finding
    }
    for currency in LocalCleanupNumbers.currencies
    where answer.contains(currency.symbol) && !currency.isNamed(in: said)
      && !currency.isAsked(for: instructions) {
      return .currency
    }
    if !mayTranslate, !mayShorten, !correction.matches(said),
       LocalCleanupLanguage.detected(in: said) == nil,
       !LocalCleanupNumbers.currencies.contains(where: { $0.isAsked(for: instructions) }),
       LocalCleanupNumbers.misplacesCurrency(of: said, in: answer) {
      return .currency
    }
    let known = Set(saidWords + words(instructions))
    if bracketed.all(in: answer).contains(where: { !words($0[1]).allSatisfy(known.contains) }) {
      return .placeholder
    }

    let long = answerWords.filter { $0.count > 3 && Int($0) == nil }
    let starts = Set(saidWords.map { $0.prefix(4) })
    let new = long.filter { !starts.contains($0.prefix(4)) }
    if !mayTranslate, long.count >= 4, Double(new.count) > 0.6 * Double(long.count) { return .newWords }
    // A greeting or a signature from the instructions is no extra.
    let instructed = Set(words(instructions)).subtracting(saidWords)
    let added = answerWords.filter { !instructed.contains($0) }.count
    if Double(added) > 1.5 * Double(saidWords.count) + 10 { return .longer }
    if !mayShorten, Double(answerWords.count) < 0.35 * Double(saidWords.count) { return .shorter }

    if !mayTranslate, openingQuestion.matches(said), !answer.contains("?"), !answer.contains("？"),
       !said.contains("?"), saidWords.count < 40, answerWords.first != saidWords.first,
       !asksToSay.matches(said) {
      return .question
    }
    if !mayTranslate, !mayShorten, !correction.matches(said), losesNumber(said: said, answer: answer) {
      return .lostNumber
    }
    return nil
  }

  /// A number or a time in the answer that nobody said.
  private static func numberFinding(said: String, instructions: String, answer: String) -> Finding? {
    var values = LocalCleanupNumbers.values(in: said)
    values.formUnion(LocalCleanupNumbers.months(in: said))
    values.formUnion(digits.all(in: said + " " + instructions).compactMap { Int($0.text) })
    values.formUnion(values.filter { (1..<12).contains($0) }.map { $0 + 12 })
    let times = LocalCleanupNumbers.times(in: said)
    let body = listNumber.replacing(in: answer) { _ in "" }
    for match in clockTime.all(in: body) {
      guard let hour = Int(match[1]), let minutes = Int(match[2]), minutes > 0 else { continue }
      let isSaid = times.contains((hour * 60 + minutes) % 720)
        || (values.contains(hour) && values.contains(minutes))
      if !isSaid { return .time }
    }
    let digitsSaid = LocalCleanupNumbers.digitsSaid(in: said)
    for match in number.all(in: clockTime.replacing(in: body) { _ in " " }) {
      let written = match.text.replacingOccurrences(of: ",", with: "")
      guard !written.contains("."), let value = Int(written) else { continue }
      if !values.contains(value), !value.isMultiple(of: 1_000), !digitsSaid.contains(written) {
        return .number
      }
    }
    return nil
  }

  private static func losesNumber(said: String, answer: String) -> Bool {
    let kept = LocalCleanupNumbers.values(in: answer).union(
      digits.all(in: answer.replacingOccurrences(of: ",", with: "")).compactMap { Int($0.text) })
    let written = kept.map(String.init).joined(separator: " ")
    // The twenty of "twenty to six" is in the answer as 5:40.
    let amounts = LocalCleanupNumbers.amountsSaid(in: LocalCleanupNumbers.writingTimesAsDigits(said))
    return amounts.contains { amount in
      !kept.contains(amount) && !kept.contains(amount % 1_000)
        && !written.contains(String(amount % 100))
    }
  }
}

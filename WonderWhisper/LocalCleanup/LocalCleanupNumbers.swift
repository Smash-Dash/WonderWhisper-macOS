import Foundation

/// Numbers, times and currencies as they are said in English, for what code does before and after
/// the model.
enum LocalCleanupNumbers {
  private static let units = words(
    "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen "
      + "sixteen seventeen eighteen nineteen")
  private static let tens = Dictionary(uniqueKeysWithValues: words(
    "zero ten twenty thirty forty fifty sixty seventy eighty ninety")
    .filter { $0.value > 1 }.map { ($0.key, $0.value * 10) })
  private static let ordinals = words(
    "zeroth first second third fourth fifth sixth seventh eighth ninth tenth eleventh twelfth "
      + "thirteenth fourteenth fifteenth sixteenth seventeenth eighteenth nineteenth")
    .merging(["twentieth": 20, "thirtieth": 30]) { $1 }
  private static let months = words(
    "none january february march april may june july august september october november december")

  private static func words(_ list: String) -> [String: Int] {
    Dictionary(uniqueKeysWithValues: list.split(separator: " ").enumerated().map { (String($1), $0) })
  }

  // MARK: - Spoken times

  private static let hourWords = units.filter { (1...12).contains($0.value) }.keys
    .sorted { $0.count > $1.count }.joined(separator: "|") + "|1[0-2]|[1-9]"
  private static let quarterOrHalf = LocalCleanupPattern(
    #"\b(?:a )?(?:(quarter|half) (past)|(quarter) (to)) (\#(hourWords))\b"#)
  private static let countedThings = "people|percent|per|dollars|pounds|euros|of|days|weeks|hours|"
    + "minutes|chairs|kilos|hundred|thousand"
  /// "ten to three" is a time only after a word that points at one. "From ten to three" and "nine
  /// to ten to five" are not.
  private static let minutesPast = LocalCleanupPattern(
    #"\b(at|by|until|till|from|before|after|around|about|to|is|it's) "#
      + #"(twenty[ -]five|twenty|ten|five) (past) (\#(hourWords))\b(?! (?:\#(countedThings))\b)"#)
  private static let minutesTo = LocalCleanupPattern(
    #"\b(?<!from )(at|by|until|till|before|after|around|about|it's) "#
      + #"(twenty[ -]five|twenty|ten|five) (to) (\#(hourWords))\b(?! (?:\#(countedThings))\b)"#)

  /// "quarter to six" as "5:45": a small model gets the sum wrong too often.
  static func writingTimesAsDigits(_ text: String) -> String {
    let quarters = quarterOrHalf.replacing(in: text) {
      let minutes = $0[1].isEmpty ? $0[3] : $0[1]
      return clock(minutes, isPast: $0[4].isEmpty, hour: $0[5]) ?? $0.text
    }
    return [minutesPast, minutesTo].reduce(quarters) { text, pattern in
      pattern.replacing(in: text) {
        guard let time = clock($0[2], isPast: $0[3].lowercased() == "past", hour: $0[4]) else {
          return $0.text
        }
        return $0[1] + " " + time
      }
    }
  }

  private static func clock(_ minutes: String, isPast: Bool, hour: String) -> String? {
    let spoken = minutes.lowercased().replacingOccurrences(of: "-", with: " ")
    let values = ["quarter": 15, "half": 30, "five": 5, "ten": 10, "twenty": 20, "twenty five": 25]
    guard let minutes = values[spoken], let hour = units[hour.lowercased()] ?? Int(hour) else { return nil }
    if isPast { return String(format: "%d:%02d", hour, minutes) }
    return String(format: "%d:%02d", hour == 1 ? 12 : hour - 1, 60 - minutes)
  }

  private static let spokenTime = LocalCleanupPattern(
    #"\b(half|quarter|ten|five|twenty) (past|to) (\w+)"#)
  private static let hourAndMinutes = LocalCleanupPattern(
    #"\b(\w+) (fifteen|thirty|forty five|twenty|ten|fifty)\b"#)

  /// Every clock time that can be heard in `text`, as minutes after twelve.
  static func times(in text: String) -> Set<Int> {
    let spoken = text.lowercased().replacingOccurrences(of: "-", with: " ")
    func hour(_ word: String) -> Int? {
      (units[word] ?? Int(word)).flatMap { (0...24).contains($0) ? $0 : nil }
    }
    var times: Set<Int> = []
    for match in spokenTime.all(in: spoken) {
      guard let hour = hour(match[3]) else { continue }
      let minutes = ["half": 30, "quarter": 15, "ten": 10, "five": 5, "twenty": 20][match[1]] ?? 0
      times.insert(((hour * 60 + (match[2] == "past" ? minutes : -minutes)) + 720) % 720)
    }
    for match in hourAndMinutes.all(in: spoken) {
      guard let hour = hour(match[1]), hour <= 12 else { continue }
      times.insert((hour * 60 + (value(of: match[2]) ?? 0)) % 720)
    }
    return times
  }

  // MARK: - Values

  private static let wordOrDigits = LocalCleanupPattern(#"[a-z]+|\d+"#)

  /// Every number that can be heard in `text`, generously: "twelve fifty" is 12, 50, 62 and 1250.
  static func values(in text: String) -> Set<Int> {
    let words = wordOrDigits.all(in: text.lowercased()).map(\.text)
    var values: Set<Int> = [0, 1]
    for start in words.indices {
      var total = 0
      var current = 0
      var previous: Int?
      var hasNumber = false
      for word in words[start..<min(start + 9, words.count)] {
        if let number = units[word] ?? tens[word] ?? ordinals[word] ?? Int(word) {
          guard number < 1_000_000_000 else {
            values.insert(number)
            break
          }
          if let previous, !(previous >= 20 && previous % 10 == 0 && number < 10), current < 100,
             let joined = Int("\(current)\(number)") {
            values.insert(joined)
          }
          current += number
          previous = number
          hasNumber = true
        } else if let factor = ["hundred": 100, "thousand": 1_000, "million": 1_000_000][word] {
          guard current < 1_000_000 else { break }
          if factor == 100 {
            current = max(current, 1) * factor
          } else {
            total += max(current, 1) * factor
            current = 0
          }
          previous = nil
          hasNumber = true
        } else if word == "and" || word == "a" {
          if !hasNumber, word == "and" { break }
          continue
        } else {
          break
        }
        values.insert(total + current)
      }
    }
    if words.contains("noon") || words.contains("midnight") { values.insert(12) }
    if saysYear.matches(text) {
      values.formUnion(values.filter { (10...99).contains($0) }.map { 2_000 + $0 })
    }
    return values
  }

  private static let saysYear = LocalCleanupPattern(#"\b(?:twenty|nineteen)[ -][a-z]+(?:ty|teen|ten)"#)

  /// Whether an English number word was said.
  static func isNamed(in text: String) -> Bool {
    wordOrDigits.all(in: text.lowercased()).contains { units[$0.text] != nil || tens[$0.text] != nil }
  }

  static func months(in text: String) -> [Int] {
    let words = Set(wordOrDigits.all(in: text.lowercased()).map(\.text))
    return months.filter { $0.value > 0 && words.contains($0.key) }.map(\.value)
  }

  /// The single digits said, in order: "oh seven nine" of a telephone number.
  static func digitsSaid(in text: String) -> String {
    wordOrDigits.all(in: text.lowercased()).compactMap { $0.text == "oh" ? 0 : units[$0.text] }.filter { $0 < 10 }
      .map(String.init).joined()
  }

  private static let one = (Array(tens.keys) + units.keys).sorted { $0.count > $1.count }
    .joined(separator: "|")
  private static let phrase = LocalCleanupPattern(
    #"\b(?:(?:\#(one))(?:[ -](?:\#(one)))?(?: hundred| thousand)?"#
      + #"(?: and (?:\#(one))(?:[ -](?:\#(one)))?)?"#
      + #"|a (?:hundred|thousand)(?: and (?:\#(one))(?:[ -](?:\#(one)))?)?)\b"#)
  private static let ordinalAhead = LocalCleanupPattern(
    #"^[ -]?(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth)\b"#)
  private static let digitBefore = LocalCleanupPattern(
    #"\b(?:one|two|three|four|five|six|seven|eight|nine|zero)[ -]\z"#)
  private static let digitRow = LocalCleanupPattern(
    #"^(?:one|two|three|four|five|six|seven|eight|nine) (?!hundred|thousand)"#)

  /// Two numbers in a row that do not make one, as "forty five" does: "twelve fifty".
  private static func hasSeparateNumbers(_ phrase: String) -> Bool {
    let numbers = wordOrDigits.all(in: phrase.lowercased()).map { units[$0.text] ?? tens[$0.text] }
    return zip(numbers, numbers.dropFirst()).contains { first, second in
      guard let first, let second else { return false }
      return first < 20 || !(1...9).contains(second)
    }
  }

  /// Numbers above twelve that were said as one amount, and so have to be in the answer.
  static func amountsSaid(in text: String) -> [Int] {
    phrase.all(in: text).compactMap { match in
      guard !ordinalAhead.matches(String(text[match.range.upperBound...].prefix(12))),
            !digitBefore.matches(String(text[..<match.range.lowerBound].suffix(8))),
            !digitRow.matches(match.text) else { return nil }
      // "twelve fifty" is a price, a time or a year, and is written in too many ways to check.
      guard !hasSeparateNumbers(match.text) else { return nil }
      return value(of: match.text).flatMap { $0 > 12 ? $0 : nil }
    }
  }

  private static func value(of phrase: String) -> Int? {
    var total = 0
    var current = 0
    for word in wordOrDigits.all(in: phrase.lowercased()).map(\.text) {
      switch word {
      case "a": current = 1
      case "hundred": current = max(current, 1) * 100
      case "thousand":
        total += max(current, 1) * 1_000
        current = 0
      case "and": continue
      default: current += units[word] ?? tens[word] ?? 0
      }
    }
    return total + current
  }

  // MARK: - Currency

  struct Currency: Equatable, Sendable {
    let symbol: String
    let singular: String
    let plural: String
    fileprivate let said: LocalCleanupPattern

    static func == (one: Currency, two: Currency) -> Bool { one.symbol == two.symbol }

    func isNamed(in text: String) -> Bool { text.contains(symbol) || said.matches(text) }

    /// Whether the instructions ask for this currency: "Write prices in £". One that is only an
    /// example, as in "Use symbols (%, £)", is no reason to change what was said.
    func isAsked(for instructions: String) -> Bool {
      instructions.components(separatedBy: .newlines).contains {
        said.matches($0) || ($0.contains(symbol) && aboutMoney.matches($0))
      }
    }
  }

  private static let aboutMoney = LocalCleanupPattern(
    #"\b(?:pric|cost|money|currenc|amount|convert|pay|sums?\b)"#)

  static let currencies = [
    Currency(
      symbol: "$", singular: "dollar", plural: "dollars",
      said: LocalCleanupPattern(
        #"\b(?:dollars?|cents?|bucks?|dollar[oi]|d[oó]lar(?:es)?)\b|美元|ドル|डॉलर"#)),
    Currency(
      symbol: "£", singular: "pound", plural: "pounds",
      said: LocalCleanupPattern(
        #"\b(?:pounds?|quid|pence|pfund|pond|sterling|sterlin[ae]|libras?)\b|英镑|ポンド|पाउंड"#)),
    Currency(
      symbol: "€", singular: "euro", plural: "euros", said: LocalCleanupPattern(#"\beuros?\b|欧元|ユーロ|यूरो"#))
  ]

  private static func isSaid(_ number: String, in said: String) -> Bool {
    let written = number.replacingOccurrences(of: ",", with: "")
    return Int(written).map(values(in: said).contains) == true || digitsSaid(in: said).contains(written)
  }

  /// Puts back the one currency that was said where the answer has another, and takes the sign off
  /// a number that was said when no currency was, in English, where every word for one is known.
  /// Nothing changes when the user's instructions ask for the currency of the answer.
  static func keepingCurrency(of said: String, instructions: String, in answer: String) -> String {
    let spoken = currencies.filter { $0.isNamed(in: said) }
    if spoken.isEmpty {
      guard LocalCleanupLanguage.detected(in: said) == nil else { return answer }
      return currencies.filter { !$0.isAsked(for: instructions) }.reduce(answer) { answer, currency in
        LocalCleanupPattern("\\\(currency.symbol)(\\d[\\d,]*)(?![\\d.]*\\d)").replacing(in: answer) {
          isSaid($0[1], in: said) ? $0[1] : $0.text
        }
      }
    }
    guard let right = spoken.first, spoken.count == 1 else { return answer }
    return currencies.reduce(answer) { answer, wrong in
      guard wrong != right, wrong.isNamed(in: answer), !wrong.isAsked(for: instructions) else {
        return answer
      }
      return LocalCleanupPattern(#"\b(?:(\#(wrong.plural))|(\#(wrong.singular)))\b"#)
        .replacing(in: answer.replacingOccurrences(of: wrong.symbol, with: right.symbol)) {
          let word = $0[1].isEmpty ? right.singular : right.plural
          return $0.text.first?.isUppercase == true ? word.capitalized : word
        }
    }
  }
}

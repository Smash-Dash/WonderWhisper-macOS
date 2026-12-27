import Foundation

/// Whether the user only gave a date, a time or a number another form: "2:30 pm" for "14:30". What
/// was there before then says nothing that the typed words do not say.
enum CommandLearningFigure {
  static func isSame(_ old: [String], _ new: [String]) -> Bool {
    let old = old.joined(separator: " "), new = new.joined(separator: " ")
    let digits = digits(old)
    if !digits.isEmpty, digits == self.digits(new) { return true }
    if let time = minutes(old), time == minutes(new) { return true }
    let date = date(old)
    return date.count > 1 && date == self.date(new)
  }

  private static func digits(_ text: String) -> String {
    text.filter { $0.isASCII && $0.isNumber }
  }

  /// Since midnight. Nil without a colon, minutes or am and pm: then it may be any number.
  private static func minutes(_ text: String) -> Int? {
    let time = #/\D*(\d{1,2})(?:[:.](\d{2}))?(?:\s*([ap])\.?m\b)?\D*/#.ignoresCase()
    guard let match = text.wholeMatch(of: time), var hours = Int(match.1), hours < 25,
          match.2 != nil || match.3 != nil else { return nil }
    if let half = match.3?.lowercased() { hours = hours % 12 + (half == "p" ? 12 : 0) }
    return hours * 60 + (match.2.flatMap { Int($0) } ?? 0)
  }

  /// Its numbers in any order, with a year as its last two digits.
  private static func date(_ text: String) -> [Int] {
    text.split { !($0.isASCII && $0.isNumber) }.compactMap { part in
      let isYear = part.count == 4 && (part.hasPrefix("19") || part.hasPrefix("20"))
      return Int(isYear ? part.suffix(2) : part)
    }.sorted()
  }
}

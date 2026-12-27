import Foundation

/// "Like the one I sent yesterday": which of the drafts the user has pasted before a turn means.
/// Found on this Mac, without a model, and only when the user's own words ask for one.
enum CommandEarlierDraft {
  static let timeLimit: TimeInterval = 0.5
  /// A longer one is cut: it is an example of how to write, not something to be repeated.
  static let characterLimit = 4_000

  private static let things =
    "(?:one|ones|e ?mails?|mails?|messages?|drafts?|repl(?:y|ies)|texts?|notes?|posts?|letters?|"
      + "invites?|updates?|answers?|announcements?|thing)"

  /// "Like the one I sent", "based on my last email to Anna", "word it the way I did yesterday".
  /// Only speaking of an earlier text asks for nothing: "did you get the email I sent yesterday?"
  /// and "I hope you like the one I sent" are words to write up.
  private static let asked = [
    likeness + "(?:the|that|this|those) (?:\\w+ ){0,3}?\(things) (?:\\w+ ){0,3}?(?:that |which )?"
      + "(?:i|we) (?:have |had |just |already )*\(sent) ",
    likeness + "my (?:last|previous|latest|earlier|other) (?:\\w+ ){0,2}?\(things) ",
    " (?:write|do|word|phrase|make|put|say|format) (?:it|this|that) (?:the (?:same )?way|like) "
      + "(?:i|we) (?:\\w+ )?\(sent) "
  ].joined(separator: "|")

  private static let sent = "(?:sent|wrote|pasted|used|made|did|posted|dictated)"
  private static let likeness = " (?:(?<! (?:you|they|we|i|he|she|would|id|youd|to|not|dont|didnt|"
    + "really|also) )like|similar to|same as|same (?:\\w+ )?as|same way as|based on|reuse|copy|match) "
    + "(?:in |with )?"

  /// "Don't write it the way I did yesterday" asks for none.
  private static let refused = " (?<! why )(?:dont|do not|never|not) "
    + "(?:(?:write|do|word|phrase|make|put|say|format) (?:it|this|that) )?"
    + "(?:in )?(?:(?:the )?(?:same )?way|like|similar to|(?:the )?same|based on|reuse|copy|match) "

  /// `words` as `CommandSpokenCue.plain` gives them.
  static func isAsked(for words: String) -> Bool {
    words.replacingOccurrences(of: refused, with: " ", options: .regularExpression)
      .range(of: asked, options: .regularExpression) != nil
  }

  /// The one the turn means: from the time it names, with the most of its words, the newest of
  /// those. Nil when there is none from that time.
  static func find(
    for transcript: String, in drafts: [CommandStoredSession.Pasted], now: Date = Date(),
    calendar: Calendar = .current
  ) -> CommandStoredSession.Pasted? {
    let words = CommandSpokenCue.plain(transcript)
    let period = period(in: words, now: now, calendar: calendar)
    let terms = Set(words.split(separator: " ").map(String.init)).subtracting(ordinary)
      .filter { $0.count > 2 }
    func score(_ draft: CommandStoredSession.Pasted) -> Int {
      let text = CommandSpokenCue.plain(draft.text + " " + (draft.appName ?? ""))
      return terms.count { text.contains(" \($0) ") }
    }
    return drafts.filter { period?.contains($0.date) != false }
      .map { (draft: $0, score: score($0)) }
      .max { ($0.score, $0.draft.date) < ($1.score, $1.draft.date) }?.draft
  }

  private static func period(in words: String, now: Date, calendar: Calendar) -> Range<Date>? {
    let today = calendar.startOfDay(for: now)
    func day(_ offset: Int) -> Date {
      calendar.date(byAdding: .day, value: offset, to: today) ?? today
    }
    func says(_ phrase: String) -> Bool { words.contains(" \(phrase) ") }
    if says("day before yesterday") { return day(-2)..<day(-1) }
    if says("yesterday") || says("last night") { return day(-1)..<today }
    if says("today") || says("this morning") || says("this afternoon") { return today..<day(1) }
    func start(of unit: Calendar.Component) -> Date? {
      calendar.dateInterval(of: unit, for: today)?.start
    }
    if let week = start(of: .weekOfYear) {
      if says("this week") { return week..<day(1) }
      if says("last week"), let last = calendar.date(byAdding: .day, value: -7, to: week) {
        return last..<week
      }
    }
    if says("last month"), let month = start(of: .month),
       let last = calendar.date(byAdding: .month, value: -1, to: month) { return last..<month }
    var english = Calendar(identifier: .gregorian)
    english.locale = Locale(identifier: "en_GB")
    for (index, name) in english.weekdaySymbols.enumerated() where says(name.lowercased()) {
      let back = (calendar.component(.weekday, from: today) - (index + 1) + 7) % 7
      let start = day(-(back == 0 ? 7 : back))
      return start..<(calendar.date(byAdding: .day, value: 1, to: start) ?? start)
    }
    return nil
  }

  /// Words of the request itself.
  private static let ordinary: Set<String> = [
    "like", "the", "one", "that", "this", "sent", "send", "wrote", "write", "pasted", "used", "made",
    "did", "posted", "yesterday", "today", "morning", "afternoon", "night", "last", "week", "month",
    "email", "emails", "mail", "message", "messages", "draft", "drafts", "reply", "text", "note",
    "post", "letter", "update", "make", "and", "but", "same", "similar", "with", "from", "for", "into",
    "before", "earlier", "have", "just", "please", "again", "way", "how", "what", "use", "based",
    "previous", "latest", "you", "day", "monday", "tuesday", "wednesday", "thursday", "friday",
    "saturday", "sunday"
  ]
}

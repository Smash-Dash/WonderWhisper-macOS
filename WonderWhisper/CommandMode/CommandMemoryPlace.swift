import Foundation

/// Where a spoken instruction holds, going by the app its words name. An app that cannot be told
/// for certain is never taken for "everywhere": then nothing is saved.
enum CommandMemoryPlace: Equatable, Sendable {
  case everywhere
  case app(CommandInstalledApp)
  /// An app was named, and it is not clear which, or not one of this Mac.
  case unclear

  /// `front` is the app the draft is for.
  init(
    of request: CommandMemoryRequest, front: CommandInstalledApp?, apps: [CommandInstalledApp]
  ) {
    let known = Self.names(of: apps + [front].compactMap { $0 })
    let places = request.instructions.map { Self.place(in: $0.said, front: front, known: known) }
    // One memory holds in one place.
    self = places.dropFirst().allSatisfy { $0 == places[0] } ? places[0] : .unclear
  }

  /// Whether the words name an app at all, so that the apps of this Mac have to be looked at.
  static func mayNameAnApp(_ request: CommandMemoryRequest) -> Bool {
    request.instructions.contains { !mentions(in: words(of: $0.said)).isEmpty }
  }

  /// "in Slack", "in the Slack app": words that say nothing else about when it holds.
  static func isOnlyAnApp(_ condition: String) -> Bool {
    let condition = CommandSpokenCue.plain(condition)
    return condition.range(
      of: "^ (?:in|inside|within|on|for|with) ", options: .regularExpression
    ) != nil && condition.range(
      of: " (?:when|whenever|if|to|from|about|and|or|messages?|e ?mails?|channels?|chats?|notes?|"
        + "replies|posts?|documents?) ",
      options: .regularExpression
    ) == nil
  }

  // MARK: - Reading the words

  private struct Word {
    let text: String
    let plain: String
    let followsComma: Bool
    /// "iMessage" and "1Password" are names too.
    var isCapital: Bool { text.contains(where: \.isUppercase) }
    /// "ISO", "UK": a form or a country rather than an app.
    var isAllCapitals: Bool { text.count > 1 && text.allSatisfy { !$0.isLowercase } }
  }

  private static func words(of text: String) -> [Word] {
    text.filter { !"'’‘`".contains($0) }.split(separator: ",", omittingEmptySubsequences: false)
      .enumerated().flatMap { index, part in
        part.split { !$0.isLetter && !$0.isNumber }.enumerated().map {
          Word(
            text: String($1), plain: $1.lowercased(), followsComma: index > 0 && $0 == 0
          )
        }
      }
  }

  /// The places in `words` where the name of an app can start, each with the word before it.
  private static func mentions(in words: [Word]) -> [(preposition: String, start: Int)] {
    words.indices.compactMap { index in
      let preposition = words[index].plain
      guard ["in", "inside", "within", "on", "for", "with"].contains(preposition) else { return nil }
      // "Sign off with Mail" is about the words.
      if preposition == "with",
         words[..<index].contains(where: { openings.contains($0.plain) }) { return nil }
      var start = index + 1
      while start < words.count, ["the", "my", "our"].contains(words[start].plain) { start += 1 }
      return start < words.count ? (preposition, start) : nil
    }
  }

  private static let openings: Set<String> = [
    "sign", "signoff", "start", "begin", "open", "end", "close", "finish", "greet", "address",
    "replace"
  ]

  private static func place(
    in said: String, front: CommandInstalledApp?, known: [(words: [String], app: CommandInstalledApp)]
  ) -> CommandMemoryPlace {
    let words = words(of: said)
    var found: [CommandInstalledApp] = []
    for (preposition, start) in mentions(in: words) {
      let rest = words[start...]
      let plain = rest.map(\.plain)
      if plain.starts(with: ["this", "app"]) {
        guard let front, !isFollowedByAnother(rest.dropFirst(2), known: known) else {
          return .unclear
        }
        found.append(front)
        continue
      }
      let matches = known.filter { plain.starts(with: $0.words) }
      let length = matches.map(\.words.count).max() ?? 0
      let apps = matches.filter { $0.words.count == length }.map(\.app)
      if let first = apps.first {
        let app = apps.first { $0.bundleID == front?.bundleID }
          ?? (apps.allSatisfy { $0.bundleID == first.bundleID } ? first : nil)
        let isCalledApp = plain.dropFirst(length).first == "app"
        let name = plain.prefix(length).joined(separator: " ")
        let isName = isCalledApp || rest.first?.isCapital == true
        // "In notes" and "for numbers" can be about any note and any number.
        if !isName, ordinaryWords.contains(name) { continue }
        if isFollowedByAnother(rest.dropFirst(isCalledApp ? length + 1 : length), known: known) {
          return .unclear
        }
        guard let app, isName || app.bundleID == front?.bundleID || !doubtfulWords.contains(name)
        else { return .unclear }
        found.append(app)
      } else if isUnknownApp(rest, after: preposition) {
        return .unclear
      } else if preposition != "for", preposition != "with",
                isFollowedByAnother(rest.dropFirst(), known: known) {
        return .unclear
      }
    }
    guard let first = found.first else { return .everywhere }
    return found.allSatisfy { $0.bundleID == first.bundleID } ? .app(first) : .unclear
  }

  /// Whether the words after "in" look like the name of an app that is not on this Mac.
  private static func isUnknownApp(_ words: ArraySlice<Word>, after preposition: String) -> Bool {
    let next = words.prefix(4).map(\.plain)
    if next.contains("app") { return !["any", "every", "each", "whichever"].contains(next[0]) }
    guard preposition != "for", preposition != "with", let first = words.first else { return false }
    return isName(first)
  }

  /// Whether a second app of this Mac comes next: "in Slack and Mail", "in Slack, Mail". One
  /// preposition stands for both, and the memory would hold in the first only. Any other word can
  /// be anything: "in Slack, I'm casual", "with Hi in Slack, or Hey".
  private static func isFollowedByAnother(
    _ words: ArraySlice<Word>, known: [(words: [String], app: CommandInstalledApp)]
  ) -> Bool {
    guard let next = words.first, next.followsComma || ["and", "or"].contains(next.plain) else {
      return false
    }
    let rest = words.drop { ["and", "or", "the", "my", "our"].contains($0.plain) }
    let plain = rest.map(\.plain)
    return known.contains {
      plain.starts(with: $0.words)
        && (rest.first?.isCapital == true
          || !ordinaryWords.contains($0.words.joined(separator: " ")))
    }
  }

  private static func isName(_ word: Word) -> Bool {
    word.isCapital && !word.isAllCapitals && !properWords.contains(word.plain)
  }

  /// Apps called like something people write about. In small letters they are not taken for one.
  private static let ordinaryWords: Set<String> = [
    "numbers", "pages", "word", "home", "music", "books", "news", "maps", "photos", "tips", "games",
    "phone", "code", "clock", "weather", "stocks", "journal", "dictionary", "preview", "console"
  ]
  /// The same, where the app is at least as likely.
  private static let doubtfulWords: Set<String> = [
    "mail", "messages", "notes", "calendar", "reminders", "contacts", "teams", "drafts", "things",
    "signal", "shortcuts", "passwords", "outlook", "excel"
  ]

  /// Names with a capital letter that are no apps: languages, countries, days, months, forms.
  private static let properWords: Set<String> = {
    let english = Locale(identifier: "en_GB")
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = english
    let languages = Set(Locale.availableIdentifiers.compactMap {
      Locale(identifier: $0).language.languageCode?.identifier
    })
    let spoken = languages.compactMap { english.localizedString(forLanguageCode: $0) }
    let countries = Locale.Region.isoRegions.compactMap {
      english.localizedString(forRegionCode: $0.identifier)
    }
    let days = calendar.weekdaySymbols
    let names = spoken + countries + days + days.map { $0 + "s" } + calendar.monthSymbols
      + ["British", "American", "Australian", "Canadian", "European", "Markdown", "Title",
         "Sentence", "Celsius", "Fahrenheit", "Latin", "Roman", "I"]
    return Set(names.compactMap { words(of: $0).first?.plain })
  }()

  /// Every name an app is called by: as Finder shows it, and without the maker or the year.
  private static func names(
    of apps: [CommandInstalledApp]
  ) -> [(words: [String], app: CommandInstalledApp)] {
    apps.flatMap { app -> [(words: [String], app: CommandInstalledApp)] in
      let full = words(of: app.name).map(\.plain)
      var short = full
      if let maker = short.first, short.count > 1,
         ["google", "microsoft", "adobe", "apple"].contains(maker) { short.removeFirst() }
      if let year = short.last, short.count > 1, year.count == 4, Int(year) != nil {
        short.removeLast()
      }
      return (full == short ? [full] : [full, short]).filter { !$0.isEmpty }.map { ($0, app) }
    }
  }
}

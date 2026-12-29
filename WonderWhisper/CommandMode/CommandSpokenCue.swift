import Foundation

/// What the user's own words ask for, found without a model. The writer reads what is on the
/// screen too, so its claim that something was asked for only counts when the words of the turn
/// bear it out. English only: in other languages nothing is locked by voice.
struct CommandSpokenCue: Sendable {
  private let words: String
  /// Whether the user said in so many words that everything else stays, and has not taken it back.
  let protectsTheRest: Bool

  init(_ transcript: String) { self.init(turns: [transcript]) }

  /// What was said in `turns`, answered together, in order. Protection of the rest lasts until a
  /// later turn speaks of the whole text or takes back what was said before it.
  init(turns: [String]) {
    let turns = turns.map(Self.plain)
    words = Self.plain(turns.joined())
    protectsTheRest = turns.reduce(false) { isProtected, turn in
      if Self.matches(turn, Self.theRest) { return true }
      return isProtected && !Self.liftsProtection(turn)
    }
  }

  /// Whether anything was said besides that everything else stays: "don't change the others" is
  /// complete, "make it blue, don't change the others" asks for a change.
  var asksForMoreThanTheRest: Bool {
    words.replacingOccurrences(of: Self.theRest, with: " ", options: .regularExpression)
      .split(separator: " ").contains { !Self.aroundTheRest.contains(String($0)) }
  }

  /// Whether the turn asks to keep `phrase`. Words with other uses, such as "keep it short", only
  /// count when the phrase was said as well.
  func asksToKeep(_ phrase: String) -> Bool {
    if Self.keeping.contains(where: words.contains) { return true }
    return names(phrase) && Self.maybeKeeping.contains(where: words.contains)
  }

  /// Which of the locked words `held` the turn lets go, when the writer says it is `claimed`.
  /// Words the user named count alone. "You can change it now" lets go of one: a second one could
  /// only come from somewhere else.
  func releases(_ claimed: [String], of held: [String]) -> [String] {
    guard allowsChange else { return [] }
    if held.contains(where: names) { return claimed.filter(names) }
    let isSeveral = Self.several.contains(where: words.contains)
    return claimed.count == 1 || isSeveral ? claimed : []
  }

  /// Whether `phrase` was said.
  func names(_ phrase: String) -> Bool {
    let phrase = Self.plain(phrase)
    return phrase != " " && words.contains(phrase)
  }

  /// The words of `draft` the user said right after "don't change", "keep" and the like. They will
  /// most likely be locked, long before the answer says so.
  func namedToStay(in draft: String) -> [String] {
    guard mayAskToKeep else { return [] }
    let said = words.split(separator: " ").map(String.init)
    let written = Self.wordRanges(in: draft)
    var phrases: [String] = []
    for index in said.indices {
      let isNegated = index > 0 && Self.negations.contains(said[index - 1])
      guard (isNegated ? Self.changing : Self.keepingVerbs).contains(said[index]) else { continue }
      let rest = said[(index + 1)...].drop { Self.beforeWords.contains($0) }
      let runs = written.indices.compactMap { start -> Range<String.Index>? in
        let count = zip(rest, written[start...]).prefix { $0 == $1.word }.count
        guard count > 1 || count == 1 && !Self.little.contains(written[start].word) else {
          return nil
        }
        return written[start].range.lowerBound..<written[start + count - 1].range.upperBound
      }
      let longest = runs.max { draft[$0].count < draft[$1].count }
      if !isNegated, Self.verbsWithOtherUses.contains(said[index]), let longest {
        // "Leave Friday out" and "keep Friday short" ask for a change.
        let count = written.count { longest.contains($0.range.lowerBound) }
        if let next = rest.dropFirst(count).first, !Self.afterWords.contains(next) { continue }
      }
      if let longest, !phrases.contains(String(draft[longest])) {
        phrases.append(String(draft[longest]))
      }
    }
    return phrases
  }

  private static func wordRanges(in text: String) -> [(word: String, range: Range<String.Index>)] {
    var words: [(String, Range<String.Index>)] = []
    text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { _, range, _, _ in
      words.append((plain(String(text[range])).trimmingCharacters(in: .whitespaces), range))
    }
    return words
  }

  private static let negations: Set<String> = ["dont", "not", "never", "without"]
  private static let changing: Set<String> = [
    "change", "changing", "touch", "touching", "alter", "altering", "edit", "rewrite", "reword"
  ]
  private static let keepingVerbs: Set<String> = [
    "keep", "keeping", "leave", "leaving", "preserve", "protect", "retain", "lock"
  ]
  private static let verbsWithOtherUses: Set<String> = ["keep", "keeping", "leave", "leaving"]
  private static let beforeWords: Set<String> = [
    "the", "my", "word", "words", "phrase", "name", "line", "sentence", "with"
  ]
  /// What can follow words that stay.
  private static let afterWords: Set<String> = [
    "and", "but", "then", "as", "exactly", "the", "unchanged", "untouched", "alone", "please",
    "change", "make", "fix", "rewrite", "shorten", "replace", "add", "remove"
  ]
  /// Words that say nothing alone.
  private static let little: Set<String> = [
    "it", "that", "this", "them", "these", "those", "a", "an", "in", "on", "to", "and", "or", "of",
    "all", "any", "is", "as", "so", "me", "you", "we", "i", "out", "up", "one", "rest"
  ]

  /// Whether the turn says that locked words may change.
  var allowsChange: Bool { Self.releasing.contains(where: words.contains) }

  /// Whether the turn could ask to keep words at all, whichever they are.
  var mayAskToKeep: Bool { (Self.keeping + Self.maybeKeeping).contains(where: words.contains) }

  private static func liftsProtection(_ turn: String) -> Bool {
    matches(turn, takingBack) || (matches(turn, theWhole) && !matches(turn, notTheWhole))
  }

  private static func matches(_ words: String, _ pattern: String) -> Bool {
    words.range(of: pattern, options: .regularExpression) != nil
  }

  /// Whether the turn asks for a public fact to be found: "look up", or "insert the address of".
  /// Asking for the user's own notes is not that, and neither is a detail of the user or of some
  /// person, such as "my address": that is on no page, and no search starts for it by itself.
  /// "Don't look it up" rules it out for all that was said with it.
  var asksForLookup: Bool {
    guard !asksForNotes, !asksForEarlierDraft, !Self.matches(words, Self.noLookup) else {
      return false
    }
    let asked = [Self.notInserting, Self.privateFact].reduce(words) {
      $0.replacingOccurrences(
        of: $1, with: "\(Self.privateMark) ", options: .regularExpression
      )
    }
    return Self.matches(asked, Self.lookingUp)
  }

  /// Whether the turn asks for something that can take lines out, join them, move them or repeat
  /// one: removing, shortening, merging, rewriting, another order or another tone.
  var asksForOtherLines: Bool {
    words.range(of: Self.otherLines, options: .regularExpression) != nil
  }

  /// Whether the turn has a common word of English that other languages do not write the same way.
  /// Without one, nobody can tell here what was asked for.
  var isEnglish: Bool { Self.english.contains(where: words.contains) }

  /// Whether the turn asks to use the user's notes, and nowhere says not to.
  var asksForNotes: Bool {
    Self.matches(words, Self.notes) && !Self.matches(words, Self.noNotes)
  }

  /// Whether the turn asks for a text like one the user pasted before. A turn gets one such extra,
  /// so asking for the notes comes first, and neither starts a search of the web by itself.
  var asksForEarlierDraft: Bool {
    !asksForNotes && CommandEarlierDraft.isAsked(for: words)
  }

  /// Whether a link is what was asked for. Without it a fact that holds one is not used.
  var asksForLink: Bool { words.range(of: Self.link, options: .regularExpression) != nil }

  var asksForEmailAddress: Bool {
    words.range(of: #" (?:e ?mail|mail address) "#, options: .regularExpression) != nil
  }

  private static let english = [
    " the ", " this ", " that ", " it ", " and ", " with ", " add ", " make ", " change ",
    " please ", " insert ", " put ", " say ", " write "
  ]

  private static let otherLines = #" (?<! dont )(?<! not )(?<! never )(?<! without )(?:"# + [
    "remov(?:e|es|ed|ing)", "delet(?:e|es|ed|ing)", "drop(?:s|ped|ping)?", "cut(?:s|ting)?",
    "eras(?:e|ing)", "omit(?:ting)?", "skip(?:ping)?", "los(?:e|ing)", "strike", "scratch", "scrap",
    "forget", "never ?mind", "(?:tak|leav)(?:e|ing) (?:\\w+ ){0,6}(?:out|off|away)",
    "get(?:ting)? rid", "do without", "(?:dont|no longer) (?:need|want)", "do not (?:need|want)",
    "(?:not|isnt|arent) needed",
    "short(?:er|en|ens|ening)?", "brief(?:er|ly)?", "concise", "condens(?:e|ed|ing)", "compact",
    "compress", "tight(?:er|en)", "trim(?:med|ming)?", "fewer", "simpl(?:er|ify)",
    "summar(?:y|ise|ize|ising|izing)", "sum up", "boil (?:\\w+ ){0,3}down",
    "merg(?:e|es|ed|ing)", "combin(?:e|es|ed|ing)", "join(?:ed|ing)?",
    "(?:put|bring) (?:\\w+ ){0,6}together", "(?:as|into) one",
    "(?:in|into|to|as) (?:one|a single|two|three) "
      + "(?:lines?|sentences?|paragraphs?|points?|items?|steps?|bullets?)",
    "rewrit(?:e|es|ing)", "rewritten", "rephras(?:e|ing)", "reword(?:ing)?", "rework", "redo",
    "restructur(?:e|ing)", "reorgani[sz]e", "clean (?:\\w+ ){0,4}up", "tidy", "translate",
    "start over", "start again", "from scratch", "repeat(?:ed|ing)?", "twice", "duplicate",
    "mov(?:e|es|ed|ing)", "swap(?:s|ped|ping)?", "switch(?:ed|ing)?", "reorder(?:ed|ing)?",
    "rearrang(?:e|ed|ing)", "sort(?:ed|ing)?", "order(?:ed|ing)?", "reverse", "shift(?:ed|ing)?",
    "(?:put|bring|place) (?!(?:an?|one|another|in) )(?:\\w+ ){1,6}"
      + "(?:first|last|before|after|above|below|top|bottom|start|end)",
    "(?:comes?|goes|go) (?:first|last|before|after|above|below|(?:at|to) the)",
    "avoid(?:ing)?", "(?:dont|do not) (?:start|begin|end|open|include|mention|say|use|write)",
    "undo", "revert", "go back", "keep only", "only keep", "just (?:keep )?the", "no",
    "(?:not|without) (?:the|an?|any)",
    "(?:more|less) (?!(?:steps?|points?|lines?|items?|things?|sentences?|paragraphs?|about) )\\w+",
    "tone", "friendl(?:y|ier)", "casual(?:ly)?", "formal(?:ly)?", "polite(?:r|ly)?", "warmer",
    "softer", "nicer", "better", "clearer", "improve", "polish",
    "(?:turn|convert|change|make) (?:\\w+ ){1,4}into"
  ].joined(separator: "|") + ") "

  private static let lookingUp = [
    " (?:look(?:ing)? (?:\\w+ ){0,3}up|search (?:for|the web|the internet|online)|google|find out) "
      + "(?!\(privateMark))",
    #" (?:check|find) (?:\w+ ){0,6}(?:online|on the web) "#,
    " (?:insert|add|include|put|fill in|find|give|get|use|tell) (?:[\\w\(privateMark)]+ ){0,8}?"
      + publicFact,
    #" insert (?:\w+ ){0,8}?(?:when|who|how (?:many|much|old|tall|high|far|long|big)) "#
  ].joined(separator: "|")

  private static let publicFact = "(?:" + [
    "address(?:es)?", "locations?", "post ?codes?", "postal codes?", "zip codes?", "hours",
    "(?:opening|closing) times?", "numbers?", "websites?", "links?", "url", "prices?", "costs?",
    "rates?", "dates?", "names? of", "population", "capital", "distance"
  ].joined(separator: "|") + ") "

  /// Stands for a private detail while a turn is looked through. No spoken word contains it.
  private static let privateMark = "§"

  /// "My address", "her new phone number", "their home address", but not "tell her the address".
  private static let privateFact = #"(?<= )(?:(?:my|our|his|her|your) "#
    + #"(?:(?!(?:the|a|an|of|for) )\w+ ){0,2}|(?:\w+ )?(?:home|private|personal) (?:\w+ )?)"#
    + publicFact

  private static let notes = #" (?:check|search|use|using|from|consult|find|pull|read|per|"#
    + #"look (?:in|at|up|through)|according to|based on) (?:\w+ ){0,4}?"# + theNotes

  private static let theNotes = #"(?:my (?:\w+ ){0,2}?notes?|my vault|obsidian) "#

  /// The words in front of a cue that turn it round: "don't", "you do not need to", "without".
  /// Only small words may be between them: "don't forget to look it up", "why don't you look it
  /// up" and "no, look it up" ask for it.
  private static let not = #"(?<! why) (?:dont|not|never|without|wont|neednt|shouldnt|mustnt|"#
    + #"doesnt|avoid|no need)(?: (?:"# + [
      "to", "for", "you", "me", "us", "we", "need", "needs", "want", "have", "please", "ever",
      "even", "think", "should", "necessary", "bother", "go", "try", "be", "do", "doing", "run",
      "and", "or", "any", "an?", "the", "on", "in", "into", "at", "from", "of", "with", "use", "using", "rely",
      "open", "read", "check", "search", "look"
    ].joined(separator: "|") + ")(?= )){0,6}"

  private static let noLookup = [
    not + #" (?:look(?:ing)? (?:(?!look )\w+ ){0,3}up|lookups?|search(?:es|ing)?|googl(?:e|ing)|"#
      + #"find(?:ing)? out|web|internet|go(?:ing)? online|"#
      + #"(?:check|find)(?:ing)? (?:\w+ ){0,6}(?:online|on the web)) "#,
    #" no (?:lookups?|searches|searching|googling|looking (?:\w+ ){0,3}up|"#
      + #"(?:web|internet|online|google) (?:search(?:es)?|lookups?)) "#
  ].joined(separator: "|")

  /// "Don't add the address": what is not wanted in the text is not wanted from the web either.
  /// "Don't use slang, add the address" is about something else.
  private static let notInserting = not
    + #" (?:insert(?:ing)?|add(?:ing)?|includ(?:e|ing)|put(?:ting)?|fill(?:ing)? in|find(?:ing)?|"#
    + #"giv(?:e|ing)|get(?:ting)?|us(?:e|ing)|tell(?:ing)?) (?:(?!(?:insert|add|include|put|fill|"#
    + #"find|give|get|use|tell|look|search|google|but|then|just) )\w+ ){0,8}?(?:"#
    + publicFact + #"|(?:when|who|how) )"#

  private static let noNotes = [
    // "Don't use slang and check my notes" is about something else.
    not + #" (?:us(?:e|ing)|(?:check|search|consult|find|pull|read|look)(?:ing)?) "#
      + #"(?:(?!(?:use|check|search|consult|find|pull|read|look|but|then|just) )\w+ ){0,4}"#
      + theNotes,
    not + " " + theNotes,
    " (?:none of|nothing (?:from|in)|ignor(?:e|ing)|except(?: for)?|but|apart from|other than|"
      + "instead of|rather than|leave out|leaving out) " + theNotes
  ].joined(separator: "|")

  private static let link = #" (?:links?|url|websites?|web ?site|web ?page|web address) "#

  private static let keeping = [
    " dont change ", " not change ", " never change ", " without changing ", " dont touch ",
    " not touch ", " without touching ", " dont alter ", " not alter ", " dont edit ", " not edit ",
    " dont rewrite ", " not rewrite ", " dont reword ", " not reword ", " as it is ", " as is ",
    " as they are ", " as it was ", " word for word ", " verbatim ", " unchanged ", " untouched ",
    " lock ", " stay the same ", " stays the same "
  ]

  private static let maybeKeeping = [
    " keep ", " keeps ", " keeping ", " leave ", " leaving ", " stay ", " stays ", " stick with ",
    " protect ", " preserve ", " retain ", " hold on to ", " exactly ", " the same "
  ]

  private static let releasing = [
    " can change ", " may change ", " can now change ", " change it now ", " change that now ",
    " can be changed ", " may be changed ", " free to change ", " can edit ", " can touch ",
    " can alter ", " can rewrite ", " can reword ", " can replace ", " can drop ", " unlock ",
    " release ", " stop keeping ", " dont need to keep ", " dont have to keep ",
    " no need to keep ", " doesnt need to stay ", " doesnt have to stay ", " no longer needs to stay ",
    " no longer has to stay "
  ]

  private static let several = [
    " all ", " any ", " anything ", " everything ", " both ", " them ", " these ", " those "
  ]

  private static let theRest = [
    #" leave (?:all )?(?:the rest|everything else|the others?) (?!to )"#,
    #" keep (?:all )?(?:the rest|everything else) (?:exactly|as|the same|unchanged|untouched|$)"#,
    #" (?:dont|not|without) (?:change|changing|touch|touching|alter|altering|edit|editing) "#
      + #"(?:any of )?(?:the rest|anything else|everything else|the others?) "#,
    #" (?:change|touch|edit) nothing else "#,
    #" only (?:change|touch|edit) "# + notAllOfIt,
    #" (?:change|touch|edit) only "# + notAllOfIt
  ].joined(separator: "|")

  private static let aroundTheRest: Set<String> = [
    "please", "and", "but", "thanks", "thank", "you", "ok", "okay", "um", "uh", "now", "also", "just",
    "alone", "exactly", "as", "it", "is", "they", "are", "the", "same", "unchanged", "untouched"
  ]

  /// Only at the start of a turn: "never mind the weather" can be text.
  private static let takingBack =
    "^ (?:(?:oh|ok|okay|no|actually|well|wait|sorry|hm|hmm|um|uh) )*"
      + "(?:never ?mind|(?:forget|scratch|cancel|ignore|strike) (?:it|that|this|what i said)) "

  private static let theWhole = [
    " (?:whole|entire|full|complete) (?:thing|text|draft|message|mail|email|note|letter|post|"
      + "answer|reply|document) ",
    " (?:all of (?:it|this)|it all|from scratch|start over|start again) ",
    " (?:change|make|rewrite|redo|replace|rephrase|reword|shorten|translate) everything "
      + "(?!else |in |about |from |after |before )"
  ].joined(separator: "|")

  /// "Don't rewrite the whole thing."
  private static let notTheWhole =
    " (?:dont|not|never|without) (?:[^ ]+ ){0,2}(?:whole|entire|full|complete|all|everything) "

  /// "Only change the tone" is about the whole text.
  private static let notAllOfIt = #"(?!(?:the |its |my )?(?:tone|style|voice|language|spellings?|"#
    + #"grammar|punctuation|wording|words|format|formatting|layout|length|order|tense|typos) )"#

  /// Lower case, without apostrophes and punctuation, with a space around every word.
  static func plain(_ text: String) -> String {
    let letters = text.lowercased().filter { !"'’‘`".contains($0) }
      .map { $0.isLetter || $0.isNumber ? $0 : " " }
    return " " + String(letters).split(separator: " ").map { $0 + " " }.joined()
  }
}

import Foundation

/// Picks the few screen terms worth sending with one finished transcript.
///
/// A window holds far more terms than a dictation uses. Terms the transcript seems to say come
/// first: the same letters whatever the case, spacing or number words (`utf sixteen`, `utf16`),
/// a few letters apart, or alike in sound (`see oh marra`, `Xiomara`). A small quota of the
/// highest-ranked other terms follows, for names heard too differently to recognise.
///
/// Pure and in memory: the same input always gives the same terms, in the same order.
enum ScreenContextTermSelector {
  /// The most terms sent with one dictation.
  static let termLimit = 20
  /// How many of them may be terms the transcript does not seem to say.
  static let unmatchedQuota = 8

  /// `candidates` are only used when the transcript says them: the refiner left some of them
  /// out as noise, so the quota is filled from `result.terms` alone.
  static func select(
    from result: ScreenContextPreprocessingResult, transcript: String
  ) -> [String] {
    var known = Set<String>()
    let pool = (result.terms + result.candidates)
      .filter { known.insert($0.lowercased()).inserted }
      .map(SpokenTerm.init)
    var speech = SpokenTranscript(transcript)

    let matches = pool.map { speech.matches(for: $0) }
    let ranked = matches.enumerated()
      .flatMap { rank, found in found.map { (rank: rank, match: $0) } }
      .sorted { ($1.match.strength, $0.rank) < ($0.match.strength, $1.rank) }
      .map(\.match)
    var picked = Selection()
    let matchedLimit = termLimit - min(unmatchedQuota, result.terms.count)
    for match in ranked where picked.terms.count < matchedLimit { picked.add(match) }

    let limit = min(termLimit, picked.terms.count + unmatchedQuota)
    let others = zip(pool, matches).prefix(result.terms.count)
      .filter { !$1.contains(where: \.isWhole) }.map(\.0)
    let faint = others.compactMap { speech.faintMatch($0) }
    for match in faint.prefix(unmatchedQuota / 2) where picked.terms.count < limit {
      picked.add(match)
    }
    for term in others.filter(\.hasName) + others.filter({ !$0.hasName })
    where picked.terms.count < limit {
      picked.add(term)
    }
    return picked.terms
  }

  /// The terms picked so far, without ones that would only repeat them.
  private struct Selection {
    private(set) var terms: [String] = []
    private var texts = Set<String>()
    private var words = Set<[UInt8]>()
    private var termsPerPlace: [Int: Int] = [:]

    /// One spoken word brings in at most this many terms (`Grok`, `Groq`), so a word that
    /// resembles half the screen cannot fill the list.
    private static let termsPerPlaceLimit = 3

    mutating func add(_ match: SpokenTranscript.Match) {
      guard termsPerPlace[match.place, default: 0] < Self.termsPerPlaceLimit,
            match.isWhole || !match.words.allSatisfy(words.contains) else { return }
      if append(match.text, words: match.words) { termsPerPlace[match.place, default: 0] += 1 }
    }

    mutating func add(_ term: SpokenTerm) {
      let termWords = term.tokens.flatMap(\.words)
      if !termWords.allSatisfy(words.contains) { _ = append(term.text, words: termWords) }
    }

    private mutating func append(_ text: String, words added: [[UInt8]]) -> Bool {
      guard texts.insert(text.lowercased()).inserted else { return false }
      terms.append(text)
      // A handle or a file name does not say how the name in it is written.
      if !text.contains(where: { "@#_./".contains($0) }) { words.formUnion(added) }
      return true
    }
  }
}

/// A screen term, and what can be heard of each of its space-separated parts. A phrase often
/// runs on into its neighbours on the screen (`Labels Priyanka Raghunathan Actions`).
private struct SpokenTerm {
  struct Token {
    let text: Substring
    let words: [[UInt8]]
    let letters: [UInt8]
    /// Written like the name of a person, place or product, not `PM` or `p95`.
    let isName: Bool

    init(_ token: Substring) {
      text = token
      words = SpeechLetters.words(in: String(token), splittingCamelCase: true)
      letters = words.flatMap { $0 }
      isName = letters.count >= 3 && token.first?.isUppercase == true
        && token.contains(where: \.isLowercase)
        && token.allSatisfy { $0.isLetter || "'’-".contains($0) }
        && !SpeechLetters.isCommonWord(letters)
    }
  }

  let text: String
  let tokens: [Token]
  let letters: [UInt8]
  var hasName: Bool { tokens.contains(where: \.isName) }
  var isFullName: Bool { tokens.count <= 3 && tokens.allSatisfy(\.isName) }

  init(_ term: String) {
    text = term
    tokens = term.split(separator: " ").map(Token.init)
    letters = tokens.flatMap(\.letters)
  }
}

/// The transcript as every run of up to `longestRun` words, joined: `pg bouncer` is compared
/// with `PgBouncer` as `pgbouncer`.
private struct SpokenTranscript {
  struct Match {
    /// The part of the screen term that was said, as it is on the screen.
    let text: String
    let words: [[UInt8]]
    let isWhole: Bool
    /// Higher is surer.
    let strength: Int
    /// The first word of the run that says it.
    let place: Int
  }

  /// Where letters are said, and how surely.
  private struct Hit {
    let strength: Int
    let place: Int
  }

  private struct Run {
    let place: Int
    let start: Int
    let end: Int
    let signature: LetterSignature
  }

  private enum Strength {
    static let exact = 1_000
    static let closest = 900
    static let sound = 700
    /// Already spelled as on the screen: sent as a confirmation, after the repairs.
    static let confirmed = 500
    static let part = 400
  }

  private static let longestRun = 5
  /// In letters. `AudioConverterFillComplexBuffer` has 31.
  private static let longestRunLength = 36

  private let raw: String
  private let lowercased: String
  private let letters: [UInt8]
  private var runsByLength: [[Run]]
  private var placeByLetters: [UInt64: Int] = [:]
  private var placeBySound: [UInt64: Int] = [:]
  private var placeByFaintSound: [UInt64: Int] = [:]
  /// The same words come back in many terms of one screen.
  private var known: [[UInt8]: Hit?] = [:]

  init(_ transcript: String) {
    raw = transcript
    lowercased = transcript.lowercased()
    let words = SpeechLetters.words(in: transcript, splittingCamelCase: false)
    letters = words.flatMap { $0 }
    runsByLength = Array(repeating: [], count: Self.longestRunLength + 1)
    let sounds = words.map(SpeechLetters.sound(of:))
    let areCommon = words.map(SpeechLetters.isCommonWord)
    var start = 0
    for place in words.indices {
      defer { start += words[place].count }
      var end = start
      var spelling = StableHash()
      var sound = SoundHash()
      var signature = LetterSignature()
      for index in place..<min(place + Self.longestRun, words.count) {
        end += words[index].count
        guard end - start <= Self.longestRunLength else { break }
        for letter in words[index] {
          spelling.add(letter)
          signature.add(letter)
        }
        for code in sounds[index] { sound.add(code) }
        guard placeByLetters[spelling.value] == nil else { continue }
        placeByLetters[spelling.value] = place
        // A common word is never a misheard name, but it can be a term ("Go") or part of one.
        if areCommon[place...index].allSatisfy({ $0 }) { continue }
        runsByLength[end - start].append(
          Run(place: place, start: start, end: end, signature: signature)
        )
        guard let value = sound.value else { continue }
        if sound.isFaint {
          if placeByFaintSound[value] == nil { placeByFaintSound[value] = place }
        } else if placeBySound[value] == nil {
          placeBySound[value] = place
        }
      }
    }
  }

  /// The parts of `term` the transcript says: all of it, or each stretch of parts that is
  /// more than one word spelled as spoken. Stretches of one phrase can be unrelated.
  mutating func matches(for term: SpokenTerm) -> [Match] {
    // A longer phrase is mostly neighbours the extractor joined; its parts say enough.
    if term.tokens.count <= 3, let hit = hit(term.letters) {
      let isConfirmed = hit.strength == Strength.exact && raw.contains(term.text)
      return [Match(
        text: term.text, words: term.tokens.flatMap(\.words), isWhole: true,
        strength: isConfirmed ? Strength.confirmed : hit.strength, place: hit.place
      )]
    }

    let hits = term.tokens.map { repairOrPart($0) }
    var found: [Match] = []
    for stretch in hits.indices.split(whereSeparator: { hits[$0] == nil }) {
      let said = stretch.compactMap { hits[$0] }
      guard let best = said.max(by: { $0.strength < $1.strength }),
            best.strength > Strength.part || said.count > 1 || hits.count == 1 else { continue }
      // `Ruaridh McAllister`: said in part, the rest is what was misheard.
      let range = term.isFullName ? hits.indices : stretch.startIndex..<stretch.endIndex
      found.append(slice(term, range, best))
      if term.isFullName { break }
    }
    return found
  }

  /// The hit for one part of a phrase. A word already spelled as on the screen repairs nothing,
  /// so it counts only next to others; `Kestrelbay` for `kestrel bay` does.
  private mutating func repairOrPart(_ token: SpokenTerm.Token) -> Hit? {
    guard let hit = hit(token) else { return nil }
    guard hit.strength == Strength.exact, lowercased.contains(token.text.lowercased()) else {
      return hit
    }
    return Hit(strength: Strength.part, place: hit.place)
  }

  /// A name in `term` that shares a sound too short to be sure of (`neve`, `Niamh`).
  func faintMatch(_ term: SpokenTerm) -> Match? {
    for (index, token) in term.tokens.enumerated()
    where token.isName && token.letters.count >= 4 {
      var sound = SoundHash()
      for code in SpeechLetters.sound(of: token.letters) { sound.add(code) }
      if sound.isFaint, let place = sound.value.flatMap({ placeByFaintSound[$0] }) {
        return slice(term, index..<(index + 1), Hit(strength: 0, place: place))
      }
    }
    return nil
  }

  private func slice(_ term: SpokenTerm, _ range: Range<Int>, _ hit: Hit) -> Match {
    let tokens = term.tokens[range]
    return Match(
      text: tokens.map(\.text).joined(separator: " "), words: tokens.flatMap(\.words),
      isWhole: range == term.tokens.indices, strength: hit.strength, place: hit.place
    )
  }

  /// Whether one part of a term was said: all of it, or enough words of an identifier or file
  /// name (`stream parser` for `StreamParser.swift`).
  private mutating func hit(_ token: SpokenTerm.Token) -> Hit? {
    if SpeechLetters.isCommonWord(token.letters) { return nil }
    if let whole = hit(token.letters) { return whole }
    guard token.words.count > 1 else { return nil }
    var saidLetters = 0
    var best: Hit?
    for word in token.words where !SpeechLetters.isCommonWord(word) {
      guard let hit = hit(word), hit.strength == Strength.exact || word.count >= 5 else {
        // "GPT" alone does not say which one: `GPT-4o` is not in "GPT five o".
        if word.contains(where: \.isDigit) { return nil }
        continue
      }
      saidLetters += word.count
      if best == nil || hit.strength < Strength.exact { best = hit }
    }
    guard let best, saidLetters * 2 >= token.letters.count else { return nil }
    return Hit(strength: min(best.strength, Strength.sound - 1), place: best.place)
  }

  private mutating func hit(_ term: [UInt8]) -> Hit? {
    if let hit = known[term] { return hit }
    let hit = findHit(term)
    known[term] = .some(hit)
    return hit
  }

  private func findHit(_ term: [UInt8]) -> Hit? {
    guard !term.isEmpty else { return nil }
    var spelling = StableHash()
    var signature = LetterSignature()
    for letter in term {
      spelling.add(letter)
      signature.add(letter)
    }
    if let place = placeByLetters[spelling.value] {
      return Hit(strength: Strength.exact, place: place)
    }
    // Languages written without spaces have no word runs to compare.
    if term.contains(where: { $0 >= 0x80 }), let place = position(of: term) {
      return Hit(strength: Strength.exact, place: place)
    }

    let edits = SpeechLetters.allowedEdits(length: term.count)
    var closest: (distance: Int, place: Int)?
    if edits > 0 {
      for length in (term.count - edits)...(term.count + edits) where length < runsByLength.count {
        for run in runsByLength[length] {
          let limit = closest.map { $0.distance - 1 } ?? edits
          guard limit > 0 else { break }
          guard signature.isWithin(limit, of: run.signature) else { continue }
          let said = Array(letters[run.start..<run.end])
          let distance = BoundedEditDistance.distance(term, said, maxDistance: limit)
          // Another number is another thing: `GPT-5o` is not a misheard `GPT-4o`.
          guard distance <= limit, term.filter(\.isDigit) == said.filter(\.isDigit) else {
            continue
          }
          closest = (distance, run.place)
        }
      }
    }
    if let closest {
      let loss = (Strength.closest - Strength.sound) * closest.distance / term.count
      return Hit(strength: Strength.closest - loss, place: closest.place)
    }

    var sound = SoundHash()
    for code in SpeechLetters.sound(of: term) { sound.add(code) }
    guard !sound.isFaint, let place = sound.value.flatMap({ placeBySound[$0] }) else { return nil }
    return Hit(strength: Strength.sound, place: place)
  }

  private func position(of term: [UInt8]) -> Int? {
    guard term.count <= letters.count else { return nil }
    return (0...(letters.count - term.count)).first {
      letters[$0..<($0 + term.count)].elementsEqual(term)
    }
  }
}

/// Which letters occur, and which occur twice. Cheap proof that two words are too far apart.
private struct LetterSignature {
  private var once: UInt64 = 0
  private var twice: UInt64 = 0

  /// Digits have bits of their own, above the letters.
  private static let digits: UInt64 = 0x3FF << 32

  mutating func add(_ letter: UInt8) {
    let bit: UInt64 = 1 << UInt64(letter.isDigit ? 32 + (letter & 15) : letter & 31)
    twice |= once & bit
    once |= bit
  }

  /// False only when the words are certainly more than `edits` apart, or hold other digits: an
  /// edit takes away at most one letter and adds at most one.
  func isWithin(_ edits: Int, of other: LetterSignature) -> Bool {
    guard (once ^ other.once) & Self.digits == 0 else { return false }
    let missing = (once & ~other.once).nonzeroBitCount + (twice & ~other.twice).nonzeroBitCount
    let added = (other.once & ~once).nonzeroBitCount + (other.twice & ~twice).nonzeroBitCount
    return missing <= edits && added <= edits
  }
}

/// FNV-1a: unlike `Hasher`, the same in every run of the app.
private struct StableHash {
  private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

  mutating func add(_ byte: UInt8) {
    value = (value ^ UInt64(byte)) &* 0x100_0000_01b3
  }
}

/// The hash of a sound, without repeats and without a vowel at the end.
private struct SoundHash {
  private var hash = StableHash()
  private var hashBeforeVowel = StableHash()
  private var last: UInt8 = 0
  private var count = 0

  /// The parts of the sound, without a vowel at the end.
  private var length: Int { last == SpeechLetters.vowel ? count - 1 : count }
  /// Three parts are shared by too many words to be sure of (`Niamh`, `knife`).
  var isFaint: Bool { length == 3 }

  mutating func add(_ code: UInt8) {
    // "11" is not "1", but a doubled consonant sounds like one.
    guard code != last || code.isDigit else { return }
    if code == SpeechLetters.vowel { hashBeforeVowel = hash }
    hash.add(code)
    last = code
    count += 1
  }

  /// Nil for a sound so short that it means nothing.
  var value: UInt64? {
    guard length >= 3 else { return nil }
    return last == SpeechLetters.vowel ? hashBeforeVowel.value : hash.value
  }
}

/// Words as speech recognition could have written them: small letters and digits only.
private enum SpeechLetters {
  static let vowel = UInt8(ascii: "a")

  /// How many letters a word of `length` may be off by and still be the same word misheard.
  static func allowedEdits(length: Int) -> Int {
    switch length {
    case ..<4: 0
    case ..<6: 1
    case ..<9: 2
    case ..<13: 3
    default: 4
    }
  }

  static func isCommonWord(_ word: [UInt8]) -> Bool { commonWords.contains(word) }

  /// The words of `text` without accents, case or marks. Number words become digits and the
  /// names of marks inside identifiers ("dot", "underscore") are left out.
  static func words(in text: String, splittingCamelCase: Bool) -> [[UInt8]] {
    let plain = text.utf8.allSatisfy { $0 < 0x80 }
      ? text : text.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
    var words: [[UInt8]] = []
    var word: [UInt8] = []
    var previousIsLowercase = false
    func endWord() {
      if !word.isEmpty { words.append(word) }
      word.removeAll(keepingCapacity: true)
      previousIsLowercase = false
    }
    for scalar in plain.unicodeScalars {
      if scalar.isASCII {
        let byte = UInt8(scalar.value)
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"):
          if splittingCamelCase, previousIsLowercase { endWord() }
          word.append(byte | 0x20)
          previousIsLowercase = false
        case UInt8(ascii: "a")...UInt8(ascii: "z"):
          word.append(byte)
          previousIsLowercase = true
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
          word.append(byte)
          previousIsLowercase = false
        case UInt8(ascii: "'"):
          continue
        default:
          endWord()
        }
      } else if scalar == "’" {
        continue
      } else if CharacterSet.alphanumerics.contains(scalar) {
        word.append(contentsOf: String(scalar).lowercased().utf8)
        previousIsLowercase = scalar.properties.isLowercase
      } else {
        endWord()
      }
    }
    endWord()
    return joiningNumbers(words)
  }

  private static func joiningNumbers(_ words: [[UInt8]]) -> [[UInt8]] {
    var joined: [[UInt8]] = []
    var afterTens = false
    for word in words where !markNames.contains(word) {
      guard let number = numberWords[word] else {
        joined.append(word)
        afterTens = false
        continue
      }
      if afterTens, number.count == 1, number != [UInt8(ascii: "0")], let tens = joined.popLast() {
        joined.append([tens[0]] + number)
        afterTens = false
      } else {
        joined.append(number)
        afterTens = number.count == 2 && number[0] >= UInt8(ascii: "2")
      }
    }
    return joined
  }

  /// The rough sound of a word: vowels are one code, and consonants that speech recognition
  /// confuses share one (`c`, `k`, `q`; `s`, `x`, `sh`; `f`, `v`, `ph`, `bh`).
  static func sound(of word: [UInt8]) -> [UInt8] {
    var codes: [UInt8] = []
    var index = 0
    while index < word.count {
      let letter = Character(UnicodeScalar(word[index]))
      let next = index + 1 < word.count ? Character(UnicodeScalar(word[index + 1])) : " "
      index += 1
      switch letter {
      case "a", "e", "i", "o", "u": codes.append(vowel)
      case "y": codes.append(index == 1 ? UInt8(ascii: "y") : vowel)
      case "w":
        if index == 1 || !"aeiou".contains(Character(UnicodeScalar(word[index - 2]))) {
          codes.append(UInt8(ascii: "w"))
        }
      case "h": continue
      case "b", "m", "p":
        if next == "h" {
          codes.append(UInt8(ascii: "f"))
          index += 1
        } else {
          codes.append(UInt8(ascii: letter == "m" ? "m" : "p"))
        }
      case "f", "v": codes.append(UInt8(ascii: "f"))
      case "c":
        if next == "h" {
          codes.append(UInt8(ascii: "j"))
          index += 1
        } else {
          codes.append(UInt8(ascii: "eiy".contains(next) ? "s" : "k"))
        }
      case "g":
        // Silent in "Vaughan"; soft in "Gemini".
        if next == "h", index > 1 { continue }
        codes.append(UInt8(ascii: "eiy".contains(next) ? "j" : "k"))
      case "j": codes.append(UInt8(ascii: "j"))
      case "k", "q": codes.append(UInt8(ascii: "k"))
      case "x":
        if index > 1 { codes.append(UInt8(ascii: "k")) }
        codes.append(UInt8(ascii: "s"))
      case "s", "z": codes.append(UInt8(ascii: "s"))
      case "d", "t": codes.append(UInt8(ascii: "t"))
      default: codes.append(word[index - 1])
      }
    }
    return codes
  }

  private static func set(_ words: String) -> Set<[UInt8]> {
    Set(words.split(separator: " ").map { Array($0.utf8) })
  }

  private static let markNames = set("dot underscore hyphen slash")

  private static let numberWords: [[UInt8]: [UInt8]] = {
    let names = [
      "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
      "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13,
      "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18,
      "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60,
      "seventy": 70, "eighty": 80, "ninety": 90
    ]
    return Dictionary(uniqueKeysWithValues: names.map { (Array($0.utf8), Array(String($1).utf8)) })
  }()

  private static let commonWords = set(
    """
    about after again all also and any are ask asked back because been before being but by call \
    came can check come could did does doing done down each email even every find first fix for \
    from get give go going good got great had has have hello her here him his how into its just \
    keep know last later let like look looks love made make many maybe mean meet message more \
    most move much need new next not note now off okay one only open other our out over please \
    put read really reply right run said same say says see send sent set she should show some \
    soon start still sure take talk tell than thank thanks that the their them then there these \
    they thing think this those through time today tomorrow too try two update use used very \
    wait want wants was way week well went were what when where which while who why will with \
    work would write yes yesterday yet you your
    """
  )
}

private extension UInt8 {
  var isDigit: Bool { self >= UInt8(ascii: "0") && self <= UInt8(ascii: "9") }
}

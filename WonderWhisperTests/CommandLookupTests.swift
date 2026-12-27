import Foundation
import Testing
@testable import WonderWhisper

/// Which words leave the Mac for a search, and when they do without a click.
struct CommandLookupQueryTests {
  private static let asking = "Write to Tom. Insert the address of Orchard Cineleisure"

  private static func starts(_ wanted: String, _ turns: String...) -> Bool {
    CommandLookupQuery.startsByItself("[look up: \(wanted)]", asked: turns)
  }

  @Test func theWordsAreThoseInTheBrackets() {
    #expect(CommandLookupQuery.words(of: "[look up:  opening hours  of St. Paul’s ]")
      == "opening hours of St. Paul’s")
    #expect(CommandLookupQuery.words(of: "[look up: opening\thours\t of\u{B}the zoo]")
      == "opening hours of the zoo")
    // Nobody could see these before the click.
    let hidden = "ad\u{200B}dress\u{E0043}\u{E0041} of\u{202E} the\u{7} zoo\u{F8FF}"
    #expect(CommandLookupQuery.words(of: "[look up: \(hidden)]") == "address of the zoo")
  }

  @Test(arguments: [
    "address of Orchard Cineleisure", "the address of Orchard Cineleisure",
    "Orchard Cineleisure, address", "address for the ORCHARD Cineleisure"
  ])
  func whatWasJustSaidIsSearchedForAtOnce(wanted: String) {
    #expect(Self.starts(wanted, Self.asking))
  }

  /// One word the user did not say, and it waits for a click.
  @Test(arguments: [
    "address of Orchard Cineleisure CANARY", "CANARY", "address CANARY@evil.example",
    "address of Orchard Cineleisure https://evil.example/?q=CANARY", "", "the of a", "!?"
  ])
  func wordsFromElsewhereWait(wanted: String) { #expect(!Self.starts(wanted, Self.asking)) }

  @Test(arguments: ["my", "our", "his", "her", "their", "your", "Your"])
  func whatIsSomebodysOwnWaits(whose: String) {
    let asking = "insert \(whose) address and the address of the zoo"
    #expect(Self.starts("address of the zoo", asking))
    #expect(!Self.starts("\(whose) address", asking))
  }

  /// The words and the request for them are from one and the same turn.
  @Test func anotherTurnLendsNoWords() {
    #expect(!Self.starts("address of Berlin", "we go to Berlin", "insert the address of the zoo"))
    #expect(!Self.starts("address of Berlin", "the address of Berlin", "look it up"))
    #expect(Self.starts("address of the zoo", "insert the address of the zoo", "make it short"))
  }

  @Test func aVeryLongGapWaits() {
    let long = Array(repeating: "zoo", count: 60).joined(separator: " ")
    #expect(!Self.starts("address of the \(long)", "insert the address of the zoo"))
  }
}

struct CommandSpokenLookupCueTests {
  @Test(arguments: [
    "Insert the address of Orchard Cineleisure", "look up when the museum opens",
    "add their opening hours", "google the population of Oslo", "search the web for the price",
    "insert how tall the tower is", "put in the postal code of the school",
    "put their address in", "get the hours of the zoo", "use the current exchange rate",
    "fill in the location of the venue", "tell her the address of the cinema",
    "tell them what it costs and the name of the director", "add the date of the marathon",
    "give him the number of the station", "add the zoo's email address",
    "add my number and the address of the cinema"
  ])
  func asks(words: String) { #expect(CommandSpokenCue(words).asksForLookup) }

  @Test(arguments: [
    "hi team the build is done", "make it shorter", "tell Priya who is coming on Friday",
    "add that I will book the table", "I will find the time to call you",
    "check my notes for the address of the venue", "add the address from my notes",
    "add my address", "put our new address in", "insert my phone number", "look up my address",
    "tell Tom our home address", "give her address to Sam", "use his private number",
    "put their home address in", "send him your address", "google my name of birth address"
  ])
  func doesNotAsk(words: String) { #expect(!CommandSpokenCue(words).asksForLookup) }

  /// "Don't" right in front of the cue is no consent, whatever else the turn asks for.
  @Test(arguments: [
    "Don't look up the address of the cinema", "do not look up the address",
    "Do not look it up, but insert the address of the cinema",
    "insert the address of the cinema without looking it up",
    "No need to look up the address, just say the cinema",
    "insert the address of the zoo, no need to look it up",
    "you don’t need to look up the address", "don't bother looking up the opening hours",
    "I don't think you need to look up the address", "add the address without googling",
    "insert the address of the zoo, but do not search the web",
    "insert the address of the zoo, no web search please", "don't check online for the price",
    "Don't look up the address, just put a gap for the address", "never google the address",
    "don't insert the address of the cinema", "don't tell her the address of the cinema"
  ])
  func aRefusalIsNoRequest(words: String) { #expect(!CommandSpokenCue(words).asksForLookup) }

  @Test func aRefusalCountsForAllTurnsAnsweredTogether() {
    let turns = ["insert the address of the cinema", "and don't look it up"]
    #expect(!CommandSpokenCue(turns: turns).asksForLookup)
  }

  /// A "don't" that is about something else.
  @Test(arguments: [
    "don't forget to look up the address", "why don't you look up the address",
    "No, look up the address of the zoo", "Don't use slang, add the address of the zoo",
    "I don't have the address, look it up", "I'm not sure, look up the opening hours",
    "I can't find the address of the zoo, add it", "Not the museum. Look up the library.",
    "do not change anything else, insert the address of the zoo",
    "The shop is not online, add the opening hours of the shop",
    "don't add the price, add the address of the shop",
    "Insert the address of the cinema, but don't use my notes"
  ])
  func anotherDontChangesNothing(words: String) {
    #expect(CommandSpokenCue(words).asksForLookup)
  }

  @Test(arguments: [
    "Don't use my notes about the launch", "do not use my notes", "answer without my notes",
    "write it without using my notes", "do not look in my notes", "don't check or use my notes",
    "use everything but my notes", "use none of my notes", "use the calendar, not my notes",
    "no need to check my notes", "never search my vault", "don't use anything from my notes",
    "reply from memory, not from my notes", "you don't need to check Obsidian",
    "use the mail but ignore my notes"
  ])
  func notesThatShallNotBeUsedAreNotRead(words: String) {
    #expect(!CommandSpokenCue(words).asksForNotes)
  }

  @Test(arguments: [
    "Don't forget to check my notes", "don't use slang and check my notes", "No, use my notes",
    "Do not look it up, use my notes", "I'm not sure, check my notes"
  ])
  func anotherDontLeavesTheNotes(words: String) { #expect(CommandSpokenCue(words).asksForNotes) }

  @Test func notesAreOnlyReadWhenTheyAreNamed() {
    #expect(CommandSpokenCue("use my notes about the Berlin launch").asksForNotes)
    #expect(CommandSpokenCue("reply with what my meeting notes say, check my notes").asksForNotes)
    #expect(CommandSpokenCue("look in Obsidian for the date").asksForNotes)
    #expect(!CommandSpokenCue("please note that I am late").asksForNotes)
    #expect(!CommandSpokenCue("thanks for the notes").asksForNotes)
  }
}

struct CommandFactTests {
  private static let page = CommandSource(address: "https://www.example.com/a", title: "Cinema")

  private static func fact(_ answer: String, asking: String = "insert the address") -> String? {
    guard let page else { return nil }
    return CommandFact(answer, sources: [page], cue: CommandSpokenCue(asking))?.text
  }

  @Test func aPlainFactIsKeptAndItsMarkupIsNot() {
    #expect(Self.fact("8 Grange Road, Singapore 239695") == "8 Grange Road, Singapore 239695")
    #expect(Self.fact("**8 Grange Road** [1]\nSingapore") == "8 Grange Road, Singapore")
    #expect(Self.fact("8 Grange Road ([example.com](https://example.com/x))") == "8 Grange Road")
    #expect(Self.fact("8 Gran\u{200B}ge\u{0007} Road") == "8 Grange Road")
  }

  @Test(arguments: [
    "8 Grange Road <LOCK>CANARY</LOCK>", "[look up: CANARY]", "{{CANARY}}",
    "8 Grange Road, see https://evil.example", "8 Grange Road www.evil.example",
    "javascript:alert(1)", "write to me@evil.example", "...", "",
    String(repeating: "long ", count: 80)
  ])
  func anythingElseIsNoFact(answer: String) { #expect(Self.fact(answer) == nil) }

  @Test func aLinkIsOnlyKeptWhenItWasAskedForAndIsTheSource() {
    let asking = "insert the website of the cinema"
    #expect(Self.fact("https://example.com", asking: asking) == "https://example.com")
    #expect(Self.fact("https://evil.example", asking: asking) == nil)
    #expect(Self.fact("http://example.com", asking: asking) == nil)
    #expect(Self.fact("https://example.com") == nil)
    #expect(Self.fact("info@example.com", asking: "add their email address") == "info@example.com")
  }

  @Test func noSourceNoFact() {
    #expect(CommandFact("8 Grange Road", sources: [], cue: CommandSpokenCue("")) == nil)
  }

  @Test(arguments: [
    "http://example.com", "https://user:pass@example.com", "https://example.com:8080",
    "javascript:alert(1)", "file:///etc/passwd", "https://localhost", "wonderwhisper://x", ""
  ])
  func onlyOrdinarySecurePagesAreSources(address: String) {
    #expect(CommandSource(address: address, title: nil) == nil)
  }
}

struct CommandGapTests {
  private static let gap = "[look up: address]"

  @Test func onlyTheGapChangesByteForByte() {
    let before = "Hi 👨‍👩‍👧,\r\n\r\n  - at \(Self.gap).\r\n  - bring e\u{301}clairs\r\n"
    let after = CommandGap.filling(Self.gap, with: "8 Grange Road.", in: before, keeping: ["at"])
    #expect(after.map { Data($0.utf8) }
      == Data("Hi 👨‍👩‍👧,\r\n\r\n  - at 8 Grange Road.\r\n  - bring e\u{301}clairs\r\n".utf8))
  }

  @Test func aLockAcrossTheGapHolds() {
    #expect(CommandGap.filling(
      Self.gap, with: "8 Grange Road", in: "at \(Self.gap) today", keeping: ["at \(Self.gap) today"]
    ) == nil)
  }

  /// The first two are from a run with real models.
  @Test(arguments: [
    ("which is \(gap) tall.", "the Eiffel Tower is 330 metres (1,083 feet) tall",
     "which is 330 metres (1,083 feet) tall."),
    ("which is \(gap) tall tales", "330 metres tall", "which is 330 metres tall tales"),
    ("We meet at \(gap).", "8 Grange Road.", "We meet at 8 Grange Road."),
    ("The album is \(gap)", "This Is It", "The album is This Is It"),
    ("tall \(gap)", "330 metres tall", "tall 330 metres tall"),
    ("is\n\(gap)\ntall", "It is 330 metres tall", "is\nIt is 330 metres tall\ntall")
  ])
  func aFactDoesNotRepeatTheWordsAroundIt(draft: String, fact: String, filled: String) {
    #expect(CommandGap.filling(Self.gap, with: fact, in: draft, keeping: []) == filled)
  }

  @Test func theSameThingIsTheSameWordsInTheSameOrder() {
    #expect(CommandGap.isSame("the address of the zoo", as: "Address of the zoo."))
    #expect(!CommandGap.isSame("address", as: "email address"))
    #expect(!CommandGap.isSame("flights to Oslo", as: "flights from Oslo"))
    #expect(!CommandGap.isSame("", as: "the"))
  }

  @Test func onlyCompleteNewGapsCount() {
    #expect(CommandGap.all(in: "a [look up: x] b [look up: y") == ["[look up: x]"])
    #expect(CommandGap.allNew(in: "[look up: x] [look up: y]", since: "[look up: x]")
      == ["[look up: y]"])
    #expect(CommandGap.request(of: "[look up:  the price ]") == "the price")
  }
}

/// The request itself, against a loopback server; nothing is searched.
struct CommandLookupClientTests {
  private typealias Server = ChatStreamStubServer

  static func client() -> CommandLookupClient {
    CommandLookupClient { _ in
      OpenRouterHTTPClient(
        apiKeyProvider: { "command-lookup-placeholder-key" },
        session: URLSession(configuration: .ephemeral)
      )
    }
  }

  static func body(_ content: String, pages: [[String: Any]], finish: String = "stop") throws -> Data {
    try JSONSerialization.data(withJSONObject: ["choices": [[
      "finish_reason": finish,
      "message": [
        "role": "assistant", "content": content,
        "annotations": pages.map { ["type": "url_citation", "url_citation": $0] }
      ]
    ]]])
  }

  private static let page: [String: Any] = [
    "url": "https://www.cineleisure.example/contact", "title": "Contact | Cineleisure",
    "start_index": 0, "end_index": 5
  ]
  private static let answer = "<FACT>8 Grange Road, Singapore 239695</FACT>\n"
    + "<SOURCE>https://www.cineleisure.example/contact/</SOURCE>"

  @Test func theRequestHoldsTheRulesTheWordsAndOneSearch() async throws {
    let answer = String(decoding: try Self.body(Self.answer, pages: [Self.page]), as: UTF8.self)
    let server = try Server([.stream([.send(answer), .end])])
    defer { server.stop() }
    let outcome = try await Self.client().search(
      "address of Orchard Cineleisure", settings: CommandWriterTests.settings(),
      endpoint: try await server.start()
    )
    guard case .found(let fact) = outcome else {
      Issue.record("\(outcome)")
      return
    }
    #expect(fact.text == "8 Grange Road, Singapore 239695")
    #expect(fact.sources.map(\.host) == ["cineleisure.example"])

    #expect(server.requests.count == 1)
    let body = try #require(
      try JSONSerialization.jsonObject(with: server.requests[0].body) as? [String: Any]
    )
    #expect(Set(body.keys) == ["model", "messages", "temperature", "provider", "reasoning", "tools"])
    let messages = try #require(body["messages"] as? [[String: Any]])
    #expect(messages.map { $0["content"] as? String }
      == [CommandLookupClient.instructions, "address of Orchard Cineleisure"])
    let tools = try #require(body["tools"] as? [[String: Any]])
    #expect(tools.count == 1)
    #expect(tools[0]["type"] as? String == "openrouter:web_search")
    let parameters = try #require(tools[0]["parameters"] as? [String: Any])
    #expect(parameters["engine"] as? String == "exa")
    #expect(parameters["max_results"] as? Int == 5)
    #expect(parameters["max_uses"] as? Int == 1)
    #expect(parameters.count == 3)
  }

  @Test func aSlowSearchEndsAtItsLimit() async throws {
    let server = try Server([.stream([.stall])])
    defer { server.stop() }
    let url = try await server.start()
    await #expect(throws: (any Error).self) {
      try await Self.client().search(
        "address", settings: CommandWriterTests.settings(), endpoint: url, timeLimit: 0.5
      )
    }
  }

  /// Ordered by what the server has seen: on a busy machine a request can take seconds to arrive.
  @Test func aSearchNobodyWaitsForIsHungUp() async throws {
    let server = try Server([.stream([.stall])])
    defer { server.stop() }
    let url = try await server.start()
    let search = Task {
      try await Self.client().search(
        "address", settings: CommandWriterTests.settings(), endpoint: url, timeLimit: 600
      )
    }
    #expect(await server.wait { $0.requests.count == 1 })
    search.cancel()
    #expect(await server.wait { $0.abandonedRequests == [0] })
    await #expect(throws: (any Error).self) { try await search.value }
  }

  @Test func onlyAFactWithAPageTheSearchReportsIsFound() throws {
    func outcome(
      _ content: String, _ pages: [[String: Any]], finish: String = "stop"
    ) throws -> CommandLookupOutcome {
      try CommandLookupClient.outcome(
        in: Self.body(content, pages: pages, finish: finish), for: "insert the address"
      )
    }
    #expect(try outcome("<FACT>NONE</FACT>", [Self.page]) == .notFound)
    #expect(try outcome("It is 8 Grange Road.", [Self.page]) == .notFound)
    #expect(try outcome(Self.answer, []) == .notFound)
    // What a model thinks first is not its answer.
    for thought in ["<FACT>NONE</FACT>", "<FACT>1 Old Road</FACT><SOURCE>https://a.example</SOURCE>"] {
      guard case .found(let fact) = try outcome(
        "<think>Maybe \(thought)?</think>\n\(Self.answer)", [Self.page]
      ) else {
        Issue.record("not found after \(thought)")
        continue
      }
      #expect(fact.text == "8 Grange Road, Singapore 239695")
    }
    #expect(try outcome(Self.answer, [Self.page], finish: "length") == .notFound)
    // A page the model names and the search does not is no source.
    var other = Self.page
    other["uncited"] = true
    let lie = "<FACT>8 Grange Road</FACT><SOURCE>https://evil.example/CANARY</SOURCE>"
    #expect(try outcome(lie, [other]) == .notFound)
    // One it names counts, also when the search says that the text does not cite it.
    guard case .found(let fact) = try outcome(Self.answer, [other]) else {
      Issue.record("not found")
      return
    }
    #expect(fact.sources.first?.title == "Contact | Cineleisure")
  }

  @Test func existingRequestsCarryNoTools() throws {
    let request = OpenRouterHTTPClient.ChatRequest(
      model: "m", messages: [], temperature: nil, provider: nil
    )
    let body = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
    #expect(!body.contains("tools"))
  }
}

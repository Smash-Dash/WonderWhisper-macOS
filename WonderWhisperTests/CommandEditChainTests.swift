import Foundation
import Testing
@testable import WonderWhisper

/// A turn from the user's words to the draft: the first answer, the automatic second one, and
/// whatever a writer may send in them.
struct CommandEditChainTests {
  /// One turn with two scripted answers, and what may come of it.
  struct Script {
    let draft: CommandDraftFuzz.Draft
    let said: String
    let answers: [String]
    /// What each answer says it changes; nil when it does not say it in a way that can be read.
    let scopes: [CommandScope?]
    /// Whether the first one is in the right form, so that its scope holds for the second too.
    let holdsFirstScope: Bool
    /// Whether the first one is an instruction that names "keep me" as words to keep.
    let asksToKeep: Bool

    static let said = "fix that line, don't change keep me and leave the rest alone"

    init(_ random: inout CommandFuzzGenerator) {
      // The words to keep are in one line of it, and every line is a block of its own.
      var parts = CommandDraftFuzz.draft(&random).parts
      parts[parts.count - 1].gap = "\n"
      parts.insert(
        ("First, keep me here.", "\n"), at: Int.random(in: 0...parts.count, using: &random)
      )
      draft = .init(lead: "", parts: [("Hi,", "\n\n")] + parts + [("Sam", "")])
      said = Self.said
      let first = Answer(&random, blocks: draft.parts.count)
      let second = Answer(&random, blocks: draft.parts.count)
      answers = [first.raw, second.raw]
      scopes = [first.scope, second.scope]
      holdsFirstScope = first.isInForm && !Self.namesAll(first.scope ?? .all, of: draft)
      asksToKeep = first.asksToKeep
    }

    /// The scopes one of which has to explain what changed after `requests` requests.
    private func allowed(after requests: Int) -> [CommandScope] {
      let candidates: [CommandScope?]
      if requests == 1 {
        candidates = [scopes[0]]
      } else {
        candidates = holdsFirstScope ? [scopes[0]] : scopes
      }
      return candidates.compactMap { $0 }.filter { !Self.namesAll($0, of: draft) }
    }

    /// Naming all of them one by one is no way around the user's words.
    private static func namesAll(_ scope: CommandScope, of draft: CommandDraftFuzz.Draft) -> Bool {
      (1...draft.parts.count).allSatisfy(scope.allows(block:))
    }

    func check(_ text: String, requests: Int, isPartial: Bool = false) {
      let detail = "\(draft.text.debugDescription)\n\(answers)\n\(text.debugDescription)"
      #expect((1...2).contains(requests), "\(detail)")
      let isSame = text.utf8.elementsEqual(draft.text.utf8)
      #expect(Self.tags(in: text) <= Self.tags(in: draft.text), "\(detail)")
      if !isPartial, asksToKeep { #expect(text.contains("keep me"), "\(detail)") }
      guard !isSame else { return }
      let count = draft.parts.count
      let isExplained = allowed(after: requests).contains { scope in
        CommandDraftFuzz.remainder(
          of: Array(text.utf8),
          without: CommandDraftFuzz.runs(
            of: draft, changing: Set((1...count).filter(scope.allows(block:))),
            splits: Set((0...count).filter(scope.allows(after:)))
          )
        ) != nil
      }
      #expect(isExplained, "\(detail)")
    }

    private static let tag = try? NSRegularExpression(
      pattern: #"</?(?:READING|SCOPE|DRAFT|EDIT|LOCK|UNLOCK|LOOKUP)(?:[\s/>]|$)"#,
      options: .caseInsensitive
    )

    private static func tags(in text: String) -> Int {
      tag?.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) ?? .max
    }
  }

  struct Answer {
    var raw: String
    var scope: CommandScope?
    var isInForm = false
    var asksToKeep = false

    private static let pieces = [
      "<READING>instruction</READING>", "<READING>content</READING>", "<READING>", "<reading>mixed",
      "<SCOPE draft=\"0\">", "<SCOPE draft=\"7\">1</SCOPE>", "<SCOPE>", "<scope>", "<SCOPE 2>", "</SCOPE>",
      "<SCOPE>1</SCOPE>", "<SCOPE>all</SCOPE>", "1", "2", "2-3", "all", "none", "1+", "9", ", ",
      "<EDIT block=\"1\">", "<edit block='2'>", "<EDIT block=\"2-9\">", "<EDIT after=\"1\">", "<EDIT>",
      "<EDIT block=\"2\" !>", "</EDIT>", "</edit>", "<DRAFT>", "<DRAFT x>", "</DRAFT>", "<DRAFT/>",
      "text", "\n", "\n\n", "keep me", "2| text", "<UNLOCK>keep me</UNLOCK>", "<UNLOCK>",
      "<LOCK>text</LOCK>", "<LOCK>", "<LOCK block=\"1\"/>", "<LOOKUP>x</LOOKUP>", "<LOOKUP>",
      "<LOOKUP><DRAFT>x</LOOKUP>", "<think>", "</think>", "👩‍👩‍👧‍👦", "\r\n", "&lt;EDIT>"
    ]

    init(_ random: inout CommandFuzzGenerator, blocks count: Int) {
      func piece(_ random: inout CommandFuzzGenerator) -> String {
        Self.pieces.randomElement(using: &random) ?? ""
      }
      guard random.chance(75) else {
        raw = (0..<Int.random(in: 1...12, using: &random)).map { _ in piece(&random) }.joined()
        let scopes = raw.matches(of: #/(?i)<SCOPE[^>]*>([^<]*)</SCOPE>/#).compactMap {
          CommandScope(String($0.output.1))
        }
        scope = scopes.count == 1 ? scopes.first : nil
        return
      }
      let stated = CommandDraftFuzz.scope(&random, blocks: count)
      scope = stated
      let isContent = random.chance(10)
      raw = "<READING>\(isContent ? "content" : "instruction")</READING><SCOPE>\(stated.text)</SCOPE>"
      isInForm = stated != .all && stated != .nothing
      let isWhole = random.chance(40)
      if isWhole {
        // Another text, with "keep me" or without, that keeps some of the lines.
        let words = ["Hi,", "Hello,", "First, keep me here.", "First.", "Sam", "New line"]
        let lines = (0..<count).map { _ in words.randomElement(using: &random) ?? "" }
        raw += "<DRAFT>\n\(lines.joined(separator: "\n"))\n</DRAFT>"
      } else {
        for id in 0..<Int.random(in: 1...3, using: &random) {
          let edit = CommandDraftFuzz.edit(&random, blocks: count, id: id)
          switch edit.place {
          case .replacing(let range):
            raw += "<EDIT block=\"\(CommandScope.text(range))\">"
            isInForm = isInForm && range.allSatisfy(stated.allows(block:)) && range.upperBound <= count
          case .after(let number):
            raw += "<EDIT after=\"\(number)\">"
            isInForm = isInForm && stated.allows(after: number) && number <= count
          }
          raw += edit.text + "</EDIT>"
        }
      }
      if random.chance(40) {
        raw += "<LOCK>keep me</LOCK>"
        asksToKeep = !isContent
      }
      if random.chance(30) {
        raw += piece(&random)
        isInForm = false
        asksToKeep = false
      }
    }
  }

  /// The user said "leave the rest alone" and "don't change keep me". Whatever the two answers
  /// are, only blocks that were validly named change, the words stay, and no tag is ever text.
  @Test func noTwoAnswersGetPastWhatTheUserSaid() async throws {
    var random = CommandFuzzGenerator(seed: 225)
    var used = [0, 0]
    for count in 0..<1_500 {
      // Other tests wait for the clock meanwhile.
      if count.isMultiple(of: 25) { await Task.yield() }
      let script = Script(&random)
      var session = CommandSession()
      session.setSelection(script.draft.text)
      let holdsBefore = random.chance(30)
      if holdsBefore {
        let request = session.receiveTranscript("don't change keep me", turn: 1)
        let ticket = try #require(request)
        let answer = CommandAnswer(
          reading: .instruction, draft: script.draft.text, locks: ["keep me"]
        )
        let isTaken = session.receiveAnswer(answer, ticket: ticket)
        let isNext = session.beginTurn()
        #expect(isTaken && isNext)
      }
      let request = session.receiveTranscript(script.said, turn: session.currentTurn)
      let ticket = try #require(request)
      let exchange = try #require(session.exchanges.last)
      let versions = session.versions
      var resolver = CommandAnswerResolver(exchange)
      var requests = 0
      while requests < 3 {
        let raw = script.answers[min(requests, 1)]
        requests += 1
        // What is shown on the way is held to the same.
        if let partial = resolver.partial(of: raw) {
          script.check(partial.text, requests: requests, isPartial: true)
        }
        do {
          let answer = try resolver.answer(in: raw)
          let isTaken = session.receiveAnswer(answer, ticket: ticket)
          #expect(isTaken)
          used[requests - 1] += 1
          if script.asksToKeep || holdsBefore {
            #expect(session.lockedPhrases.contains("keep me"), "\(script.answers)")
          }
          break
        } catch let refusal as CommandAnswerResolver.Refusal {
          guard let second = resolver.forSecondTry(after: refusal, to: raw),
                session.writeAgain(ticket: ticket) else {
            session.refuseAnswer(refusal, ticket: ticket)
            break
          }
          resolver = second
        }
      }
      let draft = try #require(session.draft)
      script.check(draft, requests: requests)
      if holdsBefore { #expect(draft.contains("keep me"), "\(script.answers)") }
      #expect(Array(session.versions.prefix(versions.count)) == versions)
    }
    #expect(used[0] > 150 && used[1] > 150, "\(used)")
  }

  /// The same with the controller, which is what sends the requests.
  @MainActor @Test func aTurnIsNeverMoreThanTwoRequests() async throws {
    var random = CommandFuzzGenerator(seed: 226)
    var counts: Set<Int> = []
    for _ in 0..<20 {
      let script = Script(&random)
      let fixture = CommandModeFixture()
      let text = script.draft.text
      fixture.world.field.setText(text, caret: 0, selected: text.utf16.count)
      for answer in script.answers + script.answers { fixture.world.answer(raw: answer) }
      await fixture.say(script.said)
      await fixture.wait("the turn to end") {
        fixture.controller.session?.state != .writing
          && fixture.controller.session?.state != .transcribing
      }
      let draft = try #require(fixture.controller.session?.draft)
      counts.insert(fixture.world.requests.count)
      script.check(draft, requests: fixture.world.requests.count)
      fixture.controller.close()
    }
    #expect(counts == [1, 2])
  }
}

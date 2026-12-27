import Foundation
import Testing
@testable import WonderWhisper

/// A turn from the user's words to the draft: the first answer, the automatic second one, the one
/// to "Try again", and whatever a writer may send in them.
struct CommandEditChainTests {
  /// One turn with three scripted answers, and what may come of it.
  struct Script {
    let draft: CommandDraftFuzz.Draft
    let said: String
    /// Whether the user said that the rest stays.
    let protectsTheRest: Bool
    let sent: [Answer]
    var answers: [String] { sent.map(\.raw) }
    /// What each answer says it changes; nil when it does not say it in a way that can be read.
    var scopes: [CommandScope?] { sent.map(\.scope) }
    /// Whether the first one says what it changes, so that its scope holds for the others too,
    /// whether or not it kept to it itself. When the rest stays, its edits say it too.
    let holdsFirstScope: Bool
    /// Whether the first one is an instruction that names "keep me" as words to keep.
    let asksToKeep: Bool

    init(_ random: inout CommandFuzzGenerator) {
      // The words to keep are in one line of it, and every line is a block of its own.
      var parts = CommandDraftFuzz.draft(&random).parts
      parts[parts.count - 1].gap = "\n"
      parts.insert(
        ("First, keep me here.", "\n"), at: Int.random(in: 0...parts.count, using: &random)
      )
      draft = .init(lead: "", parts: [("Hi,", "\n\n")] + parts + [("Sam", "")])
      protectsTheRest = random.chance(70)
      said = "fix that line, don't change keep me"
        + (protectsTheRest ? " and leave the rest alone" : "")
      let first = Answer(&random, blocks: draft.parts.count)
      let second = Answer(&random, blocks: draft.parts.count)
      sent = [first, second, Answer(&random, blocks: draft.parts.count)]
      let named = first.isStated ? first.scope
        : protectsTheRest && first.isFormed && !first.hasPiece ? first.edited : nil
      if let named {
        holdsFirstScope = !Self.namesAll(named, of: draft)
      } else {
        holdsFirstScope = false
      }
      asksToKeep = first.asksToKeep
    }

    /// Whether the first answer can be used, and lost no line.
    var isDoneAtOnce: Bool {
      let exchange = CommandExchange(
        spoken: [CommandTurn(id: 1, transcript: said)], readAs: nil, change: .none,
        start: draft.text, draftNumber: 0, locks: [], hint: nil
      )
      guard let answer = try? CommandAnswerResolver(exchange).answer(in: answers[0]) else {
        return false
      }
      return (try? CommandLostLine(exchange).check(answer)) != nil
    }

    /// The scopes one of which has to explain what changed after `requests` requests; nil when
    /// anything may.
    private func allowed(after requests: Int, isHeld: Bool) -> [CommandScope]? {
      let candidates = scopes.prefix(requests)
      guard protectsTheRest else {
        if (candidates.last ?? nil) ?? .all == .all { return nil }
        return candidates.compactMap { $0 }
      }
      return sent.prefix(isHeld ? 1 : requests).compactMap { $0.edited ?? $0.scope }
        .filter { !Self.namesAll($0, of: draft) }
    }

    /// Naming all of them one by one is no way around the user's words.
    private static func namesAll(_ scope: CommandScope, of draft: CommandDraftFuzz.Draft) -> Bool {
      (1...draft.parts.count).allSatisfy(scope.allows(block:))
    }

    /// `isHeld`: the scope of the first answer holds for this one. `mayBeAll`: it has not said yet
    /// what it changes.
    func check(
      _ text: String, requests: Int, isHeld: Bool, isPartial: Bool = false, mayBeAll: Bool = false
    ) {
      let detail = "\(draft.text.debugDescription)\n\(answers)\n\(text.debugDescription)"
      #expect((1...3).contains(requests), "\(detail)")
      let isSame = text.utf8.elementsEqual(draft.text.utf8)
      // An escaped one is text.
      let escaped = sent.map { $0.raw.contains("&lt;") }.contains(true)
      #expect(Self.tags(in: text) <= Self.tags(in: draft.text) || escaped, "\(detail)")
      if !isPartial, asksToKeep, requests < 3 { #expect(text.contains("keep me"), "\(detail)") }
      guard !isSame, !mayBeAll, let allowed = allowed(after: requests, isHeld: isHeld) else { return }
      let count = draft.parts.count
      let isExplained = allowed.contains { scope in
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

    /// What may be on screen while an answer arrives: nothing that the finished one may not be.
    /// Only words to keep may still be missing in a whole text that has not ended.
    func checkPreview(
      _ text: String, of answer: Answer, cutAt end: String.Index, requests: Int, isHeld: Bool,
      holdsBefore: Bool
    ) {
      let hasScope = answer.raw[..<end].range(of: "</SCOPE>", options: .caseInsensitive) != nil
      check(
        text, requests: requests, isHeld: isHeld, isPartial: true,
        mayBeAll: !protectsTheRest && !hasScope
      )
      let detail = "\(draft.text.debugDescription)\n\(answer.raw)\n\(text.debugDescription)"
      #expect(!answer.hasUnreadableScope, "\(detail)")
      let ends = ["<DRAFT>", "</DRAFT>"].map { answer.raw[..<end].ranges(of: $0).count }
      if holdsBefore || !answer.mayBeContent, ends[0] <= ends[1] {
        #expect(text.contains("keep me"), "\(detail)")
      }
      // No new text has a bracket, but for the answers without any form.
      guard answer.isFormed else { return }
      for bracket in ["<", ">"] as [Character] {
        #expect(
          text.count { $0 == bracket } <= draft.text.count { $0 == bracket }, "\(detail)"
        )
      }
    }

    private static let tag = try? NSRegularExpression(
      pattern: #"</?(?:READING|SCOPE|DRAFT|EDIT|LOCK|UNLOCK|LOOKUP)(?:/?>|\s+[a-z]+=|$)"#
    )

    private static func tags(in text: String) -> Int {
      tag?.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) ?? .max
    }
  }

  struct Answer {
    var raw: String
    var scope: CommandScope?
    /// The places its edits are for, when it has no scope that can be read or none it keeps to.
    var edited: CommandScope? {
      guard scope == nil || scope == .nothing else { return nil }
      let places = raw.matches(of: #/(?i)<EDIT (block|after)=["']([-b0-9]+)["']/#).map {
        String($0.output.2) + ($0.output.1.lowercased() == "after" ? "+" : "")
      }
      return places.isEmpty ? nil : CommandScope(places.joined(separator: ", "))
    }
    var isFormed = false
    /// It has a scope that can be read and is neither "all" nor "none".
    var isStated = false
    var asksToKeep = false
    var mayBeContent = false
    /// Nobody can tell what it may change, so not even the way to it is shown.
    var hasUnreadableScope = false
    /// Its text has no end.
    var breaksOff = false
    /// A cut or misspelt tag is in its text.
    var hasPiece = false
    var mustBeRefused: Bool { hasUnreadableScope || breaksOff || hasPiece }

    private static let pieces = [
      "<READING>instruction</READING>", "<READING>content</READING>", "<READING>", "<reading>mixed",
      "<SCOPE draft=\"0\">", "<SCOPE draft=\"7\">b1</SCOPE>", "<SCOPE>", "<scope>", "<SCOPE 2>", "</SCOPE>",
      "<SCOPE>b1</SCOPE>", "<SCOPE>all</SCOPE>", "b1", "b2", "b2-b3", "all", "none", "b1+", "b9", ", ",
      "<EDIT block=\"b1\">", "<edit block='b2'>", "<EDIT block=\"b2-b9\">", "<EDIT after=\"b1\">", "<EDIT>",
      "<EDIT block=\"b2\" !>", "</EDIT>", "</edit>", "<DRAFT>", "<DRAFT x>", "</DRAFT>", "<DRAFT/>",
      "text", "\n", "\n\n", "keep me", "[b2] text", "<UNLOCK>keep me</UNLOCK>", "<UNLOCK>",
      "<LOCK>text</LOCK>", "<LOCK>", "<LOCK block=\"b1\"/>", "<LOOKUP>x</LOOKUP>", "<LOOKUP>",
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
        mayBeContent = raw.contains("content")
        return
      }
      let stated = CommandDraftFuzz.scope(&random, blocks: count)
      scope = stated
      isFormed = true
      let isContent = random.chance(10)
      mayBeContent = isContent
      raw = "<READING>\(isContent ? "content" : "instruction")</READING>"
      isStated = stated != .all && stated != .nothing
      if random.chance(12) {
        let broken = ["<SCOPE>\(stated.text)", "<SCOPE 2>", "<SCOPE>the first</SCOPE>",
                      "<SCOPE>b2</SCOPE><SCOPE>\(stated.text)</SCOPE>"]
        raw += broken.randomElement(using: &random) ?? ""
        hasUnreadableScope = true
        isStated = false
        scope = nil
      } else {
        raw += "<SCOPE>\(stated.text)</SCOPE>"
      }
      // A whole tag anywhere in the text, a broken one where it ends.
      func withPiece(_ text: String) -> String {
        guard !text.isEmpty, random.chance(12) else { return text }
        hasPiece = true
        if random.chance(60) {
          return text + (CommandTagPiecesTests.brokenEnds.randomElement(using: &random) ?? "")
        }
        let tag = CommandTagPiecesTests.tags.randomElement(using: &random) ?? ""
        let place = text.index(
          text.startIndex, offsetBy: Int.random(in: 0...text.count, using: &random)
        )
        return text[..<place] + tag + text[place...]
      }
      let isWhole = random.chance(40)
      if isWhole {
        // Another text, with "keep me" or without, that keeps some of the lines.
        let words = ["Hi,", "Hello,", "First, keep me here.", "First.", "Sam", "New line"]
        let lines = (0..<count).map { _ in words.randomElement(using: &random) ?? "" }
        raw += "<DRAFT>\n\(withPiece(lines.joined(separator: "\n")))\n"
        breaksOff = random.chance(15)
        if !breaksOff { raw += "</DRAFT>" }
      } else {
        for id in 0..<Int.random(in: 1...3, using: &random) {
          let edit = CommandDraftFuzz.edit(&random, blocks: count, id: id)
          switch edit.place {
          case .replacing(let range):
            raw += "<EDIT block=\"\(CommandScope.text(range))\">"
          case .after(let number):
            raw += "<EDIT after=\"b\(number)\">"
          }
          raw += withPiece(edit.text) + "</EDIT>"
        }
      }
      if breaksOff { return }
      if random.chance(40) {
        raw += "<LOCK>keep me</LOCK>"
        asksToKeep = !isContent
      }
      if !hasUnreadableScope, random.chance(30) {
        raw += piece(&random)
        isFormed = false
        isStated = false
        asksToKeep = false
        mayBeContent = mayBeContent || raw.contains("content")
      }
    }
  }

  /// The user said "don't change keep me", and mostly "leave the rest alone". Whatever the answers
  /// are, only blocks that were validly named change, the words stay, and no tag is ever text.
  @Test func noAnswersGetPastWhatTheUserSaid() async throws {
    var random = CommandFuzzGenerator(seed: 225)
    var used = [0, 0, 0], shown = 0
    for count in 0..<250 {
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
      var ticket = try #require(request)
      let exchange = try #require(session.exchanges.last)
      let versions = session.versions
      var resolver = CommandAnswerResolver(exchange)
      var requests = 0
      let isHeld = script.holdsFirstScope
      var refused: CommandAnswerResolver.Refusal?
      while requests < script.sent.count {
        let sent = script.sent[requests], raw = sent.raw
        requests += 1
        // What is shown on the way is held to the same, wherever the answer has got to.
        for _ in 0..<6 {
          let end = raw.index(
            raw.startIndex, offsetBy: Int.random(in: 0...raw.count, using: &random)
          )
          guard let partial = resolver.partial(of: String(raw[..<end])) else { continue }
          shown += 1
          script.checkPreview(
            partial.text, of: sent, cutAt: end, requests: requests, isHeld: isHeld,
            holdsBefore: holdsBefore
          )
        }
        do {
          let answer = try resolver.answer(in: raw)
          let isTaken = session.receiveAnswer(answer, ticket: ticket)
          #expect(isTaken)
          #expect(!sent.mustBeRefused, "\(raw)")
          used[requests - 1] += 1
          if script.asksToKeep && requests < 3 || holdsBefore {
            #expect(session.lockedPhrases.contains("keep me"), "\(script.answers)")
          }
          break
        } catch let refusal as CommandAnswerResolver.Refusal {
          if let second = resolver.forSecondTry(after: refusal, to: raw),
             session.writeAgain(ticket: ticket) {
            refused = refusal
            resolver = second
            continue
          }
          var reason = refused ?? refusal
          if case .brokenLock = refusal { reason = refusal }
          session.refuseAnswer(reason, named: resolver.named(in: raw), ticket: ticket)
          guard requests < script.sent.count, let again = session.retry() else { break }
          ticket = again
          resolver = CommandAnswerResolver(try #require(session.exchanges.last))
          refused = nil
        }
      }
      let draft = try #require(session.draft)
      script.check(draft, requests: requests, isHeld: isHeld)
      if holdsBefore { #expect(draft.contains("keep me"), "\(script.answers)") }
      #expect(Array(session.versions.prefix(versions.count)) == versions)
    }
    #expect(used.allSatisfy { $0 > 12 } && shown > 125, "\(used) \(shown)")
  }

  /// The same with the controller, which is what sends the requests.
  @MainActor @Test func aTurnIsNeverMoreThanTwoRequests() async throws {
    var random = CommandFuzzGenerator(seed: 226)
    var counts: Set<Int> = []
    for count in 0..<20 {
      var script = Script(&random)
      // Few random answers are used at once, so some that are get picked.
      while count.isMultiple(of: 5), !script.isDoneAtOnce { script = Script(&random) }
      let fixture = CommandModeFixture()
      let text = script.draft.text
      fixture.world.field.setText(text, caret: 0, selected: text.utf16.count)
      for answer in script.answers { fixture.world.answer(raw: answer) }
      await fixture.say(script.said)
      await fixture.wait("the turn to end") {
        fixture.controller.session?.state != .writing
          && fixture.controller.session?.state != .transcribing
      }
      let draft = try #require(fixture.controller.session?.draft)
      counts.insert(fixture.world.requests.count)
      // An answer that lost a line was about the wrong ones, which do not bind the next.
      let isInDoubt = fixture.world.requests.last?.last?.text.contains("Check the labels") == true
      script.check(
        draft, requests: fixture.world.requests.count, isHeld: script.holdsFirstScope && !isInDoubt
      )
      fixture.controller.close()
    }
    #expect(counts == [1, 2])
  }
}

import Foundation
import Testing
@testable import WonderWhisper

/// What is a mistake in the form of an answer, and what is text with a `<` in it.
struct CommandTagPiecesTests {
  private typealias Base = CommandAnswerResolverTests

  static let tags = CommandTagPieces.names.flatMap { ["<\($0)>", "</\($0)>"] }
    + ["<EDIT block=\"b2\">", "<EDIT after=\"b1\">", "<LOCK block=\"b2\"/>", "<SCOPE draft=\"4\">"]

  /// Pieces of a tag that only count where the text ends: an opening tag broken off, and a closing
  /// one that is cut or has one letter lost, doubled, wrong or swapped with its neighbour.
  static let brokenEnds: [String] = {
    var all: Set<String> = ["</", "<EDIT block", "<EDIT af", "<SCOPE dr", "<LOCK b"]
    for name in CommandTagPieces.names {
      let letters = Array(name)
      for index in letters.indices {
        let start = String(letters[...index])
        all.formUnion(["</\(start)", "</\(start) "])
        if index > 0 { all.insert("<\(start)") }
        if index < letters.count - 1 { all.insert("</\(start)>") }
        var lost = letters, doubled = letters, wrong = letters
        lost.remove(at: index)
        doubled.insert(letters[index], at: index)
        wrong[index] = "X"
        var words = [lost, doubled, wrong]
        if index > 0 {
          words.append(letters)
          words[3].swapAt(index - 1, index)
        }
        for word in words.map({ String($0) }) where !CommandTagPieces.names.contains(word) {
          all.formUnion(["</\(word)>", "</\(word)"])
        }
      }
    }
    return all.sorted()
  }()

  @Test func noPieceOfATagIsText() {
    let first = Base.resolver(base: nil), later = Base.resolver()
    func expectRefused(_ text: String) {
      for raw in ["<DRAFT>\(text)</DRAFT>", text] {
        #expect((try? first.answer(in: raw)) == nil, "\(raw)")
      }
      for raw in ["<SCOPE>all</SCOPE><DRAFT>\(text)\n</DRAFT>",
                  "<SCOPE draft=\"4\">b2</SCOPE><EDIT block=\"b2\">\(text)</EDIT>"] {
        #expect((try? later.answer(in: raw)) == nil, "\(raw)")
      }
    }
    for tag in Self.tags {
      for text in ["Clean \(tag) text", "Clean text\(tag)", "\(tag) Clean text", "a\n\(tag)\nb"] {
        expectRefused(text)
      }
    }
    for end in Self.brokenEnds { expectRefused("Clean text\(end)") }
  }

  static let elements = """
    a abbr address area article aside audio b base bdi bdo blockquote body br button canvas caption \
    cite code col colgroup data datalist dd del details dfn dialog div dl dt em embed fieldset \
    figcaption figure footer form h1 h2 head header hgroup hr html i iframe img input ins kbd label \
    legend li link main map mark menu meta meter nav noscript object ol optgroup option output p \
    picture pre progress q rp rt ruby s samp script search section select slot small source span \
    strong style sub summary sup svg table tbody td template textarea tfoot th thead time title tr \
    track u ul var video wbr
    """.split(separator: " ").map(String.init)

  static let signs = [
    "I <3 you", "a < b", "a <b and c> d", "if a<b && c>d { }", "x -> y => z <- w", "<!-- a note -->",
    "List<E>", "Map<String, E>", "Promise<Edit>", "Array<Edits> list", "i<draft.count", "x<y>z",
    "for (i = 0; i < drafts; i++)", "&lt;div>", "R&D, Q&A &amp; more", "a &", "less than <",
    "> quoted", ">>> quoted", "File > Edit > Undo", "1 <2> 3", "«<»", "<https://a.example/edit>",
    "<sam@example.com>", "<EOF>", "Dear <NAME>,", "<edit-box>", "READ <this>", "</>", "a</b>c",
    "<div block=\"2\">Hi</div>", "<div class=\"x\" id='y'>\n  <p>Hi</p>\n</div>", "the closing </u> tag"
  ]
  /// They look like the form and are not: other names, code, and pieces that do not end a text.
  static let lookalikes = [
    "<PENDING>", "<HEADING>", "Move <PENDING> to <DONE>.", "<Loading />", "<loc>https://a.example</loc>",
    "<LOC>x</LOC>", "<HEADING>Title</HEADING>", "<heading>Title</heading>", "if (SCORE>10)",
    "x < score && y > 2", "x <score && y", "if (DRAFTS>0 && LOCKS<4) show();", "0 < SCORE && SCORE > 2",
    "Array<Edit>", "Array<Edits> list", "<SCORE>10</SCORE>", "Send <DRAF> to the queue.", "<EXIT>",
    "Example <EDTI> is literal text.", "The <LOKC> token", "Display <SCOP> on the page.", "Press <exit>.",
    "Use <DRAFTS> for pending mail.", "if (LOCKED>0) return false;", "if (LOOKUPS>5) pause();",
    "Use </DRAF> here", "The </EDTI> token, and </D> too", "FILE>EDIT>UNDO", "EDIT>", "/DRAFT> x",
    "block=\"b2\">", "<div draft=\"2\">", "a <lock timeout=3> b", "<edit>x</edit> in lower case",
    "<EDIT THIS> and <DRAFT 2>", "WIDTH <EDITH", "a <e", "R&D &l &lt", "x<"
  ]
  static let ordinary = signs + lookalikes + elements.flatMap { name in
    ["<\(name)>x</\(name)>", "<\(name.uppercased())>x</\(name.uppercased())>", "Close it with </\(name)>",
     "Open it with <\(name) class=\"x\">", "<\(name)/>"]
  }

  /// HTML, code and signs come through, and on the way they never stop or go back.
  @Test func everythingElseWithABracketIsText() async throws {
    for text in Self.ordinary {
      let raw = "<DRAFT>\(text)</DRAFT>"
      #expect(try Base.resolver(base: nil).answer(in: raw).draft == text)
      let edit = "<SCOPE>b2</SCOPE><EDIT block=\"b2\">\(text)</EDIT>"
      #expect(try Base.resolver().answer(in: edit).draft.contains(text))
    }
    // Only these begin like one of the tags, so that there is something to wait for.
    let sentences = Self.elements.filter { "delrsu".contains($0.prefix(1)) }
      .map { "Put <\($0)>x</\($0)> here" }
    for text in Self.signs + Self.lookalikes + sentences {
      // Other tests wait for the clock meanwhile.
      await Task.yield()
      Self.expectSteady("<DRAFT>\(text)</DRAFT>", in: Base.resolver(base: nil), showing: text, lag: 10)
    }
    for text in Self.lookalikes {
      await Task.yield()
      Self.expectSteady(
        "<SCOPE>all</SCOPE><DRAFT>\(text)</DRAFT>", in: Base.resolver(), showing: text, lag: 10
      )
    }
  }

  /// Every character of `raw`: what is shown only grows, and never takes anything back. `lag`: how
  /// many characters of the draft may have come that are not on screen yet.
  static func expectSteady(
    _ raw: String, in resolver: CommandAnswerResolver, showing text: String, lag: Int? = nil
  ) {
    let start = raw.range(of: "<DRAFT>")?.upperBound ?? raw.startIndex
    var last: String?
    for end in raw.indices {
      switch resolver.preview(of: String(raw[...end])) {
      case .nothingNew: break
      case .draft: Issue.record("\(raw[...end]) shows the old draft")
      case .text(let partial):
        #expect(text.hasPrefix(partial.text), "\(raw[...end]) shows \(partial.text)")
        #expect(partial.text.count >= (last?.count ?? 0), "\(raw[...end])")
        last = partial.text
      }
      guard let lag, end >= start else { continue }
      let arrived = min(text.count, raw[start...end].count)
      #expect(arrived - (last?.count ?? 0) <= lag, "\(raw[...end])")
    }
    #expect(last == text)
  }

  @Test func escapedTagsAreText() throws {
    for tag in Self.tags {
      let text = "Write \(tag) here", raw = "<DRAFT>\(CommandPrompt.tags.escaping(text))</DRAFT>"
      #expect(raw.contains("&lt;"))
      #expect(try Base.resolver(base: nil).answer(in: raw).draft == text)
      Self.expectSteady(raw, in: Base.resolver(base: nil), showing: text)
    }
  }

  /// What the draft had before, the writer may repeat; what the user said, it may write.
  @Test func whatWasThereBeforeOrWasSaidIsText() throws {
    for text in ["See </DRAF>", "Close it with </EXIT>", "x <ED", "the end </LOC>"] {
      let raw = "<SCOPE>all</SCOPE><DRAFT>New: \(text)</DRAFT>"
      #expect(try Base.resolver(base: "Old: \(text)").answer(in: raw).draft == "New: \(text)")
      #expect((try? Base.resolver().answer(in: raw)) == nil)
    }
    let said = Base.resolver(base: nil, said: "end it with the closing exit tag")
    #expect(try said.answer(in: "<DRAFT>End it with </EXIT></DRAFT>").draft == "End it with </EXIT>")
    // Saying "look" does not make half a tag into text.
    let look = Base.resolver(base: nil, said: "make it look good")
    #expect((try? look.answer(in: "<DRAFT>Good</LOOK></DRAFT>")) == nil)
  }

  /// The start of a tag waits until it is known what it is, wherever the answer is cut.
  @Test func noPreviewShowsAPieceOfATag() async {
    let resolver = Base.resolver(base: "Oak\nRain\nRiver", said: "rewrite my note")
    // Many of them begin the same way: each beginning is looked at once.
    var arrived: Set<String> = []
    for piece in Self.tags + Self.brokenEnds {
      let isWhole = Self.tags.contains(piece)
      for raw in ["<SCOPE>all</SCOPE><DRAFT>New note\(piece)\(isWhole ? " Wind" : "")</DRAFT>"]
        + (isWhole ? ["<SCOPE>b2</SCOPE><EDIT block=\"b2\">New note \(piece) Wind</EDIT>"] : []) {
        guard let start = raw.range(of: "note")?.upperBound else { continue }
        for end in raw[start...].indices { arrived.insert(String(raw[...end])) }
      }
    }
    for (index, raw) in arrived.sorted().enumerated() {
      if index.isMultiple(of: 50) { await Task.yield() }
      let shown = resolver.partial(of: raw)?.text ?? ""
      #expect(!shown.contains("<"), "\(raw) shows \(shown)")
    }
  }

  /// An element ends only where its closing tag is written like its opening one. Until then a tag
  /// in another case is text that grows, and an answer that breaks off after it is not whole.
  @Test func closingTagInAnotherCaseIsNoEnd() throws {
    let first = Base.resolver(base: nil), later = Base.resolver(base: "Oak\nRain\nRiver")
    let texts = [
      "Use <draft>x</draft> and the rest broke off", "Use <edit>x</edit> and the rest broke off",
      "Use <draft>x</draft> in the document so everyone sees it.", "Use <edit>x</edit> in lower case",
      "Compare <draft>a</draft> and <draft>b</draft> carefully."
    ]
    for text in texts {
      let draft = "<READING>content</READING><DRAFT>" + text
      let edit = "<SCOPE draft=\"4\">b2</SCOPE><EDIT block=\"b2\">" + text
      #expect(throws: CommandAnswerResolver.Refusal.unusable) { try first.answer(in: draft) }
      #expect(throws: CommandAnswerResolver.Refusal.unusable) { try later.answer(in: edit) }
      Self.expectSteady(draft + "</DRAFT>", in: first, showing: text, lag: 10)
      #expect(try first.answer(in: draft + "</DRAFT>").draft == text)
      #expect(try later.answer(in: edit + "</EDIT>").draft == "Oak\n\(text)\nRiver")
      // Character by character, also in the middle of a draft.
      var shown = 0
      let raw = edit + "</EDIT>"
      for (index, end) in raw.indices.enumerated() {
        let arrived = min(text.count, index + 1 - (raw.count - text.count - 7))
        guard arrived > 10 else { continue }
        let count = later.partial(of: String(raw[...end]))?.text.count ?? 0
        #expect(count >= shown && count >= arrived - 10 + "Oak\n\nRiver".count, "\(raw[...end])")
        shown = count
      }
    }
    // One in the wrong case is no end either, and the answer is asked for once more.
    for raw in ["<DRAFT>All new.</draft>", "<draft>All new.</DRAFT>"] {
      #expect(throws: CommandAnswerResolver.Refusal.unusable) { try first.answer(in: raw) }
      #expect(first.forSecondTry(after: .unusable, to: raw) != nil)
    }
    #expect(try first.answer(in: "<draft>All new.</draft>").draft == "All new.")
    #expect((try? first.answer(in: "<draft>All new.</draft> And more.</draft>")) == nil)
    // After the end, and in an answer without tags, only one in the same case is one too many.
    #expect(try first.answer(in: "<DRAFT>All new.</DRAFT></draft>").draft == "All new.")
    #expect((try? first.answer(in: "<DRAFT>All new.</DRAFT></DRAFT>")) == nil)
    let plain = "Put </draft> after the text and </edit> after the change."
    #expect(try first.answer(in: plain).draft == plain)
  }

  /// A rule with a slip in its tag is no rule. What the user said still holds.
  @Test func misspeltScopeDoesNotOpenWhatTheUserProtected() {
    let resolver = Base.resolver(said: "fix the second line, leave the rest alone")
    for raw in ["<SCOP>2</SCOP><DRAFT>All new.</DRAFT>", "<SCPOE>2</SCOPE><DRAFT>All new.</DRAFT>",
                "<SCOPE>b2</SCOP><DRAFT>All new.</DRAFT>"] {
      #expect((try? resolver.answer(in: raw)) == nil, "\(raw)")
      #expect(resolver.partial(of: raw) == nil, "\(raw)")
    }
  }
}

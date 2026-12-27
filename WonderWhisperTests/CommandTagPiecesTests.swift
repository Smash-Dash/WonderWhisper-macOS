import Foundation
import Testing
@testable import WonderWhisper

/// What is a mistake in the form of an answer, and what is text with a `<` in it.
struct CommandTagPiecesTests {
  private typealias Base = CommandAnswerResolverTests

  static let tags = CommandTagPieces.names.flatMap { ["<\($0)>", "</\($0)>"] }
    + ["<EDIT block=\"b2\">", "<EDIT after=\"b1\">", "<LOCK block=\"b2\"/>", "<SCOPE draft=\"4\">"]

  /// Every tag with one letter lost, doubled or swapped with its neighbour, and cut at either end
  /// for as long as three letters of its name are left.
  static let broken: [String] = {
    var all: Set<String> = Set(tags + tags.map { $0.lowercased() })
    for tag in tags {
      let letters = Array(tag)
      let name = letters.indices.filter { letters[$0].isUppercase }
      for index in letters.indices {
        // Without its `>` it is the piece before it.
        var lost = letters
        lost.remove(at: index)
        all.insert(String(lost))
        var doubled = letters
        doubled.insert(letters[index], at: index)
        all.insert(String(doubled))
        if index > 0 {
          var swapped = letters
          swapped.swapAt(index - 1, index)
          all.insert(String(swapped))
        }
        if index >= name[2] { all.insert(String(letters[...index])) }
        if index <= name[name.count - 3], tag.hasSuffix(">") { all.insert(String(letters[index...])) }
      }
    }
    return all.sorted()
  }()

  @Test func noPieceOfATagIsText() {
    let first = Base.resolver(base: nil), later = Base.resolver()
    for piece in Self.broken {
      for text in ["Clean \(piece) text", "Clean text\(piece)", "\(piece) Clean text", "a\n\(piece)\nb"] {
        for raw in ["<DRAFT>\(text)</DRAFT>", text] {
          #expect((try? first.answer(in: raw)) == nil, "\(raw)")
        }
        for raw in ["<SCOPE>all</SCOPE><DRAFT>\(text)</DRAFT>",
                    "<SCOPE draft=\"4\">b2</SCOPE><EDIT block=\"b2\">\(text)</EDIT>"] {
          #expect((try? later.answer(in: raw)) == nil, "\(raw)")
        }
      }
    }
  }

  /// Short pieces count at the end, where a tag was broken off, or as a closing one of their own.
  @Test func shortPiecesAtTheEndAreNoText() {
    for piece in ["<ED", "<SC", "</E", "</D", "</", "<L", "</ED", "</lo", "<rea", "</D>", "</ED>",
                  "<", "<<"] {
      let raw = "<DRAFT>Clean text\(piece)</DRAFT>"
      #expect((try? Base.resolver(base: nil).answer(in: raw)) == nil, "\(raw)")
    }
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
  static let ordinary = signs + elements.flatMap { name in
    ["<\(name)>x</\(name)>", "<\(name.uppercased())>x</\(name.uppercased())>", "Close it with </\(name)>",
     "Open it with <\(name) class=\"x\">", "<\(name)/>"]
  }

  /// HTML, code and signs come through, and on the way they never go back to the old draft.
  @Test func everythingElseWithABracketIsText() throws {
    for text in Self.ordinary + ["<heading>Title</heading>"] {
      let raw = "<DRAFT>\(text)</DRAFT>"
      #expect(try Base.resolver(base: nil).answer(in: raw).draft == text)
      let edit = "<SCOPE>b2</SCOPE><EDIT block=\"b2\">\(text)</EDIT>"
      #expect(try Base.resolver().answer(in: edit).draft.contains(text))
    }
    for text in Self.signs + Self.elements.map({ "Put <\($0)>x</\($0)> here" }) {
      Self.expectSteady("<DRAFT>\(text)</DRAFT>", in: Base.resolver(base: nil), showing: text)
    }
  }

  /// Every character of `raw`: what is shown only grows, and never takes anything back.
  static func expectSteady(_ raw: String, in resolver: CommandAnswerResolver, showing text: String) {
    var last: String?
    for end in raw.indices {
      switch resolver.preview(of: String(raw[...end])) {
      case .nothingNew: break
      case .draft: #expect(last == nil, "\(raw[...end])")
      case .text(let partial):
        #expect(text.hasPrefix(partial.text), "\(raw[...end]) shows \(partial.text)")
        #expect(partial.text.count >= (last?.count ?? 0), "\(raw[...end])")
        last = partial.text
      }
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
    for text in ["Use </DRAF> here", "a <lock timeout=3> b", "<EXIT>", "see <LOC>", "FILE>EDIT>UNDO", "x</",
                 "<div draft=\"2\">", "<loc>https://a.example</loc>", "<block>"] {
      let raw = "<SCOPE>all</SCOPE><DRAFT>New: \(text)</DRAFT>"
      #expect(try Base.resolver(base: "Old: \(text)").answer(in: raw).draft == "New: \(text)")
    }
    let said = Base.resolver(base: nil, said: "press exit in angle brackets, then open a block tag")
    for text in ["Press <exit>.", "Press <EXIT>.", "Then <block>."] {
      #expect(try said.answer(in: "<DRAFT>\(text)</DRAFT>").draft == text)
      #expect((try? Base.resolver(base: nil).answer(in: "<DRAFT>\(text)</DRAFT>")) == nil)
    }
    // Saying "look" does not make half a tag into text.
    let look = Base.resolver(base: nil, said: "make it look good")
    #expect((try? look.answer(in: "<DRAFT>Good</LOOK></DRAFT>")) == nil)
  }

  /// The start of a tag waits until it is known what it is, wherever the answer is cut.
  @Test func noPreviewShowsAPieceOfATag() {
    let resolver = Base.resolver(base: "Oak\nRain\nRiver", said: "rewrite my note")
    for piece in Self.broken where piece.contains("<") {
      // `less than <` may be the end of a text, `text<` may not.
      let gap = piece.hasPrefix("<</") ? "" : " "
      for raw in ["<SCOPE>all</SCOPE><DRAFT>New note\(gap)\(piece) Wind</DRAFT>",
                  "<SCOPE>b2</SCOPE><EDIT block=\"b2\">New note\(piece)</EDIT>"] {
        // Of the text only the piece matters, and what comes right after it.
        guard let start = raw.range(of: "note")?.upperBound else { continue }
        for end in raw[start...].indices.prefix(piece.count + 2) {
          let shown = resolver.partial(of: String(raw[...end]))?.text ?? ""
          #expect(!shown.contains("<"), "\(raw[...end]) shows \(shown)")
        }
      }
    }
  }

  /// A misspelt tag around the text is a rule nobody can read.
  @Test func misspeltRulesAreNotPassedOver() {
    let resolver = Base.resolver(said: "shorter, don't change the plan")
    for raw in ["<SCOP>2</SCOP><DRAFT>All new.</DRAFT>", "<SCPOE>2</SCOPE><DRAFT>All new.</DRAFT>",
                "<SCOPE>b2</SCOPE><EDIT block=\"b2\">X</EDIT><EDTI block=\"b3\">Y</EDTI>",
                "<SCOPE>b2</SCOPE><EDIT block=\"b2\">X</EDIT><LOK>The plan</LOK>"] {
      #expect(throws: CommandAnswerResolver.Refusal.unusable, "\(raw)") { try resolver.answer(in: raw) }
      #expect(resolver.partial(of: raw) == nil, "\(raw)")
    }
  }
}

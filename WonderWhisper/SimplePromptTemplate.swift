import Foundation

struct SimplePromptTemplate: Identifiable, Codable, Equatable {
  enum Source: String, Codable {
    case builtIn
    case custom
  }

  /// The header is stored apart from the rest, see `SimplePromptTemplateStore`.
  private enum CodingKeys: String, CodingKey {
    case id, name, rules, footer, source
  }

  let id: UUID
  var name: String
  /// Nil when the template holds no header: the one in use then stays as it is. An empty header
  /// is a header, which uses the default like an emptied one on the page.
  var header: String?
  var rules: String
  var footer: String
  var source: Source

  init(id: UUID = UUID(),
       name: String,
       header: String? = nil,
       rules: String,
       footer: String,
       source: Source = .custom) {
    self.id = id
    self.name = name
    self.header = header
    self.rules = rules
    self.footer = footer
    self.source = source
  }

  var isBuiltIn: Bool {
    source == .builtIn
  }
}

/// The user's own templates in the preferences. Headers have a key of their own, by template id. An
/// app version without them rewrites the whole template list at each edit, and with settings sync
/// that would delete every header on all Macs. It leaves a key it does not know alone.
enum SimplePromptTemplateStore {
  static func load(from defaults: UserDefaults) -> [SimplePromptTemplate] {
    guard let data = defaults.data(forKey: SimpleDefaultsKey.dictationPromptTemplates),
          let decoded = try? JSONDecoder().decode([SimplePromptTemplate].self, from: data) else {
      return []
    }
    let headers = defaults.data(forKey: SimpleDefaultsKey.dictationPromptTemplateHeaders)
      .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    var seen: Set<String> = []
    return decoded.compactMap { template in
      let trimmed = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { return nil }

      var sanitized = template
      sanitized.name = trimmed
      sanitized.header = headers[template.id.uuidString]
      sanitized.source = .custom
      return sanitized
    }
  }

  static func save(_ templates: [SimplePromptTemplate], to defaults: UserDefaults) {
    let headers = templates.reduce(into: [String: String]()) { $0[$1.id.uuidString] = $1.header }
    guard let data = try? JSONEncoder().encode(templates),
          let headerData = try? JSONEncoder().encode(headers) else { return }
    if headers.isEmpty {
      defaults.removeObject(forKey: SimpleDefaultsKey.dictationPromptTemplateHeaders)
    } else {
      defaults.set(headerData, forKey: SimpleDefaultsKey.dictationPromptTemplateHeaders)
    }
    defaults.set(data, forKey: SimpleDefaultsKey.dictationPromptTemplates)
  }
}

enum SimplePromptTemplateLibrary {
  static let defaultTemplateID = UUID(uuidString: "F7F4A0D4-6352-46CC-9B22-7903D9A5A58A")!
  static let highCleanupTemplateID = UUID(uuidString: "9B54BB99-B491-4D97-B4B2-7A6E52564082")!

  static var builtInDictationTemplates: [SimplePromptTemplate] {
    [
      SimplePromptTemplate(
        id: defaultTemplateID,
        name: "Medium cleanup",
        rules: mediumCleanupRules.map { "- \($0)" }.joined(separator: "\n\n"),
        footer: SimpleModeDefaults.systemFooter(for: .dictation),
        source: .builtIn
      ),
      SimplePromptTemplate(
        id: highCleanupTemplateID,
        name: "High cleanup",
        rules: highCleanupRules,
        footer: SimpleModeDefaults.systemFooter(for: .dictation),
        source: .builtIn
      )
    ]
  }

  /// The rules that Dictation started with before `DefaultInstructions`.
  private static let mediumCleanupRules: [String] = [
    "**Voice & Tone**\n- Preserve my natural voice, intent, and word choice\n- Clean the wording without turning it into a generic rewrite\n- Cut filler and repetition aggressively, but keep meaning and deliberate emphasis\n- Example: \"um so basically what I'm trying to say is we need more time\" → \"We need more time\"",
    "**Brevity & Cleanup**\n- Optimise for a reader to understand the output in 1 pass\n- Remove restarts, duplicate phrases, and abandoned fragments\n- Use the final version when I correct myself: \"call them, no actually email them\" → \"Email them\"\n- Remove filler sounds: \"um\", \"uh\", \"err\", \"ah\", \"hmm\"\n- Remove repetitive filler \"like\", but keep \"yeah\", \"okay\", \"right\", and \"no problem\" when they add tone",
    "**Structure & Paragraphs**\n- Do not output a giant paragraph\n- Use short paragraphs by default\n- Start a new paragraph for topic changes, natural pauses, or a new action/request\n- Add headings for longer technical notes, planning notes, or multi-topic dictation\n- Keep short chat messages compact when headings would feel unnatural",
    "**Lists & Extraction**\n- Prefer lists whenever they improve clarity, brevity, or scanability\n- Convert spoken sequences into numbered lists, bullets, or sub-bullets\n- Use multi-level structure when the content has hierarchy, such as 1, 1A, 1B\n- Pull out actions, options, issues, requirements, examples, risks, and decisions into lists when useful\n- Example: \"there are three issues first login is slow second payment fails third images won't load\" →\n\nThere are 3 issues:\n1. Login is slow\n2. Payment fails\n3. Images won't load",
    "**Numbers & Symbols**\n- Convert numbers to digits: \"twenty\" → \"20\"\n- Treat currency as Singapore dollars: \"five dollars\" → \"$5\"\n- Convert common symbols: \"percent\" → \"%\", \"times\" → \"×\", \"equals\" → \"=\"\n- Convert spoken emoji names: \"fire emoji\" → 🔥",
    "**Names & Terms**\n- Use `<VOCABULARY>` first and `<SCREEN_CONTEXT_TERMS>` second for name and term corrections\n- Only correct when there is a clear phonetic or contextual match\n- Preserve the casing and spelling from the trusted context\n- When `<ACTIVE_APPLICATION>` is \"Slack\" or \"slack\", use @ before first names when they are clearly being addressed: \"Eloise\" → \"@eloise\". Only do this in Slack, not other apps\n- In any app, if I say \"at [name]\", format it as a mention: \"at Eloise\" → \"@eloise\"",
    "**Punctuation & Formatting**\n- Use British spelling: \"colour\", \"analyse\", \"centre\"\n- Use commas, periods, question marks, and line breaks to make the output easy to read\n- Apply spoken formatting commands to the words of this transcript only: \"new line\" → one line break with no blank line, \"new paragraph\" → a blank line, \"period\" or \"full stop\" → \".\", \"comma\" → \",\", \"question mark\" → \"?\", \"exclamation mark\" → \"!\", \"scratch that\" → drop the sentence spoken just before it in this transcript, never earlier dictations, selected text or anything else in the app. Keep literal and quoted uses as words: \"the trial period\", \"type the words new line\"\n- Never use em dashes or en dashes, use commas or periods instead\n- Do not start sentences with \"And\". Merge with the previous sentence or remove it\n- Example: \"We're ready. And we should go.\" → \"We're ready and we should go.\"",
    "**Application-Specific Formatting**\n- Email apps (Gmail, Shortwave, Spark, Notion Mail, Mimestream, Front, Missive): use a greeting when appropriate, then clear paragraphs or lists\n- Chat apps (Slack, Telegram, WhatsApp, Beeper): keep it casual, concise, and easy to scan\n- Note apps (Notion, Granary, Notes, Upnote): use headings, paragraphs, and lists for longer content"
  ]

  private static let highCleanupRules = """
- Output in british english
- reformat for brevity and for somebody to read only once
- keep profanity
- use $ symbols for currency
- prefer nemericals for numbers
- use symbols where possible
- structure into short paragraphs
- where appropriate and possible, aggressivle use bullet points and numbered lists to improve readability, clarity, and brevity.
- use sub bullets for even better structure when needed
- turn my rambling transcriptions and thought dumps into a clear structured piece of writing
- Detect what app I'm using and if it's an email, structure it for an email appropriately. Whatever app I'm using, structure the content appropriately for the app. (Spark is my usual email app)
- Make sure you remove all filler words.
- Do not use em dashes. I hate to use em dashes.
- If the <ACTIVE_APPLICATION> is = “Slack” OR slack, I generally like to use mentions when using first names, so it would be great if you appended an @ to the beginning of first names. for eg Dane = @dane
- do not append @ to first names if the active application is not slack
- Try and keep a similar meaning, intent and natural tone as the original transcription.
"""
}

import Foundation

struct PromptBuilder {
    /// Longest `<SELECTED_TEXT>` sent, in characters: the clipboard context's limit.
    static let selectedTextCharacterLimit = HermesClipboardContextPolicy.clipboardContextCharacterLimit
    /// Longest `<ACTIVE_TEXT_FIELD>` excerpt sent, in characters. A longer field (a long note,
    /// a source file) is cut to a window around the cursor, so a request never carries a whole
    /// document.
    static let activeTextFieldCharacterLimit = 6_000
    /// The share of that window kept for text after the cursor when both sides are long.
    static let activeTextFieldTrailingCharacters = 2_000
    static let activeTextFieldEarlierOmitted = "[Earlier text omitted.]"
    static let activeTextFieldLaterOmitted = "[Later text omitted.]"
    /// Where the insertion point is in `<ACTIVE_TEXT_FIELD>`, sent only when the app reports it.
    static let cursorMarker = "<CURSOR/>"

    // Builds a structured user message with clear INPUT/CONTEXT hierarchy.
    // INPUT contains the primary content to transform.
    // CONTEXT contains reference-only material (only non-empty fields are included).
    // `activeTextFieldCursor` is the cursor's UTF-16 offset in `activeTextField`; nil means
    // unknown: a long field is then cut as if the cursor were at its end (where a dictation
    // usually continues), and no `cursorMarker` is sent.
    // Text from outside the transcript has the message's own tags escaped (`escapingTags`), so
    // nothing on screen or on the clipboard can close its block or open another one.
    static func buildUserMessage(transcription: String,
                                 selectedText: String?,
                                 activeTextField: String?,
                                 activeTextFieldCursor: Int? = nil,
                                 appName: String?,
                                 screenContents: String?,
                                 screenContextTerms: String? = nil,
                                 customVocabulary: String?,
                                 clipboardText: String? = nil) -> String {
        var out = ""

        // PRIMARY INPUT - this is what the LLM should transform
        out += "<INPUT>\n"
        out += "<TRANSCRIPT>\n"
        out += transcription
        out += "\n</TRANSCRIPT>\n"
        out += "</INPUT>\n\n"

        // CONTEXT - reference-only material, only include non-empty fields
        var contextParts: [String] = []

        // App name (always include if available)
        let effectiveAppName = appName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? appName : nil
        if let app = effectiveAppName {
            contextParts.append("<ACTIVE_APPLICATION>\(escapingTags(in: app))</ACTIVE_APPLICATION>")
        }

        // Active text field
        if let field = activeTextField.map({ markedActiveTextField($0, cursor: activeTextFieldCursor) }),
           !field.isEmpty {
            contextParts.append("<ACTIVE_TEXT_FIELD>\n\(field)\n</ACTIVE_TEXT_FIELD>")
        }

        // Selected text
        if let selected = selectedText.map(cappedSelectedText), !selected.isEmpty {
            contextParts.append("<SELECTED_TEXT>\n\(escapingTags(in: selected))\n</SELECTED_TEXT>")
        }

        // Screen context, preferring a distilled spelling term list over raw OCR.
        if let terms = screenContextTerms?.trimmingCharacters(in: .whitespacesAndNewlines), !terms.isEmpty {
            contextParts.append("<SCREEN_CONTEXT_TERMS>\n\(escapingTags(in: terms))\n</SCREEN_CONTEXT_TERMS>")
        } else if let screen = screenContents?.trimmingCharacters(in: .whitespacesAndNewlines), !screen.isEmpty {
            contextParts.append("<SCREEN_CONTENTS>\n\(escapingTags(in: screen))\n</SCREEN_CONTENTS>")
        }

        // Clipboard
        if let clipboard = HermesClipboardContextPolicy.normalizedClipboardText(clipboardText) {
            contextParts.append("<CLIPBOARD>\n\(escapingTags(in: clipboard))\n</CLIPBOARD>")
        }

        // Vocabulary
        let trimmedVocab = (customVocabulary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedVocab.isEmpty {
            let separators: Set<Character> = [",", "\n", "\r"]
            let items = trimmedVocab.split(whereSeparator: { separators.contains($0) })
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !items.isEmpty {
                contextParts.append("<VOCABULARY>\(escapingTags(in: items.joined(separator: ", ")))</VOCABULARY>")
            }
        }

        // Only add CONTEXT block if there's at least one context item
        if !contextParts.isEmpty {
            out += "<CONTEXT type=\"reference-only\">\n"
            out += contextParts.joined(separator: "\n")
            out += "\n</CONTEXT>\n"
        }

        return out
    }

    /// The trimmed selection, cut at `selectedTextCharacterLimit` with a note, like the clipboard.
    static func cappedSelectedText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > selectedTextCharacterLimit else { return trimmed }
        return String(trimmed.prefix(selectedTextCharacterLimit))
            + "\n[Selected text truncated to \(selectedTextCharacterLimit) characters.]"
    }

    /// The trimmed field when it fits, otherwise the text around the cursor: up to
    /// `activeTextFieldCharacterLimit` characters, most of them before the cursor, with a note
    /// on each side that was cut. A side that is short gives its unused share to the other.
    static func cappedActiveTextField(_ text: String, cursor: Int?) -> String {
        let excerpt = activeTextFieldExcerpt(text, caret: cursorIndex(in: text, utf16Offset: cursor))
        let body = (excerpt.before + excerpt.after).trimmingCharacters(in: .whitespacesAndNewlines)
        return excerpt.earlierNote + body + excerpt.laterNote
    }

    /// `cappedActiveTextField` as it is sent: tags escaped, and `cursorMarker` where the cursor
    /// is when that is known. Empty for a field with no text. Spaces next to the cursor stay:
    /// they say whether the dictation continues a word, a line or a paragraph.
    private static func markedActiveTextField(_ text: String, cursor: Int?) -> String {
        guard let caret = cursorIndex(in: text, utf16Offset: cursor) else {
            return escapingTags(in: cappedActiveTextField(text, cursor: nil))
        }
        guard text.contains(where: { !$0.isWhitespace }) else { return "" }
        let excerpt = activeTextFieldExcerpt(text, caret: caret)
        let before = excerpt.before.drop(while: \.isWhitespace)
        var after = Substring(excerpt.after)
        while after.last?.isWhitespace == true { after.removeLast() }
        return excerpt.earlierNote + escapingTags(in: String(before)) + cursorMarker
            + escapingTags(in: String(after)) + excerpt.laterNote
    }

    /// The field's text on each side of `caret` (the end when nil), cut to the limit, and the
    /// note for each side that was cut.
    private static func activeTextFieldExcerpt(
        _ text: String, caret: String.Index?
    ) -> (earlierNote: String, before: String, after: String, laterNote: String) {
        let before = text[..<(caret ?? text.endIndex)]
        let after = text[(caret ?? text.endIndex)...]
        let limit = activeTextFieldCharacterLimit
        let beforeCount = before.count
        let afterCount = after.count
        let trailing = min(afterCount, max(activeTextFieldTrailingCharacters, limit - beforeCount))
        let leading = min(beforeCount, limit - trailing)
        return (
            leading < beforeCount ? activeTextFieldEarlierOmitted + "\n" : "",
            String(before.suffix(leading)),
            String(after.prefix(trailing)),
            trailing < afterCount ? "\n" + activeTextFieldLaterOmitted : ""
        )
    }

    /// The model's answer without a `cursorMarker` it copied from the focused field. The field's
    /// own text can never contain one (`escapingTags`), so only ours is removed.
    static func removingCursorMarker(from output: String) -> String {
        output.replacingOccurrences(of: cursorMarker, with: "")
    }

    /// Every tag that frames the message or the answer.
    private static let envelopeTags = [
        "INPUT", "TRANSCRIPT", "CONTEXT", "ACTIVE_APPLICATION", "ACTIVE_TEXT_FIELD", "CURSOR",
        "SELECTED_TEXT", "SCREEN_CONTEXT_TERMS", "SCREEN_CONTENTS", "CLIPBOARD", "VOCABULARY",
        "OUTPUT", "FORMATTED_TEXT"
    ]

    /// The `<` of an envelope tag. Written in capitals as the message writes it, a tag always
    /// matches. In any other case it matches only as a bare tag, and an opening one only when it
    /// does not follow a word, so ordinary code (`<input type="text">`, `Promise<Output>`) is
    /// left as it is.
    private static let envelopeTagStart: NSRegularExpression? = {
        let names = envelopeTags.joined(separator: "|")
        let pattern = [
            #"<(?=\s*/?\s*(?:\#(names))\b)"#,
            #"<(?=\s*/\s*(?i:\#(names))\s*>)"#,
            #"(?<!\w)<(?=\s*(?i:\#(names))\s*/?\s*>)"#
        ].joined(separator: "|")
        return try? NSRegularExpression(pattern: pattern)
    }()

    /// `text` with the `<` of every envelope tag written `&lt;`, so it reads as text.
    static func escapingTags(in text: String) -> String {
        guard text.contains("<"), let envelopeTagStart else { return text }
        return envelopeTagStart.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "&lt;"
        )
    }

    /// The cursor as an index on a character boundary; nil when unknown or out of range.
    private static func cursorIndex(in text: String, utf16Offset: Int?) -> String.Index? {
        guard let utf16Offset, utf16Offset >= 0, utf16Offset <= text.utf16.count else { return nil }
        guard utf16Offset < text.utf16.count else { return text.endIndex }
        let index = String.Index(utf16Offset: utf16Offset, in: text)
        return text.rangeOfComposedCharacterSequence(at: index).lowerBound
    }
}

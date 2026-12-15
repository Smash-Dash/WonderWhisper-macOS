import Foundation

enum HistoryCaptureOutcome: String, Codable {
    case transcriptionFailed
    case silent
    case cleared
}

struct HistoryEntry: Identifiable, Codable, Hashable {
    let id: UUID
    var date: Date
    var appName: String?
    var bundleID: String?
    var transcript: String
    var output: String
    // Only store filenames in JSON; resolve to URLs via HistoryStore
    var audioFilename: String?
    // Additional context
    var screenContext: String?
    // How screen context was captured: "AX", "Image-Window", "Image-Display"
    var screenContextMethod: String?
    var screenImageFilename: String?
    var screenImageMimeType: String?
    var screenImageWidth: Int?
    var screenImageHeight: Int?
    var selectedText: String?
    var activeTextField: String?
    // LLM prompts captured at time of processing (for transparency)
    var llmSystemMessage: String?
    var llmUserMessage: String?
    // Models
    var transcriptionModel: String?
    var llmModel: String?
    // Performance (seconds)
    var transcriptionSeconds: Double?
    var llmSeconds: Double?
    var totalSeconds: Double?
    /// The prompt that processed the recording (dictation or command). Nil for entries made
    /// before it was recorded, and for agent turns.
    var promptID: UUID? = nil

    /// Absent on older entries and ordinary successes.
    var captureOutcome: HistoryCaptureOutcome? = nil

    enum Kind {
        case dictation
        case command
    }

    /// Command entries are the ones the command prompt processed; everything else is a
    /// dictation.
    var kind: Kind {
        promptID == SimplePromptKind.command.promptID ? .command : .dictation
    }
}

extension HistoryEntry {
    /// HistoryStore.entries is local, with new recordings and reprocessed entries first.
    static func lastPaste(in entries: [HistoryEntry], rules: String) -> (text: String, skipped: Bool)? {
        for (index, entry) in entries.enumerated() where entry.captureOutcome == nil {
            guard !entry.isBlank else { continue }
            if !entry.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || entry.output.contains(where: \.isNewline) {
                return (entry.output, index != 0)
            }
            // Older versions saved a spoken erasure as an empty output with a transcript.
            guard DeterministicDictationFormatter.format(entry.transcript) != "" else { continue }
            let text = TextReplacement.forInsertion(entry.transcript, rules: rules)
            if !text.isEmpty { return (text, index != 0) }
        }
        return nil
    }
}

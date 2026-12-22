import Foundation
import AppKit

/// Notices copied text and when it was copied. macOS has no change notification, so the
/// pasteboard's change count is polled: a copy is only known to have happened between the last
/// look that saw the old count and the look that saw the new one.
actor ClipboardContextMonitor {
    struct Contents: Sendable {
        var changeCount: Int
        var text: String?
    }

    /// The pasteboard's contents, or nil when its change count is still the given one (the text
    /// is not read then) or it could not be read.
    typealias Reader = @Sendable (_ knownChangeCount: Int?) async -> Contents?

    private struct Capture {
        var text: String
        /// When the copy was noticed.
        var noticedAt: Date
        /// The last look that did not see it yet: the copy is no older than this.
        var notBefore: Date
    }

    private static let activePollingIntervalNanoseconds: UInt64 = 1_000_000_000

    /// The newest change count seen and when it was last seen. Nil until the first look, which
    /// only sets it: text already on the pasteboard then could be of any age.
    private var baseline: (changeCount: Int, seenAt: Date)?
    private var capture: Capture?
    private var monitorTask: Task<Void, Never>?
    private let maximumRetentionWindow: TimeInterval?
    private var isMonitoringEnabled: Bool
    private let read: Reader

    init(
        maximumRetentionWindow: TimeInterval? = nil,
        startsEnabled: Bool = true,
        read: @escaping Reader = ClipboardContextMonitor.readGeneralPasteboard
    ) {
        self.maximumRetentionWindow = maximumRetentionWindow
        self.isMonitoringEnabled = startsEnabled
        self.read = read
    }

    deinit {
        monitorTask?.cancel()
    }

    /// Polls the pasteboard only while enabled.
    func setMonitoringEnabled(_ enabled: Bool) async {
        defer { startMonitorIfNeeded() }
        guard isMonitoringEnabled != enabled else { return }
        isMonitoringEnabled = enabled
        baseline = nil
        capture = nil
        if enabled { await look(at: Date()) }
    }

    func refreshSnapshot(capturedAt: Date = Date(), matchingChangeCount: Int? = nil) async {
        startMonitorIfNeeded()
        await look(at: capturedAt, matchingChangeCount: matchingChangeCount)
    }

    func consumeClipboardIfRecent(referenceDate: Date, window: TimeInterval) async -> String? {
        guard let snapshot = clipboardSnapshotIfRecent(referenceDate: referenceDate, window: window) else {
            return nil
        }
        capture = nil
        return snapshot.text
    }

    func peekClipboardSnapshotIfRecent(referenceDate: Date,
                                       window: TimeInterval) async -> (text: String, copiedAt: Date)? {
        clipboardSnapshotIfRecent(referenceDate: referenceDate, window: window)
    }

    /// The copied text when it was copied before `referenceDate` (the recording start) and at
    /// most `window` earlier. A copy made just before the start is often noticed just after it,
    /// so only one that cannot have happened before the start is left out; it stays for the
    /// next recording.
    private func clipboardSnapshotIfRecent(referenceDate: Date,
                                           window: TimeInterval) -> (text: String, copiedAt: Date)? {
        guard let capture else { return nil }
        guard referenceDate.timeIntervalSince(capture.noticedAt) <= window else {
            self.capture = nil
            return nil
        }
        guard capture.notBefore.isOnOrBefore(referenceDate) else { return nil }
        return (capture.text, min(capture.noticedAt, referenceDate))
    }

    func clear() {
        capture = nil
    }

    private func startMonitorIfNeeded() {
        guard monitorTask == nil, isMonitoringEnabled else { return }
        monitorTask = Task { [weak self] in
            await self?.runMonitor()
        }
    }

    private func runMonitor() async {
        // Disabling ends the loop; enabling starts a new one.
        defer { monitorTask = nil }
        await look(at: Date())
        while !Task.isCancelled, isMonitoringEnabled {
            try? await Task.sleep(nanoseconds: Self.activePollingIntervalNanoseconds)
            expireStaleCapture(referenceDate: Date())
            guard isMonitoringEnabled else { break }
            await look(at: Date())
        }
    }

    /// Reads the pasteboard once. `date` is when the look began, so a copy made while it runs
    /// is never taken for an older one. With `matchingChangeCount`, a pasteboard that has moved
    /// on from that count is left for the next look.
    private func look(at date: Date, matchingChangeCount: Int? = nil) async {
        let contents = await read(baseline?.changeCount)
        guard let previous = baseline else {
            if let contents { baseline = (contents.changeCount, date) }
            return
        }
        // Another look may have finished while this one was reading.
        guard let contents, contents.changeCount != previous.changeCount else {
            baseline = (previous.changeCount, max(previous.seenAt, date))
            expireStaleCapture(referenceDate: date)
            return
        }
        if let matchingChangeCount, contents.changeCount != matchingChangeCount { return }
        baseline = (contents.changeCount, date)
        let text = contents.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        capture = text.isEmpty
            ? nil : Capture(text: text, noticedAt: date, notBefore: previous.seenAt)
    }

    /// The count and the text are read together, so the text always belongs to the count.
    static let readGeneralPasteboard: Reader = { knownChangeCount in
        await MainActor.run {
            do {
                let count = try ObjCExceptionHandler.catchException {
                    NSPasteboard.general.changeCount as NSNumber
                }
                guard let changeCount = (count as? NSNumber)?.intValue,
                      changeCount != knownChangeCount else { return nil }
                let text = try? ObjCExceptionHandler.catchException {
                    NSPasteboard.general.string(forType: .string) as NSString?
                }
                return Contents(changeCount: changeCount, text: text as? String)
            } catch {
                return nil
            }
        }
    }

    private func expireStaleCapture(referenceDate: Date) {
        guard let maximumRetentionWindow, let capture,
              referenceDate.timeIntervalSince(capture.noticedAt) > maximumRetentionWindow else {
            return
        }
        self.capture = nil
    }
}

enum HermesClipboardContextPolicy {
    static let minimumRetentionWindow: TimeInterval = 1
    static let maximumRetentionWindow: TimeInterval = 600
    static let defaultRetentionWindow: TimeInterval = 20
    static let retentionWindow: TimeInterval = defaultRetentionWindow

    static func clampedRetentionWindow(_ seconds: TimeInterval) -> TimeInterval {
        min(max(seconds, minimumRetentionWindow), maximumRetentionWindow)
    }

    static func contextText(_ text: String?,
                            copiedAt: Date,
                            recordingStartedAt: Date,
                            requestSentAt _: Date? = nil,
                            retentionWindow: TimeInterval = retentionWindow) -> String? {
        let ageAtRecordingStart = recordingStartedAt.timeIntervalSince(copiedAt)
        guard ageAtRecordingStart >= 0,
              ageAtRecordingStart <= retentionWindow,
              let recentText = text?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return nil
        }
        return normalizedClipboardText(recentText)
    }

    static let clipboardContextHeader = "Last copied text attached as clipboard context:"
    static let clipboardContextCharacterLimit = 12_000

    /// The message text with recently copied text appended under a header (Beeper sends).
    static func enrichedInputText(input: String, clipboardText: String?) -> String {
        var sections = [input]
        if let clipboardContext = normalizedClipboardText(clipboardText) {
            sections.append("\(clipboardContextHeader)\n\(clipboardContext)")
        }
        return sections.joined(separator: "\n\n")
    }

    static func normalizedClipboardText(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count > clipboardContextCharacterLimit else { return trimmed }

        let limitIndex = trimmed.index(
            trimmed.startIndex,
            offsetBy: clipboardContextCharacterLimit
        )
        return String(trimmed[..<limitIndex])
            + "\n[Clipboard text truncated to \(clipboardContextCharacterLimit) characters.]"
    }
}

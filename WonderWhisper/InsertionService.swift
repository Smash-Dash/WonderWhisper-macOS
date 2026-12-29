import Foundation
import AppKit
import Carbon.HIToolbox

/// What `DictationController` needs from text insertion; tests substitute a recorder of calls.
protocol DictationTextInserting: AnyObject {
    var useAXInsertion: Bool { get set }
    /// Returns how the text was handed over, for the dictation timing line.
    @discardableResult
    func insert(_ text: String, targetProcessIdentifier: pid_t?) -> DictationPasteMethod
    /// Does the slow parts of a paste ahead of it, while the user is still talking. It may
    /// block, so it is called off the dictation's critical path; skipping it changes nothing
    /// but the paste's speed.
    func prepareInsertion(targetBundleIdentifier: String?)
    /// Releases whatever `prepareInsertion` kept, when no paste will use it.
    func discardPreparedInsertion()
}

extension DictationTextInserting {
    func prepareInsertion(targetBundleIdentifier: String?) {}
    func discardPreparedInsertion() {}
}

final class InsertionService: DictationTextInserting {
    var useAXInsertion: Bool = false
    private static let syntheticPasteSuppressionDuration: TimeInterval = 0.35
    private let preparedClipboard = PreparedPasteboardSnapshot()
    private let pasteKeyCache = PasteKeyCodeCache()
    private let pasteScript = PasteAppleScript.shared
    private let targetGate: InsertionTargetGate
    private(set) var trace = InsertionTrace()
    private var insertionCount = 0
    private var lastInsertion: TimeInterval?

    struct FocusedEditor {
        let pid: pid_t
        let isSettable: (CFString) -> Bool
        let write: (CFString, String) -> Bool
    }
    private let focusedEditor: () -> FocusedEditor?

    init(targetGate: InsertionTargetGate = .live,
         focusedEditor: @escaping () -> FocusedEditor? = InsertionService.liveFocusedEditor) {
        self.focusedEditor = focusedEditor
        self.targetGate = targetGate
    }

    /// Reads the clipboard (to restore it after the paste), resolves the Command-V key for the
    /// current keyboard layout and, for an app pasted into through System Events, compiles the
    /// paste script when Automation is already granted. Nothing is sent to any other app, so
    /// no permission prompt can appear because of it.
    func prepareInsertion(targetBundleIdentifier: String?) {
        preparedClipboard.prepare()
        pasteKeyCache.resolve(with: Self.currentLayoutPasteKeyCode)
        if let targetBundleIdentifier, prefersAppleScript(for: targetBundleIdentifier) {
            pasteScript.prepare(permission: PasteAppleScript.currentAutomationPermission())
        }
    }

    func discardPreparedInsertion() {
        preparedClipboard.discard()
    }

    @discardableResult
    func insert(_ text: String, targetProcessIdentifier: pid_t? = nil) -> DictationPasteMethod {
        guard LiveSystemAccess.isAllowed else { return .qaGuard }
        trace = InsertionTrace()
        let method = insertText(text, targetProcessIdentifier: targetProcessIdentifier)
        logTrace(result: method)
        return method
    }

    private func logTrace(result: DictationPasteMethod) {
        let now = DictationClock.now()
        insertionCount += 1
        let copies = Bundle.main.bundleIdentifier.map {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).count
        } ?? 0
        let line = trace.line(
            number: insertionCount, result: result, sinceLast: lastInsertion.map { now - $0 }, copies: copies
        )
        lastInsertion = now
        AppLog.insertion.log("\(line, privacy: .public)")
    }

    /// Notes a way of inserting for the log line; whether it worked is all the caller gets.
    private func tried(_ method: DictationPasteMethod, _ attempt: () -> InsertionTrace.Ending) -> Bool {
        let start = DictationClock.now()
        let ending = attempt()
        trace.add(method, ending, seconds: DictationClock.now() - start)
        return ending == .ok
    }

    private func insertText(_ text: String, targetProcessIdentifier: pid_t?) -> DictationPasteMethod {
        let initialFront = NSWorkspace.shared.frontmostApplication
        AppLog.insertion.log("Insertion start targetPid=\(targetProcessIdentifier ?? -1, privacy: .public) frontmost=\(initialFront?.bundleIdentifier ?? "?", privacy: .public) textChars=\(text.count, privacy: .public)")
        // With a target, paste only while that exact app is frontmost (before and after any
        // settle wait); never into whatever happens to be in front instead.
        let verdict = targetGate.resolve(target: targetProcessIdentifier)
        let activeFront = NSWorkspace.shared.frontmostApplication
        AppLog.insertion.log("Insertion target verdict=\(String(describing: verdict), privacy: .public) frontmost=\(activeFront?.bundleIdentifier ?? "?", privacy: .public)")
        guard verdict != .targetUnavailable else {
            AppLog.insertion.error("Insertion: target pid=\(targetProcessIdentifier ?? -1, privacy: .public) unavailable; skipped paste into \(activeFront?.bundleIdentifier ?? "?", privacy: .public)")
            return .targetUnavailable
        }
        #if DEBUG
        // QA only: never paste anywhere but the designated QA target app.
        if AppConfig.isQABuild,
           let allowed = AppConfig.defaults.string(forKey: QADefaultsKey.insertionTargetBundle),
           !allowed.isEmpty,
           activeFront?.bundleIdentifier != allowed {
            let front = activeFront?.bundleIdentifier ?? "?"
            AppLog.insertion.error("Insertion: QA guard skipped paste into \(front, privacy: .public)")
            return .qaGuard
        }
        #endif

        // Special-case: if our app is frontmost, insert directly into the first responder text
        // view. Only without a target: one is never WonderWhisper itself, so WonderWhisper coming
        // forward after the gate must fall through to the focus checks below and be refused.
        if targetProcessIdentifier == nil,
           let bundleID = Bundle.main.bundleIdentifier,
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID,
           tried(.firstResponder, { insertIntoFirstResponder(text) ? .ok : .failed }) {
            AppLog.dictation.log("Insertion: inserted into WonderWhisper first responder")
            return .firstResponder
        }
        // From here on, a target that loses focus (to another app) stops the paste before the
        // clipboard is touched and before every paste method, so the text never lands there.
        let isOnTarget: () -> Bool = { [targetGate = self.targetGate] in
            guard let targetProcessIdentifier else { return true }
            let onTarget = targetGate.frontmostProcessIdentifier() == targetProcessIdentifier
            if !onTarget {
                AppLog.insertion.error("Insertion: target pid=\(targetProcessIdentifier, privacy: .public) lost focus; paste abandoned")
            }
            return onTarget
        }
        return insertExternally(text, target: targetProcessIdentifier, isOnTarget: isOnTarget) {
            paste(text, targetProcessIdentifier: targetProcessIdentifier, isOnTarget: isOnTarget)
        }
    }

    func insertExternally(_ text: String, target: pid_t?, isOnTarget: () -> Bool,
                          fallback: () -> DictationPasteMethod) -> DictationPasteMethod {
        guard useAXInsertion else { return fallback() }
        guard isOnTarget() else { return .targetUnavailable }
        // The editor owns the selection and its UTF-16 offsets. Never rewrite the draft.
        let attribute = kAXSelectedTextAttribute as CFString
        guard let editor = focusedEditor(), target == nil || target == editor.pid,
              editor.isSettable(attribute) else { return fallback() }
        guard isOnTarget() else { return .targetUnavailable }
        let written = tried(.axValue) { editor.write(attribute, text) ? .ok : .failed }
        return written ? .axValue : fallback()
    }

    private func paste(_ text: String, targetProcessIdentifier: pid_t?, isOnTarget: @escaping () -> Bool) -> DictationPasteMethod {
        // Fallback: write to pasteboard (optionally as rich text) + Command-V with clipboard restore
        let pb = NSPasteboard.general
        var snapshot: PasteboardSnapshot?
        var ourChange = pb.changeCount

        // Paste strategy selection:
        // - Prefer AppleScript for known-problematic apps (Slack/Electron/Chromium/UpNote)
        // - Otherwise try AX menu Paste first
        // - Always fall back to synthesized Command+V if the chosen method fails
        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        let preferAppleScript = prefersAppleScript(for: frontBundle)
        // Each step logs its own success, as the primary (first-tried) or fallback method.
        let appleScriptStep = PasteSequence.Step(method: .appleScript) { [self] in
            guard tried(.appleScript, pasteUsingAppleScript) else { return false }
            AppLog.dictation.log("\(preferAppleScript ? "Insertion: AppleScript paste succeeded" : "Insertion: AppleScript paste succeeded after AX failed", privacy: .public)")
            return true
        }
        // With a target, the Paste menu item is looked up in that app, not whatever is in front.
        let axStep = PasteSequence.Step(method: .axMenu) { [self] in
            let pressed = tried(.axMenu) { axPressPasteInApp(processIdentifier: targetProcessIdentifier) }
            guard pressed else { return false }
            AppLog.dictation.log("\(preferAppleScript ? "Insertion: AX menu paste succeeded after AppleScript failed" : "Insertion: AX menu paste succeeded", privacy: .public)")
            return true
        }
        let sequence = PasteSequence(
            isOnTarget: isOnTarget,
            snapshotClipboard: { [preparedClipboard = self.preparedClipboard] in
                // The complete clipboard, to put back afterwards: the one read while recording
                // when the clipboard has not changed since, otherwise read now.
                let (taken, wasPrepared) = preparedClipboard.take(for: pb)
                snapshot = taken
                AppLog.insertion.log("Insertion clipboard snapshot prepared=\(wasPrepared, privacy: .public)")
            },
            writeClipboard: {
                pb.clearContents()
                pb.writeObjects([Self.pasteboardItem(
                    for: text, formatted: AppConfig.defaults.bool(forKey: "insertion.pasteFormatted")
                )])
                ourChange = pb.changeCount
                AppLog.insertion.log("Insertion pasteboard prepared changeCount=\(ourChange, privacy: .public) frontBundle=\(frontBundle, privacy: .public)")
            },
            restoreClipboard: { [weak self] in
                guard let snapshot else { return }
                self?.restorePasteboard(snapshot, ifChangeCountEquals: ourChange, orContentMatches: text)
            },
            steps: preferAppleScript ? [appleScriptStep, axStep] : [axStep, appleScriptStep],
            commandV: { [self] in
                let sent = tried(.cgEvent) { synthesizeCmdV() ? .ok : .notTrusted }
                let allFailedLog = preferAppleScript
                    ? "Insertion: AppleScript and AX paste failed; synthesized Cmd+V"
                    : "Insertion: AX and AppleScript paste failed; synthesized Cmd+V"
                AppLog.dictation.log("\(allFailedLog, privacy: .public)")
                return sent
            }
        )
        let (used, clipboardWritten) = sequence.run()
        if clipboardWritten, let snapshot {
            let fast = AppConfig.defaults.bool(forKey: "insertion.fastMode")
            let delay: TimeInterval = fast ? 0.12 : 0.45
            let change = ourChange
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.restorePasteboard(snapshot, ifChangeCountEquals: change, orContentMatches: text)
            }
        }
        return used
    }

    /// The pasteboard item for `text`: plain text, plus HTML when formatted paste is on and the
    /// text has formatting to keep. Without any, it pastes exactly like a Copy of the text.
    static func pasteboardItem(for text: String, formatted: Bool) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // Mark as transient to avoid cluttering clipboard history (Raycast, Paste, etc.)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))

        if formatted, !needsPlainText(text), hasFormatting(text), let htmlData = htmlForPaste(from: text) {
            // public.html
            item.setData(htmlData, forType: .html)
            // Some apps (Electron/web) explicitly look for text/html
            item.setData(htmlData, forType: NSPasteboard.PasteboardType("text/html"))
            // Deliberately no RTF: Cocoa text views prefer RTF over HTML when both are
            // present, and Apple's HTML importer builds real NSTextLists from <ul>/<ol>,
            // so HTML-only gives every target its best rendition.
        }
        return item
    }

    /// Whether `bundleID` is pasted into through System Events first (a known app, or the
    /// user's "always use AppleScript paste" setting).
    private func prefersAppleScript(for bundleID: String) -> Bool {
        shouldPreferAppleScript(for: bundleID)
            || AppConfig.defaults.bool(forKey: "insertion.useAppleScriptPaste")
    }

    private func shouldPreferAppleScript(for bundleID: String) -> Bool {
        // Known apps where CGEvent Cmd+V can be ignored intermittently
        let prefer: Set<String> = [
            "com.tinyspeck.slackmacgap",     // Slack
            "com.google.Chrome",             // Chrome
            "com.brave.Browser",             // Brave
            "com.microsoft.edgemac",         // Edge
            "org.mozilla.firefox",           // Firefox
            "com.getupnote.desktop",         // UpNote (Electron)
            "com.todesktop.230313mzl4w4u92", // Cursor
            "com.microsoft.VSCode"           // VS Code
        ]
        if prefer.contains(bundleID) { return true }
        // Heuristic: Electron-based apps often have bundle IDs containing "electron"
        return bundleID.lowercased().contains("electron")
    }

    private func pasteUsingAppleScript() -> InsertionTrace.Ending {
        // A declined Automation permission fails every time, so the next method runs at once.
        guard !pasteScript.isAutomationDenied else {
            AppLog.insertion.log("AppleScript paste skipped: Automation for System Events was declined")
            return .declined
        }
        suppressSyntheticPasteHotkeys()
        // Requires Automation (Apple Events) permission to control System Events
        var error = 0
        return pasteScript.paste { error = $0 } ? .ok : .error(error)
    }

    private func insertIntoFirstResponder(_ text: String) -> Bool {
        var success = false
        let insertBlock = {
            if let responder = NSApp.keyWindow?.firstResponder as? NSTextView {
                responder.insertText(text, replacementRange: responder.selectedRange())
                success = true
            }
        }
        if Thread.isMainThread {
            insertBlock()
        } else {
            DispatchQueue.main.sync {
                insertBlock()
            }
        }
        return success
    }

    private static func liveFocusedEditor() -> FocusedEditor? {
        // Asked of the app itself: a timeout set on the system-wide element would apply to every
        // Accessibility call this process makes.
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var focused: AnyObject?
        let err = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
        guard err == .success,
              let element = focused,
              CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        let axElement = (element as! AXUIElement)
        AXUIElementSetMessagingTimeout(axElement, 0.25)
        var pid: pid_t = 0
        guard AXUIElementGetPid(axElement, &pid) == .success else { return nil }
        return FocusedEditor(pid: pid, isSettable: { attribute in
            var settable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(axElement, attribute, &settable) == .success && settable.boolValue
        }, write: { attribute, text in
            let error = AXUIElementSetAttributeValue(axElement, attribute, text as CFString)
            if error != .success {
                AppLog.insertion.error("Accessibility write failed error=\(error.rawValue, privacy: .public)")
            }
            return error == .success
        })
    }

    /// False when the key event was not sent because Accessibility is not trusted.
    private func synthesizeCmdV() -> Bool {
        guard AccessibilityTrust.canPostSyntheticEvents() else {
            AppLog.insertion.error("Insertion: skipped Cmd+V, Accessibility not trusted (no-prompt mode)")
            return false
        }
        AppLog.insertion.log("Insertion: synthesizing Cmd+V")
        suppressSyntheticPasteHotkeys()
        let src = CGEventSource(stateID: .hidSystemState)
        let keyV = resolvePasteKeyCode()
        let keyCmd: CGKeyCode = 0x37 // left Command virtual key

        // Detect currently held modifiers that could interfere with paste (not Command)
        let modsToTempRelease: [CGKeyCode] = [
            CGKeyCode(kVK_Control), CGKeyCode(kVK_RightControl),
            CGKeyCode(kVK_Option),  CGKeyCode(kVK_RightOption),
            CGKeyCode(kVK_Shift),   CGKeyCode(kVK_RightShift)
        ].filter { CGEventSource.keyState(.hidSystemState, key: $0) }

        // Temporarily release interfering modifiers (do NOT touch Command)
        for code in modsToTempRelease {
            let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
            up?.post(tap: .cghidEventTap)
        }

        // Explicit Command down
        let cmdDown = CGEvent(keyboardEventSource: src, virtualKey: keyCmd, keyDown: true)
        cmdDown?.post(tap: .cghidEventTap)

        // V down/up with Command flag set
        let vDown = CGEvent(keyboardEventSource: src, virtualKey: keyV, keyDown: true)
        vDown?.flags = .maskCommand
        vDown?.post(tap: .cghidEventTap)

        let vUp = CGEvent(keyboardEventSource: src, virtualKey: keyV, keyDown: false)
        vUp?.flags = .maskCommand
        vUp?.post(tap: .cghidEventTap)

        // Command up
        let cmdUp = CGEvent(keyboardEventSource: src, virtualKey: keyCmd, keyDown: false)
        cmdUp?.post(tap: .cghidEventTap)

        // Restore previously held modifiers — but ONLY those the user is still physically
        // holding. Re-pressing a modifier the user has since released (common when the dictation
        // hotkey itself is a modifier let go to end push-to-talk) would leave it stuck down.
        for code in modsToTempRelease {
            guard CGEventSource.keyState(.hidSystemState, key: code) else { continue }
            let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)
            down?.post(tap: .cghidEventTap)
        }
        return true
    }

    /// The key that types "v" with Command held under the current keyboard layout, so the
    /// Cmd+V fallback still pastes on Dvorak, AZERTY and similar. Resolved while recording
    /// (`prepareInsertion`); resolved here only when that did not happen or the layout changed.
    private func resolvePasteKeyCode() -> CGKeyCode {
        pasteKeyCache.value ?? pasteKeyCache.resolve(with: Self.currentLayoutPasteKeyCode)
    }

    /// Reads the current keyboard layout. Input-source APIs must run on the main thread.
    private static func currentLayoutPasteKeyCode() -> CGKeyCode {
        var keyCode = CGKeyCode(kVK_ANSI_V)
        let resolve = {
            guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return }
            keyCode = pasteKeyCode(inputSource: source)
        }
        if Thread.isMainThread {
            resolve()
        } else {
            DispatchQueue.main.sync { resolve() }
        }
        return keyCode
    }

    static func pasteKeyCode(inputSource: TISInputSource) -> CGKeyCode {
        guard let raw = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else {
            return CGKeyCode(kVK_ANSI_V)
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return pasteKeyCode(layoutData: layoutData)
    }

    static func pasteKeyCode(layoutData: Data) -> CGKeyCode {
        layoutData.withUnsafeBytes { buffer -> CGKeyCode in
            guard let base = buffer.baseAddress, buffer.count >= MemoryLayout<UCKeyboardLayout>.size else {
                return CGKeyCode(kVK_ANSI_V)
            }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            return pasteKeyCode { keyCode in
                var deadKeyState: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout, keyCode, UInt16(kUCKeyActionDown), UInt32((cmdKey >> 8) & 0xFF),
                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                    &deadKeyState, chars.count, &length, &chars
                )
                return status == noErr ? String(utf16CodeUnits: chars, count: length) : nil
            }
        }
    }

    /// First key code whose Command character is "v", trying the ANSI V key first. Layouts
    /// with no such key (some non-Latin ones) keep the ANSI V key, which macOS also uses.
    static func pasteKeyCode(commandCharacter: (CGKeyCode) -> String?) -> CGKeyCode {
        let ansiV = CGKeyCode(kVK_ANSI_V)
        let candidates = [ansiV] + (0..<128).map { CGKeyCode($0) }.filter { $0 != ansiV }
        return candidates.first { commandCharacter($0)?.lowercased() == "v" } ?? ansiV
    }

    private func suppressSyntheticPasteHotkeys() {
        HotkeyManager.suppressActivation(for: Self.syntheticPasteSuppressionDuration)
    }

    /// Presses Paste in the menu bar of `processIdentifier`, or of the frontmost app when nil.
    private func axPressPasteInApp(processIdentifier: pid_t?) -> InsertionTrace.Ending {
        // Requires Accessibility permission; works under sandbox
        FrontmostAppMenu.pressEditMenuItem(in: processIdentifier) { item in
            // Looks like Paste: by title or by its Cmd+V shortcut
            var titleObj: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &titleObj)
            let title = (titleObj as? String)?.lowercased() ?? ""
            var cmdCharObj: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(item, kAXMenuItemCmdCharAttribute as CFString, &cmdCharObj)
            let cmdChar = (cmdCharObj as? String)?.lowercased()
            return Self.isPasteItem(title: title, commandCharacter: cmdChar)
        }
    }

    /// Whether a menu item, both parts in lower case, is Paste. "Undo Paste" comes before it in
    /// the Edit menu after every paste, and pressing that takes the last text away again; its
    /// own shortcut tells it apart, and its first word where it has none.
    static func isPasteItem(title: String, commandCharacter: String?) -> Bool {
        if let commandCharacter, !commandCharacter.isEmpty { return commandCharacter == "v" }
        return title.contains("paste") && !title.hasPrefix("undo") && !title.hasPrefix("redo")
    }

    // MARK: - Formatting helpers
    /// A leading space or a final line break (spoken-command output) would be lost in HTML,
    /// which trims both, so such text is pasted as plain text only.
    static func needsPlainText(_ text: String) -> Bool {
        text.first?.isWhitespace == true || text.hasSuffix("\n")
    }

    /// Whether `htmlForPaste` would turn any of `text` into a list, bold, italic or code.
    static func hasFormatting(_ text: String) -> Bool {
        let lines = pasteLines(text)
        let numbersStayTyped = hasBrokenUpNumbering(lines)
        return lines.contains { line in
            listItemText(line, markers: bulletMarkers) != nil
                || (!numbersStayTyped && orderedItem(line) != nil)
                || inlineHTML(line).contains("</")
        }
    }

    private static let bulletMarkers = ["- ", "* ", "• "]

    private static func pasteLines(_ text: String) -> [String] {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Whether any run of numbered lines does not count up from 1, for example because blank
    /// lines or notes split a list. Editors number every <ol> from 1 (some ignore `start`), so
    /// the numbers of such a text are only right as typed text.
    private static func hasBrokenUpNumbering(_ lines: [String]) -> Bool {
        var next = 1
        for line in lines {
            guard let item = orderedItem(line) else {
                next = 1
                continue
            }
            guard item.number == next else { return true }
            next += 1
        }
        return false
    }

    /// Markdown-ish dictation output → paste-ready HTML. Line-oriented: `- ` / `* ` bullets
    /// and `1. ` numbered items become real <ul>/<ol> lists (contiguous runs; see
    /// `hasBrokenUpNumbering` for numbers that stay text), everything
    /// else becomes paragraphs. A blank line is written out as an empty paragraph, because many
    /// editors give paragraphs no spacing; the margins are off so that others do not add theirs
    /// to it (inline: a style sheet makes Chrome paste a font size too). Inline **bold**,
    /// *italic*, and `code` are converted; all other text is HTML-escaped. Static and pure
    /// for tests.
    static func htmlForPaste(from text: String) -> Data? {
        let lines = pasteLines(text)
        if lines == [""] { return nil }
        let numbersStayTyped = hasBrokenUpNumbering(lines)

        let noMargin = #"style="margin:0""#
        var body = ""
        var bullets: [String] = []
        var numbered: [String] = []
        var paragraph: [String] = []

        func flushLists() {
            if !bullets.isEmpty {
                body += "<ul \(noMargin)>" + bullets.map { "<li>\($0)</li>" }.joined() + "</ul>"
                bullets.removeAll()
            }
            if !numbered.isEmpty {
                body += "<ol \(noMargin)>" + numbered.map { "<li>\($0)</li>" }.joined() + "</ol>"
                numbered.removeAll()
            }
        }
        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            body += "<p \(noMargin)>" + paragraph.joined(separator: "<br>") + "</p>"
            paragraph.removeAll()
        }

        for line in lines {
            if line.isEmpty {
                flushLists()
                flushParagraph()
                body += "<p \(noMargin)><br></p>"
                continue
            }
            if let bullet = listItemText(line, markers: bulletMarkers) {
                flushParagraph()
                if !numbered.isEmpty { flushLists() }
                bullets.append(inlineHTML(bullet))
                continue
            }
            if !numbersStayTyped, let item = orderedItem(line) {
                flushParagraph()
                if !bullets.isEmpty { flushLists() }
                numbered.append(inlineHTML(item.text))
                continue
            }
            flushLists()
            paragraph.append(inlineHTML(line))
        }
        flushLists()
        flushParagraph()

        let html = """
        <!doctype html><html><head><meta charset="utf-8"></head><body>\(body)</body></html>
        """
        return html.data(using: .utf8)
    }

    private static func listItemText(_ line: String, markers: [String]) -> String? {
        for marker in markers where line.hasPrefix(marker) {
            return String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// `1. text` / `2) text` → its number and "text"; anything else nil.
    private static func orderedItem(_ line: String) -> (number: Int, text: String)? {
        guard let range = line.range(of: #"^\d{1,3}[.)]\s+"#, options: .regularExpression)
        else { return nil }
        guard let number = Int(line.prefix(while: \.isNumber)) else { return nil }
        return (number, String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces))
    }

    /// Escape HTML, then convert **bold**, *italic*/_italic_, and `code` spans.
    static func inlineHTML(_ text: String) -> String {
        var escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        // Paired-token replacement; non-greedy so multiple spans on one line stay separate.
        for (pattern, tag) in [(#"\*\*(.+?)\*\*"#, "strong"),
                               (#"`([^`]+)`"#, "code"),
                               (#"(?<!\w)\*(\S(?:[^*\n]*\S)?)\*(?!\w)"#, "em"),
                               (#"(?<![\w])_([^_]+)_(?![\w])"#, "em")] {
            escaped = escaped.replacingOccurrences(
                of: pattern,
                with: "<\(tag)>$1</\(tag)>",
                options: .regularExpression
            )
        }
        return escaped
    }

    // MARK: - Clipboard restore
    private func restorePasteboard(_ snapshot: PasteboardSnapshot, ifChangeCountEquals changeCount: Int, orContentMatches text: String) {
        let pb = NSPasteboard.general
        // Do not clobber user clipboard if they copied something else since
        // If change count changed, check if the content is still effectively what we pasted.
        // This handles cases where clipboard managers or system events bump the count without content change.
        if pb.changeCount != changeCount {
             let current = pb.string(forType: .string)
             if current != text {
                 return
             }
        }
        snapshot.restore(to: pb)
    }
}

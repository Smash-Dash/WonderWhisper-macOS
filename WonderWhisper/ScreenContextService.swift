import Foundation
import ApplicationServices
import AppKit
import Carbon.HIToolbox

/// Reads what a dictation may use from the app it is dictated into. Every read is bound to the
/// `ContextTarget` frozen at key-down and asks `ContextPrivacyGate` first.
final class ScreenContextService {
    private let termsCache = ScreenContextTermsCache()
    private let privacyGate = ContextPrivacyGate()
    private let clipboardQueue = DispatchQueue(label: "com.wonderwhisper.screencontext.clipboard", qos: .userInitiated)

    /// The app in front and its front window, as they are now.
    func keyDownTarget(sessionEpoch: Int) -> ContextTarget? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return ContextTarget(
            processIdentifier: app.processIdentifier,
            appName: app.localizedName,
            bundleID: app.bundleIdentifier,
            window: ScreenContextWindowKey.front(of: app.processIdentifier),
            sessionEpoch: sessionEpoch
        )
    }

    func activeTextField(in target: ContextTarget) -> ActiveTextFieldContext? {
        reader(for: target).activeTextField()
    }

    /// The text of `field` in `target`, whether or not it still has the focus.
    func text(of field: any ContextAXElement, in target: ContextTarget) -> ActiveTextFieldContext? {
        reader(for: target).text(of: field)
    }

    func selectedText(in target: ContextTarget) -> String? {
        // Try Accessibility APIs first (fast, non-destructive)
        let ax = reader(for: target).selection()
        if let text = ax.text { return text }
        guard ax.canFallBack else { return nil }
        // AX could not read this app's selection at all; copy it through the pasteboard instead.
        // The copy runs on the clipboard queue, possibly after another one, so it reads the
        // caller's cancellation through its task: a read whose dictation was cancelled must not
        // clear the clipboard or send Command-C to whatever app is in front by then.
        return withUnsafeCurrentTask { task in
            let isCancelled = { task?.isCancelled ?? false }
            guard !isCancelled() else { return nil }
            return clipboardQueue.sync {
                copySelectedTextNonDestructively(in: target, isCancelled: isCancelled)
            }
        }
    }

    /// Whether something is selected in an app that does not say: whether its own Copy menu item
    /// copies anything. What it copies is not looked at. No keys are sent, because nobody knows
    /// what has the focus there: a remote desktop can pass Command-C on as Control-C.
    func probeSelection(in target: ContextTarget) -> SelectionCopyFallback.Answer {
        guard LiveSystemAccess.isAllowed, !target.isOwnApp else { return .unknown }
        let isInFront = {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
        }
        return clipboardQueue.sync {
            SelectionCopyFallback(
                findCopyItem: {
                    FrontmostAppMenu.findPress(in: target.processIdentifier, where: Self.isCopyItem)
                },
                sendCommandC: {},
                isCancelled: { !isInFront() },
                isAllowed: { [privacyGate] in !privacyGate.isSecureInputOn() }
            ).probe()
        }
    }

    /// The menu item for Command-C, in any language.
    private static func isCopyItem(_ item: AXUIElement) -> Bool {
        var key: CFTypeRef?, modifiers: CFTypeRef?
        AXUIElementCopyAttributeValue(item, kAXMenuItemCmdCharAttribute as CFString, &key)
        guard (key as? String)?.uppercased() == "C" else { return false }
        AXUIElementCopyAttributeValue(
            item, kAXMenuItemCmdModifiersAttribute as CFString, &modifiers
        )
        // 0 is Command alone.
        return (modifiers as? NSNumber)?.intValue == 0
    }

    private func reader(for target: ContextTarget) -> ContextTextReader {
        ContextTextReader(
            application: LiveContextAXElement(processIdentifier: target.processIdentifier),
            windowNumber: target.window?.windowNumber,
            gate: privacyGate
        )
    }

    /// Returns once no copy fallback is using the clipboard. A cancelled one stops within a
    /// poll and puts the clipboard back.
    func clipboardCopyEnded() async {
        await withCheckedContinuation { continuation in
            clipboardQueue.async { continuation.resume() }
        }
    }

    /// Captures the target window, reads its text and distils spelling terms from it.
    ///
    /// `onLocalTerms` receives the locally extracted terms as soon as the window has been read,
    /// before the slower Apple Intelligence pass; the return value is the best result. Terms
    /// captured for this same window within the last few seconds are returned at once.
    /// The work runs in its own task, and cancelling the caller cancels that task, which stops
    /// the text recognition request and the on-device model instead of leaving them running.
    func captureWindowContextTerms(
        for target: ContextTarget,
        preferAccurate: Bool,
        onLocalTerms: @escaping @Sendable (ScreenContextPreprocessingResult) -> Void
    ) async -> ScreenContextPreprocessingResult? {
        guard !target.isOwnApp, let window = target.window else {
            AppLog.screen.log("Screen context: no window to capture")
            return nil
        }
        let cache = termsCache
        let gate = privacyGate
        return await Self.runCancellable {
            let capture = ScreenCaptureService()
            let correctionHints = ScreenContextPreprocessor.defaultCorrectionHints()
            let preprocessor = ScreenContextPreprocessor(correctionHints: correctionHints)
            return await Self.screenContextTerms(
                for: window,
                cache: cache,
                isAllowed: {
                    let verdict = gate.verdict(
                        for: LiveContextAXElement(processIdentifier: target.processIdentifier),
                        in: window.windowNumber
                    )
                    if verdict != .allowed {
                        AppLog.screen.log("Screen not read: \(verdict.rawValue, privacy: .public)")
                    }
                    return verdict == .allowed
                },
                capture: {
                    guard let image = await capture.captureWindow(window) else { return nil }
                    return (image, window.isUnchanged())
                },
                recognize: {
                    await capture.recognizeText(
                        in: $0, preferAccurate: preferAccurate, customWords: correctionHints
                    )
                },
                preprocess: { await preprocessor.preprocess(ocrText: $0, onLocalTerms: $1) },
                onLocalTerms: onLocalTerms
            )
        }
    }

    /// Runs `operation` in a task of its own at user-initiated priority (the caller may run
    /// lower) and ties its life to the caller's: cancelling the caller cancels `operation`.
    static func runCancellable<Value: Sendable>(
        _ operation: @escaping @Sendable () async -> Value
    ) async -> Value {
        let work = Task.detached(priority: .userInitiated, operation: operation)
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// The capture pipeline for `window`, one stage after another, stopping between stages once
    /// cancelled. `isAllowed` (the privacy gate) is asked before anything is read, cached terms
    /// included, and again before the captured picture is.
    ///
    /// The local terms are cached the moment they exist, so stopping the slower refinement does
    /// not lose them; refined terms replace them. Nothing is cached once cancelled, or when
    /// `capture` says the window no longer was what `window` describes (another tab, moved).
    static func screenContextTerms<Image>(
        for window: ScreenContextWindowKey,
        cache: ScreenContextTermsCache,
        isAllowed: () -> Bool,
        capture: () async -> (image: Image, isUnchanged: Bool)?,
        recognize: (Image) async -> String?,
        preprocess: (String, @escaping (ScreenContextPreprocessingResult) -> Void) async
            -> ScreenContextPreprocessingResult?,
        onLocalTerms: @escaping (ScreenContextPreprocessingResult) -> Void
    ) async -> ScreenContextPreprocessingResult? {
        guard !Task.isCancelled, isAllowed() else { return nil }
        if let cached = cache.result(for: window) {
            AppLog.screen.log("Screen context: reusing terms captured moments ago for this window")
            return cached
        }
        guard let captured = await capture(), !Task.isCancelled, isAllowed() else { return nil }
        guard let text = await recognize(captured.image), !Task.isCancelled,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        let store = { (result: ScreenContextPreprocessingResult) in
            if captured.isUnchanged, !Task.isCancelled { cache.store(result, for: window) }
        }
        let result = await preprocess(text) { local in
            store(local)
            onLocalTerms(local)
        }
        if let result { store(result) }
        return result
    }
}

private extension ScreenContextService {
    func copySelectedTextNonDestructively(
        in target: ContextTarget, isCancelled: @escaping () -> Bool
    ) -> String? {
        // Avoid copying from ourselves. The fallback also borrows the user's clipboard.
        guard LiveSystemAccess.isAllowed, !target.isOwnApp else { return nil }
        let app = LiveContextAXElement(processIdentifier: target.processIdentifier)
        // Keys go to whatever app is in front, so the copy is over once that is not the target.
        let isOver = {
            isCancelled()
                || NSWorkspace.shared.frontmostApplication?.processIdentifier != target.processIdentifier
        }
        // Another copy may have run first, and searching the menu takes a while: the focus can
        // have moved to another window or a protected field since the last look.
        let isAllowed = {
            self.privacyGate.verdict(for: app, in: target.window?.windowNumber) == .allowed
        }
        // AX menu "Copy" first, Command-C when the menu has none; see `SelectionCopyFallback`
        // for when it stops and when it puts the clipboard back.
        let text = SelectionCopyFallback(
            findCopyItem: { self.axFindCopy(in: target.processIdentifier) },
            sendCommandC: synthesizeCmdC,
            isCancelled: isOver,
            isAllowed: isAllowed
        ).run()
        // As after an Accessibility read: the app may have copied from the window it is in now.
        return text != nil && isAllowed() ? text : nil
    }

    func axFindCopy(in processIdentifier: pid_t) -> (() -> Bool)? {
        FrontmostAppMenu.findPress(in: processIdentifier) { item in
            var titleObj: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &titleObj)
            let t = titleObj as? String ?? ""
            return t == "Copy" || t.localizedCaseInsensitiveContains("Copy")
        }
    }

    func synthesizeCmdC() {
        guard AccessibilityTrust.canPostSyntheticEvents() else { return }
        let src = CGEventSource(stateID: .hidSystemState)
        let keyC: CGKeyCode = CGKeyCode(kVK_ANSI_C)
        let down = CGEvent(keyboardEventSource: src, virtualKey: keyC, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: src, virtualKey: keyC, keyDown: false)
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

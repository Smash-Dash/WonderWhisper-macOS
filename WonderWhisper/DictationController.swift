import Foundation
import AppKit
import ApplicationServices
import AVFoundation
import OSLog
import os.signpost

/// Everything a dictation needs from its prompt, resolved before it starts and applied in one
/// step, so a session can never mix the previous prompt's provider or settings with its own.
struct DictationConfiguration {
    var transcriber: TranscriptionProvider?
    var transcriberSettings: TranscriptionSettings
    var llm: OpenRouterLLMProvider
    var llmSettings: LLMSettings
    var llmEnabled: Bool
    var screenContextEnabled: Bool
    var screenContextCaptureMode: ScreenContextCaptureMode
    var clipboardContextEnabled: Bool
    var selectedTextEnabled: Bool
    var activeTextFieldEnabled: Bool
    var autoMuteEnabled: Bool
    /// Only the transcript is wanted (Command Mode, Beeper): the recording is transcribed whole.
    var isTranscriptionOnly = false
    /// The recording is for private clean-up, now or once Beeper has the transcript: it may go to
    /// no cloud engine when the on-device one fails.
    var keepsRecordingOnMac = false
    /// The same for a Beeper message, which can still become private while it is recorded.
    var messagePrivacy = MessagePrivacy()
}

/// What a dictation reads from the app it is dictated into. `ScreenContextService` is the live
/// implementation; the replay tests substitute scripted answers.
protocol DictationScreenContextProviding {
    /// The app and window in front now. Asked once per recording, at its start; every read
    /// below is about that target.
    func keyDownTarget(sessionEpoch: Int) -> ContextTarget?
    func selectedText(in target: ContextTarget) -> String?
    func activeTextField(in target: ContextTarget) -> ActiveTextFieldContext?
    /// Returns once no read of the selection is borrowing the clipboard.
    func clipboardCopyEnded() async
    /// `onLocalTerms` gets the quickly extracted terms as soon as the window has been read;
    /// the return value is the best result (refined when that finishes). Cancelling the calling
    /// task stops the capture.
    func captureWindowContextTerms(
        for target: ContextTarget,
        preferAccurate: Bool,
        onLocalTerms: @escaping @Sendable (ScreenContextPreprocessingResult) -> Void
    ) async -> ScreenContextPreprocessingResult?
}

/// The focused text field's text around the insertion point, and where that point is in it.
struct ActiveTextFieldContext: Equatable, Sendable {
    var text: String
    /// UTF-16 offset of the insertion point in `text`; nil when the app does not report one.
    var cursorLocation: Int?
}

/// The selection and the focused field as they were when recording started.
struct DictationTextContext: Equatable, Sendable {
    var selectedText: String?
    var activeTextField: ActiveTextFieldContext?
}

extension ScreenContextService: DictationScreenContextProviding {}

actor DictationController {
    private let spLog = OSLog(subsystem: AppConfig.bundleIdentifier, category: "Dictation-SP")
    enum State: Equatable, Sendable { case idle, recording, transcribing, processing, inserting, error(String) }
    /// What the controller reports as a dictation moves along (see `events()`).
    enum Event: Equatable, Sendable {
        case state(State)
        /// This dictation's text was pasted (`DictationPasteMethod.issuedPaste`). Always sent
        /// before the state returns to idle.
        case inserted
        /// This dictation's text was not pasted, for a reason the user can act on; `notice` is
        /// a few words for the recording bar. Sent instead of `inserted`, before idle.
        case pasteNotIssued(notice: String)
    }
    struct TranscriptionOnlyResult: Equatable {
        var fileURL: URL?
        var appName: String?
        var bundleID: String?
        var transcript: String
        var screenContext: String?
        var screenContextMethod: String?
        var selectedText: String?
        var activeTextField: String?
        var transcriptionModel: String
        var transcriptionSeconds: Double
        var totalSeconds: Double
        /// What was copied just before the recording, when clipboard context is on.
        var clipboardText: String? = nil
        /// Nothing was said into the microphone.
        var isSilent = false
        /// The clean-up model chosen as the recording began, for a clean-up that comes later.
        var cleanupModel: String? = nil
        var privacy = MessagePrivacy()
    }
    private(set) var state: State = .idle {
        didSet {
            if state != oldValue { eventContinuation?.yield(.state(state)) }
            // A configuration that arrived mid-session lands once the session is over.
            guard deferredConfiguration != nil, !isSessionActive else { return }
            Task { self.applyDeferredConfigurationIfIdle() }
        }
    }
    /// The newest configuration received while a session was active (see `apply`).
    private var deferredConfiguration: DictationConfiguration?
    private var reprocessID: UUID?

    private func ownsReprocess(_ id: UUID) -> Bool {
        reprocessID == id && !Task.isCancelled
    }

    /// The output of the dictation that just finished, kept from before its outcome is
    /// reported until History has published it (`HistoryStore.append`'s `onPublished`), without
    /// holding the session open for the save, so Paste Last offered by a "Use Paste Last"
    /// notice pastes this text rather than the previous entry. `id` tells dictations apart.
    private var unpublishedOutput: (id: Int, text: String)?
    private var unpublishedOutputCounter = 0
    private var eventContinuation: AsyncStream<Event>.Continuation?

    /// Every state change and every paste, in the order they happen, starting with the current
    /// state. The UI follows this instead of polling `currentState()`, so a change shows at
    /// once and "inserted" can never arrive after "idle". One subscriber: a new call ends the
    /// previous stream.
    func events() -> AsyncStream<Event> {
        eventContinuation?.finish()
        let (stream, continuation) = AsyncStream<Event>.makeStream()
        eventContinuation = continuation
        continuation.yield(.state(state))
        return stream
    }

    private let recorder: DictationAudioCapturing
    private var transcriber: TranscriptionProvider
    private var transcriberSettings: TranscriptionSettings
    private var llm: OpenRouterLLMProvider
    private var llmSettings: LLMSettings
    private let inserter: DictationTextInserting
    private let screenContext: any DictationScreenContextProviding
    private let history: HistoryStore?
    /// Holds `dictation.deterministicFormatting.enabled`; tests pass their own suite.
    private let formattingDefaults: UserDefaults

    private var llmEnabled: Bool = true
    private var isConfiguredToStayOnMac = false
    private var messagePrivacy = MessagePrivacy()
    private var keepsRecordingOnMac: Bool { isConfiguredToStayOnMac || messagePrivacy.isPrivate }
    private var screenContextEnabled: Bool = true
    private var clipboardContextEnabled: Bool = false
    private var selectedTextEnabled: Bool = true
    private var activeTextFieldEnabled: Bool = true
    private var currentRecordingURL: URL?
    /// The app and window in front when recording started: what is being dictated into, read
    /// for context and pasted into, whatever is in front by the time the transcript arrives.
    private var contextTarget: ContextTarget?
    private var preCapturedScreen: ScreenContextPreprocessingResult?
    /// The read of the selection and the focused field that starts with every recording.
    /// `result` is set the moment the read ends, so the stop path can look without waiting;
    /// "read and found nothing" is a result with nil fields, and nothing is ever read again.
    private struct TextContextRead {
        let task: Task<Void, Never>
        let result: OSAllocatedUnfairLock<DictationTextContext?>
    }
    private var textContextRead: TextContextRead?
    /// The read had not ended when the transcript arrived and was cancelled: it may still be
    /// putting the clipboard back.
    private var textContextReadAbandoned = false
    /// Reads the clipboard, the paste key and the paste script ahead of the paste.
    private var insertionPreparationTask: Task<Void, Never>?
    /// The caller's capture-stopped callback, running alongside transcription; its value is
    /// how long it took from the capture stopping.
    private var captureStoppedCallback: Task<TimeInterval, Never>?
    /// The speculative-shadow comparison, run beside the LLM request instead of ahead of it and
    /// collected into the timings when the session ends (`endSession`).
    private var speculativeHitsTask: Task<DictationSpeculativeShadow.Hits, Never>?
    /// Transcribes the recording in progress while the user talks, for an engine that can.
    private var segmentSession: DictationSegmentSession?
    /// What the stop in progress has started before its release tail is over.
    private var releaseOverlap: DictationReleaseOverlap?
    private var clipboardSnapshotForSession: String?
    private let clipboardMonitor: ClipboardContextMonitor
    private let clipboardWindowSeconds: TimeInterval = 10
    private var screenContextCaptureGeneration: Int = 0
    private var screenContextCaptureTask: Task<Void, Never>?

    private var screenContextCaptureMode: ScreenContextCaptureMode = .image
    private var autoMuteEnabled: Bool = false

    /// The streaming provider instance captured at session start. Finalizing this exact
    /// instance (instead of re-reading `transcriber`) prevents a mid-session provider swap
    /// from finalizing the wrong object and discarding the audio.
    private var activeStreamingProvider: TranscriptionProvider? {
        didSet { onLocalLiveChange?(activeStreamingProvider is any LocalLiveTranscribing) }
    }
    /// Facts for a Soniox session's `context.general`, read synchronously at start so they
    /// never delay recording. Screen capture is not awaited: it starts after the stream.
    private let sonioxSessionFacts: SonioxSessionFacts
    /// Told when this dictation's captured on-device live session starts or ends (overlay).
    private var onLocalLiveChange: (@Sendable (Bool) -> Void)?
    /// File-capable transcriber used to recover an empty streaming result. Soniox cannot
    /// transcribe files, so without this an empty Soniox stream silently drops the whole
    /// utterance even though a backup recording exists. Typically a Groq provider.
    private let fileFallbackTranscriber: TranscriptionProvider?
    private let localCleanup: LocalCleanupRuntime

    /// Surfaces a dictation failure to the UI. Without this, a dead stream plus a failed
    /// recovery is indistinguishable from silence: the preview overlay hides on stop and
    /// nothing else reports the error.
    private var onUserFacingError: (@Sendable (String) async -> Void)?
    /// Stage timeline of the dictation in progress, logged as one `[Timing]` line when it ends.
    private var stageTimings: DictationStageTimings?
    private var timingSessionCounter = 0
    /// Monotonic clock for every stage time (`DictationClock.now`); tests pass a scripted one.
    private let now: @Sendable () -> TimeInterval
    /// The clock audio buffers are stamped with; tests pass their recording's own.
    private let captureClock: @Sendable () -> TimeInterval
    /// Waits out a fixed release tail instead of the clock, in tests.
    private let fixedTailWait: (@Sendable () async throws -> Void)?
    /// Awaited before each History call a reprocess makes (its audio and image lookups and its
    /// final replacement), where the state alone can read idle. Nothing by default; tests hold
    /// it to reach those gaps.
    private let reprocessHistoryStep: @Sendable () async -> Void
    /// Receives each dictation's finished stage timeline, as it is logged.
    private var onStageTimings: (@Sendable (DictationStageTimings) -> Void)?

    /// Recording keeps running this long after a release or toggle stop, so the last word is not
    /// clipped. Cancel (Escape) during the tail stops at once.
    static let defaultReleaseTail: TimeInterval = 0.2
    /// A clip of exact zeros at least this long tells the user the mic sent nothing.
    static let digitalSilenceNoticeSeconds: TimeInterval = 0.4
    private let releaseTail: TimeInterval
    // Tests observe cancellation of this exact wait, independent of executor latency.
    private(set) var releaseTailTask: Task<DictationReleaseTail.Ending, Error>?
    /// When the release tail in progress began; nil once its length is recorded.
    private var releaseTailStartedAt: TimeInterval?
    /// Set while a stop is finishing, so repeated stop requests finalise once.
    private var stopInProgress = false
    /// Bumped by every start and cancel; a stop that resumes into a newer epoch does nothing.
    private var sessionEpoch = 0
    /// True when the recorder's finish delegate reported success for the current recording.
    private var recordingFinishedCleanly = false

    init(recorder: DictationAudioCapturing,
         transcriber: TranscriptionProvider,
         transcriberSettings: TranscriptionSettings,
         llm: OpenRouterLLMProvider,
         llmSettings: LLMSettings,
         inserter: DictationTextInserting,
         screenContext: any DictationScreenContextProviding = ScreenContextService(),
         clipboardMonitor: ClipboardContextMonitor = ClipboardContextMonitor(startsEnabled: false),
         history: HistoryStore? = nil,
         fileFallbackTranscriber: TranscriptionProvider? = nil,
         localCleanup: LocalCleanupRuntime = .shared,
         releaseTail: TimeInterval = DictationController.defaultReleaseTail,
         formattingDefaults: UserDefaults = AppConfig.defaults,
         sonioxSessionFacts: @escaping SonioxSessionFacts =
            DictationController.liveSonioxSessionFacts,
         clock: @escaping @Sendable () -> TimeInterval = DictationClock.now,
         captureClock: @escaping @Sendable () -> TimeInterval = DictationClock.now,
         fixedTailWait: (@Sendable () async throws -> Void)? = nil,
         reprocessHistoryStep: @escaping @Sendable () async -> Void = {}) {
        self.reprocessHistoryStep = reprocessHistoryStep
        self.recorder = recorder
        self.now = clock
        self.captureClock = captureClock
        self.fixedTailWait = fixedTailWait
        self.sonioxSessionFacts = sonioxSessionFacts
        self.releaseTail = releaseTail
        self.transcriber = transcriber
        self.transcriberSettings = transcriberSettings
        self.llm = llm
        self.llmSettings = llmSettings
        self.inserter = inserter
        self.screenContext = screenContext
        self.clipboardMonitor = clipboardMonitor
        self.history = history
        self.fileFallbackTranscriber = fileFallbackTranscriber
        self.localCleanup = localCleanup
        self.formattingDefaults = formattingDefaults
    }

    private var currentPrompt: PromptConfiguration?

    typealias SonioxSessionFacts = @Sendable () -> [SonioxContext.GeneralEntry]

    /// The user's name and the app in front when dictation starts. Both are in-memory reads.
    static let liveSonioxSessionFacts: SonioxSessionFacts = {
        SonioxContext.dictationGeneral(
            userName: MeetingSpeakerDirectory.currentUserName(),
            activeApp: NSWorkspace.shared.frontmostApplication?.localizedName
        )
    }

    func setOnUserFacingError(_ callback: @escaping @Sendable (String) async -> Void) {
        onUserFacingError = callback
    }

    func setOnLocalLiveChange(_ callback: @escaping @Sendable (Bool) -> Void) {
        onLocalLiveChange = callback
    }

    func setOnStageTimings(_ callback: @escaping @Sendable (DictationStageTimings) -> Void) {
        onStageTimings = callback
    }

    private func reportRecoveryFailure(_ message: String) async {
        await onUserFacingError?(message)
    }

    func toggle(
        userPrompt: String,
        activePrompt: PromptConfiguration? = nil,
        trigger: DictationTriggerTimes? = nil,
        configuration: DictationConfiguration? = nil
    ) async {
        guard reprocessID == nil else { return }
        self.currentPrompt = activePrompt
        switch state {
        case .idle, .error:
            // Apply the session's own configuration before anything else, in one step. It was
            // built from the latest settings, so it supersedes any deferred one.
            if let configuration {
                apply(configuration)
            } else {
                applyDeferredConfigurationIfIdle()
            }
            messagePrivacy = configuration?.messagePrivacy ?? MessagePrivacy()
            sessionEpoch += 1
            recordingFinishedCleanly = false
            timingSessionCounter += 1
            var timings = DictationStageTimings(session: timingSessionCounter, engine: transcriberSettings.model)
            timings.physicalKeyDown = trigger?.keyEvent
            timings.hotkeyCallback = trigger?.callback ?? now()
            do {
                AppLog.dictation.log("Recording start")
                let startEpoch = sessionEpoch
                let target = screenContext.keyDownTarget(sessionEpoch: startEpoch)
                contextTarget = target

                // Mutes the output on its own queue; recording does not wait for it.
                if autoMuteEnabled {
                    SystemAudioController.shared.beginRecordingHold()
                }

                // Always start file recording as backup for all providers
                recorder.captureProfile = .standard16k

                // Update state IMMEDIATELY after starting recording for instant UI feedback
                let segments = makeSegmentSession(
                    isTranscriptionOnly: configuration?.isTranscriptionOnly ?? false
                )
                let url = try recorder.startRecording(segments: segments)
                segmentSession = segments
                state = .recording
                timings.recorderStarted = now()
                stageTimings = timings

                let recordingStart = Date()
                currentRecordingURL = url
                // Opens the cleanup and upload connections in the background while the user talks.
                prewarmConnections(cleanup: llmEnabled)

                // If Parakeet is active, preload models in the background to hide cold-start latency.
                // Residency is read first, in the same task, so the timing line says whether the
                // model was already loaded when this dictation began (no suspension on this path).
                if let pk = transcriber as? ParakeetTranscriptionProvider {
                    let epoch = sessionEpoch
                    let settingsAtStart = transcriberSettings
                    let requestedAt = DictationClock.now()
                    Task {
                        let resident = await pk.isResident(for: settingsAtStart)
                        await self.noteModelWarmAtStart(resident, epoch: epoch)
                        await pk.warmUp(requestedAt: requestedAt, settings: settingsAtStart)
                    }
                }
                if let qwen = transcriber as? QwenASRTranscriptionProvider {
                    Task { await qwen.warmUp() }
                }
                if let nano = transcriber as? CohereNanoTranscriptionProvider {
                    Task { await nano.warmUp() }
                }
                if let tiny = transcriber as? TinyASRTranscriptionProvider {
                    let settingsAtStart = transcriberSettings
                    Task { await tiny.warmUp(settings: settingsAtStart) }
                }

                if let soniox = transcriber as? SonioxStreamingProvider {
                    await soniox.updateSettings(transcriberSettings)
                    await soniox.setSessionGeneralContext(sonioxSessionFacts())
                    await soniox.setInputSampleRate(16_000)
                    try await soniox.beginRealtime()
                    do {
                        try recorder.startStreamingPCM16 { data in
                            soniox.enqueuePCM16(data)
                        }
                    } catch {
                        AppLog.dictation.error("Soniox streaming audio start failed; continuing with file fallback: \(error.localizedDescription)")
                        await soniox.abort()
                    }
                }

                if let xaiStreaming = transcriber as? XAIStreamingTranscriptionProvider {
                    try await xaiStreaming.beginRealtime(settings: transcriberSettings)
                    do {
                        try recorder.startStreamingPCM16 { data in
                            xaiStreaming.enqueuePCM16(data)
                        }
                    } catch {
                        AppLog.dictation.error("xAI streaming audio start failed; continuing with file fallback: \(error.localizedDescription)")
                        await xaiStreaming.abort()
                    }
                }

                // Parakeet Unified Live and TinyASR: the same recorder PCM feed, decoded on device.
                var isLocalLive = false
                if let local = transcriber as? any LocalLiveTranscribing,
                   await local.beginLiveStream(settings: transcriberSettings) {
                    do {
                        try recorder.startStreamingPCM16 { local.enqueuePCM16($0) }
                        isLocalLive = true
                    } catch {
                        AppLog.dictation.error(
                            "On-device live audio start failed; transcribing the file instead: \(error.localizedDescription)"
                        )
                        await local.endLiveDictation()
                    }
                }

                // Capture the streaming instance we just started so finalization targets *this*
                // object even if the active provider is swapped mid-session (settings change, etc.).
                if transcriber is SonioxStreamingProvider
                    || transcriber is XAIStreamingTranscriptionProvider
                    || isLocalLive {
                    activeStreamingProvider = transcriber
                } else {
                    activeStreamingProvider = nil
                }

                // Pre-capture screen context early so it is ready once recording stops
                preCapturedScreen = nil
                cancelTextContextCapture()
                clipboardSnapshotForSession = nil
                screenContextCaptureGeneration += 1
                let contextGeneration = screenContextCaptureGeneration

                if llmEnabled && screenContextEnabled, let target,
                   target.sessionEpoch == sessionEpoch {
                    screenContextCaptureTask?.cancel()
                    screenContextCaptureTask = Task {
                        await self.preCaptureScreenContext(of: target, generation: contextGeneration)
                    }
                }
                if clipboardContextEnabled {
                    await clipboardMonitor.refreshSnapshot()
                    clipboardSnapshotForSession = await clipboardMonitor.consumeClipboardIfRecent(referenceDate: recordingStart, window: clipboardWindowSeconds)
                }
                // The selection and the focused field are read now, whatever the Screen Context
                // setting, so the stop path never has to. This starts after the clipboard
                // snapshot above because the selection's copy fallback borrows the clipboard.
                if startEpoch == sessionEpoch, state == .recording {
                    startTextContextPreCapture(in: target)
                    startInsertionPreparation()
                }
            } catch {
                AppLog.dictation.error("Recording start failed: \(error.localizedDescription)")
                recorder.stopStreamingPCM16()
                if let soniox = transcriber as? SonioxStreamingProvider {
                    await soniox.abort()
                }
                if let xaiStreaming = transcriber as? XAIStreamingTranscriptionProvider {
                    await xaiStreaming.abort()
                }
                await (transcriber as? any LocalLiveTranscribing)?.endLiveDictation()
                _ = recorder.stopRecording()
                if autoMuteEnabled {
                    SystemAudioController.shared.endRecordingHold()
                }
                resetTransientSessionState()
                stageTimings = stageTimings ?? timings
                logStageTimings(outcome: "startFailed", recordingURL: nil)
                state = .error("Recording start failed: \(error.localizedDescription)")
            }
        case .recording:
            guard !stopInProgress else { return }
            markStopRequested(trigger)
            await stopAndProcess(userPrompt: userPrompt)
        default:
            break
        }
    }

    // Helper to detect effectively empty transcripts (empty or punctuation-only)
    private func looksEmptyOrPunctuation(_ s: String) -> Bool {
        // Empty/whitespace and punctuation-only ("...", "—", "…") both have no alphanumerics.
        return s.trimmingCharacters(in: .whitespacesAndNewlines).rangeOfCharacter(from: .alphanumerics) == nil
    }

    /// Finalizes the active streaming provider (or transcribes the file for non-streaming
    /// providers) and ALWAYS attempts a file-based recovery when streaming yields nothing
    /// usable. This is the single safety net that guarantees a recorded utterance is never
    /// silently dropped — covering Soniox (which can't transcribe files), websocket drops,
    /// thrown finalizers, and mid-session provider swaps.
    ///
    /// `previewSnapshot`: shadow mode's read of the preview at the capture stop. The stream's
    /// finalizer starts after it, so that read is always the text from before finalisation.
    private func finalizeTranscript(
        recordingFileURL: URL?,
        settings: TranscriptionSettings,
        previewSnapshot: Task<String, Never>? = nil
    ) async throws -> String {
        let streamer = activeStreamingProvider ?? transcriber

        // On-device engines stream only when their live session started (`activeStreamingProvider`).
        let isStreamingProvider = streamer is SonioxStreamingProvider
            || streamer is XAIStreamingTranscriptionProvider
            || activeStreamingProvider is any LocalLiveTranscribing

        // A stream whose finalizer only returns text starts finalizing now, alongside the audio
        // prep below, instead of after it. The silence gate still decides: a silent clip aborts
        // the stream and its text is never used.
        var streamFinalize: Task<String, Error>?
        if isStreamingProvider, recordingFileURL != nil, Self.finalizesAlongsideSilenceGate(streamer) {
            streamFinalize = Task { try await self.endStream(streamer, after: previewSnapshot) }
        }

        // Audio prep: make sure the recording is complete, then the silence gate. A silent clip
        // is never transcribed: no ASR, no fallback, no LLM, no insertion. The backup recording is
        // kept (it goes to history) so it can still be recovered.
        if let fileURL = recordingFileURL {
            let prepStart = now()
            await waitForCompleteRecording(fileURL)
            let analysis: DictationSilenceGate.Analysis?
            if streamFinalize != nil {
                // Off the actor, so the finalizer started above runs while the file is read.
                analysis = await Task.detached(priority: .userInitiated) {
                    DictationSilenceGate.analyze(fileURL: fileURL)
                }.value
            } else {
                analysis = DictationSilenceGate.analyze(fileURL: fileURL)
            }
            stageTimings?.audioPrep = now() - prepStart
            if let duration = analysis?.durationSeconds, duration > 0 { stageTimings?.audioSeconds = duration }
            if let analysis, !analysis.isSilent {
                let level = analysis.loudestWindowDBFS
                AppLog.dictation.log("Silence gate: loudest window \(level, format: .fixed(precision: 1), privacy: .public) dBFS; transcribing")
            }
            if let analysis, analysis.isSilent {
                let level = analysis.loudestWindowDBFS
                let floor = analysis.noiseFloorDBFS ?? DictationSilenceGate.floorDBFS
                AppLog.dictation.log("Silence gate: loudest window \(level, format: .fixed(precision: 1), privacy: .public) dBFS, floor \(floor, format: .fixed(precision: 1), privacy: .public) dBFS, sustained \(analysis.sustainedWindows, privacy: .public) windows, digital silence \(analysis.isDigitalSilence, privacy: .public), \(analysis.durationSeconds, format: .fixed(precision: 2), privacy: .public) s; skipping transcription")
                stageTimings?.outcome = "silent"
                // Exact zeros for longer than a tap: the mic delivered no signal at all (muted in
                // hardware, a closed lid, a stuck device), which a quiet room never does.
                if analysis.isDigitalSilence, analysis.durationSeconds >= Self.digitalSilenceNoticeSeconds {
                    await reportRecoveryFailure("The microphone sent no sound. Check that it is connected and not muted, or choose another in Settings → Audio.")
                }
                if isStreamingProvider {
                    // Close the stream (normal closure) and discard whatever it had. A finalizer
                    // already running ends with the abort; its result is never read. It is not
                    // waited for: it knows its own stream, so if it resumes after the next
                    // recording has begun another one it touches nothing there.
                    await abortStreamer(streamer)
                    streamFinalize?.cancel()
                }
                return ""
            }
        }

        // Non-streaming providers transcribe the recorded file directly. Errors here propagate
        // to the caller's error handler exactly as before (there is nothing to recover from).
        guard isStreamingProvider else {
            guard let fileURL = recordingFileURL else {
                throw NSError(domain: "DictationController", code: -1, userInfo: [NSLocalizedDescriptionKey: "No recording file"])
            }
            AppLog.dictation.log("Transcription start (file) provider=\(String(describing: type(of: self.transcriber)), privacy: .public) model=\(settings.model, privacy: .public) file=\(fileURL.lastPathComponent, privacy: .public)")
            stageTimings?.modelWarmAtASR = await modelResidency(settings: settings)
            let asrStart = now()
            defer { stageTimings?.asr = now() - asrStart }
            // Most of it is already transcribed; any doubt ends in the whole file below.
            if let transcript = await transcriptFromSegments(fileURL: fileURL) { return transcript }
            do {
                return try await transcriber.transcribe(fileURL: fileURL, settings: settings)
            } catch let qwenError as QwenASRError where qwenError.shouldFallBack {
                // Qwen failed its load check or decoded garbage. Never paste that: re-transcribe
                // the same recording with Parakeet (if downloaded) or the injected Groq fallback.
                return try await recoverFromUnusableQwen(qwenError, fileURL: fileURL, settings: settings)
            }
        }

        // Streaming providers: finalize, but never let a thrown finalizer lose the utterance —
        // fall through to the file fallback instead.
        let asrStart = now()
        defer { stageTimings?.asr = now() - asrStart }
        var transcript = ""
        do {
            if let streamFinalize {
                transcript = try await streamFinalize.value
            } else {
                transcript = try await endStream(streamer, after: previewSnapshot)
            }
        } catch {
            AppLog.dictation.error("Streaming finalize failed: \(SpeechEngineLog.describe(error), privacy: .public); attempting file fallback")
            await abortStreamer(streamer)
            transcript = ""
        }

        // Safety net: streaming produced nothing usable -> transcribe the backup recording.
        if looksEmptyOrPunctuation(transcript) {
            guard let fileURL = recordingFileURL else {
                AppLog.dictation.warning("Streaming empty and no backup recording available")
                return transcript
            }
            guard let fallback = fileCapableFallback(for: streamer) else {
                AppLog.dictation.warning("Streaming empty and no file-capable fallback (set a Groq API key to recover Soniox failures)")
                return transcript
            }
            let recoverySettings = Self.fileRecoverySettings(from: settings)
            AppLog.dictation.log("Streaming empty/punctuation-only; recovering via file transcription model=\(recoverySettings.model, privacy: .public)")
            await waitForCompleteRecording(fileURL)
            let recovered: String?
            do {
                recovered = try await fallback.transcribe(fileURL: fileURL, settings: recoverySettings)
            } catch {
                // Previously `try?` swallowed this. A 404/auth failure here means the utterance is
                // lost, so it must at least reach the log and the user-facing error surface.
                AppLog.dictation.error("File fallback failed: \(SpeechEngineLog.describe(error), privacy: .public)")
                await reportRecoveryFailure("Transcription recovery failed: \(error.localizedDescription)")
                recovered = nil
            }
            if let recovered, !looksEmptyOrPunctuation(recovered) {
                AppLog.dictation.log("Recovered \(recovered.count) chars via file fallback")
                transcript = recovered
            } else {
                AppLog.dictation.warning("File fallback produced empty/failed result")
            }
        }

        return transcript
    }

    /// Qwen leg of the finalize safety net. Picks Parakeet when a model is downloaded, else the
    /// injected Groq `fileFallbackTranscriber`, and tells the user which engine ran. Throws the
    /// recovery error when no fallback can produce text, so garbage is never inserted.
    private func recoverFromUnusableQwen(
        _ qwenError: QwenASRError,
        fileURL: URL,
        settings: TranscriptionSettings
    ) async throws -> String {
        let choice = QwenASRFallback.choice(language: settings.language)
        AppLog.dictation.error("Qwen unusable (\(SpeechEngineLog.describe(qwenError), privacy: .public)); falling back to \(choice.label, privacy: .public)")
        let recovered: String
        do {
            // The recording was made for on-device speech, so it goes to no cloud engine either.
            if keepsRecordingOnMac || cleansUpOnDevice, choice == .groq { throw QwenFallbackError.keptOnThisMac }
            let groq = fileFallbackTranscriber
            let recover: @Sendable () async throws -> String = {
                try await QwenASRFallback.transcribe(
                    fileURL: fileURL, choice: choice, settings: settings, groq: groq
                )
            }
            if choice == .groq {
                recovered = try await messagePrivacy.whileNotPrivate(recover)
            } else {
                recovered = try await recover()
            }
        } catch {
            let error: Error = choice == .groq && messagePrivacy.isPrivate ? QwenFallbackError.keptOnThisMac : error
            AppLog.dictation.error("Qwen fallback (\(choice.label, privacy: .public)) failed: \(SpeechEngineLog.describe(error), privacy: .public)")
            await reportRecoveryFailure(error.localizedDescription)
            throw error
        }
        AppLog.dictation.log("Recovered \(recovered.count) chars via Qwen fallback \(choice.label, privacy: .public)")
        await reportRecoveryFailure(QwenASRFallback.userNotice(for: qwenError, choice: choice))
        return recovered
    }

    /// A file-capable transcriber used to recover an empty streaming result. Soniox cannot
    /// transcribe files, so it uses the injected fallback (Groq). xAI streaming can transcribe
    /// its own backup recording directly.
    private func fileCapableFallback(for streamer: TranscriptionProvider) -> TranscriptionProvider? {
        if streamer is SonioxStreamingProvider { return fileFallbackTranscriber }
        return streamer
    }

    /// Streaming engines advertise model ids that the file-upload APIs reject — Groq answers
    /// `soniox-streaming` with 404 `model_not_found`, which `try?` then swallows, silently
    /// dropping the whole utterance. Recovery must therefore rewrite the endpoint AND the model
    /// to the file-capable equivalent before re-transcribing the backup recording.
    static func fileRecoverySettings(from settings: TranscriptionSettings) -> TranscriptionSettings {
        switch settings.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "soniox-streaming":
            return rewritten(settings,
                             endpoint: AppConfig.groqAudioTranscriptions,
                             model: AppConfig.defaultTranscriptionModel)
        case AppConfig.defaultXAIStreamingTranscriptionModel:
            return rewritten(settings,
                             endpoint: AppConfig.xaiSpeechToText,
                             model: AppConfig.defaultXAITranscriptionModel)
        default:
            return settings // already a file-capable engine
        }
    }

    private static func rewritten(_ settings: TranscriptionSettings,
                                  endpoint: URL,
                                  model: String) -> TranscriptionSettings {
        TranscriptionSettings(
            endpoint: endpoint,
            model: model,
            timeout: settings.timeout,
            language: settings.language,
            vocabularyTerms: settings.vocabularyTerms,
            context: settings.context
        )
    }

    /// Provider + settings that can actually transcribe a saved recording. Used by both the
    /// live empty-stream safety net and history reprocessing, so the two can never disagree.
    private func fileRecovery(
        for provider: TranscriptionProvider,
        settings: TranscriptionSettings
    ) -> (provider: TranscriptionProvider, settings: TranscriptionSettings)? {
        guard let fallback = fileCapableFallback(for: provider) else { return nil }
        return (fallback, Self.fileRecoverySettings(from: settings))
    }

    /// Finalizes a live stream and returns its transcript. `previewSnapshot` (shadow mode) is a
    /// read on the engine's own executor that began when the capture stopped; it is over by
    /// now in practice, and the finalizer would have queued behind it there anyway.
    private func endStream(
        _ streamer: TranscriptionProvider, after previewSnapshot: Task<String, Never>? = nil
    ) async throws -> String {
        _ = await previewSnapshot?.value
        if let soniox = streamer as? SonioxStreamingProvider { return try await soniox.endRealtime() }
        if let xaiStreaming = streamer as? XAIStreamingTranscriptionProvider {
            return try await xaiStreaming.endRealtime()
        }
        if let local = streamer as? any LocalLiveTranscribing { return try await local.endLiveStream() }
        return ""
    }

    /// Whether a stream may finalize while the silence gate is still reading the recording.
    /// True where an abort that lands mid-finalize just discards the text (xAI streaming and
    /// on-device live engines). Soniox reports stream errors to the user from inside its finalizer,
    /// so it waits for the gate: a clip the gate discards must never surface a stream error.
    static func finalizesAlongsideSilenceGate(_ streamer: TranscriptionProvider) -> Bool {
        streamer is XAIStreamingTranscriptionProvider || streamer is any LocalLiveTranscribing
    }

    /// Best-effort abort of whichever streaming provider is active (used when finalize throws).
    private func abortStreamer(_ streamer: TranscriptionProvider) async {
        if let soniox = streamer as? SonioxStreamingProvider { await soniox.abort() }
        else if let xaiStreaming = streamer as? XAIStreamingTranscriptionProvider { await xaiStreaming.abort() }
        else if let local = streamer as? any LocalLiveTranscribing { await local.abortLiveStream() }
    }

    private func stopAndProcess(
        userPrompt: String,
        onCaptureStopped: (@Sendable () async -> Void)? = nil
    ) async {
        guard state == .recording, !stopInProgress else { return }
        stopInProgress = true
        defer { stopInProgress = false }
        // A long dictation can outlive the connections opened at its start; the release tail
        // is long enough to open them again. Does nothing when they were opened recently. The
        // built-in model was already told to load.
        prewarmConnections(cleanup: llmEnabled && !cleansUpOnDevice)
        // Shadow mode only: reads the streaming preview now and 150 ms from now, on the
        // engine's executor. Nothing here waits for it.
        var shadow = speculativeShadowAtStop()
        let releasedAt = captureClock()
        startReleaseOverlap(userPrompt: userPrompt, releasedAt: releasedAt)
        // Keep recording through the release tail; a cancel during it ends the session here.
        guard await recordReleaseTail(releasedAt: releasedAt) else {
            shadow?.cancel()
            return
        }
        shadow?.releaseTailEnded()
        let captureStopStart = now()
        // Past the tail a cancel can no longer discard this recording.
        state = .transcribing
        AppLog.dictation.log("Stop requested provider=\(String(describing: type(of: self.transcriber)), privacy: .public) model=\(self.transcriberSettings.model, privacy: .public)")
        // Stop live streaming if active
        AppLog.dictation.log("Stopping streaming recorder")
        recorder.stopStreamingPCM16()
        // Do NOT abort streaming providers here; we want them to finalize
        // and provide a fast, low-latency final transcript.

        AppLog.dictation.log("Stopping file recorder")
        let capture = await recorder.stopRecordingAndWaitForFinish() // Always have file as backup
        let recordingFileURL = capture.url
        recordingFinishedCleanly = capture.finishedSuccessfully
        stageTimings?.tap = capture.tapDiagnostics
        noteCaptureStopped(since: captureStopStart, then: onCaptureStopped)
        shadow?.captureStopped()
        if let recordingFileURL {
            AppLog.dictation.log("File recorder finalized file=\(recordingFileURL.lastPathComponent, privacy: .public)")
        } else {
            AppLog.dictation.warning("File recorder returned nil URL")
        }
        
        if autoMuteEnabled {
            SystemAudioController.shared.endRecordingHold()
        }

        let pipeId = OSSignpostID(log: spLog)
        os_signpost(.begin, log: spLog, name: "HW.pipeline.total", signpostID: pipeId)
        defer {
            logStageTimings(outcome: nil, recordingURL: recordingFileURL)
            resetTransientSessionState()
            os_signpost(.end, log: spLog, name: "HW.pipeline.total", signpostID: pipeId)
        }

        // Kept locally: once this session ends, the next one may start while its entry is saved.
        let app = contextTarget
        let captureModeForSession: ScreenContextCaptureMode = {
            if preCapturedScreen != nil { return .text }
            return screenContextCaptureMode
        }()
        var activeTextFieldForHistory: String? = nil

        do {
            let overallStart = Date()
            state = .transcribing
            let t0 = Date()
            var transcript: String = ""
            var hotkeySettings = TranscriptionSettings(
                endpoint: transcriberSettings.endpoint,
                model: transcriberSettings.model,
                timeout: transcriberSettings.timeout,
                language: transcriberSettings.language,
                vocabularyTerms: transcriberSettings.vocabularyTerms,
                context: "hotkey"
            )
            hotkeySettings.onDeviceScreenTerms = onDeviceScreenTerms(preCapturedScreen?.terms)

            os_signpost(.begin, log: spLog, name: "HW.file.transcribe", signpostID: pipeId)
            transcript = try await finalizeTranscript(
                recordingFileURL: recordingFileURL, settings: hotkeySettings,
                previewSnapshot: shadow?.atCaptureStop
            )
            await (activeStreamingProvider as? any LocalLiveTranscribing)?.endLiveDictation()
            let transcribeDT = Date().timeIntervalSince(t0)
            AppLog.dictation.log("Transcription done in \(transcribeDT, format: .fixed(precision: 3))s")
            os_signpost(.end, log: spLog, name: "HW.file.transcribe", signpostID: pipeId)
            let vocabularyStart = now()
            transcript = applyVocabularyCorrections(to: transcript)
            let contextStart = now()
            stageTimings?.vocabulary = contextStart - vocabularyStart
            if let shadow, !looksEmptyOrPunctuation(transcript) {
                startSpeculativeHits(shadow, finalTranscript: transcript)
            }

            // Read when recording started; whatever that found by now is used, without waiting.
            let textContext = takeTextContext()
            let selected = textContext.selectedText
            let activeTextField = textContext.activeTextField
            activeTextFieldForHistory = activeTextField?.text
            stageTimings?.contextGather = now() - contextStart

            // Skip LLM and insertion if transcript is still empty after all fallbacks
            if looksEmptyOrPunctuation(transcript) {
                AppLog.dictation.warning("Transcript empty or punctuation-only; skipping LLM and insertion")
                let silent = stageTimings?.outcome == "silent"
                if !silent { stageTimings?.outcome = "empty" }
                await endSession(.idle)
                // Record history entry with empty transcript
                await history?.append(
                    fileURL: recordingFileURL ?? currentRecordingURL,
                    appName: app?.appName,
                    bundleID: screenContextEnabled ? app?.bundleID : nil,
                    transcript: transcript,
                    output: "",
                    screenContext: nil,
                    screenContextMethod: nil,
                    screenImage: nil,
                    selectedText: selected,
                    activeTextField: activeTextFieldForHistory,
                    llmSystemMessage: nil,
                    llmUserMessage: nil,
                    transcriptionModel: transcriberSettings.model,
                    llmModel: nil,
                    transcriptionSeconds: transcribeDT,
                    llmSeconds: nil,
                    totalSeconds: Date().timeIntervalSince(overallStart),
                    promptID: currentPrompt?.id,
                    captureOutcome: silent ? .silent : .transcriptionFailed
                )
                return
            }

            if llmEnabled && screenContextEnabled {
                stageTimings?.screenContextState = settleScreenContext()
                stageTimings?.screenContextTier = preCapturedScreen?.method.rawValue
            } else {
                stageTimings?.screenContextState = .disabled
            }

            var output = transcript
            var llmDT: TimeInterval = 0
            
            var screenTermsForPrompt: String? = nil
            var screenTermsForHistory: String? = nil
            var screenMethod: String? = nil
            var userMsgForHistory: String? = nil
            let systemForHistory = llmEnabled ? llmSettings.systemPrompt : nil
            if llmEnabled {
                state = .processing
                let promptStart = now()
                let prompt = cleanupPrompt(transcript: transcript, textContext: textContext)
                let userMsg = prompt.userMessage
                screenTermsForPrompt = prompt.screenTerms
                screenTermsForHistory = prompt.screenTermsForHistory
                screenMethod = prompt.screenMethod
                AppLog.dictation.log("Prompt context lengths: transcript=\(transcript.count) selected=\(selected?.count ?? 0) activeField=\(activeTextField?.text.count ?? 0) screen=\(screenTermsForPrompt?.count ?? 0) clipboard=\(self.clipboardSnapshotForSession?.count ?? 0)")
                // Capture full user message for history
                userMsgForHistory = userMsg
                AppLog.dictation.log("LLM processing start")
                os_signpost(.begin, log: spLog, name: "HW.llm.process", signpostID: pipeId)
                // Monotonic, so a wall-clock adjustment mid-request cannot skew the duration.
                let llmStart = now()
                let gatheredBeforePrompt = stageTimings?.contextGather ?? 0
                stageTimings?.contextGather = gatheredBeforePrompt + (llmStart - promptStart)
                var earlySeconds: TimeInterval?
                do {
                    let call = cleanupCall(prompt, userPrompt: userPrompt, transcript: transcript)
                    let answer: StreamedCleanup
                    if let early = takeEarlyCleanup(matching: call) {
                        let result = await early.value
                        answer = result.answer
                        earlySeconds = result.seconds
                        stageTimings?.overlap.llmRequest = result.seconds
                    } else {
                        answer = await call.send()
                    }
                    noteCleanup(answer)
                    output = try PromptBuilder.removingCursorMarker(from: answer.result.get())
                    if Self.isDictationCleanup(currentPrompt), Self.isBlank(output),
                       DeterministicDictationFormatter.format(transcript) != "" {
                        stageTimings?.llmOutcome = .error
                        output = transcript
                    }

                    stageTimings?.llm = now() - llmStart
                    llmDT = earlySeconds ?? (now() - llmStart)
                    AppLog.dictation.log("LLM processing done in \(llmDT, format: .fixed(precision: 3))s")
                    os_signpost(.end, log: spLog, name: "HW.llm.process", signpostID: pipeId)
                } catch {
                    let ns = error as NSError
                    stageTimings?.llm = now() - llmStart
                    llmDT = earlySeconds ?? (now() - llmStart)
                    AppLog.dictation.error("LLM error after \(llmDT, format: .fixed(precision: 3))s: \(ns.localizedDescription) domain=\(ns.domain) code=\(ns.code)")
                    // Fallback to raw transcript on LLM failure
                    output = transcript
                }
            }

            // Spoken command sentences without cleanup, before the user's spelling rules.
            var formattedLocally = false
            if !llmEnabled,
               formattingDefaults.bool(forKey: DeterministicDictationFormatter.enabledKey),
               let formatted = DeterministicDictationFormatter.format(output) {
                output = formatted
                formattedLocally = true
            }
            let rules = AppConfig.defaults.string(forKey: "vocab.spelling") ?? ""
            if formattedLocally {
                let replaced = TextReplacement.apply(to: output, withRules: rules)
                output = DeterministicDictationFormatter.finishForInsertion(replaced)
            } else {
                output = TextReplacement.forInsertion(output, rules: rules)
            }

            state = .inserting
            os_signpost(.begin, log: spLog, name: "HW.insert.total", signpostID: pipeId)
            let pasteStart = now()
            var pasteMethod = DictationPasteMethod.none
            if !output.isEmpty {
                // Pasting over a clipboard that a cancelled copy is still restoring would lose
                // what the user had on it.
                if textContextReadAbandoned { await screenContext.clipboardCopyEnded() }
                pasteMethod = inserter.insert(
                    output, targetProcessIdentifier: contextTarget?.pasteProcessIdentifier
                )
            }
            let pasteEnd = now()
            stageTimings?.paste = pasteEnd - pasteStart
            stageTimings?.pasteMethod = pasteMethod
            // A blocked, untrusted or skipped insertion is not a paste: it gets its own outcome
            // and no paste-issued time, so it never counts as a stop-to-paste measurement.
            stageTimings?.outcome = pasteMethod.outcome
            if pasteMethod.issuedPaste { stageTimings?.pasteIssued = pasteEnd }
            os_signpost(.end, log: spLog, name: "HW.insert.total", signpostID: pipeId)
            // Paste Last uses this text until History has it, so the notice below can be acted
            // on at once, even while the entry is still being saved.
            let unpublishedID = noteUnpublishedOutput(output)
            // Sent before the state change below, on the same ordered stream, so it always
            // arrives first. Only a paste that was actually sent earns "inserted"; a blocked,
            // untrusted or unavailable target gets its notice, and empty output stays quiet.
            if pasteMethod.issuedPaste {
                eventContinuation?.yield(.inserted)
            } else if let notice = pasteMethod.notice {
                eventContinuation?.yield(.pasteNotIssued(notice: notice))
            }

            await endSession(.idle)

            // Record history entry
            let totalDT = Date().timeIntervalSince(overallStart)
            let imageForHistory: ScreenCaptureSnapshot? = nil
            await history?.append(
                fileURL: recordingFileURL ?? currentRecordingURL,
                appName: app?.appName,
                bundleID: screenContextEnabled ? app?.bundleID : nil,
                transcript: transcript,
                output: output,
                screenContext: screenTermsForHistory,
                screenContextMethod: screenMethod,
                screenImage: imageForHistory,
                selectedText: selected,
                activeTextField: activeTextFieldForHistory,
                llmSystemMessage: systemForHistory,
                llmUserMessage: userMsgForHistory,
                transcriptionModel: transcriberSettings.model,
                llmModel: llmEnabled ? llmSettings.model : nil,
                transcriptionSeconds: transcribeDT,
                llmSeconds: llmEnabled ? llmDT : nil,
                totalSeconds: totalDT,
                promptID: currentPrompt?.id,
                captureOutcome: output.isEmpty ? .cleared : nil,
                onPublished: { Task { await self.clearUnpublishedOutput(unpublishedID) } }
            )
            if history == nil { clearUnpublishedOutput(unpublishedID) }
        } catch {
            AppLog.dictation.error("Pipeline error: \(SpeechEngineLog.describe(error), privacy: .public)")
            stageTimings?.outcome = "error"
            // Persist audio so the user can reprocess later even on failure
            let imageForHistory: ScreenCaptureSnapshot? = nil
            let textForHistory = (captureModeForSession == .text) ? preCapturedScreen?.contextText : nil
            // Whatever the read at recording start found; a failure never starts another read.
            let textContextForHistory = takeTextContext()
            let historyEntry = await history?.append(
                fileURL: recordingFileURL,
                appName: app?.appName,
                bundleID: screenContextEnabled ? app?.bundleID : nil,
                transcript: "",
                output: "",
                screenContext: textForHistory,
                screenContextMethod: (captureModeForSession == .text) ? preCapturedScreen?.method.rawValue : imageForHistory?.method.rawValue,
                screenImage: imageForHistory,
                selectedText: textContextForHistory.selectedText,
                activeTextField: activeTextFieldForHistory ?? textContextForHistory.activeTextField?.text,
                llmSystemMessage: llmEnabled ? llmSettings.systemPrompt : nil,
                llmUserMessage: nil,
                transcriptionModel: transcriberSettings.model,
                llmModel: llmEnabled ? llmSettings.model : nil,
                transcriptionSeconds: nil,
                llmSeconds: nil,
                totalSeconds: nil,
                promptID: currentPrompt?.id,
                captureOutcome: .transcriptionFailed
            )
            var message = error.localizedDescription
            // Said only once it is true: the entry can fail to save.
            if error as? QwenFallbackError == .keptOnThisMac, let historyEntry,
               await history?.hasRecording(ofSaved: historyEntry) == true {
                message += " Try again from History."
            }
            await endSession(.error(message))
        }
    }

    func currentState() -> State { state }

    func updateLLMEnabled(_ enabled: Bool) { self.llmEnabled = enabled }
    func updateScreenContextEnabled(_ enabled: Bool) { self.screenContextEnabled = enabled }
    func updateScreenContextCaptureMode(_ mode: ScreenContextCaptureMode) { self.screenContextCaptureMode = mode }
    func updateClipboardContextEnabled(_ enabled: Bool) {
        clipboardContextEnabled = enabled
        Task { await clipboardMonitor.setMonitoringEnabled(enabled) }
        if !enabled {
            clipboardSnapshotForSession = nil
            Task { await clipboardMonitor.clear() }
        }
    }

    func setUseAXInsertion(_ enabled: Bool) { inserter.useAXInsertion = enabled }

    private func applyVocabularyCorrections(to transcript: String) -> String {
        let vocabulary = AppConfig.defaults.string(forKey: "vocab.custom") ?? ""
        let corrected = VocabularyTextCorrector.apply(to: transcript, vocabulary: vocabulary)
        if corrected != transcript {
            AppLog.dictation.log("Applied deterministic vocabulary corrections")
        }
        return corrected
    }

    private func resetTransientSessionState() {
        recordingFinishedCleanly = false
        screenContextCaptureTask?.cancel()
        screenContextCaptureTask = nil
        activeStreamingProvider = nil
        currentRecordingURL = nil
        contextTarget = nil
        preCapturedScreen = nil
        clipboardSnapshotForSession = nil
        screenContextCaptureGeneration += 1
        discardSessionPreparation()
        captureStoppedCallback = nil
        speculativeHitsTask = nil
        discardSegments()
        recorder.captureProfile = .standard16k
    }

    /// Ends the reads that started with the recording and releases what they kept.
    private func discardSessionPreparation() {
        cancelTextContextCapture()
        insertionPreparationTask?.cancel()
        insertionPreparationTask = nil
        inserter.discardPreparedInsertion()
    }

    /// Decides what the cleanup prompt gets from the screen: the terms in place when the
    /// transcript arrives, or none. Never waits; whatever is still running is stopped. Local
    /// terms it had already extracted stay cached for the next dictation into that window.
    private func settleScreenContext() -> DictationScreenContextState {
        let isRunning = screenContextCaptureTask != nil
        stopScreenContextCapture()
        let state: DictationScreenContextState =
            preCapturedScreen != nil ? .ready : isRunning ? .notReady : .noTerms
        AppLog.dictation.log("Screen context after transcription: \(state.rawValue, privacy: .public)")
        return state
    }

    /// Cancels the screen capture (it stops reading the screen and refining terms) and makes
    /// sure nothing it still returns is stored.
    private func stopScreenContextCapture() {
        screenContextCaptureTask?.cancel()
        screenContextCaptureTask = nil
        screenContextCaptureGeneration += 1
    }

    /// Opens the connections the stop path is about to use, in the background and without
    /// waiting. Each host is opened at most once in a while, so calling this twice costs nothing.
    private func prewarmConnections(cleanup: Bool) {
        if cleanup, cleansUpOnDevice {
            let start = LocalCleanupRequest.start(settings: llmSettings)
            Task { [localCleanup] in try? await localCleanup.warmUp(reading: start) }
        } else if cleanup {
            llm.prewarmConnection(settings: llmSettings)
        }
        (transcriber as? TranscriptionConnectionPrewarming)?
            .prewarmConnection(settings: transcriberSettings)
    }

    // MARK: - Session configuration, release tail, recording completion

    /// Whether a dictation is between its start and its end (recording through inserting), or
    /// a reprocess is running, including while it waits on History between its own stages.
    private var isSessionActive: Bool {
        if reprocessID != nil { return true }
        switch state {
        case .idle, .error: return false
        case .recording, .transcribing, .processing, .inserting: return true
        }
    }

    /// Whether a dictation or a reprocess is in progress, as Paste Last sees it.
    func hasActiveOperation() -> Bool { isSessionActive }

    /// Applies a whole configuration in one actor step. During a session it is kept for the next
    /// one instead, so a settings change (engine, model, prompt) never switches the provider or
    /// model a recording in progress finishes with.
    func apply(_ configuration: DictationConfiguration) {
        if isSessionActive {
            deferredConfiguration = configuration
            return
        }
        deferredConfiguration = nil
        applyNow(configuration)
        updateSelectedTextEnabled(configuration.selectedTextEnabled)
        updateActiveTextFieldEnabled(configuration.activeTextFieldEnabled)
    }

    private func applyDeferredConfigurationIfIdle() {
        guard !isSessionActive, let deferred = deferredConfiguration else { return }
        apply(deferred)
    }

    private func applyNow(_ configuration: DictationConfiguration) {
        if let provider = configuration.transcriber { transcriber = provider }
        transcriberSettings = configuration.transcriberSettings
        llm = configuration.llm
        llmSettings = configuration.llmSettings
        llmEnabled = configuration.llmEnabled
        isConfiguredToStayOnMac = configuration.keepsRecordingOnMac
        screenContextEnabled = configuration.screenContextEnabled
        screenContextCaptureMode = configuration.screenContextCaptureMode
        updateClipboardContextEnabled(configuration.clipboardContextEnabled)
        autoMuteEnabled = configuration.autoMuteEnabled
    }

    /// Waits out the release tail while still recording. False when the session was cancelled
    /// (or replaced) during the tail, in which case the caller must do nothing more.
    /// With the default tail and a recorder that reports frame levels, the tail can extend
    /// (`DictationReleaseTail`: 200 ms, up to 600 ms while speech continues); otherwise it is fixed.
    private func recordReleaseTail(releasedAt: TimeInterval) async -> Bool {
        let epoch = sessionEpoch
        releaseTailStartedAt = now()
        // A cancel ends the session during the tail and records the tail itself. By the time
        // this resumes, a newer session may own the timings, so a stale tail writes nothing.
        defer { if epoch == sessionEpoch { noteReleaseTailEnded() } }
        if releaseTail > 0 {
            let frames = releaseTail == Self.defaultReleaseTail ? recorder.releaseTailFrames : nil
            // Measured from the stop reaching the controller, like the fixed tail, so it is never
            // shorter than before even when a chord guard delayed it past the physical key-up.
            let tail = Task { [releaseTail, fixedTailWait] in
                guard let frames else {
                    if let fixedTailWait {
                        try await fixedTailWait()
                        return DictationReleaseTail.Ending(reason: .fixed)
                    }
                    try await DictationReleaseTail.waitForFixedTail(releaseTail, releasedAt: releasedAt)
                    return DictationReleaseTail.Ending(reason: .fixed)
                }
                // Woken by the 200 ms floor, the 600 ms cap or a new frame; never polled.
                return try await DictationReleaseTail.waitUntilFinished(frames: frames, releasedAt: releasedAt)
            }
            releaseTailTask = tail
            let ending = try? await tail.value
            if releaseTailTask == tail { releaseTailTask = nil }
            guard let ending else { return false }
            if epoch == sessionEpoch { stageTimings?.tailEnding = ending }
        }
        return epoch == sessionEpoch && state == .recording
    }

    /// The recorder's finish delegate already reported a complete file; only the safety-timeout
    /// path (or an error) still polls for the file size to settle.
    private func waitForCompleteRecording(_ url: URL) async {
        if recordingFinishedCleanly { return }
        AppLog.dictation.log("Waiting for stable file file=\(url.lastPathComponent, privacy: .public)")
        await Self.waitUntilFileIsStable(url)
    }

    // MARK: - Stage timings

    /// Records when the stop was asked for: the key release (or toggle press) event time.
    private func markStopRequested(_ trigger: DictationTriggerTimes?) {
        guard stageTimings != nil, stageTimings?.keyUp == nil else { return }
        let entered = now()
        stageTimings?.keyUp = trigger?.keyEvent ?? trigger?.callback ?? entered
        stageTimings?.stopEntered = entered
    }

    /// Records the length of the release tail in progress, once, for the session it belongs to.
    private func noteReleaseTailEnded() {
        guard let startedAt = releaseTailStartedAt else { return }
        releaseTailStartedAt = nil
        stageTimings?.releaseTail = now() - startedAt
    }

    /// Records how the cleanup request went: first-token time, whether it was hedged, and how
    /// it ended. A request that was not streamed (a local model server) has an outcome only.
    private func noteCleanup(_ answer: StreamedCleanup) {
        stageTimings?.llmFirstToken = answer.report?.firstToken
        stageTimings?.llmHedged = answer.report?.hedged
        stageTimings?.llmOutcome = DictationCleanupOutcome(answer.result)
        // Only an answer that is used says anything about its provider's speed.
        answer.learn()
    }

    /// Shadow mode for a speculative cleanup request (`DictationSpeculativeShadow`). Only where
    /// one could ever be sent: cleanup is on, the engine streams and has a preview, and the
    /// prompt keeps no conversation.
    private func speculativeShadowAtStop() -> DictationSpeculativeShadow? {
        guard llmEnabled, currentPrompt?.conversationModeEnabled != true,
              let source = activeStreamingProvider as? any DictationPreviewTranscriptProviding
        else { return nil }
        return DictationSpeculativeShadow(source: source)
    }

    /// Compares the snapshots with the final transcript and puts the result on the timing
    /// line. The snapshots get the vocabulary corrections the final transcript got, since a
    /// speculative request would have been built from the corrected text.
    /// Starts comparing the shadow snapshots with the final transcript. Log-only work (up to
    /// three vocabulary-correction passes), so it runs off the actor while the LLM request goes
    /// out; `endSession` waits for it and records the flags.
    private func startSpeculativeHits(
        _ shadow: DictationSpeculativeShadow, finalTranscript: String
    ) {
        let vocabulary = AppConfig.defaults.string(forKey: "vocab.custom") ?? ""
        speculativeHitsTask = Task.detached(priority: .utility) {
            await shadow.hits(finalTranscript: finalTranscript) {
                VocabularyTextCorrector.apply(to: $0, vocabulary: vocabulary)
            }
        }
    }

    private func collectSpeculativeHits() async {
        guard let task = speculativeHitsTask else { return }
        speculativeHitsTask = nil
        let hits = await task.value
        stageTimings?.specHitKeyUp = hits.keyUp
        stageTimings?.specHit150ms = hits.afterDelay
        stageTimings?.specHitCaptureStop = hits.captureStop
    }

    /// Marks the capture as stopped and starts the caller's capture-stopped callback. The
    /// callback (a main-actor hop) runs alongside transcription instead of ahead of it; it is
    /// timed on its own and waited for before the session ends (`endSession`).
    private func noteCaptureStopped(
        since captureStopStart: TimeInterval,
        then onCaptureStopped: (@Sendable () async -> Void)?
    ) {
        let stoppedAt = now()
        stageTimings?.captureStop = stoppedAt - captureStopStart
        stageTimings?.captureStopped = stoppedAt
        guard let onCaptureStopped else { return }
        let clock = now
        captureStoppedCallback = Task.detached(priority: .userInitiated) {
            await onCaptureStopped()
            return clock() - stoppedAt
        }
    }

    /// Leaves the active part of a session. The capture-stopped callback has always finished
    /// by the time the state changes here, so `finish` still returns only after it ran, and its
    /// time (from the capture stopping to the callback returning) reaches the timing line.
    private func endSession(_ newState: State) async {
        await collectSpeculativeHits()
        if let callback = captureStoppedCallback {
            captureStoppedCallback = nil
            stageTimings?.onCaptureStopped = await callback.value
        }
        state = newState
    }

    private func noteModelWarmAtStart(_ resident: Bool, epoch: Int) {
        guard epoch == sessionEpoch else { return }
        stageTimings?.modelWarmAtStart = resident
    }

    /// Whether the model the next transcription would use is already loaded (local engines only).
    private func modelResidency(settings: TranscriptionSettings) async -> Bool? {
        if let parakeet = transcriber as? ParakeetTranscriptionProvider {
            return await parakeet.isResident(for: settings)
        }
        return nil
    }

    /// Emits the `[Timing]` line for the dictation in progress, once.
    private func logStageTimings(outcome: String?, recordingURL: URL?) {
        guard var timings = stageTimings else { return }
        stageTimings = nil
        if let outcome { timings.outcome = outcome }
        if timings.audioSeconds == nil, let recordingURL {
            timings.audioSeconds = Self.audioDuration(of: recordingURL)
        }
        let line = timings.logLine()
        AppLog.dictation.log("\(line, privacy: .public)")
        onStageTimings?(timings)
    }

    private static func audioDuration(of url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else {
            return nil
        }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    // Explicit controls for UI actions
    /// Stops after the release tail and processes. `onCaptureStopped` runs once the recorder has
    /// stopped (before transcription), not at all if the session is cancelled during the tail.
    func finish(
        userPrompt: String,
        activePrompt: PromptConfiguration? = nil,
        trigger: DictationTriggerTimes? = nil,
        onCaptureStopped: (@Sendable () async -> Void)? = nil
    ) async {
        guard state == .recording, !stopInProgress else { return }
        self.currentPrompt = activePrompt
        markStopRequested(trigger)
        await stopAndProcess(userPrompt: userPrompt, onCaptureStopped: onCaptureStopped)
    }

    /// `savesFailedRecording`: a recording that cannot be transcribed goes to History, where it
    /// can be transcribed again, and the error is an `UntranscribedRecordingError`. One that no
    /// cloud engine may help with is always kept.
    func finishTranscriptionOnly(
        activePrompt: PromptConfiguration? = nil,
        savesFailedRecording: Bool = false,
        trigger: DictationTriggerTimes? = nil,
        onCaptureStopped: (@Sendable () async -> Void)? = nil
    ) async throws -> TranscriptionOnlyResult? {
        guard state == .recording, !stopInProgress else { return nil }
        self.currentPrompt = activePrompt
        markStopRequested(trigger)
        stopInProgress = true
        defer { stopInProgress = false }
        // Settings changed meanwhile are applied before the result is made.
        let cleanupModel = llmSettings.model
        let privacy = messagePrivacy
        prewarmConnections(cleanup: false)
        // Never from parts, also when the start did not know that only the text is wanted.
        discardSegments()
        guard await recordReleaseTail(releasedAt: captureClock()) else { return nil }
        let captureStopStart = now()
        state = .transcribing

        AppLog.dictation.log("Stop requested for transcription-only flow provider=\(String(describing: type(of: self.transcriber)), privacy: .public) model=\(self.transcriberSettings.model, privacy: .public)")
        recorder.stopStreamingPCM16()

        let capture = await recorder.stopRecordingAndWaitForFinish()
        let recordingFileURL = capture.url
        recordingFinishedCleanly = capture.finishedSuccessfully
        stageTimings?.tap = capture.tapDiagnostics
        noteCaptureStopped(since: captureStopStart, then: onCaptureStopped)
        if autoMuteEnabled {
            SystemAudioController.shared.endRecordingHold()
        }

        let pipeId = OSSignpostID(log: spLog)
        os_signpost(.begin, log: spLog, name: "HW.pipeline.transcriptionOnly", signpostID: pipeId)
        defer {
            logStageTimings(outcome: nil, recordingURL: recordingFileURL)
            resetTransientSessionState()
            os_signpost(.end, log: spLog, name: "HW.pipeline.transcriptionOnly", signpostID: pipeId)
        }

        let app = contextTarget
        let overallStart = Date()
        let activeTextFieldForHistory: String?
        do {
            state = .transcribing
            let t0 = Date()
            var transcript = ""
            var hotkeySettings = TranscriptionSettings(
                endpoint: transcriberSettings.endpoint,
                model: transcriberSettings.model,
                timeout: transcriberSettings.timeout,
                language: transcriberSettings.language,
                vocabularyTerms: transcriberSettings.vocabularyTerms,
                context: "hermes"
            )
            hotkeySettings.onDeviceScreenTerms = onDeviceScreenTerms(preCapturedScreen?.terms)

            os_signpost(.begin, log: spLog, name: "HW.file.transcribe", signpostID: pipeId)
            transcript = try await finalizeTranscript(recordingFileURL: recordingFileURL, settings: hotkeySettings)
            await (activeStreamingProvider as? any LocalLiveTranscribing)?.endLiveDictation()
            let transcribeDT = Date().timeIntervalSince(t0)
            os_signpost(.end, log: spLog, name: "HW.file.transcribe", signpostID: pipeId)
            let vocabularyStart = now()
            transcript = applyVocabularyCorrections(to: transcript)
            let contextStart = now()
            stageTimings?.vocabulary = contextStart - vocabularyStart
            let isSilent = stageTimings?.outcome == "silent"
            stageTimings?.outcome = "transcriptOnly"

            let textContext = takeTextContext()
            let selected = textContext.selectedText
            activeTextFieldForHistory = textContext.activeTextField?.text
            stageTimings?.contextGather = now() - contextStart

            await endSession(.idle)
            return TranscriptionOnlyResult(
                fileURL: recordingFileURL ?? currentRecordingURL,
                appName: app?.appName,
                bundleID: screenContextEnabled ? app?.bundleID : nil,
                transcript: transcript,
                screenContext: preCapturedScreen?.contextText,
                screenContextMethod: preCapturedScreen?.method.rawValue,
                selectedText: selected,
                activeTextField: activeTextFieldForHistory,
                transcriptionModel: transcriberSettings.model,
                transcriptionSeconds: transcribeDT,
                totalSeconds: Date().timeIntervalSince(overallStart),
                clipboardText: clipboardSnapshotForSession,
                isSilent: isSilent,
                cleanupModel: cleanupModel,
                privacy: privacy
            )
        } catch {
            AppLog.dictation.error("Transcription-only pipeline error: \(SpeechEngineLog.describe(error), privacy: .public)")
            stageTimings?.outcome = "error"
            var historyEntry: UUID?
            let savesFailedRecording = savesFailedRecording || keepsRecordingOnMac
            if savesFailedRecording {
                historyEntry = await history?.append(
                    fileURL: recordingFileURL,
                    appName: app?.appName,
                    bundleID: screenContextEnabled ? app?.bundleID : nil,
                    transcript: "",
                    output: "",
                    screenContext: nil,
                    screenContextMethod: nil,
                    screenImage: nil,
                    selectedText: nil,
                    activeTextField: nil,
                    transcriptionModel: transcriberSettings.model,
                    llmModel: nil,
                    transcriptionSeconds: nil,
                    llmSeconds: nil,
                    totalSeconds: nil,
                    promptID: activePrompt?.id,
                    captureOutcome: .transcriptionFailed
                )
            }
            await endSession(.error(error.localizedDescription))
            guard savesFailedRecording else { throw error }
            throw UntranscribedRecordingError(
                historyEntry: historyEntry, reason: error.localizedDescription)
        }
    }

    func cancel() async {
        // Cancel only applies to active recording; do not emit any output or history
        guard state == .recording else { return }
        // Ends a release tail in progress too: its stop resumes into a newer epoch and returns.
        // The tail is timed here, before the line below is logged, because that stop no longer
        // owns this session's timings when it resumes.
        noteReleaseTailEnded()
        sessionEpoch += 1
        llm.cancelKeyWarmUp()
        discardSegments()
        releaseTailTask?.cancel()
        releaseTailTask = nil
        // Stop live mic streaming if active
        recorder.stopStreamingPCM16()
        // Abort the active streaming provider session immediately (best-effort)
        await abortStreamer(activeStreamingProvider ?? transcriber)
        await (activeStreamingProvider as? any LocalLiveTranscribing)?.endLiveDictation()
        activeStreamingProvider = nil
        // Stop file recording and delete any created file
        _ = recorder.stopRecording()
        
        if autoMuteEnabled {
            SystemAudioController.shared.endRecordingHold()
        }
        
        if let url = currentRecordingURL { try? FileManager.default.removeItem(at: url) }
        currentRecordingURL = nil
        logStageTimings(outcome: "cancelled", recordingURL: nil)
        // Reset any pre-captured context, and stop the screen capture if it is still running.
        preCapturedScreen = nil
        clipboardSnapshotForSession = nil
        stopScreenContextCapture()
        contextTarget = nil
        discardSessionPreparation()
        Task { await clipboardMonitor.clear() }
        // Return to idle; no processing/transcription/insertion/history occurs
        state = .idle
    }

    /// Pastes `text` now, into whatever app is frontmost (the Paste Last shortcut). Refused,
    /// before any state change or event, while a dictation or a reprocess is in progress
    /// (recording, its release tail, transcription, cleanup, insertion): moving the state to
    /// idle then would strand the recorder, since stop and Escape only act on `.recording`.
    /// Returns whether the paste ran.
    @discardableResult
    func insert(_ text: String) -> Bool {
        guard !isSessionActive else {
            AppLog.dictation.log("Paste Last ignored: a dictation is in progress (state=\(String(describing: self.state), privacy: .public))")
            return false
        }
        guard !text.isEmpty else { return false }
        state = .inserting
        inserter.insert(text, targetProcessIdentifier: nil)
        state = .idle
        return true
    }

    /// Reads the clipboard and gets the paste ready ahead of `insertCommandDraft`. Left alone
    /// while a dictation has its own insertion prepared.
    func prepareCommandDraft(for bundleID: String?) {
        guard !isSessionActive else { return }
        inserter.prepareInsertion(targetBundleIdentifier: bundleID)
    }

    func discardCommandDraft() {
        guard !isSessionActive else { return }
        inserter.discardPreparedInsertion()
    }

    /// Pastes a Command draft into `target` (nil: WonderWhisper itself), once
    /// `CommandPasteGuard` has allowed it. Nil when a recording or a paste is in progress.
    func insertCommandDraft(_ text: String, target: pid_t?) -> DictationPasteMethod? {
        guard !isSessionActive else { return nil }
        state = .inserting
        let method = inserter.insert(text, targetProcessIdentifier: target)
        // Not every way of inserting uses the clipboard.
        inserter.discardPreparedInsertion()
        state = .idle
        return method
    }

    /// Paste Last: the dictation that just finished while History has not published it,
    /// otherwise the newest History entry's text, which `savedText` reads only then. Reading it
    /// here rather than before the call means a publication that just cleared the pending text
    /// is already visible, so the new entry is pasted, never the one before it. Returns whether
    /// a paste ran; refused like `insert` while a dictation or reprocess is in progress.
    @discardableResult
    func pasteLast(savedText: @Sendable () async -> String?) async -> Bool {
        // Refused before History is read, so a busy controller never waits on the main thread.
        guard !isSessionActive else {
            AppLog.dictation.log("Paste Last ignored: a dictation is in progress (state=\(String(describing: self.state), privacy: .public))")
            return false
        }
        let pending = unpublishedOutput?.text
        let text: String?
        if let pending {
            text = pending
        } else {
            text = await savedText()
        }
        guard let text else { return false }
        return insert(text)
    }

    /// Whether a finished dictation's text is waiting for History to publish it.
    func hasUnpublishedOutput() -> Bool { unpublishedOutput != nil }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func noteUnpublishedOutput(_ output: String) -> Int {
        unpublishedOutputCounter += 1
        if !output.isEmpty {
            unpublishedOutput = (unpublishedOutputCounter, output)
        }
        return unpublishedOutputCounter
    }

    /// History has published the dictation `id`, so Paste Last reads it from there again.
    private func clearUnpublishedOutput(_ id: Int) {
        if unpublishedOutput?.id == id { unpublishedOutput = nil }
    }

    /// The built-in dictation prompt: its cleanup drops a model's leaked `<think>` blocks.
    static func isDictationCleanup(_ prompt: PromptConfiguration?) -> Bool {
        prompt?.id == SimplePromptKind.dictation.promptID
    }

    /// `configuration`: the settings of the entry's own kind, applied in the same step that
    /// claims the controller.
    func reprocess(
        entry: HistoryEntry, userPrompt: String, configuration: DictationConfiguration? = nil
    ) async {
        guard !isSessionActive, let history, !Task.isCancelled else { return }
        // Timeline Retry acknowledges a completed failure. Return to idle and reserve
        // synchronously, so no start can slip between the reset and the new operation.
        if case .error = state { state = .idle }
        guard state == .idle else { return }
        if let configuration {
            apply(configuration)
        } else {
            applyDeferredConfigurationIfIdle()
        }
        let id = UUID()
        reprocessID = id
        var terminal: State = .idle
        defer {
            if reprocessID == id {
                // Publish once, after History, and drain deferred settings in this actor turn.
                state = Task.isCancelled ? .idle : terminal
                reprocessID = nil
                applyDeferredConfigurationIfIdle()
            }
        }
        state = .processing
        await reprocessHistoryStep()
        guard ownsReprocess(id) else { return }
        let audioURL = await history.audioURL(for: entry)
        guard ownsReprocess(id) else { return }
        let useSavedTranscript = Self.shouldReprocessSavedTranscriptOnly(
            entry: entry,
            currentTranscriptionModel: transcriberSettings.model,
            hasAudio: audioURL != nil
        )
        guard useSavedTranscript || audioURL != nil else { return }

        do {
            let overallStart = Date()
            let transcript: String
            let transcribeDT: TimeInterval?

            if useSavedTranscript {
                transcript = entry.transcript
                transcribeDT = nil
            } else {
                guard let url = audioURL else { return }
                state = .transcribing
                let t0 = Date()
                var baseSettings = TranscriptionSettings(
                    endpoint: transcriberSettings.endpoint,
                    model: transcriberSettings.model,
                    timeout: transcriberSettings.timeout,
                    language: transcriberSettings.language,
                    vocabularyTerms: transcriberSettings.vocabularyTerms,
                    context: "reprocess"
                )
                if entry.screenContextMethod.flatMap(ScreenContextPreprocessingMethod.init(rawValue:)) != nil {
                    baseSettings.onDeviceScreenTerms = onDeviceScreenTerms(
                        entry.screenContext?.components(separatedBy: ", ")
                    )
                }
                // A streaming engine cannot transcribe a saved file (Soniox throws
                // notImplemented; both reject their streaming model id on the file API), so
                // route through the same recovery mapping the live safety net uses.
                guard let recovery = fileRecovery(for: transcriber, settings: baseSettings) else {
                    AppLog.dictation.warning("Reprocess has no file-capable transcriber for the current engine")
                    await reportRecoveryFailure("Cannot re-transcribe: set a Groq API key to recover streaming recordings.")
                    guard ownsReprocess(id) else { return }
                    return
                }
                let raw = try await recovery.provider.transcribe(fileURL: url, settings: recovery.settings)
                guard ownsReprocess(id) else { return }
                transcript = applyVocabularyCorrections(to: raw)
                transcribeDT = Date().timeIntervalSince(t0)
                guard !looksEmptyOrPunctuation(transcript) else {
                    await reportRecoveryFailure("No speech was transcribed. The recording is still available.")
                    guard ownsReprocess(id) else { return }
                    return
                }
            }

            var output = transcript
            var cleanupFailure: Error?
            var llmDT: TimeInterval = 0
            var userMsgForHistory: String? = nil
            let systemForHistory = llmEnabled ? llmSettings.systemPrompt : nil

            // Use original context from history entry instead of fetching new context
            let selected = entry.selectedText
            let screenInstruction = entry.screenContext
            let appNameForPrompt = entry.appName
            // A saved term list is chosen from again for this transcript, like a live one.
            let screenTerms = entry.screenContextMethod
                .flatMap(ScreenContextPreprocessingMethod.init(rawValue:))
                .map { method in
                    ScreenContextTermSelector.select(
                        from: ScreenContextPreprocessingResult(
                            terms: (screenInstruction ?? "").components(separatedBy: ", "),
                            method: method
                        ),
                        transcript: transcript
                    ).joined(separator: ", ")
                }
            var screenAttachment: LLMImageAttachment? = nil
            await reprocessHistoryStep()
            guard ownsReprocess(id) else { return }
            let imageURL = await history.imageURL(for: entry)
            guard ownsReprocess(id) else { return }
            if let imageURL,
               let data = try? Data(contentsOf: imageURL) {
                let inferredMime = entry.screenImageMimeType
                    ?? HistoryStore.mimeType(forExtension: imageURL.pathExtension)
                screenAttachment = LLMImageAttachment(
                    data: data,
                    mimeType: inferredMime,
                    detail: .high
                )
            }

            if llmEnabled {
                state = .processing
                let userMsg = PromptBuilder.buildUserMessage(
                    transcription: transcript,
                    selectedText: selected,
                    activeTextField: entry.activeTextField,
                    appName: appNameForPrompt,
                    screenContents: screenTerms == nil ? screenInstruction : nil,
                    screenContextTerms: screenTerms,
                    customVocabulary: AppConfig.defaults.string(forKey: "vocab.custom")
                )
                // Capture full user message for history
                userMsgForHistory = userMsg
                let llmStart = now()
                if let onDevice = onDeviceRequest(
                    transcript: transcript, text: userMsg, userPrompt: userPrompt
                ) {
                    do {
                        output = try await onDevice.answer(from: localCleanup)
                    } catch where !(error is CancellationError) && Self.hadNoTranscript(entry) {
                        // This is the first text of a recording that had none: keep it.
                        cleanupFailure = error
                    }
                } else {
                    output = try await llm.process(
                        text: userMsg,
                        userPrompt: userPrompt,
                        settings: llmSettings,
                        imageAttachment: screenAttachment
                    )
                }
                guard ownsReprocess(id) else { return }
                llmDT = now() - llmStart
            }
            if entry.kind == .dictation, Self.isBlank(output),
               DeterministicDictationFormatter.format(transcript) != "" {
                output = transcript
            }
            let rules = AppConfig.defaults.string(forKey: "vocab.spelling") ?? ""
            output = TextReplacement.forInsertion(output, rules: rules)
            var updated = entry
            updated.captureOutcome = output.isEmpty ? .cleared : nil
            updated.date = Date()
            updated.transcript = transcript
            updated.output = output
            // Keep original context (screenContext, selectedText, screenContextMethod, appName, bundleID)
            // Only update the processing results and metadata
            updated.llmSystemMessage = systemForHistory
            updated.llmUserMessage = userMsgForHistory
            updated.transcriptionModel = useSavedTranscript
                ? (entry.transcriptionModel ?? transcriberSettings.model)
                : transcriberSettings.model
            updated.llmModel = llmEnabled ? llmSettings.model : nil
            updated.transcriptionSeconds = useSavedTranscript ? entry.transcriptionSeconds : transcribeDT
            updated.llmSeconds = llmEnabled ? llmDT : nil
            updated.totalSeconds = Date().timeIntervalSince(overallStart)
            await reprocessHistoryStep()
            guard ownsReprocess(id) else { return }
            let result = await history.replace(id: entry.id, with: updated)
            guard ownsReprocess(id) else { return }
            if let message = result.message ?? cleanupFailure?.localizedDescription {
                terminal = .error(message)
            }
        } catch {
            guard ownsReprocess(id), !(error is CancellationError) else { return }
            terminal = .error(error.localizedDescription)
        }
    }

    /// The recording could not be transcribed so far.
    private static func hadNoTranscript(_ entry: HistoryEntry) -> Bool {
        entry.captureOutcome == .transcriptionFailed || isBlank(entry.transcript)
    }

    static func shouldReprocessSavedTranscriptOnly(entry: HistoryEntry,
                                                   currentTranscriptionModel: String,
                                                   hasAudio: Bool) -> Bool {
        // An empty transcript has nothing for the LLM to reprocess, so when the audio is still
        // on disk always re-transcribe instead. Without this, a streaming entry that landed
        // empty re-runs the LLM on "" forever and can never be recovered.
        if hasAudio, entry.captureOutcome == .transcriptionFailed
            || entry.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if isRealtimeOnlyTranscriptionModel(entry.transcriptionModel) {
            return true
        }
        if !hasAudio && !entry.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return isRealtimeOnlyTranscriptionModel(currentTranscriptionModel)
    }

    private static func isRealtimeOnlyTranscriptionModel(_ model: String?) -> Bool {
        let normalized = model?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return normalized == "soniox-streaming"
            || normalized == AppConfig.defaultXAIStreamingTranscriptionModel.lowercased()
    }
}

// MARK: - Pre-capture helpers
extension DictationController {
    /// Starts reading the selection and the focused field for this recording, off the actor
    /// (the read can take most of a second when it has to fall back to a copy).
    private func startTextContextPreCapture(in target: ContextTarget?) {
        let wantsSelection = selectedTextEnabled
        let wantsField = activeTextFieldEnabled
        guard let target, wantsSelection || wantsField else { return }
        let screenContext = self.screenContext
        let result = OSAllocatedUnfairLock<DictationTextContext?>(initialState: nil)
        let task = Task.detached(priority: .userInitiated) {
            let context = DictationController.readTextContext(
                from: screenContext, in: target, selection: wantsSelection, field: wantsField
            )
            guard !Task.isCancelled else { return }
            result.withLock { $0 = context }
            AppLog.dictation.log("Text context read at start: selected=\(context.selectedText?.count ?? 0, privacy: .public) activeField=\(context.activeTextField?.text.count ?? 0, privacy: .public)")
        }
        textContextRead = TextContextRead(task: task, result: result)
    }

    /// Forgets this session's read and cancels it if it is still queued or running. The read of
    /// the selection can borrow the clipboard and send Command-C; once its dictation is over
    /// (Escape, an error, the end of the session) it must do neither, and it checks for this
    /// cancellation before each of them.
    private func cancelTextContextCapture() {
        textContextRead?.task.cancel()
        textContextRead = nil
        textContextReadAbandoned = false
    }

    /// One read of the selection, then of the focused field unless there is a selection (the
    /// selection is then what the user is talking about). A cancelled task reads nothing more.
    static func readTextContext(
        from screenContext: any DictationScreenContextProviding,
        in target: ContextTarget,
        selection: Bool,
        field: Bool
    ) -> DictationTextContext {
        var context = DictationTextContext()
        guard !Task.isCancelled else { return context }
        if selection,
           let selected = screenContext.selectedText(in: target)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !selected.isEmpty {
            context.selectedText = selected
        }
        guard !Task.isCancelled else { return DictationTextContext() }
        if context.selectedText == nil, field,
           let focused = screenContext.activeTextField(in: target), !focused.text.isEmpty {
            context.activeTextField = focused
        }
        return context
    }

    /// The selection and the focused field for this dictation, from the read that began with
    /// the recording. A read that has not ended by now is cancelled and the dictation goes on
    /// without it: context is never worth holding up the paste.
    private func takeTextContext() -> DictationTextContext {
        guard let read = textContextRead else { return DictationTextContext() }
        if read.result.withLock({ $0 }) == nil {
            read.task.cancel()
            textContextReadAbandoned = true
            AppLog.dictation.log("Text context not read in time; continuing without it")
        }
        return textContextSoFar()
    }

    /// What that read has found by now; the read goes on.
    private func textContextSoFar() -> DictationTextContext {
        guard let context = textContextRead?.result.withLock({ $0 }) else { return DictationTextContext() }
        return DictationTextContext(
            selectedText: selectedTextEnabled ? context.selectedText : nil,
            activeTextField: activeTextFieldEnabled ? context.activeTextField : nil
        )
    }

    /// Does the slow parts of the paste (clipboard snapshot, paste key, paste script) while the
    /// user is still talking. It starts after the text read because that read's copy fallback
    /// borrows the clipboard.
    private func startInsertionPreparation() {
        insertionPreparationTask?.cancel()
        let inserter = self.inserter
        let read = textContextRead?.task
        let targetBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        insertionPreparationTask = Task.detached(priority: .utility) {
            await read?.value
            guard !Task.isCancelled else { return }
            inserter.prepareInsertion(targetBundleIdentifier: targetBundleIdentifier)
        }
    }

    private func preCaptureScreenContext(of target: ContextTarget, generation: Int) async {
        defer {
            if generation == screenContextCaptureGeneration {
                screenContextCaptureTask = nil
            }
        }
        guard screenContextEnabled, generation == screenContextCaptureGeneration else { return }

        // The quick terms are stored the moment the window has been read; the refined result
        // replaces them only if it is back before the transcript is.
        let result = await screenContext.captureWindowContextTerms(
            for: target,
            preferAccurate: true,
            onLocalTerms: { [weak self] local in
                Task { await self?.noteScreenContextTerms(local, generation: generation, isFinal: false) }
            }
        )
        if let result {
            noteScreenContextTerms(result, generation: generation, isFinal: true)
        }
    }

    /// Screen terms for the speech engine: only for one that runs on this Mac and takes them, and
    /// only while Screen Context is on for this kind of dictation.
    private func onDeviceScreenTerms(_ terms: [String]?) -> [String] {
        guard transcriber is TinyASRTranscriptionProvider, llmEnabled, screenContextEnabled else {
            return []
        }
        return terms ?? []
    }

    private func noteScreenContextTerms(
        _ result: ScreenContextPreprocessingResult,
        generation: Int,
        isFinal: Bool
    ) {
        guard generation == screenContextCaptureGeneration, !result.terms.isEmpty else { return }
        // Quick terms that arrive after the final result never replace it.
        guard isFinal || preCapturedScreen == nil else { return }
        preCapturedScreen = result
        if let live = activeStreamingProvider as? TinyASRTranscriptionProvider {
            let terms = onDeviceScreenTerms(result.terms)
            Task { await live.updateScreenTerms(terms) }
        }
        AppLog.dictation.log("Screen context terms captured via \(result.method.rawValue, privacy: .public): \(result.terms.count, privacy: .public) terms, \(result.candidates.count, privacy: .public) candidates")
    }

    func updateSelectedTextEnabled(_ enabled: Bool) {
        selectedTextEnabled = enabled
    }

    func updateActiveTextFieldEnabled(_ enabled: Bool) {
        activeTextFieldEnabled = enabled
    }
}

// MARK: - Transcribing while recording, and working through the release tail
extension DictationController {
    /// What the release tail has started; it ends once its request is sent or not worth sending.
    var earlyWork: Task<Void, Never>? { releaseOverlap?.task }
    /// The screen capture still running, if any.
    var screenContextCapture: Task<Void, Never>? { screenContextCaptureTask }
    /// The read of the selection and the focused field that starts with a recording.
    var startContextRead: Task<Void, Never>? { textContextRead?.task }

    /// Nil where the recording is transcribed whole: another engine, Command Mode, a prompt that
    /// keeps a conversation, or a recording of which only the text is wanted.
    private func makeSegmentSession(isTranscriptionOnly: Bool) -> DictationSegmentSession? {
        discardSegments()
        guard !isTranscriptionOnly, currentPrompt?.conversationModeEnabled != true,
              let engine = transcriber as? any DictationSegmentTranscribing,
              engine.transcribesSegments(settings: transcriberSettings) else { return nil }
        return DictationSegmentSession(engine: engine, settings: transcriberSettings)
    }

    /// Ends all of it; an early cleanup still running is cancelled and its answer never read.
    private func discardSegments() {
        releaseOverlap?.cancel()
        releaseOverlap = nil
        segmentSession?.cancel()
        segmentSession = nil
    }

    /// Starts on the transcript and the cleanup while the release tail is still recording. A
    /// prompt that keeps a conversation waits for the final transcript.
    ///
    /// `releasedAt` is when the dictation was ended: the release of a held key, or the second
    /// press of a toggle. That press ends the dictation as a release does, so the work may start
    /// although the key is still down.
    private func startReleaseOverlap(userPrompt: String, releasedAt: TimeInterval) {
        guard let segments = segmentSession, releaseTail > 0,
              currentPrompt?.conversationModeEnabled != true else { return }
        segments.keyReleased(at: releasedAt)
        let epoch = sessionEpoch
        releaseOverlap = DictationReleaseOverlap(task: Task {
            await self.workThroughReleaseTail(segments, userPrompt: userPrompt, epoch: epoch)
        })
    }

    /// Every step after a wait checks that this is still the same dictation and its key is still
    /// just released: a cancelled one sends nothing, and once the tail is over the stop path
    /// itself goes on.
    private func workThroughReleaseTail(
        _ segments: DictationSegmentSession, userPrompt: String, epoch: Int
    ) async {
        let begun = now()
        let release = await segments.snapshotOnceQuiet()
        guard epoch == sessionEpoch, state == .recording, releaseOverlap != nil else { return }
        let snapshot: DictationSegmentSession.Snapshot
        switch release {
        case .quiet(let taken): snapshot = taken
        case .noRoom:
            releaseOverlap?.missed = .noRoom
            return
        case .sound, .stopped: return
        }
        let decodeStart = now()
        stageTimings?.overlap.start = decodeStart - begun
        let text = Task { await segments.text(upTo: snapshot) }
        releaseOverlap?.snapshot = snapshot
        releaseOverlap?.text = text
        let raw = await text.value
        guard let raw, epoch == sessionEpoch, releaseOverlap != nil, !Task.isCancelled else { return }
        stageTimings?.overlap.asr = now() - decodeStart
        // Nothing may leave the Mac from a recording the silence gate could still reject, and
        // nothing is sent that is already out of date because more was said since.
        guard state == .recording, llmEnabled, segments.passesSilenceGate,
              segments.verdict(after: snapshot) == .quiet else { return }
        let transcript = applyVocabularyCorrections(to: raw)
        guard !looksEmptyOrPunctuation(transcript) else { return }
        let prompt = cleanupPrompt(transcript: transcript, textContext: textContextSoFar())
        let call = cleanupCall(prompt, userPrompt: userPrompt, transcript: transcript)
        let clock = now
        releaseOverlap?.cleanup = .init(call: call, task: Task.detached(priority: .userInitiated) {
            let start = clock()
            let answer = await call.send()
            return (answer, clock() - start)
        })
    }

    /// The finished recording's transcript from its segments, or nil to transcribe the file.
    private func transcriptFromSegments(fileURL: URL) async -> String? {
        guard let segments = segmentSession else { return nil }
        if recordingFinishedCleanly, let file = try? AVAudioFile(forReading: fileURL) {
            segments.finish(fileSamples: Int(file.length))
        } else {
            segments.fail(.sampleMismatch)
        }
        var transcript = await transcriptFromReleaseTail(segments)
        if transcript == nil {
            // Without a cut the file is the open segment: today's path as it is.
            if segments.cutCount > 0 { transcript = await segments.finalText() }
            // One decode at a time. What had not started was dropped; what is running is
            // stopped, and waited for until it has.
            await segments.settle()
        }
        stageTimings?.overlap.segments = segments.cutCount
        if let failure = segments.failure {
            stageTimings?.overlap.segmentFallback = failure
            AppLog.dictation.log("Segments not used (\(failure.rawValue, privacy: .public)); transcribing the whole file")
        }
        return transcript
    }

    /// The transcript taken during the release tail, if the finished recording proves that only
    /// quiet came after it. Otherwise that work is dropped, its cleanup request with it.
    private func transcriptFromReleaseTail(_ segments: DictationSegmentSession) async -> String? {
        guard let overlap = releaseOverlap else { return nil }
        guard let snapshot = overlap.snapshot, let text = overlap.text else {
            dropOverlap(segments.failure == nil ? overlap.missed ?? .noQuiet : .segments)
            return nil
        }
        stageTimings?.overlap.text = .redone
        switch segments.verdict(after: snapshot) {
        case .sound: dropOverlap(.sound)
        case .unproven: dropOverlap(segments.failure == nil ? .unproven : .segments)
        case .quiet:
            if let transcript = await text.value {
                stageTimings?.overlap.text = .used
                return transcript
            }
            dropOverlap(.segments)
        }
        return nil
    }

    private func dropOverlap(_ reason: DictationOverlapTimings.Reason) {
        stageTimings?.overlap.reason = reason
        if releaseOverlap?.cleanup != nil { stageTimings?.overlap.llm = .redone }
        releaseOverlap?.cancel()
        releaseOverlap = nil
    }

    /// The cleanup sent during the release tail, if `call` is the request it sent.
    private func takeEarlyCleanup(
        matching call: DictationCleanupCall
    ) -> Task<(answer: StreamedCleanup, seconds: TimeInterval), Never>? {
        guard let cleanup = releaseOverlap?.cleanup else { return nil }
        guard cleanup.call.isIdentical(to: call) else {
            dropOverlap(.request)
            return nil
        }
        stageTimings?.overlap.llm = .used
        return cleanup.task
    }

    private func cleanupCall(
        _ prompt: CleanupPrompt, userPrompt: String, transcript: String
    ) -> DictationCleanupCall {
        DictationCleanupCall(
            llm: llm, text: prompt.userMessage, userPrompt: userPrompt, settings: llmSettings,
            dictation: Self.isDictationCleanup(currentPrompt)
                ? DictationCleanupRequest(transcript: transcript) : nil,
            sessionEpoch: sessionEpoch,
            onDevice: onDeviceRequest(
                transcript: transcript, text: prompt.userMessage, userPrompt: userPrompt
            ),
            runtime: localCleanup
        )
    }

    /// Dictation text stays on this Mac: the built-in model does the clean-up.
    private var cleansUpOnDevice: Bool { llmEnabled && LocalCleanupModel.isBuiltIn(llmSettings.model) }

    private func onDeviceRequest(
        transcript: String, text: String, userPrompt: String
    ) -> LocalCleanupRequest? {
        guard cleansUpOnDevice else { return nil }
        return LocalCleanupRequest(
            transcript: transcript, text: text, userPrompt: userPrompt, settings: llmSettings
        )
    }

    private struct CleanupPrompt {
        var userMessage: String
        var screenTerms: String?
        var screenTermsForHistory: String?
        var screenMethod: String?
    }

    /// The cleanup's user message from the transcript and the context in place now.
    private func cleanupPrompt(
        transcript: String, textContext: DictationTextContext
    ) -> CleanupPrompt {
        var prompt = CleanupPrompt(userMessage: "")
        if screenContextEnabled, let screen = preCapturedScreen {
            // Only what this transcript may need goes to the model.
            let terms = ScreenContextTermSelector.select(from: screen, transcript: transcript)
            prompt.screenTerms = terms.joined(separator: ", ")
            prompt.screenTermsForHistory = screen.historyText(sent: terms)
            prompt.screenMethod = screen.method.rawValue
        }
        prompt.userMessage = PromptBuilder.buildUserMessage(
            transcription: transcript,
            selectedText: textContext.selectedText,
            activeTextField: textContext.activeTextField?.text,
            activeTextFieldCursor: textContext.activeTextField?.cursorLocation,
            appName: contextTarget?.appName,
            screenContents: nil,
            screenContextTerms: prompt.screenTerms,
            customVocabulary: AppConfig.defaults.string(forKey: "vocab.custom"),
            clipboardText: clipboardSnapshotForSession
        )
        return prompt
    }
}

// MARK: - File Finalization Helper
extension DictationController {
    /// Waits until the file's size has remained unchanged for a short window,
    /// or until a timeout elapses. This helps avoid racing with AVAudioRecorder's
    /// final flush on some systems.
    static func waitUntilFileIsStable(_ url: URL, minStableMillis: Int = 50, timeoutSeconds: Double = 3.0) async {
        let fm = FileManager.default
        let pollInterval: useconds_t = 50_000 // 50 ms
        let minStable: useconds_t = useconds_t(minStableMillis) * 1000
        var lastSize: UInt64 = 0
        var stableFor: useconds_t = 0
        let deadline = Date().addingTimeInterval(timeoutSeconds)

        func currentSize() -> UInt64 {
            if let attrs = try? fm.attributesOfItem(atPath: url.path), let n = attrs[.size] as? NSNumber {
                return n.uint64Value
            }
            return 0
        }

        lastSize = currentSize()
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: UInt64(pollInterval) * 1_000)
            let s = currentSize()
            if s == lastSize {
                stableFor += pollInterval
                if stableFor >= minStable { break }
            } else {
                stableFor = 0
                lastSize = s
            }
        }
    }
}

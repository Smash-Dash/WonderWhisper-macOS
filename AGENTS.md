# Repository Guidelines

Scope: Entire repository  
Owner: WonderWhisper Development Team
Last updated: December 26, 2026

Note to agents and contributors: Keep this document up to date with any changes.

## Project Structure & Module Organization
WonderWhisper stores SwiftUI sources under `WonderWhisper/`, with views, view models, and helpers grouped by feature. Shared assets live in `WonderWhisper/Assets.xcassets`, while project settings and entitlements sit beside the sources. Unit tests reside in `WonderWhisperTests/`. Local build artifacts accumulate under `build/`, and Xcode writes derived data to `DerivedData_WW/`.

### Architecture Overview
Core components: `DictationViewModel` (orchestrates recording → transcription → OpenRouter → insertion; the experimental Beeper integration lives in its `BeeperController`), `MeetingCoordinator` (orchestrates dual-source meeting capture, streaming transcription, notes, and export), `CommandModeController` (Command Mode sessions, see below), `HistoryStore` (file-based JSON persistence), the `TranscriptionProvider` protocol (`ParakeetTranscriptionProvider`, `QwenASRTranscriptionProvider`, cloud providers), and service layers (`AudioRecorder`, `ScreenContextService`, `InsertionService`, `PromptHotkeyManager`). `HotkeyManager` retains only the Paste Last Carbon shortcut and shared shortcut value types. Storage paths remain under `~/Library/Application Support/HermesWhisper/` for compatibility with existing history, meeting audio, screenshots, and conversation state. The bundle identifier and Keychain service likewise retain their Hermes-era values so the WonderWhisper rebrand does not reset macOS permissions, settings, or credentials. API keys are stored in macOS Keychain via `KeychainService`.

### Dictation Pipeline Timing and Local Dictation
Each dictation logs one `[Timing]` line (`DictationStageTimings`): physical key-down, hotkey
callback, recorder started, key-up, capture stopped, audio prep, ASR, vocabulary, LLM, paste issued
("issued", not verified insertion) and key-up to paste issued, plus engine id, audio length and
whether Parakeet was resident. It never carries transcript text. Hotkey times come from the key
event (`DictationClock`), so a chord-guarded modifier shows its 160 ms guard.

`PromptHotkeyManager` keeps one pending record per chord-guarded selection (main queue only),
with a generation number and a strict one-shot timer (`StrictPromptHotkeyGuardTimer`). When the
guard ends the record is removed first, then suppression, bindings and modifiers are checked again
before the press fires. An early wake rearms for the time left. A chord, suppression, a binding
change or teardown cancels the press, and a press whose guard ends during suppression is dropped.

The stop-to-paste part of the line is a full breakdown (issue #162), every time on the one
monotonic clock (`DictationClock`, injected into `DictationController` as `clock`):
`keyUpToStopEnterMs` (stop key event to the controller's stop entry: the toggle chord guard plus
the hops from the hotkey callback), `releaseTailMs`, `captureStopMs`, `audioPrepMs`, `asrMs`,
`vocabMs`, `contextGatherMs` (collecting what was read while recording, never waited for, plus
building the prompt), `screenContextState` (`disabled`, `ready`, `noTerms`, `notReady`) and
`screenContextTier` (the term method), `llmMs` (with `llmTtftMs`, the first
generated token of the request that answered; `llmHedged`; and `llmOutcome`: `ok`,
`noFirstToken`, `stalled`, `endedEarly`, `truncated`, `error`), `pasteMs` with `pasteMethod`
(`DictationPasteMethod`: `axMenu`, `appleScript`, `cgEvent`, `axValue`, `firstResponder`,
`notTrusted`, `qaGuard`, `none`; returned by `DictationTextInserting.insert`), and `unaccountedMs`:
key-up to paste issued minus every stage above, so a stall no stage measures is visible. A new
stage on that path must be added to `DictationStageTimings.stopToPasteStages`.
`onCaptureStoppedMs` (the caller's main-actor callback, from the capture stopping to its return)
is logged too, but the callback runs alongside transcription, so it is not one of those stages.

`tailEnd` (`standard`, `quiet`, `cap`, `fixed`) and `tailFloorDbfs` say why the release tail ended.
Work that ran beside a stage has fields of its own and is in no total (`DictationOverlapTimings`,
issue #241): `segments` (cuts made while recording), `segmentFallback`, `overlapText` and `overlapLlm`
(`used` or `redone`), `overlapReason` (`noQuiet`, `noRoom`, `sound`, `unproven`, `request`,
`segments`),
`overlapStartMs` (from the stop), `overlapAsrMs` and `overlapLlmMs`. With them, `asrMs` and `llmMs`
are only what was still waited for.

Four fields say what the microphone tap delivered (`DictationTapDiagnostics`, issue #202). They
are not stages and change no total: `tapFrames` and `tapRatesHz` (frame length and sample rate of
the first five accepted buffers, comma separated), `tapGenerationChanges` (taps replaced by a
route change) and `tapEndGapMs` (tap removal minus the end of the last delivered audio, signed
and never clamped). The gap estimates coverage, not dropped samples. It reads `-` when the last
buffer had no valid host time or no buffer followed a route change; all four read `-` on the
legacy recorder. `DictationTapMonitor` collects them on the audio queue, never in the tap callback.

What a dictation prepares while the user is still talking (issue #164), so the stop path does
not: the selection and the focused field are read once at recording start, off the actor and
whatever the Screen Context setting (`TextContextRead`: a finished read is final, and one still
running when the transcript arrives is cancelled, never awaited or repeated); the screen terms
arrive in two tiers (`captureWindowContextTerms(for:preferAccurate:onLocalTerms:)`: local terms as
soon as the window is read, Apple Intelligence terms if they are back in time; the terms in place
when the transcript arrives are used, without waiting, and the capture is cancelled for real); `ConnectionPrewarmer` opens the cleanup
and upload connections (one unauthenticated `HEAD` per host, at most every 20 s, off under the
test host); `OpenRouterKeyWarmth` uses the OpenRouter key once (`GET /api/v1/key`, issue #246) when it
was not answered in the last 50 s, at the start and again at the stop, for cleanup through
OpenRouter only (no other gateway may ever get it, nothing waits for it, Escape cancels it); `DictationTextInserting.prepareInsertion` snapshots the clipboard
(`PreparedPasteboardSnapshot`, used only if `changeCount` is unchanged at the paste), resolves
the Command-V key (`PasteKeyCodeCache`) and, for an app pasted into through System Events,
compiles `PasteAppleScript` when Automation is already granted. Nothing is sent to System Events
before the paste. `DictationController.events()` pushes every state change and `.inserted`, in
order. There is no polling timer: the view model re-applies the last pushed state itself when
the Beeper flags change, when startup ends, and once when the 1.5 s start grace window ends.

All of that context is about one `ContextTarget` (process, front window, app name, session epoch),
frozen in `toggle` before the recorder starts and also the paste target. `ContextPrivacyGate` is
asked before every read, and after it for the field and the selection: a protected field, an app
that does not say what has the focus (`noValue` and `attributeUnsupported` included), and a focus in
another or an unknown window block the field, the selection, child elements, the copy fallback,
cached terms and the capture. Nothing below a blocked child is looked into. The window of a focused
element comes from the private `_AXUIElementGetWindow`, looked up with `dlsym` in
`LiveContextAXElement`; without it every read is blocked. `SelectionCopyFallback` finds the Copy
menu item before it clears the clipboard and asks the gate again right before each copy.
`ContextTextReader` reads 2,000 UTF-16 units before the cursor and 1,000 after it through
`ContextAXElement`, within 0.75 s in total. Set Accessibility timeouts on app elements, never on
the system-wide one (that changes the whole process). `ScreenCaptureService.captureWindow` captures
that window alone at its display's scale, longest edge 2,560 pixels, or nothing.

`outcome=pasteIssued` means a paste was sent. An insertion that sent none has its own outcome
(`pasteBlocked` for the QA guard, `pasteUntrusted` when Accessibility is not trusted,
`pasteSkipped` for empty output) and no paste-issued time, so `keyUpToPasteIssuedMs` and
`unaccountedMs` read `-` while `pasteMs` and `pasteMethod` are still logged. A cancel during the
release tail records `releaseTailMs` itself before it logs `outcome=cancelled`; the stop it
interrupted writes its tail only while its own session is still the current one
(`sessionEpoch`), never into a newer session.

Each insertion logs one `[Insertion]` line (`InsertionTrace`, issue #261): its number, the result, every
way that was tried in order with its ending and time, the time since the last insertion and the
running copies of the app. `InsertionTrace` takes no strings: never add text, titles or app names.

Each chat request (`OpenRouterHTTPClient.postChat` and `streamChat`) also logs one `[LLMNet]` line
(`OpenRouterRequestMetrics`, from `URLSessionTaskMetrics` through a per-task delegate that only
reads timings): `queuedMs` (start of the exchange to sending the request: waiting for a
connection or opening it), `dnsMs`, `tcpMs`, `tlsMs`, `requestMs`, `ttfbMs` (HTTP time to first byte: request
start to first response byte, which an error response has too), `totalMs`, `reused`, protocol,
status and the gateway class (`openrouter`, `vercel`, `local`, `custom`). It never carries the
URL, host, headers, key or any text. `ttftMs` is the first generated token of a streamed answer
(`ChatStreamMark`, monotonic, from the request being sent); it is `-` for a request that is
not streamed or produced no token. A streamed dictation cleanup also fills `provider` (the name
OpenRouter gives, reduced to plain characters), `firstDataMs` (first stream event of any kind),
`maxGapMs` (longest silence between events up to the end of the answer), `finishMs`
(`finish_reason`), `ttftDelayMs` and `finishDelayMs` (how long the first text and the end had been
on this Mac when our code read them, `StreamDelivery`: a high number is our own delay, one near 0
means the wait was the service's), `reasoningTokens` and `cachedTokens`, and `hedge` (1 for the second request);
they are `-` elsewhere. `keyIdleMs` is the time since OpenRouter last answered this key (`-` when it
never did, or for another gateway) and `keyWarmed` whether that was the early use. Its line is written once the reader has read the stream to its end, because
the usage comes last. After each cleanup `[LLMHedge]` counts the cleanups, second requests and those
that won since the app was opened (`CleanupHedgeCount`).

Dictation cleanup is streamed (issue #166): `OpenRouterLLMProvider.processStreamed` →
`OpenRouterHTTPClient.completeStreamedChat` (`OpenRouterStreamedChat.swift`). The answer is
returned at `finish_reason` and the stream is read on to `[DONE]` (at most
`ChatStreamDeadlines.drainLimit`, 5 s) so the connection is reused. `ChatStreamDeadlines` limit
silence only: `firstToken` and `idle` are both the cleanup timeout, and only a `data:` line
counts as activity. The shared session's whole-request backstop
(`OpenRouterHTTPClient.sessionResourceLimit`, one hour) is the only limit on a stream that
keeps arriving. `hedgeAfter` (`ChatFirstTokenBudget`, measured per host, model and provider route)
starts at most one second request; the first to produce a token is kept and the other cancelled. A stream
that ends without a finish, or finishes with `length` or `content_filter`, is a failure
(`ChatStreamError`), so the raw transcript is pasted; partial text never is. A 400 that names
`temperature` or `reasoning` is resent once without that field (`ChatTemperatureSupport`,
`ChatReasoningSupport`). History reprocess and Beeper cleanup still use `postChat`.

Which provider a cleanup asks for is a `CleanupProviderRoute` (issue #242), decided in
`OpenRouterLLMProvider.prepare`: the user's own choice (`DictationProviderChoices`, per model, sent
as `provider.only`), else the measured list of that exact model (`MeasuredCleanupProviders`, sent as
`provider.order` for routing Auto and Latency, live dictations only), else the routing setting's
`sort` as before. `order` and `sort` are never sent together. `ProviderRanking` (pure) puts the list
in order from the measured times and this Mac's recent results; feed it another kind of result as a
`Signal` with a weight. With a list the hedge asks for the others in it, ignores the first provider
and is due after a fixed 550 ms, plus 0.2 ms a word and 300 ms when the key was cold (not answered
for a minute): never derive that delay from past answers. A first request that fails after the usual
time starts it at once (`ChatStreamDeadlines.hedgeOnFailureAfter`). The time of an answer to a cold key is in
no ranking and no first-token budget. With a chosen provider
it asks for the same one. A list that is refused before any token (400, 403,
404) is dropped for that model until relaunch and the same dictation is sent with the sort. A chosen
provider holds for everything that sends a dictation with that model (live, Reprocess, Beeper
cleanup, Compare Models), never for Command Mode or meetings. When a model gets a new revision,
measure again before giving it a list.

For a streaming engine with cleanup on, `DictationSpeculativeShadow` reads the live transcript
(`DictationPreviewTranscriptProviding`: Soniox, xAI streaming) at the stop, 150 ms later if the
release tail is still running, and at capture stop, and `[Timing]` ends with `specHitKeyUp`,
`specHit150ms` and `specHitCaptureStop`: whether each equalled the final transcript byte for
byte after the same vocabulary corrections (`-` when not measured). It only reads and logs:
no request is made from it and nothing it reads is inserted.

An on-device file engine that conforms to `DictationSegmentTranscribing` (today only
`cohere-nano-local`) is transcribed while the user talks (issue #241). `DictationCaptureWriter`
hands every sample it writes to a `DictationSegmentSession`, which cuts at a pause of 500 ms once a
segment is 8 s long, or at the quietest 100 ms by 28 s (`DictationSegmenter`), and decodes one
segment at a time. Segments never overlap and leave nothing out, so their texts are joined with a
space and never merged. An engine error, a capped window, an empty segment that was not silent, a
gap in the audio, a microphone change or a sample count other than the file's sets `failure`, and
the whole file is transcribed as before. A recording without a cut, an automatic or unknown
language, Japanese and Chinese also take that path. A segment that was silent was not decoded, which
is not the same as nothing said: if no segment has text, or a frame of one that was not decoded
is not quiet, the whole file decides (`notDecoded`).
Command Mode, conversations and transcription-only recordings (Beeper) have no segment session at
all; that is settled as the recording starts (`makeSegmentSession`). The engine runs one decode at a
time, whoever asked (`SerialDecodeQueue`), and drops what a cancelled dictation still had queued.

An on-device engine that conforms to `LocalLiveTranscribing` (Parakeet Unified Live, TinyASR) gets the
recorder's PCM while the user talks and shows live text; `DictationController` knows only the
protocol. TinyASR (`WonderWhisper/TinyASR`, issue #275) runs the C library of `Packages/TinyASR` on a
queue of its own (`TinyASRWork`), never on the main thread, the audio callback or an actor's thread.
`TinyASRLanguage` picks the pack for the dictation language, `TinyASRModelStore` downloads, checks and
deletes packs. The model sometimes writes nothing for a whole sentence: `TinyASRCoverage` finds loud
speech without words and `TinyASRRepair` decodes it again, for live and saved audio. Vocabulary and,
while Screen Context and clean-up are on, screen terms (`TranscriptionSettings.onDeviceScreenTerms`)
reach it; never fill that field for an engine that sends its settings anywhere.

At the stop (the release of a held key, or the second press of a toggle), `startReleaseOverlap`
works beside the release tail (`DictationReleaseOverlap`): once 60 ms captured after the stop are
quiet it decodes the open segment and sends the cleanup. Quiet that starts later than 60 ms after
the stop starts nothing, and so does a buffer without a capture time. Quiet here is 3 dB above a
room the recording has proven, and never 4 dB above its noise floor (below), far
stricter than the tail's own line; without that proof nothing is done early. The early
text is used only when every sample after it is just as quiet and nothing is missing
(`verdict(after:)`), and its decode is cancelled by the first sound; the early answer only when the text and settings of the request built
afterwards are the same byte for byte (`DictationCleanupCall.isIdentical`; the measured provider
order is not compared, the user's routing and own provider are, and so is the endpoint really used). Otherwise that part is done again. An answer
counts in the ranking, first-token budget and hedge count only once it is used
(`StreamedCleanup.learn`). The early request needs a complete window of the file that the silence
gate cannot reject (`DictationSilenceGateWatch`), and after Escape no request leaves the Mac, a
retry or second one included (`ChatStreamLaunches`). Anything that changes the cleanup request belongs in
`DictationCleanupCall`, or a wrong early answer could be used.

A hotkey dictation is a `DictationSessionMachine` session (starting, recording, stopping): the
hotkey's prompt and ASR/LLM settings are resolved synchronously into a `DictationConfiguration`
and applied with the recorder start in one controller step; the selected-text check runs while
recording; a release during startup stops the session once recording; repeated stops finalise
once. Recording continues 200 ms after release or a toggle stop (`releaseTail`); with device-bound
capture the tail can only extend (`DictationReleaseTail`, 20 ms frame levels from the tap): up
to 600 ms while the user is still talking, ending on 160 ms of contiguous quiet. The noise floor it
is judged by (`DictationRoomLevel`) is the second quietest frame, so one stray dip does not count,
once 200 ms of room 20 dB below the voice were heard; until then it is the quietest frame, which
can only keep the tail running. If the last 30 s show a room and a voice of their own, the tail
takes the louder of their quietest frame and that floor; early work always takes the floor. A recorder
without frame levels, or a custom tail, waits a fixed tail (`waitForFixedTail`). Every wait uses
`DictationReleaseTail.strictSleep` (zero tolerance) and checks the monotonic clock again on
waking, so a tail is never shorter than asked for; it can still end late on a busy Mac. Escape or cancel during that tail stops at once and inserts nothing. In `finalizeTranscript`, after the recording is
complete, `DictationSilenceGate` (30 ms DC-removed RMS windows every 15 ms, loudest below -50 dBFS
= silent unless 12+ windows run at `max(-66, noise floor + 12)` dBFS; exact zeros for 0.4 s or more
also tell the user the mic sent no sound) skips ASR, LLM and insertion for file engines and closes Soniox/xAI streams without a
fallback; the backup WAV still goes to history. The file-stable poll runs only when the recorder's
finish delegate did not report success; the 80 ms insertion settle runs only when the target app
had to be activated.

Dictation capture (`AudioRecorder`) opens one `AVAudioEngine` per dictation and binds its input
unit to the chosen microphone (`kAudioOutputUnitProperty_CurrentDevice`), so the macOS default
input never changes. One ~20 ms tap (short, so stopping loses no release tail) is reduced to one
mono channel per session (`DictationMonoInput`: normalised to planar Float32, channel 1 unless
the first buffer with signal is louder on another, then locked) and feeds `DictationCaptureWriter`
on the audio queue: the 16 kHz mono Int16 backup WAV, the Soniox/xAI PCM16 sink in ~100 ms chunks
(attached by `startStreamingPCM16`, never a second stream) and the 30 fps meter. Stop is one
sequence on the queue (remove the tap, drain queued buffers, finish the writer, detach the
stream last), so the file and stream hold the same frames; it reports success, so the
file-stable poll is skipped. A route change restarts the tap (at most 3 times, buffers from an
older tap dropped); if that fails, `onCaptureLost` ends the dictation, keeping what was written.
The hidden `audio.capture.legacyRecorder` default restores the old `AVAudioRecorder` path.
`DictationInputRoute` picks the mic: an explicit choice always wins (except a closed MacBook's
built-in mic, which records silence); following the system default, a Bluetooth headset is passed
over for the built-in or a wired mic, never a virtual or Continuity input.
The start chime waits for `AudioRecorder.onFirstAudio` (`DictationFirstAudioGate`: first buffer,
or for a Bluetooth mic the first at -70 dBFS or louder, capped at 2.5 s); recording never waits.

Dictation reliability invariants (keep them when touching streaming engines): `finalizeTranscript`
is the single finalize path and falls back to the backup WAV when a stream returns nothing or
fails (Soniox cannot transcribe files, so the injected Groq `fileFallbackTranscriber` does it);
`activeStreamingProvider` is captured at session start and finalize uses it; Soniox drops only the
exact `<fin>`/`<end>` control tokens; `DictationViewModel.toggleInFlight` guards `toggle()`; Soniox endpointing, diarization and
language identification options stay as they are unless an issue says otherwise.

Dictation uses one `ParakeetTranscriptionProvider` (`residency: .whileSelected`,
`padsInput: true`), shared by every Parakeet model id and the controller's initial transcriber.
While Parakeet is the engine (or a prompt's voice override) the selected backend loads in the
background at launch and after a Unified/Ultra switch, followed by one silent prewarm decode
serialised with real decoding through `ParakeetBoostingCoordinator`; it unloads on an engine switch,
a system memory-pressure warning, or after the "Keep model in memory" idle time
(`parakeet.keepInMemory`, default 10 minutes; postponed while a recording, transcription or
meeting runs; the key-down warm-up reloads it), and a generation counter stops a late load or
prewarm from bringing it back. Key-down prewarms again after 2 idle minutes. Audio sent to Unified and Ultra is
padded to `max(n, 24_000) + 6_400` samples at 16 kHz (`ParakeetInputPadding`); the saved recording
is unchanged. Meeting recovery and Qwen fallbacks keep their own idle-unload instances.

### Private Clean-up
Everything is in `WonderWhisper/LocalCleanup/` (issue #250; behaviour in `docs/spec.md`).
- `LocalCleanupRequest` is a dictation for the model inside the app. It holds no address, and
  `DictationCleanupCall` prepares no web request beside it. `OpenRouterLLMProvider` refuses the model
  and `AppConfig.llmRoute` gives it a file URL, so other code that is handed it can send nothing.
  Keep it that way: `LocalCleanupDictationTests` checks that every failure pastes the transcript with
  no request made, and that no recording goes to Groq.
- It has no prompt of its own and gets none (owner's decision). `OpenRouterLLMProvider.messages`
  makes the messages of every model, this one included, and `LocalCleanupChatTemplate` only puts
  them in the model's own turn format. To change what it is told, change the prompt for all.
- `LocalCleanupNumbers` writes a currency sign only where the words around it leave no doubt. A
  missed one is harmless, a wrong one changes what was said.
- Beeper cleans up after its recording has ended, so it must not ask Settings for the model then.
  `beginBeeperRecording` settles the whole configuration before its first wait, and the model comes
  back in `TranscriptionOnlyResult.cleanupModel`. `BeeperMessageModelTests` runs whole messages and
  counts the requests.
- Private is sticky for a Beeper message. Each has one `MessagePrivacy`, which only goes from off to
  on: at the start, or by `keepOpenBeeperMessagesPrivate` wherever the selection changes. The
  speech fallback, the clean-up and their retries ask it when they send (`whileNotPrivate`). Never
  decide it by comparing models or from the settings the controller holds: those wait for the end
  of the session.
- `LocalCleanupGuard` blocks answers that look wrong. Every rule costs good answers too, so a new one
  needs a count of both. It hears numbers in English only. `ownInstructions(in:)` leaves the standard
  prompt text out of what it reads as asked for: that text names translations, summaries and "£".
- `LocalCleanupRuntime.shared` loads at recording start, answers one dictation at a time and unloads
  when idle, under memory pressure or when the model is no longer chosen. All MLX work, Qwen speech
  included, runs on `QwenInferenceQueue.mlx`. MLX's memory cap is set for each call and put back.
- `LocalCleanupMLXEngine` keeps what the model has read and goes back to where the next request parts
  from it: the system prompt is read while the user talks, the context after the transcript is not.
  Guessed words (`LocalCleanupCopyGuide`) are kept only when the model would have written them
  itself, so they change speed, never text.
- The model's files, sizes and hashes are in `LocalCleanupModel.gemma`, for one commit. They are kept
  in `CleanupModels/` in the app's support folder, and used only after `LocalCleanupStore.verify`.
- Run `--cleanup-self-test <model dir> <requests> <answers>` on a notarized build before it is
  published, beside `--qwen-self-test`.

Debug builds launched under another bundle identifier (QA builds, e.g. `...hermeswhisper.qa`) keep
their storage (`$WW_QA_ROOT` or `$TMPDIR/WonderWhisper-QA`) and Keychain items apart from the user's.
A QA build also takes API keys from `WW_QA_KEY_<alias>` launch environment variables (for example
`WW_QA_KEY_SONIOX_API_KEY`), reads `qa.*` switches (`QADefaultsKey`), and pastes only into the
bundle named by `qa.insertion.targetBundle`; all of this is compiled out of Release.

### Command Mode Sessions
Everything is in `WonderWhisper/CommandMode/` (issue #224; behaviour in `docs/spec.md`).
- `CommandSession` is a pure value with the turns, drafts and states. Change what is allowed
  there, with a test in `CommandSessionTests`; `CommandModeController` only carries it out.
- No draft is ever removed. `versions` only grows, each version knows its `base`, and `cursor` says
  which one is on screen. Ask `line(of:)` whether one draft was made from another; a higher number
  does not mean that. Moving the cursor must change nothing else (`CommandDraftStepTests`).
- A Command turn is recorded and transcribed like a dictation, then `finishTranscriptionOnly` hands
  its transcript to the session (`DictationViewModel+CommandMode.swift`). It never reaches the
  cleanup or paste of a dictation.
- `CommandWriter` sends one streamed request per turn. `CommandPrompt` keeps the start of the
  messages the same for the whole session (prompt caching): append, never rewrite earlier ones. The
  one exception is the cut to half the size when a session passes the character limit.
- The writer proposes, the app decides (issue #225). `CommandAnswerParser` reads an answer,
  `CommandAnswerResolver` checks it against the draft the request was made from and gives back the
  next draft or refuses all of it. `CommandDraftBlocks` labels the lines ("[b4] ") and applies edits: it
  copies every block no edit names. Never read a bare number as a label: it can be a list number. Never let text of an answer reach the session another way.
  What the panel shows of an arriving answer (`preview(of:)`) is held to the same rules.
- `CommandTagPieces` finds what is left of a tag in a text: the exact names in capitals, and a cut or
  misspelt closing tag at the end. Everything of an answer that becomes text goes through it before
  its escaped tags are put back. Do not let it guess at more: ordinary text must never be refused.
- An answer states what it may change in `<SCOPE>` before its text. `CommandSpokenCue` reads the
  user's own words, in English, as a second check: a lock, a release and "leave the rest alone"
  count only when they were said. Never decide any of the three from the answer or context alone.
- `CommandAnswerCheck` looks for slips in an answer that keeps every rule: `CommandLostLine` (a line
  that is gone or doubled unasked) and `CommandGuessedFact`. They use the turn's one second request,
  never look at an answer when none is left, and so never refuse a turn. Whatever is added there
  must not hit an ordinary turn.
- Locks belong to the session (`CommandSession.lockedPhrases`), are compared byte for byte and
  checked in every finished answer. Spelling rules never touch locked words.
- A turn sends one request. A refused answer, whatever the reason, may cost one more by itself
  (`CommandSession.writeAgain`), never a third.
- `CommandPasteGuard` compares the place frozen at key-down with the place now. The last reading of
  the place is the last thing before the insertion: read nothing after it. When it cannot tell,
  it refuses. Titles are compared without unread counts (`CommandPlace.withoutUnread`).
  `insertCommandDraft` is called once per Return and never retried. The text is looked for in the
  element that was checked, never in whatever has the focus by then.
- `CommandKeyHold` keeps typed keys from every app between Return and the text being in the field
  (`CommandHeldKeys` has the rules, tested without a keyboard). Whoever holds must let go on every
  path, and before the panel takes the keyboard again; the hold also ends by itself. Events posted
  while the tap is on pass through it: switch it off before keys are sent on from anywhere else
  than its callback, or they change their order. Its tap comes after those of the shortcuts, which
  have to see every key once and when it is typed. Nothing is pasted once `mayPaste` is false. Never
  put a kept key together anew: macOS drops its release. Its times depend on each other
  (`theLatestPasteIsInBeforeTheKeysGoOn`).
- What arrives late for a recording names it with `CommandModeController.Turn`, never with a turn
  number alone: every session counts its turns from 1.
- An app that tells nothing through Accessibility is asked to (`AppAccessibilitySwitch`), for as long
  as `CommandExposure` lasts: one per opening of a session, ended when it is pasted, closed or
  cancelled and at quit. A place is read only once earlier ends are through. New browsers go in `AppAccessibilitySwitch.browsers`. Never set
  `AXEnhancedUserInterface` anywhere else, and never turn it off when it was on before.
- A web lookup (issue #226) is a second request, only for a turn whose own words ask for a fact.
  The gap in the draft is the request: `CommandLookupQuery` takes its words from the brackets, and
  is the only source of them. `startsByItself` decides whether that needs a click; give it nothing
  but the gap and the turns being answered. There is no `<LOOKUP>` tag; an echoed one is dropped. `CommandFact` is the only way of a result into a
  draft, through `CommandGap.filling` and the block edits. `CommandSession` says which search is
  current; the controller cancels every other one. A search belongs to a version and its
  descendants (`line(of:)`), never to `cursor`: only `isSearching` is about the search itself, all
  the panel asks is about the draft on screen. Its result goes only into the gap it was started
  for; a search of a refused answer is `isCarriedOver` until the next answer turns out to lack the
  same thing. `CommandSpokenCue.noLookup` and `noNotes` are the refusals ("don't look it up"); they
  win over every cue. `CommandGuessedFact` asks once more for an answer with a fact from memory in such a turn; it uses the turn's one second request and never refuses.
- Context besides the field is a `CommandReference`: `CommandSurroundings` reads it during the first
  turn (`CommandWindowTextReader`, or `CommandBeeperReader`) and is never waited for;
  `CommandNotesReader` runs when a turn asks for notes. New sources belong there: escaped, listed in
  the panel, removable, off for excluded apps, gated by `ContextPrivacyGate`, and not in History.
  Never ask an element for its value or description before its role and subrole have passed the
  gate: `ScriptedAXElement.wasRead` tells in tests.
- Every recording has one owner: the History entry of a session with one turn, or nobody, and then
  `CommandModeController` deletes it.
- At quit `AppDelegate` calls `saveForQuit()` and, last, `flushForQuit()`. Whatever the controller
  writes to History goes through `store(_:)`, or the quit does not wait for it.
- `CommandPanelContent` decides what the panel shows, `CommandPanelCopy` holds every line of text,
  and `CommandPanelWindow` handles the keys. The panel must never activate the app or become main,
  and must be off the screen before a paste is checked.
- Tests: `CommandModeFixture` scripts the app, writer and insertion. `CommandPanelClickTests` drives
  the real panel far off screen; `CommandPanelRenderTests` draws every state with
  `TEST_RUNNER_WW_RENDER_DIR`.
- `CommandSession.Kept` is what is stored of a session. `CommandSessionArchive` keeps one file per
  session beside its newest History entry, on History's own queue. Whatever removes an entry has to
  remove its session too (`HistorySyncLocal.delete`, `HistoryStore.enforceMaxEntries`), and a file
  whose entry is gone is never shown. Keep out of it what was read for the writer and the memories.
  A change of `Kept` or of a type in it needs a new `CommandStoredSession.currentVersion` or fields
  that old files decode without.
- A session opened from the list has no place of its own (`CommandPlaceMismatch.earlierSession`): it
  is only pasted with "Paste here", and nothing is read for it.
- `CommandEarlierDraft` finds a pasted draft for a turn that asks for one like it. A turn gets one
  extra at most: the notes, an earlier draft or a web search (`CommandSpokenCue`).
- One `[CommandTiming]` log line per turn has key-up to panel, transcript, request, first text and ready, in
  milliseconds, whether it was answered with edits, and how many requests it took. A lookup adds
  `[CommandLookup]` and a read of the window `[CommandWindowText]`, numbers only as well. Never log
  what was said, written, read or searched for.
- `Scripts/eval-command-mode.sh` runs the scripted sessions (`CommandSessionEvalCases`) against
  real models with `OPENROUTER_API_KEY` from the environment. It costs money and never runs in
  `Scripts/check.sh`. Run it after changing the rules in `CommandPrompt`. After changing
  `CommandLearningPrompt` or what is remembered, `--memory-only` runs that part alone
  (`CommandSessionEvalMemoryCases`, `CommandLearningEval`), with the time and price of a request.
  After changing the default text (`DefaultInstructions`), `--instructions-only` runs a few short
  cases with it. `--key-stdin` takes the key from standard input, so no environment has it.
  `--edits-only` leaves out the comparison with writing the whole text. The report counts the gaps
  that were searched for without a click and lists the others.
  Never give a key to xcodebuild (`TEST_RUNNER_…`): it writes the environment of the tests into the
  result bundle. The script hands it over through a named pipe and searches what the run left behind.

### Command Mode Memory
What Command Mode remembers, on the Memory page (issue #227; data in `datamodel.md`).
- `CommandMemory` has the rules as a pure value, `CommandMemoryStore` the file.
  `CommandMemoryLibrary.shared` holds the app's one store: `await open()` from anywhere gives it,
  `store` is nil until the first open has finished. It opens 5 seconds after launch, or sooner when
  somebody asks. Never create a second store and never wait for it on the way to a recording.
- `CommandMemoryUse` is memory as one session uses it: which memories go with a request (chosen once
  a session, from what is loaded, never waited for), what the user asked to have remembered, Undo.
  In a request memories are escaped text. Nothing in them may decide a lock, a scope or a search.
- `CommandMemoryRequest` finds "always", "never" and "remember" in the user's own words. Only words
  the user said are saved, and only from a turn that was read as an instruction or, in a mixed turn,
  where the writer marked them. The topic comes from the list in `CommandMemoryTopic`.
  `CommandMemoryPlace` finds the app they name among the apps of this Mac (`CommandInstalledApp`);
  a name that is not clear saves nothing, never "everywhere".
  Saves and undos run in one chain (`CommandMemoryUse.saving`), because the store can only undo the
  last save.
- A turn has one automatic second request, and memory must never cost it: `<REMEMBER>` is taken out
  of an answer before anything is judged, and `CommandAnswerCheck` does not look at a turn that
  saves a memory.
- `CommandFixedPreference` has the preferences with a few fixed values (spelling, emojis, times and
  so on). What is learnt comes out in those words however the model says it. Its values, the list
  in `CommandLearningPrompt` and `CommandMemoryTopic` belong together; a test compares them.
- `CommandMemoryLearner` is the learning step after a paste. Nothing waits for it. It looks at the
  switch, the times it was turned off and `CommandMemoryStore.removals` before the request and again
  right before each save. `CommandLearning` decides what the request holds, and the page promises it
  (`CommandMemoryCopy.learningOn`, `learningInfo`): only the changes the user asked for or typed,
  never the rest of the draft, the first dictation or the screen. Change the text and the request
  together, with a canary in `CommandMemoryUseTests`. The promotion rules stay in `CommandMemory`.
- `CommandMemoryPageModel` turns every `ChangeResult` and load status into a notice or banner with
  a way on. All wording is in `CommandMemoryCopy`. Actions go through `inOrder`: each waits for the
  one before it and looks again at what is there, so none is dropped while another is being saved.
  `reconcile()` handles a memory that changed or went while an editor or a question is about it;
  what the user typed is never lost to it and never overwrites it unseen. Whatever opens another
  editor asks `leaveEditor()` first, which keeps an edit with changed text open.
- `CommandMemory.sideEffects` applies a change to a copy to show what it does to other memories.
- Draw the line around anything with controls in it with `surfaceOutline`. A `strokeBorder` overlay
  takes the clicks at some heights on macOS 26 only, so tests on macOS 27 don't notice.
- A set-aside file (`setAsideFiles`) holds memories that are not in the store. Only Delete
  Everything may remove it.
- Tests: `CommandUseFixture` runs sessions with a real store and real session files in a scratch
  folder. `CommandMemorySpeedTests` writes what it all costs to `TEST_RUNNER_WW_MEASURE=/path`.
  `CommandMemoryFixture` writes made-up memories to a scratch folder, `CommandMemoryStage`
  drives the page off screen, `SaveGate` holds a save or makes it fail; `MenuCatcher` and
  `PopoverCatcher` keep menus and popovers from opening. Suites that focus a SwiftUI text field
  carry `.usesTextFields`, which gives them one turn at a time: windows share one field editor.
  `CommandMemoryPageRenderTests` draws every state with `TEST_RUNNER_WW_RENDER_DIR`.

### MCP Server
A read-only MCP server for meetings (`MCP*.swift`, guide in `docs/mcp.md`), off by default,
switched on in Settings › Integrations › MCP server. It binds 127.0.0.1 only (tailnet access is
Tailscale Serve, set up by the user; public access is Tailscale Funnel, which the app runs via
`MCPTailscaleFunnel` in the foreground, so the route ends with the app), needs
`Authorization: Bearer <token>` on every request (Keychain item `MCP_SERVER_TOKEN`, never in
defaults or logs), checks `Host`/`Origin`, and reads meeting folders directly without writing. Never route it through `MeetingSessionStore.loadAll()`
(it rewrites live meetings as interrupted). Authentication sits behind `MCPAuthenticating`.
`MCPTailscaleAddress` is the hostname field with its optional port: the name is accepted on that
port only, and on 443 besides only for a Funnel request while public access is on. Start every
`tailscale` command with `MCPSystemProcessRunner.environment`: without `TAILSCALE_BE_CLI` the Mac
app's binary opens as the GUI. Never read an answer that isn't understood as "not connected" or
"no route" (`MCPFunnelState.unavailable`). Tests use `FakeTailscale` or `ScriptedTailscaleApp`; never
run a `tailscale` command that changes anything.

### Microphone Selection
The app includes persistent microphone priority ordering in **Settings → Audio**. Users can choose
the system default or rank remembered microphones; unavailable choices fall through to the
highest-priority connected device and then the system default. Selection is persisted via
`AudioInputSelection` and `AudioDeviceManager` and displayed in `AudioSettingsPane.swift`. Core
Audio's private `CADefaultDeviceAggregate-*` devices are never listed.

### iCloud Settings Sync
Opt-in from **Settings → General → iCloud** (default off). Preferences sync through a JSON file in
the user's iCloud Drive (`~/Library/Mobile Documents/com~apple~CloudDocs/WonderWhisper/settings.json`)
rather than `NSUbiquitousKeyValueStore`/CloudKit, because the app is unsandboxed and Developer ID
signed: an iCloud container would need an iCloud capability and provisioning profile. Only keys
in `SettingsSyncRegistry.synced` travel (vocabulary and the bool
`parakeet.vocabularyBoosting.enabled`, Dictation/Command prompts and templates,
favorite/selected models, transcription engine/language, meeting models and prompt, Beeper chats
and monitoring, hotkeys, general UX toggles); `SettingsSyncRegistry.excluded` documents what stays
per Mac (microphones, folder paths, integration on/off and connection settings, history/state,
debug flags). API keys never leave the Keychain.

Ordering invariant: each value carries an immutable `(Lamport counter, writer deviceID)`
version (`SettingsSyncVersion`) created by a genuine edit or explicit first-enable/Repair choice.
Received, agreed, persisted and relayed values retain that version; the higher version wins per
key. The engine reserves explicit batch stamps before writing IO and persists its clock; if the
coordinated read finds a newer maximum, it retries without writing after reserving above that
maximum. Genuine edits and undos to un-agreed keys during adoption or allowlist re-addition are
tracked across IO/retries and versioned above the completed baseline. Counters must be integers in
`0...2^40`. At the ceiling sync shows a blocked error and never reuses versions. Recovery is sync
off/on followed by "Replace iCloud" when the file maximum is below the ceiling; a file at the
ceiling requires restoring an earlier backup. The file format is schema 3, which older schema-2
builds must never overwrite. No ordering reset feature remains. "Use iCloud" adopts every cloud
key, resets included; "Replace iCloud" stamps the whole batch above every file/conflict maximum.
Undecodable entries are backed up as `settings.blocked-<key>.json` and block their keys until
Repair or Replace. Recovery confirmations say this Mac's copy wins on all Macs. Before either
recovery overwrites a copy, every affected cloud/conflict document, including healthy values, is
saved as `settings.backup-<milliseconds>-<uuid>.json`; backup failure aborts the write.
Writes that view models make as a side effect of applying received settings
(including deferred `Task` hops, however late they run) carry task-local provenance with no time
window and are dropped by `AppConfig.defaults` (`SyncProvenanceUserDefaults`), so they never count
as edits; long-lived workers a `didSet` starts (the Beeper monitor) are created through
`SettingsSyncProvenance.withoutRemoteApply`. The logic lives
in the pure `SettingsSyncEngine` and `SettingsSyncTransaction`, which `SettingsSyncSimulationTests`
drives through thousands of seeded multi-Mac histories checked against an independent operation
log (non-atomic syncs, conflicts, relaunches, provenance-suppressed hops, allowlist changes and a
mid-history schema-1 rewrite). Local edits are uploaded after a 2 s
debounce. Each sync reads,
merges (including unresolved iCloud conflict versions) and writes inside one coordinated
transaction. Remote edits arrive via `NSFilePresenter` plus a 30 s poll, are validated against the
key's `Expectation` (type, range, decodable JSON), and are applied as one batch through
`SettingsSyncLiveApply.swift` / `DictationViewModel.withSyncedSettingsBatch`. Echo is prevented by
value fingerprints, not flags; turning sync off cancels any in-flight sync. First enable asks
"Use iCloud Settings" or "Replace iCloud with This Mac's Settings" (authoritative) if a file
exists. To sync a new preference, add its existing key and expectation to the registry and, if a
view model caches it, re-read it in `SettingsSyncLiveApply.swift`. Tests use temp folders only
(`SettingsSyncTests`).

### Test Isolation
Under the test runner (`AppConfig.isTestRun`), `AppConfig.defaults` is a wiped scratch suite and
`AppStoragePaths.appSupportRoot()` resolves to a process-specific scratch directory
(`$TMPDIR/WonderWhisperTests-<pid>/Application Support/HermesWhisper`), so tests that build real
stores (history, meetings) never touch the user's data. Preference helpers default
to `AppConfig.defaults`, never `.standard`. `TestIsolationTests` guards this; keep new storage
under `appSupportRoot()`. Parakeet providers built by the view model and the meeting recovery
transcriber get an empty scratch models folder (`AppConfig.testScratchParakeetModels`) instead of
discovering the shared FluidAudio models. Tests that need installed Parakeet models are opt-in
with `TEST_RUNNER_WW_RUN_MODEL_TESTS=1`; FluidAudio E2E tests use
`TEST_RUNNER_WW_PARAKEET_E2E=1`. Qwen model tests inject explicit scratch model directories through
`TEST_RUNNER_QWEN_{GOOD,TRUNC,ZEROTAIL}_MODEL_DIR`; `QwenASRE2ETests` uses the good scratch model
and synthesizes its own audio with `say`. Provider tests that depend on the selected Parakeet model
inject `selectedModel:` rather than reading the shared scratch `parakeet.version`, which
view-model tests write.
`KeychainService` keeps secrets in a process-only in-memory store under the test runner and
resolves to the test-only service `com.danekapoor.hermeswhisper.tests`, never the shipping or
legacy service (`KeychainIsolationTests`). Render and snapshot tests make no network calls: the
model browser and the OpenRouter voice model list skip their fetch under the test runner.

For a test host that must have a separate bundle ID, build the ordinary app from the same
revision without launching it, set `TEST_RUNNER_WW_TEST_SHIPPING_APP` to that .app path and build
the tests with `Scripts/test-host.xcconfig`, as `Scripts/check.sh` does.
`StorageIdentityPinTests` checks both products. Normal runs still pin the host directly.

The test host is the whole app on a Mac someone may be using, so two things keep it apart:
- `LiveSystemAccess.isAllowed` is false in a test host, a headless launch and a self-test, whatever
  macOS permits them. Every event tap, system shortcut, global event monitor, microphone, synthetic
  key, press in another app's menu and insertion asks it first; `LiveSystemAccessTests` fails for a
  file that does not.
- `Scripts/test-host.xcconfig` gives the host its own bundle ID and an ad hoc signature, so it does
  not inherit the Accessibility and microphone permissions of the user's copy. `Scripts/check.sh`
  uses it; pass `-xcconfig Scripts/test-host.xcconfig` to every other `xcodebuild ... test`.

Hands-on QA runs a Debug build re-signed with a different bundle identifier
(`AppConfig.isQABuild`): its own defaults domain, Keychain service and storage under `$WW_QA_ROOT`,
including every FluidAudio model (Parakeet, Bark Clean, CTC, diarizer) and the Qwen cache. A QA
build never changes the default microphone or raises its input gain. Release builds never isolate.
A QA build never shows the macOS Accessibility prompt (`AccessibilityTrust`): it only checks
trust silently, and event taps and synthetic paste/copy stay off unless the process is already
trusted. Any Debug launch can opt in with `--qa-no-accessibility-prompt`; pass it on every QA launch
(`open -n -g --env WW_QA_ROOT=... <app> --args --qa-no-accessibility-prompt`). Release builds
always prompt as before.

`Date.<=` and `Date.>=` are back-deployed from the macOS 27.2 SDK and crash on pre-release 27.2
builds that lack them; use `isOnOrAfter` / `isOnOrBefore` (`DateOrdering.swift`).
`DateBackDeployImportTests` fails if either symbol is imported again.

## Feature Scope & Providers
- The main window sidebar holds the Timeline filters (All, Dictations, Commands, Meetings) and
  "Set up" (Dictation, Command, Vocabulary, Memory). Compare Models is in the header's
  More menu; a meeting or Compare opened from the Timeline shows a Back link.
  Configuration lives in a native Settings window (Cmd+, / menu bar "Settings…") with a
  sidebar of pages (`SettingsTab.sidebarGroups`): General; Transcription, Models, Audio;
  Meetings, Shortcuts; Integrations (Beeper, MCP server) and Permissions. Settings
  surfaces use `SettingsPage` (grouped `Form`) and the shared components (`SettingsRow`,
  `SettingsToggleRow`, `InfoButton`, `StatusBadge`, `APIKeyRow`, `NumberStepperRow`,
  `ModelPickerRow`, `FolderPickerRow`); other surfaces use `CardSurface`, `SectionHeader`,
  `PillChip`, `EmptyStateView` and `SidebarItem`. All take values from `DesignTokens` (spacing,
  radii, type, colour roles); `OverlayPalette` covers floating surfaces until they move onto the
  tokens. Text budget: one title and at most one short subtitle per row; longer help goes in an
  `InfoButton`, not a footer. General (`GeneralSettingsPane`) is the exemplar page; new settings
  should follow it (issue #54). New UI uses these tokens and components; see
  [docs/design-system.md](docs/design-system.md) for the rules and the full list.
  `SettingsRouter.shared.show(_:)` opens a specific page. Moving a control never changes its UserDefaults/Keychain key. Scratchpad, Pro
  mode, and file transcription workflows have been removed; keep new work within these surfaces.
- Transcription uses Groq Whisper Large V3 Turbo through stable file upload (legacy engine ID `groq-streaming`), local Parakeet (`parakeet-local`), local Qwen3-ASR 0.6B (`qwen-local`, MLX, offline file decode only), Soniox V6 (`soniox-streaming`, `stt-rt-v6`), OpenRouter speech-to-text models (`openrouter-transcription`, default `openai/gpt-transcribe`; retired OpenAI ids map to it), xAI Grok Speech-to-Text (`xai-stt`), or Cohere Transcribe 2 and Transcribe 2 Nano in the cloud (`cohere-transcribe-2.0`, `cohere-transcribe-2.0-nano`; batch upload, dictation only, no vocabulary), or local Cohere Transcribe 2 Nano (`cohere-nano-local`, FluidAudio `CoherePipeline` on Core ML, offline file decode only, dictation only, no vocabulary, same idle unload as Parakeet), or local TinyASR (`tinyasr-local`, Telegram's Zipformer models through the prebuilt Rust library in `Packages/TinyASR`, CPU, live text and file decode, one pack per group of languages, dictation only, same idle unload). Users pick the engine in **Settings → Transcription**; default is Parakeet. Parakeet runs Bark Clean, English Parakeet Unified, multilingual Parakeet Ultra, multilingual Nemotron Unified or Parakeet Unified Live (streamed on device with live text, `StreamingUnifiedAsrManager`) (`parakeet.version`), and Unified rescores toward the Vocabulary list via FluidAudio CTC boosting (`ParakeetVocabularyBoosting`). Do not reintroduce other providers without explicitly updating this document. Qwen is dictation-only and is not a meeting engine.
- Meetings retain separate microphone and system-audio capture tracks. System audio comes from a
  private Core Audio process tap before output volume and device routing, while ScreenCaptureKit
  supplies the selected microphone. Speakers are "me by channel, them by diarizer, names by
  roster": everything on the microphone is the user (`meeting.userName`, else "You"), and only
  the call side is split into voices. Engines: Parakeet Unified (free, on-device, two source
  streams, no live speaker split); Soniox V6 (`soniox-separate`, `stt-rt-v6`, two WebSockets, diarization on
  the system stream only, about $0.24 per meeting hour); Grok Voice Transcribe 2.0 (`xai-grok`,
  `XAIMeetingStreamingProvider`, one two-channel WebSocket fed by `MeetingStereoAligner` with
  channel 0 the microphone and channel 1 the call, `diarize=true`, $0.20 per stream hour; whether
  two channels bill once or twice is unconfirmed). The retired single-stream Soniox beta
  (`soniox`) still decodes and runs as `soniox-separate`; the mixer and its NLMS echo canceller
  were removed. Attendees and the user's name lead the cloud vocabulary terms. After Stop,
  when the call side has no live labels (Parakeet), `MeetingSpeakerPassService` (FluidAudio
  `OfflineDiarizerManager`, `meeting.speakers.localPass`, default on) diarizes the retained system
  track on the Mac and `MeetingSpeakerRelabeler` labels the call's words. Live cloud labels are
  kept: on a 41 s three-voice synthetic call the pass found two voices (74% of words right)
  against Grok's live 76%. Speaker names and merges live on the session (`speakerNames`, `speakerMerges`, keyed by
  `MeetingSpeakerKey.rawValue`), resolved by `MeetingSpeakerDirectory` and edited only through
  `MeetingSpeakerEditor`; tokens are never rewritten for a rename. The only other attendee names
  the only voice on the call. `MeetingSpeakerNameSuggester` (`meeting.speakers.suggestNames`,
  needs AI notes) asks the summary model for names, keeps only quoted, attendee-constrained ones,
  and the user accepts each. The notes prompt gets a participants header. The microphone passes
  `MeetingMicrophoneGate` before any engine (`meeting.microphone.gate`: off, normal (default),
  strict): 10 ms frames, a 120 Hz high-pass, and speech only above the noise floor (quietest
  100 ms of the last 5 s; speech with no pause at all from the first moment is gated until the
  first breath) plus a margin, the user's speaking level minus a
  range (strict only; `MeetingSpeakingLevelEstimator`: 80th percentile of speech-like frames from
  the last 120 s, learned whether or not the gate is open, kept through silences, quieter voices
  weighted down; an established level does not drop a lot until 600 speech-like frames in total
  have been only quieter, about ten seconds, then it is learned again) and an absolute minimum;
  the learned level also caps the floor so speech without pauses stays open.
  Opening and staying open need a 6 dB swing within the last 2 s (speech, not a fan), and
  staying open 6 dB above the floor; 200 ms look-ahead, hangover, fades, and a fresh start at
  timeline gaps (and after 300 ms of exact digital silence, which is how saved audio carries a
  capture pause). Normal's absolute minimum is -72 dBFS, so low-gain microphones still open it. Normal never drops speech for being quieter than the user, so it cannot lose
  the user (other voices are transcribed); strict leaves out much quieter voices (for about ten
  seconds of a voice heard on its own) at the cost of about ten seconds of speech on a quieter
  microphone. Everything else is turned down 20 dB (relative to the speech: the gain after it
  raises both) on the same timeline (not exact silence: Grok drops about half of the real speech
  around exact zeros), so cloud engines cannot invent words from near-silence ("yeah, yeah") or
  (strict) take quiet
  room voices as the user; muted audio is exact silence. Then `MeetingMicrophoneAutoGain` (in every
  mode) brings the user's speaking level (80th percentile of speech-like frames) to -16 dBFS, up
  to +30 dB, never down, rising 1 dB per speech-like frame until the level is learned and 10 dB/s
  after, dropping at once, with a soft limiter: Grok returns no words at all for a built-in
  microphone at half input volume (speech near -40 dBFS). Meeting capture also raises the input
  volume to full at start, as dictation does (whatever the voice processing setting: meeting
  capture never uses voice processing). The gain is learned again after a timeline gap or 300 ms
  of exact zeros (muted audio with real sound is skipped, so a mute keeps it), and exact zeros
  teach neither it nor the gate. Recovery skips a saved minute only when the gate let nothing
  through
  (`keptRanges`), and with the gate off and no mutes it transcribes the saved audio as saved
  (no gated copy is made, so no gain either; the live stream had the gain). The companion's
  microphone button mutes transcription (audio is
  still saved); `MeetingMicrophoneMuteRecorder` stamps muted chunks at capture into
  `microphoneMutedRanges` (saved at every mute press, a mute still on saved open-ended and cut
  at the run's end on resume), and both recovery paths gate the saved microphone audio with the
  session's mode (kept from the first recording, never changed by a resume) and ranges; tail
  recovery first warms the gate on the two saved minutes before the tail. Saved CAF audio is
  never gated, and saved microphone audio is padded with silence across capture pauses
  (`MeetingAudioGapPadding`) so it stays on the live timeline. Tap audio and both
  ScreenCaptureKit outputs share one path: `MeetingNativeAudioInput` makes ScreenCaptureKit
  buffers mono at the native rate (the tap is mono already), then each source's
  `MeetingStreamResampler` converts to 16 kHz with one converter per epoch (a stretch with no gap
  and one format; none is made at 16 kHz). A step of more than 30 ms past the expected time, a rate
  or format change, a tap rebuild, a stream restart or stop ends the epoch: partial native batch,
  converter tail, partial live chunk, then a new anchor. Smaller steps are jitter; an earlier or
  invalid time never moves the timeline. Output times are the epoch start plus emitted frames, never
  the time of the buffer that pushed the audio out. Audio the tap had to drop (counted by its ring)
  also ends the epoch and is saved as the same length of silence, however short. Audio
  is retained as bounded one-minute CAF segments under `Meetings/<uuid>/`. Manual sessions capture
  all Mac system audio; automatically detected sessions restrict capture to the detected
  application scope. Trigger apps are editable: Slack and supported browsers retain strict
  Huddle/Google Meet evidence, while explicitly configured standalone apps may start on microphone
  use. Core Audio process activity wakes strict automatic-start validation immediately.
  Fallback checks run every 5 s idle, 3 s with suspicious evidence and 5 s on an active
  automatic call. A candidate gets a separate 1 s start confirmation. An active meeting tolerates browser
  title and individual audio-signal dropouts before a 30-second confirmed stop. Soniox non-final
  text is transient UI only; Stop ends local capture immediately while final tokens, notes, and
  export finish in a session-scoped background task. Failed live-stream tails are recovered from
  retained CAF segments with local Parakeet Unified. Full Soniox failures first recover both retained
  raw tracks with Soniox Async V6 (`stt-async-v6`) so system-audio speaker labels survive; if that fails, local Parakeet
  remains the fallback. The async request sends `context.terms` from the same builder as the live
  streams (`MeetingTranscriptionService.vocabularyTerms`: the session's user and attendees first,
  then the user's vocabulary; no fixed terms), evaluated once when recovery starts and shared by
  both source requests; live context is not stored, so recovery does not replay the historic terms.
  Every Soniox WebSocket sends its key in the `Authorization: Bearer` header only (Soniox refuses a
  key sent only in the start message from 15 January 2027); the start message carries no key. One cumulative late 100 ms frame is tolerated on the Grok stream before full
  recovery. Two-channel ingestion runs on a dedicated serial ingress actor so token and UI
  callbacks cannot starve audio delivery. If live ingestion falls behind, transcription pauses and is recovered
  later while durable audio capture continues uninterrupted. The companion includes a durable Manual notes
  tab backed by an atomically saved local sidecar; those notes remain separate from generated Markdown,
  appear in history and exports, and join the transcript only when cloud-generated notes are opted in.
  Generated notes are cloud opt-in. Optional live
  context uses its own fast OpenRouter model and sends a bounded recent transcript window to extract useful
  subjects at a rate-limited cadence, ranks Markdown locally inside the chosen Obsidian vault, and
  sends only bounded matching excerpts back to OpenRouter in one batched brief request.
  The companion's Ask tab (`MeetingAskController`, `MeetingAskTabView`) answers questions about the
  meeting with the meeting-notes model, key and route (`AppConfig.llmRoute`), streamed over SSE
  (`OpenRouterHTTPClient.streamChat`). Each question rebuilds the context from a session snapshot
  off the main actor (`MeetingAskContextBuilder`: recent turns verbatim, earlier turns condensed);
  with "Search my Obsidian notes" on, `MeetingAskVault` searches the vault read-only, confined to
  the vault's real path, meeting notes first. The controller is separate from the coordinator so
  streamed text never redraws the transcript. Finished turns are saved as `MeetingSession.askTurns`.
- Webhooks: when a meeting note finishes (after the completed session is persisted, detached
  from finalization), `MeetingWebhookCenter` POSTs JSON to every enabled endpoint configured in
  Settings > Meetings > Webhooks. Payload (`schemaVersion` 1), written by an ordered JSON
  writer (`MeetingWebhookJSONValue`, not `JSONEncoder`) in this key order so the Markdown is the
  last key of the body and a receiver that keeps only the start still gets all metadata:
  `event` (`meeting.note.completed`, `meeting.note.resent`, `webhook.test`), `schemaVersion`,
  `deliveryId` (reused across retries), [`sendId`], `sentAt`, `app` (`name`, `version`,
  `build`), [`part` (`index`, `total`, `endMarker`, `sha256`)], `note` (`id`, `title`, `startedAt`,
  `endedAt`, `durationSeconds`, `recordedSeconds`, `elapsedSeconds`, `detectedApp`,
  [`attendees`], [`content`], `markdown`). Bracketed fields are additive and absent from an
  unsplit full-note body. `durationSeconds` and `recordedSeconds` are both the recorded time
  (sum of capture runs; pauses and the gap before a Resume excluded, unchanged meaning);
  `elapsedSeconds` is `endedAt - startedAt` (wall clock, null while unended), so a resumed
  meeting can report 2001 recorded seconds across 6720 elapsed. `attendees` (typed in the
  meeting detail view) is sent, and listed in the exported front matter, only when non-empty.
  Per-endpoint settings (non-secret, in the endpoint JSON, older endpoints decode with the
  defaults): `content` `full` (default, `MeetingObsidianExporter.document(for:)`) or `summary`
  (the same document built without the `## Transcript` section, adds `note.content:
  "summary"`); `splitIntoParts` (default off), `maxBodyCharacters` (default 3800, clamped 1000
  to 1,000,000), `partDelaySeconds` (default 7, 0 to 60) and `noteDelaySeconds` (default 30, 0
  to 600). A split send (`MeetingWebhookPayloadSplitter`) cuts the Markdown so every whole
  serialized body, end marker included, is at most the max in UTF-8 bytes, preferring cuts
  before headings, then blank lines, line breaks, sentence ends, spaces, then a hard cut
  between grapheme clusters, each only if the part is at least 85 percent full; each part
  repeats the metadata (dropping `detectedApp` and `elapsedSeconds` when null) with a shared
  `sendId`, its own `deliveryId` and `part`, and its Markdown ends with a blank line plus
  `END-OF-PAYLOAD part N of M` (also `part.endMarker`); removing that suffix, the parts join
  back exactly, and `part.sha256` is the lowercase hex SHA-256 of that chunk (UTF-8, the value
  the delivery log stores as the part fingerprint). Split sends are paced: one request in flight per endpoint (a FIFO of sends,
  including tests, shown as "Queued for X (behind N notes)"), `partDelaySeconds` after each
  delivered part, `noteDelaySeconds` between the last request of one send and the first of the
  next, and 429/503 back off by `Retry-After` or else 30s, 60s, 120s, 240s while later parts and
  sends wait; that cooldown outlives a send that gives up, so the next send waits until
  max(note gap, the last `Retry-After` or the backoff that would have applied), shown as
  "Waiting for X rate limit (4m)". Unsplit sends are not paced, keep the original backoff and
  still run alongside each other; a split send also waits for unsplit sends still running to
  that endpoint (and an unsplit send for queued split work), so toggling splitting never
  overlaps requests. Parts
  are retried on their own and logged as their own records ("part 2 of 3"); a part that fails
  for good leaves the rest recorded as "Skipped: part N failed"; a limit too small for the
  metadata fails the send without sending. "Send to Webhook" sends every part again with a new
  `sendId`. "Resend Missing Parts" (the Send menu, and Retry on a failed split send) and
  "Resend Parts..." (typed numbers, for parts the log says arrived but the receiver lost)
  resend only those parts of the newest split send with its `sendId`, numbering and `total`,
  new `deliveryId`s and event `meeting.note.resent`. They re-cut the note with the stored chunk
  budget and refuse ("The note changed since it was sent...") unless the SHA-256 of the note
  Markdown and of each part's chunk, the content setting and the max body size match what the
  part records stored. Status lines show each endpoint's newest send (a partial resend reuses
  its send ID with a newer rank; each part shows its newest record), ranked by `sendOrder` (a
  number stamped once at enqueue on every part record, strictly increasing within a run and
  seeded synchronously from the saved log when the center starts, kept numeric because the
  log's ISO 8601 dates drop fractional seconds; older records fall back to `sendCreatedAt`,
  then `createdAt`), so an older send resuming from backoff never hides a newer one. The first part a
  receiver ignored, else the first it only captured as a setup check, speaks for the send ahead
  of parts still in flight or failed. Headers
  (per part, signature over that part's body): `X-WonderWhisper-Event`, `-Delivery`,
  `-Timestamp` (unix seconds) and, with a signing secret, `X-WonderWhisper-Signature:
  sha256=<hex HMAC-SHA256 of "<timestamp>.<raw body>">`, plus `Idempotency-Key` and
  `X-Webhook-Event`. Body `deliveryId`, `Idempotency-Key` and `X-WonderWhisper-Delivery` carry
  one identical string (uppercase UUID, reused across retries); `X-Webhook-Event` repeats the
  event. Custom headers cannot use `Content-Type`, `Idempotency-Key`, `X-Webhook-Event` or
  `X-WonderWhisper-*` (any case), nor, for a MausBot address, `X-GitHub-Event`,
  `X-Event-Type`, `CE-Type`, `X-Webhook-Id` or `Webhook-Id`; a saved header that is now
  reserved is not sent and the editor flags it. For a 2xx response the transport
  (`MeetingWebhookURLSessionTransport`, per-task delegate) reads at most 4 KB of the body
  (`MeetingWebhookReceiverOutcome`): a JSON object whose `ignored`, `captured` or `duplicate` is
  a literal `true` sets the record's `receiverOutcome`; ignored shows orange "Reached X, but it
  ignored this event type", captured grey "Reached X. Its automation is off, so it saved this
  as a setup check only", both delivered and never retried; duplicate, an overflowing, non-JSON
  or non-object body, and a body read failure after the 2xx status are a plain "Sent". Reply
  bodies are never stored, logged or put in error text. Up to 5 attempts (2s, 10s, 30s, 120s plus jitter,
  `Retry-After` capped at 10 min) on network errors, 408, 425, 429 and 5xx; other 4xx and all
  3xx fail at once (redirects are refused). `https` is required except for localhost, private
  ranges and Tailscale `100.64.0.0/10`. Endpoints live in `meeting.webhooks.endpoints`
  (excluded from settings sync); the secret and header values live in the Keychain as
  `meeting.webhook.<id>.signingSecret` and `meeting.webhook.<id>.headers` (JSON). The delivery
  log `meeting-webhook-deliveries.json` (app support root, newest 200) never stores bodies,
  secrets or header values (split parts store SHA-256 fingerprints only); queued and in-flight
  records become failed on the next launch. MausBot addresses (`MeetingWebhookMausBotAddress`:
  path `/hooks/wh_<id>` with an optional `/<secret>` on a host the validator accepts): the editor
  (`MeetingWebhookEditorDraft`) moves the secret of a complete pasted address (`whsec_` plus 43
  base64url characters after one percent-decode, no query or fragment) out of the URL into a
  masked `Authorization: Bearer` header draft, replacing any Authorization draft, shows the green
  "MausBot address recognised" badge, and on a new webhook applies once the full note, split,
  40,000 bytes, 30 s and 30 s; the secret reaches the Keychain only on Save, and pointing the URL
  elsewhere clears the moved header. Saved secret-in-URL addresses are not migrated. Before
  sending to a MausBot address every part must format, as `JSON.stringify(JSON.parse(body),
  null, 2)` counts it in UTF-16 code units (`MeetingWebhookJSONValue.javaScriptFormattedLength`),
  to at most 47,000 characters (MausBot cuts at 48,000), so the splitter cuts the Markdown to
  the smaller of the byte and formatted budgets; when even an empty part can't fit, or an
  unsplit body would be cut, the send fails with "Too long for MausBot..." without sending, and
  partial resends check the same limit. `Scripts/webhook-receiver/assemble_meeting_note.py`
  (Python standard library, tests beside it) reassembles parts on the receiving side; see
  `docs/webhooks.md`.
- Cloud LLM requests route through OpenRouter or the Vercel AI Gateway
  (`https://ai-gateway.vercel.sh/v1`, OpenAI-compatible), decided per model: the model browser
  offers both catalogs, and favorites saved from the Vercel catalog carry a `vercel:` ID prefix.
  `AppConfig.llmRoute(for:)` resolves endpoint, Keychain alias (`OPENROUTER_API_KEY` /
  `AI_GATEWAY_API_KEY`), and the on-the-wire model from that one string, so mixed favorites
  work with both keys saved. OpenRouter-only request fields (routing priority, reasoning) are
  omitted on Vercel-routed requests; OpenRouter speech-to-text keeps the OpenRouter key.
  The one local route: favorites with a `local:` prefix go to a local OpenAI-compatible server
  (Ollama, LM Studio) at `llm.localServer.baseURL` (per Mac, not synced; plain http only to
  localhost, 127.0.0.1 or ::1). The route type, not the URL, decides that no key, app headers
  or OpenRouter-only fields are sent, and local requests refuse redirects (`LocalLLMServer`;
  issue #94 in `docs/decisions.md`). Other providers (Groq Chat, Cerebras, etc.) are not part of
  the shipping build, so any new integration must be justified and added here.
- Command Mode has its own model, reasoning, routing and timeout (issue #223), on the same
  gateways. `CommandLLMPreferences` holds what the user chose (`command.llm.*`, absent until
  chosen) and `CommandLLMSettings.resolve` turns it into what is sent; read
  `DictationViewModel.commandLLMSettings`, never the keys. Defaults: `openai/gpt-6.2-sol`,
  reasoning low, routing auto (sent as `latency`), 10 s. While no Command model is chosen and
  dictation runs on a `vercel:` or `local:` model, commands use dictation's model and timeout,
  even with an OpenRouter key saved: text never moves to another provider unasked.
  OpenRouter lists reasoning as mandatory for GPT-6.2 Sol and Kimi K3.2 Flash, low as their lowest
  level and more as their default, so the resolver never returns "omit" or a level below low for them
  (`reasoningLevels(for:)`). Dictation never reads `command.llm.*` and Command never reads
  `llm.openrouter.*`; keep it that way (`CommandLLMSettingsTests` compares the encoded requests).
  Reprocess and Compare Models use the settings of the entry's own kind.

## Build, Test, and Development Commands
**Single check:** run `Scripts/check.sh` before every push. It runs a grep-based secret scan of tracked files, the Python script tests, the Debug build, the full test suite with the standard flags below and the Periphery dead-code check, prints a pass/fail summary with test counts, and exits non-zero on any failure. Derived data goes to `build/check` (override with `WW_CHECK_DERIVED_DATA`); `WW_CHECK_CI=1` builds without a signing identity and skips package macro validation, for CI runners. CI (`.github/workflows/check.yml`, Xcode 27.2 on the Blacksmith `blacksmith-6vcpu-macos-27` runner; pull requests from forks are skipped so they never use the paid runner) runs the same script on every pull request; it is advisory, not a required check. The individual commands below are for narrower runs.

**Dead code:** `Scripts/check-deadcode.sh` scans the app with [Periphery](https://github.com/peripheryapp/periphery) (install with `brew install periphery`; CI pins 3.8.0) using `.periphery.yml`, and fails on unused declarations that are not in `.periphery-baseline.json`, naming each as `file:line: kind name`. `Scripts/check.sh` runs it after the tests with `--skip-build`, reusing their index store; standalone it builds for testing first (or pass `--index-store-path <DerivedData>/Index.noindex/DataStore`). Fix a failure by deleting the dead code; if a declaration is reached dynamically, add `// periphery:ignore - <reason>` above it (or a narrow retain rule in `.periphery.yml`); to defer it on purpose, run `Scripts/check-deadcode.sh --update-baseline` and commit the baseline. Baseline entries match on USR, so moving code does not break them; entries for code that is gone only warn until the next `--update-baseline`. The scan reports app code only: tests are indexed, so code used only by tests counts as used.

Use `open "WonderWhisper.xcodeproj"` to launch Xcode. For a CLI build, run `xcodebuild -project "WonderWhisper.xcodeproj" -scheme "WonderWhisper" -configuration Debug -skipPackagePluginValidation build`. Run the whole suite with `Scripts/check.sh`, because one test needs the ordinary build that it keeps. To run a single test, use `xcodebuild -project "WonderWhisper.xcodeproj" -scheme "WonderWhisper" -destination 'platform=macOS' -skipPackagePluginValidation -xcconfig Scripts/test-host.xcconfig test -only-testing:WonderWhisperTests/WonderWhisperTests/testName`. After a successful script build, `open build/Build/Products/Debug/WonderWhisper.app` launches the latest artifact. The project uses Swift Testing framework (not XCTest) with `@Test` annotations. The `-skipPackagePluginValidation` flag is required because `Packages/QwenSpeech` pulls mlx-swift, whose unused CUDA plugin is blocked by Xcode until trusted. In the Xcode UI, enable the mlx-swift `CudaBuild` plugin when prompted (it is not used on Mac). MLX also needs the Metal toolchain: `xcodebuild -downloadComponent MetalToolchain` once per machine.

## Releases & Auto-Update
`Scripts/release.sh [TAG]` archives, signs, notarizes, publishes the GitHub release, and updates
the Sparkle appcast and the Homebrew cask. TAG must be `YYYY-MM-DD` with an optional `.N` same-day revision.
Release archives are Apple Silicon only (`ARCHS=arm64 EXCLUDED_ARCHS=x86_64`). MLX and
`Packages/QwenSpeech` cannot compile for x86_64, so never let the generic “Any Mac” destination
build both slices. `Packages/TinyASR/libtinyasr.xcframework` is arm64 only as well. It is checked in:
no build runs Rust. Only `Scripts/build-tinyasr.sh` makes it, from the pinned commit, and `--verify`
proves that it is still the same to the byte. Run the TinyASR model check below after a new one.
The committed `WonderWhisper.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
records the reviewed dependency graph. The release archive uses
`-onlyUsePackageVersionsFromResolvedFile`; copy the tested candidate's lockfile when integrating
worktrees, then commit it before releasing.

Versioning is derived from the tag, not stored in the project: `2026-07-26` yields
`CFBundleShortVersionString = 2026-07-26` and `CFBundleVersion = 2026072600` (`.1` -> `...01`).
Sparkle decides whether an update exists by comparing `CFBundleVersion`, so the revision suffix
is zero-padded — a bare concatenation would sort `2026-07-25.1` above `2026-08-01` and strand
every later release. Do not hardcode `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` in the project.

Auto-update uses Sparkle 2.10.0 via SPM (`UpdaterController.swift`). The app is not sandboxed, so
no Sparkle XPC services or entitlements are needed. `SUFeedURL` points at `appcast.xml` on `main`;
`SUPublicEDKey` in `WonderWhisper-Info.plist` must match the EdDSA private key held in the login
Keychain (service `https://sparkle-project.org`, account `ed25519`). That key signs every DMG —
if it is lost, updates can still be recovered through key rotation because the app is Developer ID
signed, but do not rotate the certificate and the EdDSA key at the same time.

`Scripts/update_appcast.py` writes the feed (release notes are converted to HTML inside CDATA);
verify it with `python3 Scripts/test_update_appcast.py`. The appcast is committed *after* the DMG
is uploaded, so the feed never advertises a download that does not exist yet. Sparkle also refuses
any update whose code signature does not match the running app, which is what preserves the user's
Accessibility and Microphone grants across updates — so releases must keep using the same
Developer ID identity.

Every release also updates the Homebrew cask (`Casks/wonderwhisper.rb` in `dkapo88/homebrew-tap`).
`release.sh` checks tap access before the build and runs `Scripts/publish_homebrew_cask.sh TAG` last,
copying the checksum GitHub reports for the uploaded DMG. A release is not finished until that step
passes; if it fails, run that command again on its own. Verify the script with
`python3 Scripts/test_publish_homebrew_cask.py`.

## Coding Style & Naming Conventions
Adopt 2-space indentation and keep lines near 100 characters. Name types with PascalCase, functions and variables with camelCase, and prefer `static let` for constants. Match filenames to the primary type (`AudioTranscriber.swift`). Imports should be organized: Foundation first, then Apple frameworks (SwiftUI, AVFoundation, etc.), then `@testable import` in tests. Favor small SwiftUI views, avoid force unwraps (use `guard` or optional chaining), use explicit error handling with `do-catch` or `throws`, and add SwiftUI previews when practical. One primary type per file. Run `swiftformat .` and `swiftlint` before posting changes when tooling is available.

## Testing Guidelines

Automatic meeting QA checklist (#198)
- Trigger Core Audio activity between idle checks and verify immediate validation, then
  confirmation after 1 s of stable evidence. The event restarts the fallback interval.
- With events withheld, verify 5 s idle, 3 s suspicious and 5 s during an automatic call.
  Verify no heartbeat for manual calls or disabled detection and 30 s of absence before stop.

Tests use Swift Testing framework (not XCTest). Use `@Test` annotation and name functions descriptively, such as `func freshInstallSimpleModeDefaultsMatchVoiceFirstWorkflow()`. Use `#expect` for assertions and `.disabled("reason")` to skip tests. Target audio, transcription, and provider logic first, then UI flows. Aim for ≥80% coverage on critical modules. Run `Scripts/check.sh` before every push and before opening a pull request.

TinyASR model check: `TinyASRModelE2ETests` downloads the English pack into a temporary folder, dictates
clips at speaking pace and transcribes them from their files. Run it with
`TEST_RUNNER_WW_TINYASR_CLIPS=<folder of clips>` (its header has the details).

Dictation pipeline tests replay through the real `DictationController` with
`DictationReplayHarness` (`WonderWhisperTests`): a synthetic WAV fixture, a fixed transcript, a
stubbed chat endpoint on a `.invalid` host and scripted stage times, either exact on a hand-moved
clock (`.scripted`) or real on the monotonic clock (`.real`). Cleanup quality is judged with the
golden set: `GoldenTranscriptSet` holds 100 invented cases (fillers, self-corrections, lists,
spoken commands, vocabulary and screen-term repair, do-not-answer questions),
`GoldenTranscriptEvaluator` checks an output against a case, and `GoldenReplay.scorecard` scores
a prompt and model over the set (`expectGoldenPassRate`). The set's fingerprint is pinned
(`setIsPinned`); change a case and the pin together. Never add real dictations to it.

## Commit & Pull Request Guidelines
Write imperative, focused commits such as `fix: handle microphone permission denial`. In PRs, describe the approach, link related issues, and flag risks. Include screenshots or GIFs for UI updates and confirm build, tests, and lint all succeed locally. Note any gaps explicitly.

## Security & Configuration Tips
Speech engine logs are content-free: Parakeet, Soniox and Qwen write through `SpeechEngineLog`,
whose lines are public in the unified log, so a line holds counts, fixed categories, model names and
numeric codes only. Never log transcript text, vocabulary, a payload or its keys, server or close
text, an error description, `userInfo` or a file path; use `SpeechEngineLog.describe(error)`. The user
still sees the full error. `SpeechEngineLogPrivacyTests` plants canaries and reads the exact lines.

Never commit secrets; use local `.xcconfig` files or Keychain values instead. Review entitlements and Hardened Runtime settings when adding capabilities. Avoid private macOS APIs and audit third-party dependencies periodically.

## Documentation Index
- `docs/design-system.md`: design tokens, shared components and UI rules (issue #54).
- `datamodel.md` — Canonical data model reference (entities, relationships, invariants, storage). Update this whenever schema/types, field names, relationships, storage paths, or configuration keys change. Include breaking change notes and update tests.
- `docs/spec.md` — Product spec by screen, linked to the Paper designs (source of truth for look and flow).
- `docs/decisions.md` — Product and technical decisions with the rejected alternatives.
- `docs/webhooks.md` — Sending meeting notes to webhooks and MausBot automations, the payload, and the receiver helper.

## Agent Workflow & Maintenance
- If you change build/test/run commands, directory layout, coding style/lint rules, or security practices, update this document in the same change.
- If you change the data model, update `datamodel.md` first, then add a brief summary here only if it impacts contributor workflow (e.g., migrations, new storage locations).
- Prefer small, targeted edits and add a one-line entry to the changelog below.
- When in doubt, link to source files/paths instead of duplicating long content.

## External Rules
This repository includes Cursor-specific rules in `.cursor/rules/` covering project structure, Swift style, build/test commands, testing guidelines, security/config, and commit/PR conventions. These rules are automatically applied by Cursor but summarized above for other tools.

## Changelog
- 2026-12-31 (#275) TinyASR is a dictation engine: on device, live text, 16 packs of languages chosen by
  the dictation language, downloaded and deleted in Settings → Transcription. The library is prebuilt in
  `Packages/TinyASR`. `LocalLiveTranscribing` is the protocol of on-device engines with live text.
- 2026-12-30 (#273) Command Mode says when an answer changed nothing (`CommandSession.changedNothing`)
  and refuses a new draft with two or more left-over block labels (`CommandAnswerResolver.hasLabels`),
  for every model. When private clean-up keeps a failed recording on the Mac, the message mentions
  History only once the recording is there.
- 2026-12-30 (#271) A Beeper message is cleaned up by the model chosen as its recording began, like a
  dictation, also when another one is chosen meanwhile. Private clean-up chosen at the start
  or at any moment before the message is finished keeps its recording and text on the Mac to the end.
- 2026-12-29 (#261) One `[Insertion]` log line per insertion shows which ways of pasting were tried and
  how each ended, so a double paste can be traced. How the app pastes has not changed.
- 2026-12-29 (#250) Private clean-up has no prompt of its own any more. The model inside the app gets
  the same Header, Rules, Footer and message as every other model (`OpenRouterLLMProvider.messages`),
  also in Reprocess and Beeper, and its answer is read the same way. The checks of the answer stay.
- 2026-12-29 (#259) Test, headless and self-test runs no longer hear the user's keys, open a
  microphone or insert text (`LiveSystemAccess`), and tests run under their own bundle ID with an ad
  hoc signature (`Scripts/test-host.xcconfig`). Before, a test host reacted to the user's dictation
  shortcut beside their own copy of the app and pasted the raw transcript as well.
- 2026-12-29 (#258) MCP: the Tailscale hostname can have a port (`my-mac.tail1234.ts.net:9443`), and
  is accepted on exactly that port. The binary inside Tailscale's Mac app is run as the command line
  (`TAILSCALE_BE_CLI=1`), so Tailscale is found. Answers that can't be read are called unexpected,
  any use of port 443 is noticed, and public access isn't offered while 443 is taken.
- 2026-12-29 (#250) Private clean-up: a model that is downloaded in Settings → Models cleans
  dictations up inside the app and follows the user's instructions. No clean-up request leaves the
  Mac, and any failure pastes the transcript. Its recordings never go to Groq, Beeper's included
  (`DictationConfiguration.keepsRecordingOnMac`), and one that fails is in History. With History sync
  on, Settings says what is copied to iCloud. Command Mode keeps its own model.
- 2026-12-29 (#265) Dictation templates hold the Header too. It is stored by template id in
  `simple.dictation.promptTemplateHeaders` (`SimplePromptTemplateStore`), so that a Mac on an
  earlier version, which rewrites the template list without it, cannot delete it through sync. A
  template without a header leaves the one in use. A new field of a template needs the same care.
  Only deleting a template removes its header, and the edit sheet saves only what was changed in it.
  The Save Template sheet saves what is typed in it.
- 2026-12-29 (#269) Templates with the same name are all read, and one without a name is "Untitled".
  Before, only the first was, and the next edit deleted the others. A taken name gets a number when it
  is saved.
- 2026-12-29 (#254) With "Paste as rich text", numbered items keep the numbers they were given. When
  a numbered list in the text is broken up or does not count up from 1, its numbered items are pasted
  as ordinary lines (`InsertionService.hasBrokenUpNumbering`): editors number each list from 1, and
  Quill ignores a `start`. Lists numbered from 1 without gaps stay real lists.
- 2026-12-29 (#250) MLX moved from 0.31.6 to 0.33.1 (plus mlx-swift#537), which checks several
  guessed words in one step much faster. speech-swift asks for exactly mlx-swift-lm 3.31.4, so the
  part of it that runs Qwen3-ASR now lives in `Packages/QwenSpeech`, with its source commit, licence
  and changes in its README. The app resolves 12 outside packages instead of 41. Qwen speech keeps
  its model, cache and settings.
- 2026-12-29 (#252) "Paste as rich text" keeps the blank lines between paragraphs. Text without
  lists, bold, italic or code is pasted as plain text only, exactly like Copy
  (`InsertionService.hasFormatting`). In the HTML of the rest a blank line is an empty paragraph,
  and blocks have an inline `margin:0`: a style sheet makes Chrome paste a font size as well.
- 2026-12-28 (#241) Dictation with Cohere Nano is transcribed while the user talks, cut at pauses,
  and the last part and the cleanup start during the release tail. They are used only when the
  finished recording and request prove them right; any doubt transcribes the whole file as before.
  The release tail's noise floor leaves out one stray dip once the recording has shown its
  room, so it no longer runs the tail to its cap, and it is remembered while the user never pauses. `[Timing]` gains `tailEnd`, `tailFloorDbfs`,
  `segments`, `segmentFallback` and the `overlap…` fields.
- 2026-12-28 (#248) Dictation's Rules and Command's Instructions start with one text
  (`DefaultInstructions`), in British spelling in the regions that write it and in American
  elsewhere. Saved rules that are exactly an earlier default become it and keep their spelling;
  edited ones stay. What only dictation needs is in its default footer. The earlier dictation rules
  are now only the medium cleanup template; a template that equals an earlier default is saved with
  a line break at the end, so that it is not upgraded.
- 2026-12-28 (#248) The Command page has one box, "Instructions". A session is sent what is in it; a
  cleared box sends nothing. Header, footer and the old one-shot rules are off the page; a fixed
  header and footer remain for Compare Models and Reprocess.
- 2026-12-28 (#242) Dictation cleanup asks OpenRouter for the providers that were measured quickest
  for the model, reordered by how they answered lately on this Mac (`ProviderRanking`), and its
  second request goes to another one of them after 550 ms. Settings › Models has a Provider row for
  the dictation model with live prices (`ProviderPickerRow`, `OpenRouterProviderCatalog`); the
  choice is `llm.dictation.providers`, per Mac. `[LLMNet]` says which provider answered, with first
  data, longest gap, finish, reasoning and cached tokens; `[LLMHedge]` counts second requests.
- 2026-12-27 (#227) Command Mode uses its memories, saves "always …" and "never …" at once (for the
  app they name), learns after a paste in fixed words and opens earlier sessions. Deleting a
  History entry says when a session goes with it. `eval-command-mode.sh --memory-only` tests it live.
  Quitting keeps the open session and waits for what is on its way to History.
- 2026-12-27 (#236) While the Command panel asks for a place, a click in another app no longer
  brings the keyboard back to the panel: it stays with that app, and only Return is claimed, to
  paste there. The claim ends with typing, a password field, a dictation, another app in front, or
  30 seconds after the last click.
  New `CommandAppClicks` and `CommandReturnKey`. The panel's outline takes no clicks
  (`surfaceOutline`): as a plain overlay it can take those for the buttons on macOS 26.
- 2026-12-27 (#227) The Memory page under Set up shows what Command Mode remembers, by app, with
  the words each memory was learnt from. Memories can be added, edited, limited to an app, pinned,
  deleted and exported; "Learn from my changes" is stored for the learning step that follows
  (`command.memory.learning`). An unused learnt memory now goes 90 days after it was saved as
  dormant, so several can be kept after a long absence.
- 2026-12-26 (#226) Command Mode looks up a public fact on the web when a turn asks for one, with only
  the words in the draft's brackets, and shows its source; it also knows the text around the field, the open
  Beeper chat and, when asked, Obsidian notes. New settings: "Look up information on the web" and
  "Excluded apps".
- 2026-12-26 (#225) Command Mode edits only the lines a request is about: the writer names them and
  the app copies the rest byte for byte or refuses the answer. "Don't change …" keeps words until
  the user lets them go, by voice or in the panel. A refused answer is asked for once more. New `CommandDraftBlocks`, `CommandEdit`,
  `CommandLock`, `CommandSpokenCue`, `CommandAnswerResolver` and `Scripts/eval-command-mode.sh`.
- 2026-12-26 (#224) Command Mode is a session: a panel with the draft, changed by voice or by hand,
  pasted only on Return and only where it started. New `WonderWhisper/CommandMode/`. The old
  four-message memory (`ConversationHistoryStore`) is gone; its files stay unread. "Reopen Last
  Command" is in the menu bar menu. Pasting through the menu bar, dictations included, no longer
  takes "Undo Paste" for Paste (`InsertionService.isPasteItem`). The Command page has no "Selected
  text" switch any more: a session always reads the selection.
- 2026-12-26 (#231) MCP quit warns if discovery is still pending at the deadline. Controller
  tests bind port zero, click suites queue first layouts, and timing tests coordinate on the
  release task, held transcript samples and admitted connections.
- 2026-12-26 (#223) Command Mode has its own model settings: Settings → Models has a Dictation and
  a Command section, each with Model, Routing priority and Reasoning, and Command also has
  Timeout. New keys `command.llm.{model,reasoning,routing,timeout}`; the model stays on each Mac
  and the other three sync. Dictation's keys and requests are unchanged. The model in use is now
  chosen in those sections, so the favourites list no longer has "Use". Reprocess and Compare
  Models run an entry with the settings of its own kind.
- 2026-12-23 (#220) `Scripts/release.sh` now updates the Homebrew cask as its last step, through
  `Scripts/publish_homebrew_cask.sh`. The tap had stayed on 2026-07-27.1.
- 2026-12-22 (#218) The app target's Release configuration sets `DEAD_CODE_STRIPPING = YES`, so the
  linker drops code and data nothing refers to. The effective value was `NO`. Release archive,
  ad-hoc signed, arm64: executable 37.11 → 27.46 MiB, DMG 20.66 → 13.21 MiB. Most of it is data in
  FluidAudio's text-processing library (`libtext_processing_rs.a`) for functions the app never
  calls, then unused MLX code. Debug, tests and packages keep their settings. Code reached only by
  a name looked up at run time (`dlsym`, `NSClassFromString`) is invisible to the linker, so refer
  to it directly.
- 2026-12-22 (#214) The system audio tap's IOProc no longer runs Objective-C, allocates, locks or
  dispatches. It mixes each buffer (interleaved or planar) to mono into a lock-free ring
  (`SystemTapRing`, plain C++; the compiler rejects blocking calls there), and `HWSystemTapRun`
  empties it every 20 ms on the delivery queue. A full ring drops the newest whole buffer and counts
  it. `MeetingCaptureService` saves a counted loss as the same length of silence, however short, and
  leaves the hole in live audio; a late delivery alone adds nothing. A rate change delivers the old
  audio at the old rate, then restarts the IOProc; if that fails, the tap is rebuilt with the usual
  retries. Core Audio calls go through `HWSystemTapHardware`, so tests use a fake device.
  Starting and stopping the tap is async: the wait for the device (woken by a stream notification,
  1 s limit), its retries and all Core Audio calls run on the tap's own control queue. A newer start,
  a stop or task cancellation ends a waiting start at once and undoes what it made. Rebuilds run one
  at a time (`beginSystemTapRebuild`); cancelling the first start is not a reason to fall back to
  ScreenCaptureKit.
- 2026-12-22 (#215) Screen terms are chosen for each transcript. `ScreenContextTermSelector` (pure, in
  memory, right after transcription) sends the terms the transcript says, by letters, small edits,
  number words or sound, then up to 8 of the window's other top terms, at most 20 in all instead of
  the same 40. It matches against up to 240 extracted terms
  (`ScreenContextPreprocessingResult.candidates`); a term Apple Intelligence left out is sent only
  when it is said. History keeps the sent terms first, then the rest of the window's list, and
  Reprocess selects again. `ScreenContextBenchmarkTests` compares no terms, the static 40 and the
  selection on synthetic screens through the real extractor (table attached to the test result);
  run it for any change to extraction or selection. `extract` no longer orders ties at random.
- 2026-12-22 (#207) Context reads are bound to the window in front at key-down (`ContextTarget`) and
  pass one privacy gate (`ContextPrivacyGate`) that blocks protected fields, unknown focus and a
  focus in any other window, screen text recognition included. An app that exposes no focused
  element gives no context and is never sent a copy. The capture is of that window alone, at Retina
  scale up to 2,560 pixels, never the display and never WonderWhisper's own windows. The focused
  field is read as a window around the cursor (`ContextTextReader`), with per-app Accessibility
  timeouts and one deadline. Nothing waits for context after the transcript: `[Timing]` drops
  `screenContextWaitMs` and `screenContextState` gains `notReady` in place of `readyAfterWait`,
  `noTermsAfterWait` and `timeout`. Local screen terms are cached as soon as they exist, even when
  the refinement is cancelled.
- 2026-12-22 (#209) The companion and the meeting page share one live transcript,
  `MeetingCoordinator.liveTranscript` (`MeetingLiveTranscript`). It groups the tokens once, off the
  main actor, at most once a second and only while a view subscribes (`readsLiveTranscript`). It
  publishes the speaker directory and blocks together (`MeetingTranscriptDisplay`). An append never
  drops a running computation; a correction, late insert, rename, merge, attendee or name change
  does. Any new code that changes the live meeting must go through `replace` or `appendTokens`,
  which report the change. Stop refreshes at once. `MeetingTranscriptBlockCache` now serves
  finished meetings only and adopts the last live display. Edits, exports, notes and saves still
  read `sessions`.
- 2026-12-22 (#212) Timing tests hold up when the whole suite starts at once on CI. Order comes from
  events (`ChatStreamStubServer.Step.waitUntil`, `FakeTailscale.holdStatus`), tight ceilings take the
  fastest of several runs, and wall-clock limits sit far from the failure they detect.
- 2026-12-22 (#203) Screen context repairs. An answer with reversed or unclosed `<OUTPUT>` tags no
  longer crashes or pastes a tag, and a one-piece answer with `finish_reason: error` throws.
  `ScreenContextTermExtractor` keeps acronyms (`LLM`, `CI`, `XML`), names with numbers (`p95`,
  `Qwen3`) and identifiers (files, `@handles`, `#channels`, snake_case), drops UUIDs, hashes and
  timestamps, and repairs a term to a correction hint only when it is the same spelling misread
  (`GPT-40`, never `Grok` to `Groq`). Refined terms are used alone, without the local terms the
  refiner rejected, and the builder no longer appends a "Key Terms" line.
  `ClipboardContextMonitor` tracks when a copy was last not there, so one made just before the
  hotkey is used and text of unknown age never is. The prompt caps `<CLIPBOARD>` at 12,000
  characters, names the app in front at key-down, sends the focused field even with text
  highlighted when Selected Text is off, marks the insertion point with `<CURSOR/>` and escapes
  its own tags inside context text (`PromptBuilder.escapingTags`). The default dictation footer
  explains the field and the marker; only unedited defaults are upgraded, by SHA-256.
- 2026-12-22 (#205) Meeting audio is resampled continuously instead of in separate 100 ms pieces.
  Each source keeps one converter per epoch, so there are no seams every 100 ms. Gaps over 30 ms
  in the system audio tap are now detected and padded like the microphone's, an invalid buffer
  time no longer restarts the meeting clock, and devices with more than two channels are
  averaged whatever their layout. New: `MeetingStreamResampler`, `MeetingNativeAudioInput`,
  `MeetingSampleQueue`.
- 2026-12-22 (#202) Speech engine logs no longer hold content. Removed the Parakeet and Qwen
  transcript previews, Soniox's start message, payloads, JSON keys, server error and close
  text, and raw error descriptions, `userInfo` and model paths. `DictationController` logs
  engine failures by kind and code. Counts, callbacks, requests and user-facing errors are unchanged.
- 2026-12-22 (#202) `[Timing]` gains `tapFrames`, `tapRatesHz`, `tapGenerationChanges` and
  `tapEndGapMs`, collected on the audio queue. Existing fields, totals and the final
  `specHit*` flags are unchanged, and so is capture.
- 2026-12-22 (#202) The release tail and the 160 ms hotkey chord guard use zero-tolerance timers.
  Tail and guard lengths are unchanged and neither can end early. A guarded press now has one
  pending record, so a stale timer cannot fire a newer press.
- 2026-12-16 (#200) The Timeline and sidebar observe `timelineMeetingSummaries`. Final
  batches append in place, and the companion caches transcript revisions and formatted
  blocks. The coordinator keeps up to four idle persisted transcripts (50,000 tokens total)
  across local and imported meetings. Memory pressure drops unpinned clean transcripts.
  Record Sync stores rebuildable `<uuid>.summary.json` files beside full imported meetings
  and reads individual full files on demand. Cloud records remain full. Release-tail
  frames use a 1,500-slot ring with ordered snapshots.
- 2026-12-16 (#198) Timeline searches attendees and manual notes. Copy Notes Only skips
  transcript loading. Record sync has its own manual status. Documented detection intervals.
- 2026-12-16 (#196) Copy and Obsidian export render a meeting snapshot once off the main
  actor. One writer serializes new copies. A later clipboard change or meeting edit wins.
  Ask cancels vault reads between files and keeps the best four matches in stable order.
  Each Beeper monitor remembers 2,000 recent IDs plus two cursor boundary pages. Missing,
  stalled and reset cursors never clear the FIFO. Replays older than both windows can appear
  as new messages because opaque cursors cannot distinguish them from late arrivals.
- 2026-12-16 (#194) Replace only AX selected text, reserve reprocessing through History replacement, and discard replies from retired Beeper monitors.
- 2026-12-16 (#192) Flush meeting edits before quit and resume, reuse verified transcript sidecars, publish History changes after disk success, and defer mutations of unreadable or newer cloud records.
- 2026-12-16 (#190) Blank dictation cleanup falls back to the transcript. Whitespace and
  empty output tags cannot win against an active hedge. History records optional
  `captureOutcome` values for failed transcription, silence and cleared output. Local failures
  with audio offer Retry and Show Audio on the Timeline. More → Recover Audio also lists older
  audio-only entries. Paste Last prefers pending output, then the newest usable local result,
  preserving saved spacing and applying replacements only to transcript-only records.
- 2026-12-16: Clarified synced deletes, microphone transcription pauses and Obsidian copies, and made collapsed Timeline actions accessible without hover (#188).
- 2026-12-16: Dictation delivery audit fixes (issue #186). Paste Last (`DictationController.insert`)
  is refused, before any state change or event, while a dictation or reprocess is active
  (recording, release tail, ASR, cleanup, inserting), so it can no longer move a live recording to
  idle and strand the recorder; idle Paste Last is unchanged. `InsertionService` routes every
  targeted paste through `InsertionTargetGate` (injectable frontmost lookup, activation and settle
  wait): with a captured target PID the paste goes ahead only while that PID is frontmost, before
  delivery and again after the settle wait; a quit, refused, timed-out or unfocused target returns
  the new `DictationPasteMethod.targetUnavailable` (`outcome=pasteTargetUnavailable`) and pastes
  nothing. A nil target (Paste Last) pastes as before. The controller's `.inserted` event (the
  recording bar's Done tick) now follows `issuedPaste` instead of non-blank text; a non-issued
  paste with a `notice` (target unavailable, Accessibility untrusted) sends
  `.pasteNotIssued(notice:)` before idle and the bar shows it as a short error, while empty output
  and the QA guard stay quiet. The dictation is saved to History either way, so Paste Last works.
  QA follow-up: `PasteSequence` re-checks the target PID before the clipboard is read, before it
  is changed and before every paste method (AX menu, AppleScript, Command-V); focus moving away
  stops with `.targetUnavailable` and puts the clipboard back. The AX menu Paste is looked up in
  the target's own menu bar. `DictationController.pasteLast(savedText:)` prefers the dictation
  that just finished until History has published it (`HistoryStore.append`'s new `onPublished`
  callback; `append` still returns once the save is queued, so the session never waits on the
  disk), so Paste Last at the notice pastes the new text. `reprocess` reserves
  `isReprocessing` before its first await and holds it through the History replacement.
  `onPublished` fires only for a saved entry (a failed save keeps the text for Paste Last),
  `pasteLast(savedText:)` reads History lazily and only when nothing is pending, and the
  first-responder paste is skipped whenever an external target PID is set.
- 2026-12-12: Performance Tier 3 3C (issue #184). `DictationViewModel`, `MeetingCoordinator`,
  `MeetingWebhookCenter` and the new `BeeperController` are `@MainActor @Observable`, so SwiftUI
  re-renders a view only for the properties its body reads (no more coordinator-wide
  `objectWillChange`). What used to be `@Published` is tracked, plus the few plain properties
  views read directly or through a method (`importedOrigins`, `recordingRunIDs`,
  `finalizingSessionIDs` mirroring the untracked `finalizationTasks`,
  `BeeperController.activeRecordingPromptID`); every other stored property is
  `@ObservationIgnored`. Views take plain `var` (or `@Bindable var` where they bind `$vm.x`).
  AppKit controllers follow values through `@ObservationIgnored` lazy `CurrentValueSubject`s sent
  from each property's `didSet` after the value is stored (`isRecordingPublisher`,
  `statusPublisher`, `simpleVoiceEnginePublisher`, `activeSessionIDPublisher`,
  `responseWindowStatesPublisher`...): they replay the current value on subscribe, so the menu
  bar's `.dropFirst()` still fires only for real changes. Under `@Observable` a `didSet` also runs
  for assignments in `init` once every property is set; the prompt `didSet`s already return
  while `isInitializing`. Beeper (settings, response monitor, voice/text replies, response
  panels, clipboard context) moved out of `DictationViewModel` (−1,261 lines) into
  `BeeperController` (`vm.beeper`), which reaches back only through `BeeperControllerHost`
  (notice line, status re-derivation, hotkey re-registration, LLM cleanup). The recording flow
  (`beginBeeperRecording`/`finishBeeperRecording`, hotkeys) stays in the view model. Off by
  default, it starts no monitor task and no pasteboard polling.
- 2026-12-12: Performance Tier 3 3B (issue #182). Meeting storage is split: `manifest.json` holds
  metadata and a `transcriptSummary` (`tokenCount`, `hasText`); the tokens live in a sibling
  `transcript.json`, written atomically before the manifest. `MeetingSessionStore.loadAll()` and
  `MCPMeetingReader.summaries()` read manifests only, and `MeetingCoordinator.sessions` holds
  summaries (`MeetingSession.isTranscriptLoaded` false) until `loadTranscript(for:)` loads one
  for the meeting page, export, copy, resume, regenerate, speaker suggestions, webhooks or sync
  (sync reads `transcript.json` per record without keeping it). Truncation guard: `save` of a
  summary writes the manifest only, and encoding a summary as a full record throws. Legacy
  inline manifests read unchanged (no write on read) and migrate on their next save, tokens
  first; a resume checkpoint keeps `transcript.json` so a discarded resume restores it. Sync
  records stay full sessions with `transcriptTokens` inline.
- 2026-12-12: Performance Tier 3 3A (issue #180). The FluidAudio package reference in
  `project.pbxproj` sets SwiftPM package traits natively (`traits = (Diarizer, NemoTextProcessing)`
  on the `XCRemoteSwiftPackageReference`; Xcode 27.2 reads them, no wrapper package or fork), so
  the default `TTS` trait is off: FluidAudio's TTS backends (Kokoro, PocketTTS, LuxTTS...) and
  `FluidAudio_LuxTtsG2pResources.bundle` no longer ship. The pin is unchanged (`5ce73147` already
  has `Package@swift-6.2.swift`) and so is `Package.resolved`. Audit correction:
  `NemoTextProcessing` stays on. It is not unused: `BarkTranscriptCleanup.defaultNormalizer`
  runs FluidAudio's NeMo ITN (`TextNormalizer.normalizeSentence`) on every Bark Clean transcript
  (the default local model) to write "17%", "2:30 p.m." and "$520", and without the trait
  `TextNormalizer` silently passes text through. Dropping it (the planned -18.3 MB) would need a
  product decision first. Release build (ad-hoc): executable 54.99 → 51.70 MiB (-3.29 MiB),
  `.app` 62.97 → 58.71 MiB (-4.26 MiB); TTS symbols in the link map 5,110 → 134 (what remains is
  FluidAudio's always-compiled `ModelNames` constants and small enums); NeMo and diarizer symbols
  unchanged.
- 2026-12-12: Performance Tier 2 2C/2D (issue #178). Cloud batch uploads: `AudioUploadEncoder`
  transcodes a 16-bit PCM WAV losslessly to FLAC with CoreAudio (`ExtAudioFile`, no new
  dependency) for the request body only; Groq, Cohere, xAI and OpenRouter all accept FLAC, so
  all four send `<name>.flac` / `audio/flac` (OpenRouter `input_audio.format` `flac`). Anything
  that can't be encoded losslessly or smaller (non-PCM, float, unreadable, encoder error) goes
  as the original WAV. The WAV on disk, the backup-WAV recovery path and `TranscriptionCache`
  keys (source file and bytes) are unchanged, and Cohere's 25 MB guard still measures the WAV.
  Storage: meeting `manifest.json` is written compact (no pretty-print or sorted keys; older
  pretty-printed manifests still load). `RecordSyncEngine` keeps imported copies one per file in
  `<kind>-state-imported/<uuid>.json` beside a small `*-state.json` index (`importedIDs`;
  `imported` is written empty so an older build still reads published dates and tombstones),
  rewriting only changed copies; a monolithic state from an earlier build is migrated on its
  next save. It reuses one JSON encoder and decoder, decodes a record file's schema and envelope
  in one parse, and rereads `deletes.log` only when its size, date or file number changed.
  `HistoryStore.enforceMaxEntries()` (on a save or a lower limit) also removes entry files past
  the limit that were never loaded, with their audio and screenshots, keeping media a retained
  entry references (case-insensitively and by file identity); loading still never deletes. A
  media name is only followed when it is a plain file name inside History, so `../` or absolute
  names can't reach outside it. A lower limit or save during the first load prunes once that
  load lands. `allEntryFiles`/`currentIndex` are main-actor only; the queue scans and decodes.
- 2026-12-12: Performance Tier 2 2A/2B (issue #176). Meeting live previews and audio levels
  publish on `MeetingCoordinator.liveTelemetry` (`MeetingLiveTelemetry`), observed only by the
  live transcript lists and the bubble's level bar, never through the coordinator's
  `objectWillChange`. The meeting companion and bubble panels are created on first use and
  mount their SwiftUI content only while shown (the companion keeps its tab across a minimise).
  `MeetingTranscriptBlockCache` keeps the speaker directory and transcript blocks between
  renders (blocks only on the Transcript tab); `HermesMarkdownRenderCache` keeps rendered
  HTML/Markdown, and the attributed text view skips unchanged strings. Audio: the capture writer
  reuses its output buffer, mono Float32 taps pass through without a copy, meter/first-audio/
  release-tail levels and the Parakeet live chunk conversion use vDSP, 16 kHz mono files skip
  the converter for Qwen3-ASR, Cohere Nano and Bark Clean (`Mono16kAudioFileReader`, same
  samples), the silence gate skips the quiet-speech measures for clips reaching -50 dBFS, and
  the speculative-shadow comparison runs beside the LLM request instead of before it.
- 2026-12-12: Performance Tier 1 (issue #170). Release strips the installed product
  (`STRIP_INSTALLED_PRODUCT`, `DEPLOYMENT_POSTPROCESSING`; dSYMs unchanged), `ENABLE_PREVIEWS`
  is off in Release and the unused `ENABLE_NATIVE_SPEECH_ANALYZER` condition is gone. The view
  model's 200 ms status timer is replaced by re-applying on change; the meeting detector's
  CoreAudio listeners run only while automatic detection is on. Launch: no `Host.current()`
  (the sync device name is read from the configuration store on first sync), record sync is
  built only when on, the menu bar builds its menu once (the Input Device list is read when the
  submenu opens, and recording only retints the icon), `DictationViewModel.init` writes each
  core preference at most once and each `didSet` writes only its own key, the Parakeet defaults
  observer watches only the app's defaults and acts only on a model change, and the Obsidian
  legacy-key migration runs once (`meeting.obsidian.legacyKeysMigrated`).
- 2026-12-10: Default OpenRouter cleanup model is now `moonshotai/kimi-k2.6` (issue #168):
  `moonshotai/kimi-k2-0905` has no OpenRouter endpoints and 404s. A stored
  `simple.model.selected` or `llm.model` that is exactly a retired default (`kimi-k2-0905`,
  `kimi-k2-instruct`) loads as the new default; other choices, `vercel:` and local models are
  kept (`SimpleModeDefaults.replacingRetiredDefaultModel`).
- 2026-12-10: Post-recording latency Phase 2 (issue #166): dictation cleanup is a streamed
  request with limits on silence (first token, between chunks) instead of a cap on the whole
  answer, one hedge request when the first token is late, and `ttftMs`/`llmTtftMs`,
  `llmHedged` and `llmOutcome` in the logs. A partial answer (ended early, `length`,
  `content_filter`) pastes the raw transcript. With Reasoning on "Omit" the Dictation prompt
  asks for reasoning off, with a per-model memory for models that refuse it
  (`llm.reasoningOff.rejectedModels`); routing "Auto" asks for `latency` up to 150 transcript
  words and `throughput` above, for dictation cleanup only. The default model and the absence
  of `max_tokens` are unchanged. `[Timing]` gains `specHitKeyUp`, `specHit150ms` and
  `specHitCaptureStop` (log only) for Soniox and xAI streaming.
- 2026-12-09: Post-recording latency Phase 1 (issue #164): the stalls between the transcript and
  the paste that never changed output are gone. The selection and focused field are read once at
  recording start (never again after transcription, and the copy fallback only when Accessibility
  cannot read the selection); screen context uses `SCScreenshotManager` straight into Vision
  (same size, `.accurate`), publishes local terms at once, cancels for real and is reused
  for the same window for 15 s; connections are warmed while recording; Keychain keys are cached
  in memory (dropped on save or delete); a fresh recording skips the transcription-cache lookup;
  xAI streams share one ephemeral session; the release tail is event-driven (200 ms floor kept);
  the capture-stopped callback runs alongside transcription; controller state is pushed; the
  clipboard snapshot, paste key and paste script are prepared while recording; and the prompt
  caps `<ACTIVE_TEXT_FIELD>` (6,000 characters around the cursor) and `<SELECTED_TEXT>` (12,000).
  The system prompt, prompt order and `max_tokens` are unchanged.
- 2026-12-09: Post-recording latency Phase 0 (issue #162): the `[Timing]` line breaks stop to
  paste into every stage with `unaccountedMs` as the remainder (`pasteIssueMs` is now `pasteMs`),
  `llmMs` is measured on the monotonic clock, and chat requests log an `[LLMNet]` line from
  `URLSessionTaskMetrics`. Dictation output is unchanged. Tests gained a replay harness
  (`DictationReplayHarness`: WAV fixture, scripted clock, stubbed chat endpoint, all under the
  temporary folder) and a 100-case synthetic golden set (`GoldenTranscriptSet`, scored by
  `GoldenTranscriptEvaluator`) for judging cleanup prompts and models.
- 2026-12-09: Prompt Details (issue #160) replaces the "Prompt Debug Information" sheet and the
  entry menu's "View Prompt…" (now "Prompt Details…", on every entry): facts as chips, a metrics
  strip, Prompt / Output / Context / JSON on a `NeutralTabBar` (extracted from
  `IntegrationsTabBar`), text blocks with a `CopyButton` that reads "Copied", and empty states.
  Stored `HistoryEntry` keys are unchanged. `PromptDetailsClickTests` clicks it off screen.
- 2026-12-09: Settings › Integrations matches the other Settings pages (issue #154): the pane sits
  on the page surface, Beeper / MCP server is a SwiftUI tab bar (`IntegrationsTabBar`, neutral
  selection, no accent) instead of a segmented picker, and the experimental footnote is gone (the
  explanation is in Beeper's info button).
- 2026-12-09: Update indicator in the main window sidebar (issue #152): Sparkle's scheduled
  checks use gentle reminders, so a found update shows as an "Update" capsule beside Settings
  (and the menu bar item reads "Install Update…") instead of an alert popping up. The idle
  refresh icon runs a quiet check with brief checking / up-to-date feedback; the capsule opens
  Sparkle's update window. `UpdateAvailability` holds the state behind an `UpdateDriver`, so
  tests run offline; `UpdateSidebarClickTests` clicks both states off screen.
- 2026-12-09: Public MCP access for cloud agents (issue #39): Tailscale Funnel on/off from Settings
  (`MCPTailscaleFunnel`, a foreground Funnel under `MCPWatchedProcess` that ends with the app),
  Funnel requests refused unless public access is on, stricter public rate limits with doubling
  lockouts, and an in-memory access log (`MCPAccessLog`).
- 2026-12-09: Soniox V6 gets more context (issue #24): meeting streams send `context.general`
  (topic, user, attendees, attendee email domains, meeting app) and dictation sends the user's
  name and frontmost app, read without delaying the start. The fixed workplace meeting terms are
  gone; only names and the user's vocabulary are sent as terms. `SonioxContext` keeps the whole
  context within 10,000 characters.
- 2026-12-09: CI runs on Blacksmith (issue #157): `check.yml` uses `blacksmith-6vcpu-macos-27`,
  picks Xcode 27.2 by the version it reports rather than a fixed path and fails unless the SDK
  is 27.2, and skips pull requests from forks. The repository moved to
  `Smash-Dash/WonderWhisper-macOS`; `SUFeedURL`, `Scripts/release.sh`, the README and the
  OpenRouter referer point there. Existing `appcast.xml` entries and the `dkapo88/tap` Homebrew
  tap keep their old URLs, which GitHub redirects.
- 2026-12-09: Record sync publishes each record under the date read with it (issue #108):
  `RecordSyncLocal.read` returns the record and its modification date from one snapshot, so an
  edit landing between a pass's listing and its read is never published under the older date.
- 2026-12-09: Added the Periphery dead-code check (issue #147): `Scripts/check-deadcode.sh`,
  `.periphery.yml` and a baseline of the existing unused declarations; `Scripts/check.sh` runs it
  as its fifth step and CI installs Periphery 3.8.0.
- 2026-12-08: Main window header takes clicks again (issue #145): it is a top bar above the
  page, whose scroll view had grown into the title bar area over it; search has a close button.
- 2026-12-08: Dictation start no longer waits for "Mute system audio while recording" (issue
  #98). `SystemAudioController` mutes and unmutes on its own serial queue (no settle waits),
  skips Bluetooth LE as well as classic Bluetooth, lifts a held mute when a meeting starts, and
  unmutes on quit. Tests and QA builds get no `OutputMuteSwitch`; tests use a fake.
- 2026-12-08: Main window redesign (issue #80): dark neutral theme, a black sidebar of
  Timeline filters, one header with Start Meeting, the Timeline replacing History, and meeting
  and Compare pages opened from it with a Back link.
- 2026-12-08: Meeting stream recovery tests wait on signals, not clocks (issue #134).
  `MeetingCaptureService` takes an injectable `streamRetrySleep` for the backoff and exposes
  `streamRecoveriesFinished()` (every recovery it began has returned); the tests' fakes signal
  when streams are made and started. Their 30 s deadline failed on busy CI runners.
- 2026-12-08: Retired the Hermes integration (issue #120): the Agents › Hermes page, its
  Settings pane and Shortcuts row, the Hermes API client, chat session stores, the menu bar
  pending-response count and the Hermes source and Voice Reply button of the floating response
  window are gone. The response window (`HermesResponseWindowController`, `HermesMarkdownView`,
  `HermesClipboardContextPolicy`) stays for Beeper and Meetings under its old names. Stored
  `hermes.*` defaults, chat files under `HermesWhisper/` and the `HERMES_API_SERVER_KEY` Keychain
  item stay in place unread; settings sync lists the keys as excluded.
- 2026-12-08: Retired the Codex integration (issue #120): its Settings pane, Shortcuts row,
  App Server and Desktop IPC clients, task monitor and the Codex response-window source are gone.
  Stored `codex.*` defaults stay on disk unread; settings sync lists them as excluded, so an older
  build's entries in the sync file are kept. A key that was bound to Codex is free for other flows.
- 2026-12-08: Replaced the dictation overlay's equaliser with the handwriting recording bar
  (issue #68, `WonderWhisper/RecordingBar/`): a pen whose strokes follow the voice level, set
  into type while transcribing, then a tick, an error with a short reason, or a wipe on cancel.
  `RecordingBarOverlayController` keeps the old panel's place, Spaces and screen behaviour;
  `RecordingBarStateMapper` maps `isRecording`, the polled `status` and
  `DictationViewModel.dictationCancelled` to the bar. Cancel and Finish appear on hover; the
  panel is click-through outside recording. Elapsed time and a no-audio hint are built in;
  Reduce Motion and Reduce Transparency are honoured. The display link runs at up to 60 Hz and
  stops in silence and when hidden.
- 2026-12-08: Added "Keep model in memory" (Always, 10 minutes, 2 minutes; default 10 minutes) to
  Settings → Transcription (issue #74): after that long without dictation the selected Parakeet
  model is released (about 600 MB of Neural Engine memory) and the key-down warm-up loads it again.
- 2026-12-07: Added the Ask tab to the live meeting window (issue #33): chat about the meeting so
  far with the meeting-notes model, streamed answers, follow-ups, long-meeting reduction, an
  optional read-only Obsidian notes search that names the notes used, and the chat saved with the
  meeting (`askTurns`).
- 2026-12-07: Settings window moved from 8 toolbar tabs to a sidebar of pages; added colour,
  type and layout tokens and shared components (`SettingsRow`, `InfoButton`, `CardSurface`,
  `PillChip`, `EmptyStateView`, `SidebarItem`); General rebuilt on them as the exemplar, with
  long help moved behind info buttons (issue #54, phase 1).
- 2026-12-07: Moved OpenRouter Voice to `openai/gpt-transcribe` with retired OpenAI ids mapped to
  it (with or without the `openai/` prefix), updated FluidAudio to 0.18.5, and added Nemotron
  Unified as an opt-in on-device multilingual dictation model (issue #32). Settings' Download
  fetches each Unified-backend model's own family and fails if its files are still missing.
- 2026-12-07: Added the `check` GitHub Actions workflow running `Scripts/check.sh` on pull
  requests (advisory) on Xcode 27.2 (#51).
- 2026-12-07: Added `Scripts/check.sh` as the single check before every push: secret scan, Python
  script tests, Debug build and full test suite, with a pass/fail summary (#47).
- 2026-11-09: Added persistent meeting Discard with safe confirmation; resumed discard restores
  pre-resume metadata and removes only appended files, fenced against abandoned-run callbacks;
  failed discards persist a retry request and block resume until resolved (#29).
- 2026-11-05: Released 2026-11-05 with Soniox V6 for dictation and meetings (issue #23, PR #25).
- 2026-11-04: Moved Soniox dictation and both live meeting streams to `stt-rt-v6` and meeting
  async recovery to `stt-async-v6` (issue #23). `SonioxStreamingProvider.apiModel(for:)` maps
  empty, `soniox-streaming` and `stt-rt-v3`/`v4`/`v5` to `stt-rt-v6`. The WebSocket key moved
  to the `Authorization` header (start message carries no key). Async recovery sends the live
  streams' `context.terms` built from the recovered session's names. The default dictation rules
  gained a bounded spoken formatting commands bullet; a saved rules text that exactly matches an
  earlier default (`SimpleModeDefaults.upgradedDictationRules`) is upgraded once, anything else is
  untouched. Labels read Soniox V6; persisted engine ids are unchanged. Debug-only QA switches
  (`QADefaultsKey`, QA builds only) force full meeting recovery or a Soniox async failure.
- 2026-11-03: Released 2026-11-03 with meeting webhooks that work with MausBot automations (issue #20).
- 2026-11-03: Meeting webhooks work with MausBot automations (issue #20): `Idempotency-Key` and
  `X-Webhook-Event` with one delivery id string, reserved header names, ignored/captured reply
  statuses from at most 4 KB of a 2xx reply, the 48,000-character formatted-length guard,
  `part.sha256`, the editor's MausBot secret move and defaults, and the
  `Scripts/webhook-receiver/assemble_meeting_note.py` receiver helper.
- 2026-11-02: Released 2026-11-02.1 with the pre-release macOS 27.2 dictation crash fix and a unified transcription model picker with runtime status.
- 2026-11-02: Fixed the released modifier-hotkey crash (issue #16): `Date.<=`/`>=` from the 27.2
  SDK are null on pre-release 27.2; hotkey suppression uses an uptime deadline, three wall-clock
  comparisons use `isOnOrAfter`. One transcription picker lists Bark Clean, Unified, Ultra and Qwen
  by name with model-specific status and Download/Retry; model changes mid-dictation apply next
  dictation; QA builds isolate all model caches and leave the microphone settings alone.
- 2026-11-02: Released 2026-11-02 with Bark Clean as the default local dictation model and faster local dictation (phase 1).
- 2026-11-02: Bark Clean (Underdog Bark 3.0 Clean via FluidAudio 0.18.0) is the default local
  dictation model for new installs (issue #10); existing installs keep theirs via a per-Mac pin
  (`ParakeetModelDefaults`, see `datamodel.md` v1.27). Meetings stay on Unified.
- 2026-11-01: Faster, more complete local dictation (issue #8, phase 1): stage timing log, Parakeet
  kept warm while selected with a background load and prewarm, session-safe faster start without
  the 100 ms sleep, 200 ms release tail, Parakeet input padding, silence gate, and narrower waits.
- 2026-10-23: Released 2026-10-23 with automatic gain for quiet meeting microphones and the gentler noise gate.
- 2026-10-23: Fixed meeting transcripts going quiet on a quiet microphone: automatic gain on the
  meeting microphone, input volume raised at meeting start, and the noise gate turns audio down
  20 dB instead of to exact silence (Grok lost words around exact zeros).
- 2026-10-22: Released 2026-10-22 with the meeting microphone noise gate (Off/Normal/Strict) and the companion mute button.
- 2026-10-22: Meeting microphone noise gate (Off/Normal/Strict, default Normal) so silence and
  background sound are no longer transcribed as the user, plus a mute button in the meeting
  companion; recovery from saved audio applies the same gate and mutes.
- 2026-10-20: Released 2026-10-20 with meeting speakers: the mic is you, call voices are told apart (Grok Voice Transcribe 2.0, separate Soniox streams, an on-Mac pass for Parakeet), and speakers can be renamed, merged and given suggested names.
- 2026-10-19: Meeting speakers: the microphone is the user ("Your name" setting), only the call is
  diarized (Soniox system stream, Grok channel 1), single-stream Soniox retired, new Grok Voice
  Transcribe 2.0 two-channel engine, on-Mac call diarization after Parakeet meetings,
  rename/merge/separate speakers with per-speaker colours, attendee-constrained name
  suggestions, and a participants header for notes.
- 2026-10-15: Released 2026-10-15 with paced split webhooks, end marker, partial resend, duration fields and attendees.
- 2026-10-15: Meeting webhooks: split parts end with `END-OF-PAYLOAD part N of M` (and
  `part.endMarker`), fill to about 85 to 100 percent of the max, and are paced per endpoint
  (one request at a time, 7s between parts, 30s between notes, 429/503 back off from 30s);
  "Resend Missing Parts" / "Resend Parts..." reuse the send's `sendId`; payloads add
  `recordedSeconds`, `elapsedSeconds` and optional `attendees` (also in the front matter).
- 2026-10-14: Released 2026-10-14.1 with ordered webhook bodies, optional split parts and summary-only content.
- 2026-10-14: Meeting webhooks: body keys now in a fixed order with `note.markdown` last (still
  schema v1); per-endpoint "Send: Summary only / Full note" and "Split into multiple webhooks"
  with a max body size (default 3800), sending sequential parts with `sendId` and `part`.
- 2026-10-14: Released 2026-10-14 with meeting webhook export.
- 2026-10-14: Meeting webhook export: finished notes POST to user-configured webhooks with
  HMAC signing, Keychain-stored headers, retries, a delivery log, a meeting status line, a
  "Send to Webhook" action and "Send Test" in Settings > Meetings.
- 2026-10-12: Released 2026-10-12.1. Minimized meeting bubble is now a dark recording pill
  (dot, timer, level bars); companion header, tabs, transcript turns and context cards redrawn
  from plain-value views in `MeetingCompanionComponents.swift`.
- 2026-10-12: Released 2026-10-12. Meeting companion drags by its header (`performDrag`), since
  `isMovableByWindowBackground` stopped working on macOS 27.2. Dropped `NSAllowsLocalNetworking`,
  which overrode `NSAllowsArbitraryLoads` and blocked plain-HTTP Hermes on Tailscale IPs.
- 2026-10-08: Committed the tested package lockfile and made release archives enforce it so
  stale worktree package caches cannot change the reviewed dependency versions.
- 2026-10-08: Released 2026-10-08.1 with FluidAudio 0.17.7, Parakeet Ultra and vocabulary
  boosting, opt-in iCloud settings sync, verified Qwen loads with safe transcription fallback,
  and Sparkle 2.10.0.
- 2026-10-08: Reject Qwen speech-unit loops at 30 exact consecutive repeats regardless of
  coverage, length or compression; preserve existing single-character and symbol guards.
- 2026-10-08: Require exact consecutive repetition alongside Qwen compression (>2.4):
  eight repeats, 60% visible-character coverage and 200 visible characters; retain a
  whole-transcript single-word exception at twelve repeats/36 visible characters for
  joined chunk loops. Progressing lists, short counting and repeated code identifiers
  now have guard and verified-runtime regressions.
- 2026-10-08: Made Qwen fallback language-aware (25-language Parakeet v3/Ultra set,
  English-only Unified, selected-model auto detection, ISO-639-1 Groq hints); narrowed
  decode guards to dominant bangs, window-confirmed zlib repetition, replacement
  characters and implausible output rate, including validation after joining chunks.
  Qwen E2E now uses only opt-in scratch models/audio; keep hosted runs scoped to Qwen,
  SimpleModeModelTests and DictationRecoveryTests with protected-data snapshots.
- 2026-10-08: Qwen loads are verified before use: safetensors integrity, eager `withError` eval of
  every weight, then a canary decode of bundled `qwen-canary.wav`; one unload/clear-cache/reload
  retry, else Qwen is marked unhealthy. Every decode is garbage-checked again (token-0 `!` runs,
  compression loops, replacement characters, implausible output rate). Unhealthy or garbage
  Qwen falls back to compatible downloaded Parakeet or Groq for that dictation, never pasting
  garbage. `QwenASRRuntime` is now an actor with
  generation-coalesced loads; MLX work stays on its serial queue. Opt-in real-model tests take
  scratch dirs via `TEST_RUNNER_QWEN_{GOOD,TRUNC,ZEROTAIL}_MODEL_DIR`.
- 2026-10-08: Added the Parakeet vocabulary boosting toggle to the iCloud sync allowlist as a
  bool, with adoption and subsequent-edit round-trip coverage.
- 2026-10-08: Simplified sync ordering to counter/writer versions and schema 3; reserved batch
  stamps before writes, retained first-baseline edits/undos, and confirmed Repair/Replace with
  healthy cloud/conflict backups. Expanded the independent simulation to interleave edits during
  first enable and allowlist re-addition.
- 2026-10-08: Added opt-in iCloud settings sync (Settings → General) through
  `iCloud Drive/WonderWhisper/settings.json`, with an explicit key allowlist, per-key
  last-writer-wins merge, a first-enable keep-which-copy choice, and live apply; API keys stay
  per-Mac.
- 2026-10-08: Settled in-flight sync edits by version, removed the provenance time window, capped
  counters at 2^40, added Repair for blocked iCloud
  entries (with raw backups), dropped allowlist-removed keys from sync state, and rebuilt the
  simulation oracle as an independent operation log.
- 2026-10-08: Made sync versions immutable `(counter, writer)` pairs created only by genuine edits,
  persisted pending edits, explicit "Use iCloud"/"Replace iCloud" batches, preserved undecodable
  entries, remote-apply provenance for deferred view-model saves, a seeded multi-Mac simulation
  test, and opt-in model tests with scratch Parakeet models.
- 2026-10-08: Replaced sync's wall-clock ordering and 24 h skew horizon with a Lamport counter
  (settings file schema 2), retried pending conflict versions on unchanged files, recomputed
  notices every sync, dropped the deferred reset cleanup, and isolated all app storage and
  preferences from real user data under the test runner.
- 2026-10-08: Hardened iCloud settings sync: batch live apply, hybrid logical clock and an
  authoritative "Replace iCloud", single coordinated read-merge-write with iCloud conflict
  versions, timestamped resets, cancellation on disable, and per-key validation of received values.
- 2026-10-08: Further sync hardening: out-of-range timestamps are rejected instead of trapping,
  unreadable iCloud conflict versions are kept for retry, the first-enable choice persists until a
  sync succeeds, timestamps over 24 h ahead are ignored and can't poison the clock, cancellation is
  checked at the commit point, and received resets restore launch defaults live.
- 2026-10-08: Bumped FluidAudio 0.15.4 → 0.17.7 (now statically links the prebuilt Rust
  `NemoTextProcessing.xcframework`, a `.a`, so there is no extra binary to sign). Parakeet v3 is replaced by Parakeet Ultra; the picker reads
  "English (Unified)" / "Multilingual (Ultra)", `parakeet.version` stays the key and a stored
  `v3` reads as `ultra`. Old v3 files stay on disk.
- 2026-10-08: Parakeet Unified now boosts the Vocabulary list (CTC 110M rescoring) for
  dictation, meeting recovery and live Parakeet meetings (corrections land at finish). On by
  default when the list has terms; toggle in Settings → Transcription
  (`parakeet.vocabularyBoosting.enabled`). Best-effort: dictation never waits on the CTC model.
- 2026-10-08: Released 2026-10-08: native Settings window (Cmd+,) with 8 grouped-Form tabs,
  Meeting settings moved to Settings → Meetings, sidebar cut from 12 items to 7, and small UI
  bug fixes.
- 2026-10-08: Added a native Settings window (Cmd+,) with grouped-Form tabs and shared settings
  components; moved Meeting settings out of the meeting-list footer into Settings → Meetings
  (trigger apps as an in-form list) with a slim Meetings toolbar (auto-detect, gear, Start).
- 2026-10-08: Slimmed the sidebar from 12 items to 7 grouped work surfaces; Codex, Beeper,
  Hermes connection, Microphone, Permissions and Settings moved into Settings tabs, all hotkeys
  into Settings → Shortcuts with conflicts marked; added "Open WonderWhisper" and "Settings…" to
  the menu bar menu and a missing-permissions banner.
- 2026-10-08: Rebuilt History (list + detail, empty entries hidden, retention in General),
  Dictation/Command (options form + one Header/Rules/Footer editor), Compare and Hermes chat;
  shared type/spacing/radius scale and overlay palette across the app.
- 2026-10-08: Fixed "Sort by: Sort", Vocabulary "comma-separated" copy, phantom
  CADefaultDeviceAggregate microphones, Qwen red X on "Model downloaded", and the meeting
  "play" icon (now "Resume Recording").
- 2026-08-20.3: Reverted Qwen to the 2026-08-19.4 in-process greedy GCD path.
  The out-of-process helper deadlocked dictation (no overlay on the next
  attempt). Vocabulary injection toggle is unchanged.
- 2026-08-20.2: Run Qwen MLX in a child process. The GUI process's Metal
  (SwiftUI/overlay) poisons greedy decode into 448 `!` tokens; in-process
  reload does not recover. The same wav decodes as English in `--qwen-self-test`.
- 2026-08-20.1: Stopped Qwen MLX kernel compile from overlapping full-display
  OCR, and reload/retry once if a decode looks like mixed-script garbage. The
  2026-08-20 Sparkle binary was fine in a fresh process; the GUI process stuck
  after first-load raced Vision/Apple Intelligence.
- 2026-08-20: Kept Qwen Vocabulary-tab decoder context (on by default) and added
  Settings → Qwen "Inject vocabulary into Qwen" so a trailing-utterance echo
  can be turned off without dropping post-decode spelling correction.
- 2026-08-19.4: Disabled Hardened Runtime library validation and Developer ID
  signed the MLX metallib bundle. Qwen still garbled in 2026-08-19.3 after JIT
  entitlements; XCTest (get-task-allow) could transcribe the same wav.
- 2026-08-19.3: Allowed JIT / unsigned executable memory under Hardened Runtime
  so MLX Metal kernels load in the notarized app. Qwen worked in Debug and
  Release XCTest (get-task-allow) but garbled after Developer ID export.
- 2026-08-19.2: Qwen dictation uses the greedy `transcribe(audio:sampleRate:)`
  path (same as `speech transcribe`) instead of generateSlow with a
  repetition penalty, which still produced garbage in the Release build.
- 2026-08-19.1: Moved Qwen MLX decode off the Swift actor onto a serial GCD
  queue and capped decoder tokens by audio duration after the 2026-08-19
  production build emitted garbage text and ballooned unified memory.
- 2026-08-19: Pinned Release archives to arm64 so speech-swift/MLX does not try to
  compile the Intel slice.
- 2026-08-19: Serialized Qwen3-ASR load/download/transcribe on one runtime, download
  weights without a second GPU model, chunk long files, and require a complete cache.
- 2026-08-19: Added local Qwen3-ASR 0.6B (`qwen-local`) as an optional dictation engine.
  File-based MLX inference via speech-swift; first-run HuggingFace download; not used for meetings.
- 2026-07-29: Routed all app preference reads/writes through `AppConfig.defaults`, which is
  `.standard` in a normal launch and a wiped scratch suite under the test runner, so unit
  tests can no longer clobber live user data (a test fixture previously overwrote the real
  Beeper chat list).
- 2026-07-29: Made "Paste as rich text" produce real formatting: markdown-ish dictation output
  (bullets, numbered lists, bold/italic/code) converts to semantic HTML on the pasteboard with
  a plain-text fallback, and the toggle is now exposed in Settings → Language model.
- 2026-07-29: Made the LLM gateway travel with the model instead of a global toggle: the model
  browser now offers the Vercel AI Gateway catalog alongside OpenRouter, Vercel favorites carry
  a `vercel:` ID prefix, and each request resolves endpoint and key from its model ID.
- 2026-07-28: Added Vercel AI Gateway support for LLM chat requests with its own Keychain key
  (superseded same-week by the per-model routing above; no global picker ships).
- 2026-07-28: Replaced Beeper response snooze with a real mute that drops a sender's messages
  for the chosen duration, appended burst messages into the open response window as a thread
  instead of counters, and gave minimized pills the chat title with a hover text preview.
- 2026-07-28: Added a centre-anchored expand/collapse animation to the dictation overlay,
  drove the visualizer from a display link with time-scaled smoothing to remove flicker,
  made the live transcript preview open at one line, and softened its background.
- 2026-07-28: Redesigned the dictation recording overlay as a compact dark capsule with a
  centre-out gradient equalizer, and routed its metering through the shared
  `MeetingAudioMeter` response (with close-mic headroom) so dictation and meeting
  visualizers react to audio identically.
- 2026-07-28: Rendered Markdown pipe tables in meeting summaries, manual notes, and Hermes
  replies through the AppKit text engine instead of flattening them into raw pipe text.
- 2026-07-28: Signed Debug builds with the Developer ID identity so they match the release
  designated requirement and stop re-prompting for Accessibility and other TCC permissions.
- 2026-07-28: Bounded meeting transcription finalization so a stalled provider handshake falls
  back to retained-audio recovery instead of stranding the session in `processing`, and made
  regenerating a summary also replace a placeholder meeting title.
- 2026-07-27: Replaced the anonymous minimized response orb with a compact source-aware pill for
  Beeper, Hermes, and Codex while preserving response-window lifecycle behavior.
- 2026-07-27: Coalesced Beeper message bursts into the newest attending panel while preserving
  draft reply targets and flushing or clearing held messages according to snooze and panel actions.
- 2026-07-25: Added Sparkle 2.9.4 in-app auto-update with an EdDSA-signed appcast, a
  "Check for Updates…" item in the app menu, menu bar, and Settings, and date-derived
  release versioning so each build reports a unique increasing `CFBundleVersion`.
- 2026-07-25: Fixed silent dictation data loss when a streaming engine returns nothing: the
  empty-transcript file recovery now maps the streaming engine to a file-capable model and
  endpoint instead of sending `soniox-streaming` to Groq (a guaranteed 404), reprocess
  re-transcribes an empty entry whenever its audio is still on disk instead of re-running the
  LLM on an empty string, and recovery failures surface in the overlay rather than being
  swallowed by `try?`.
- 2026-07-23: Retained full-display OCR for reliable dictation context and hardened the separate
  active-window screenshot path to fall back after capture failures.
- 2026-07-23: Added a bounded post-transcription wait for dictation screen context and aligned
  screen-context prompt tags and documented spelling-replacement rules with runtime behavior.
- 2026-07-23: Reset meeting details to the summary at the top when selecting a recording while
  retaining transcript auto-scroll only for the actively recording meeting.
- 2026-07-23: Bounded automatic meeting detection fallback to five seconds after missed Core Audio
  events and recognized active Zoom browser meetings alongside Google Meet.
- 2026-07-22: Made automatic meeting detection event-first with adaptive idle, suspicious, and
  active polling so expensive Core Audio process scans no longer run every two seconds at idle.
- 2026-07-22: Replaced meeting Resume and summary retry labels with compact accessible icons and
  added a spacious modal editor for the restorable meeting-summary prompt and richer default.
- 2026-07-22: Added safe meeting-session resume with appended audio and transcript timelines,
  accumulated recording duration, and automatic full-summary regeneration after stopping.
- 2026-07-22: Added in-app meeting-summary regeneration and bounded automatic retries for
  transient OpenRouter timeouts, connection failures, rate limits, and server errors.
- 2026-07-16: Added Codex App Server voice tasks with date-folder creation, automatic pinning,
  projectless-task monitoring, clipboard context, and desktop-routed voice and typed replies.
- 2026-07-16: Made meeting auto-detection event-driven from Core Audio activity changes with a
  two-second fallback heartbeat and one-second stable confirmation.
- 2026-07-16: Reordered the main sidebar around history, core voice tools, meetings, integrations,
  supporting tools, and settings.
- 2026-07-16: Added remembered microphone priority ordering with automatic fallback across
  dictation and meeting capture when a preferred device is unavailable.
- 2026-07-16: Batched live context into strict 30-second transcript windows, reduced noisy topic
  discovery and broad vault matches, skipped hidden audio metering and silent-source echo work,
  reduced active meeting detection scans, bounded growing transcript persistence work, and replaced
  leaking ambient Beeper WebSocket cycles with bounded polling.
- 2026-07-15: Added ScreenCaptureKit system-audio startup fallback when the Core Audio tap is unavailable and expanded generated meeting summaries with a substantive prose TL;DR.
- 2026-07-14: Grouped genuinely overlapping recovered speakers into readable utterances while preserving sequential turn order in display and export.
- 2026-07-14: Batched native microphone callbacks before resampling, aligned mixed Soniox output across normal drift, and bounded genuine source stalls at 30 seconds with recovery.
- 2026-07-13: Preserved speaker labels during genuine Soniox full-stream recovery with async diarization, retained local Parakeet as the fallback, and stopped one harmless late audio frame from discarding a healthy live transcript.
- 2026-07-13: Required paired microphone and output activity for strict meeting liveness and reduced end confirmation to 30 seconds, so lingering browser audio cannot prevent auto-stop.
- 2026-07-13: Stopped full meeting windows from redrawing for bubble-only audio levels so long transcripts and live context remain responsive.
- 2026-07-13: Scoped automatic meeting capture to matching Core Audio helper processes so browser system audio is not recorded as silence.
- 2026-07-13: Moved live meeting ingestion off the main actor so unrelated UI and network work cannot pause transcription.
- 2026-07-13: Removed unreachable Groq chunk streaming, audio preprocessing, LLM SSE/provider abstractions, custom HTTP/2 plumbing, legacy dictation hotkey machinery, debug capture, and the empty UI-test target.
- 2026-07-13: Replaced the Hermes-style menu bar microphone with a template WonderWhisper monogram based on the app logo.
- 2026-07-12: Stopped forcing reasoning off for generated meeting notes so models with mandatory provider-managed reasoning remain compatible.
- 2026-07-12: Rebranded the macOS app, project, targets, build products, documentation, and release tooling from HermesWhisper back to WonderWhisper while retaining the Hermes-era bundle identifier and local storage path for upgrade compatibility.
- 2026-07-12: Hardened mixed meeting capture across audio-route changes, bounded live-transcription backlog, and preserved partial transcripts when raw recovery is incomplete.
- 2026-07-12: Replaced ScreenCaptureKit system-audio meeting capture with a private Core Audio process tap so muted speakers and headphone route changes do not remove outgoing audio, and preserved forward microphone clock gaps after route changes.
- 2026-07-12: Normalized variable ScreenCaptureKit meeting callbacks into fixed 100 ms frames so queue capacity tracks audio time rather than unstable callback counts.
- 2026-07-12: Isolated mixed Soniox audio ingestion from transcript/UI callbacks to prevent live transcription starvation after sustained token activity.
- 2026-07-12: Vectorized single-stream meeting echo cancellation and made live-transcription backlog degrade to raw-audio recovery without stopping the recording.
- 2026-07-12: Added an experimental echo-reduced single-stream Soniox meeting path with speaker labels, half-rate cloud usage, raw-source recovery, and a separate-stream fallback.
- 2026-07-12: Removed the meeting title from the compact companion toolbar so live timing and recording controls remain legible at the default width.
- 2026-07-12: Refined the meeting companion toolbar with clearer title hierarchy, compact live timing, and balanced minimize and stop controls.
- 2026-07-12: Made the minimized meeting bubble independently draggable without restoring, and retained its custom screen position across minimize cycles.
- 2026-07-12: Removed session-level meeting companion Hide and enlarged the sole Minimize control's hit target.
- 2026-07-12: Split the minimized meeting bubble into its own panel so restoring reveals the untouched full-size companion frame.
- 2026-07-12: Added a reversible minimized meeting-companion bubble with live dual-source audio visualization while preserving session-level Hide.
- 2026-07-12: Split the Obsidian vault root used for live context from the nested meeting-summary export folder.
- 2026-07-12: Made the full Meeting settings header toggle its expanded state.
- 2026-07-12: Replaced meeting AI model text fields with clearly labelled pickers sourced from OpenRouter favorites.
- 2026-07-11: Added a compact durable Manual notes companion tab, history/export display, and final-summary evidence alongside the transcript.
- 2026-07-11: Ported the alternate meeting HUD's compact translucent presentation and trigger-app UX, added menu-bar controls, automatic-start Keep/Discard, meeting-safe dictation muting, separate context/final-note models, local CAF tail recovery, generated titles, and Markdown/audio conveniences.
- 2026-07-11: Prevented Meet detector flapping from stopping and restarting live calls, added transient Soniox non-final captions, fixed the end-of-audio keepalive race, and moved transcript finalization behind an immediate meeting stop.
- 2026-07-11: Reduced automatic meeting confirmation to two one-second observations, replaced the blanket post-meeting cooldown with same-call suppression, and added an opt-in dual-stream Soniox V5 meeting transcription engine while retaining Parakeet as the default.
- 2026-07-11: Resolved Dia's anonymous Arc-branded audio helpers with `proc_pidpath`, added rate-limited subject-aware Obsidian retrieval and batched context briefs, surfaced ticket links and vault errors, suppressed timestamp-aligned system-audio echo from rendered microphone transcripts, and relabeled transcript sources as Microphone/System audio rather than implying speaker diarization.
- 2026-07-10: Fixed equal-timestamp Parakeet token ordering, changed Google Meet detection to a matching foreground or background browser tab plus microphone activity, added detector diagnostics, and made live Obsidian ticket matching tolerate spaced initials and identifiers found in note filenames.
- 2026-07-10: Added Meetings with durable dual-source system/microphone capture, streaming Parakeet Unified transcription, source-separated transcripts, automatic Slack Huddle and Google Meet detection, a floating transcript/context companion, generated notes, and Obsidian Markdown export.
- 2026-06-21: Bumped FluidAudio to 0.15.4 and added Parakeet Unified 0.6B (English, offline-batch via `UnifiedAsrManager`) as a user-selectable on-device model alongside v3 (multilingual); dropped v2. Model choice persists under `parakeet.version` ("unified"/"v3", default unified) and is picked in the Parakeet settings section.
- 2026-06-17: Routed F5 prompt hotkeys through the event-tap path so bare F5 and function-row F5 variants can trigger dictation.
- 2026-06-17: Updated Soniox real-time transcription to V5 and mapped legacy V4 model settings to the V5 default.
- 2026-06-01: Made Beeper response monitoring ambient for the configured chat, surfacing new incoming replies even when the user replies directly in Beeper.
- 2026-05-31: Added a dedicated Beeper voice-send integration with chat ID storage, token storage, configurable shortcut, copied-text context, bounded response polling, and experimental WebSocket-first monitoring.
- 2026-05-21: Added LLM-only history reprocessing for real-time transcripts and a Compare sidebar tab for favorite-model output and timing tests.
- 2026-05-21: Tightened the default medium cleanup prompt body for brevity, voice preservation, and stronger list extraction.
- 2026-05-20: Added an OpenRouter reasoning setting for omitting, disabling, or minimizing model reasoning.
- 2026-05-20: Stopped forcing OpenRouter reasoning parameters by default and preserved failed LLM attempt timing.
- 2026-05-20: Added a separate xAI Grok STT streaming engine with ordered audio draining and async xAI fallback.
- 2026-05-20: Increased streaming PCM conversion buffer capacity to prevent truncated live audio frames.
- 2026-05-20: Made Soniox streaming accept and buffer audio immediately during WebSocket startup.
- 2026-05-20: Added xAI STT keyterm injection, a transcription language selector, and deterministic vocabulary near-miss corrections.
- 2026-05-19: Added reusable dictation prompt templates with save, edit, delete, and built-in defaults.
- 2026-05-19: Added a Permissions sidebar tab for checking and prompting required macOS permissions.
- 2026-05-16: Replaced unsigned preview install notes with signed notarized release install guidance.
- 2026-05-09: Documented unsigned preview install instructions for GitHub release DMGs.
- 2026-05-09: Expanded the README with app overview, dictation, Command Mode, Hermes setup, context, timeout, and prompt-tag documentation.
- 2026-05-09: Updated the HermesWhisper README header image asset.
- 2026-05-09: Updated the menu bar icon, synced menu microphone selection, added voice-model menu controls, and showed pending Hermes response counts in the status item.
- 2026-05-09: Restored the macOS app icon to the original WonderWhisper icon.
- 2026-05-09: Added a copyable Hermes setup prompt to help first-time users collect API URL, key, conversation prefix, and profile settings.
- 2026-05-09: Updated fresh-install defaults for Hermes URL, timeouts, hotkeys, screen context toggles, and OpenRouter favorites.
- 2026-05-09: Removed the stale menu-bar API Keys action and limited Keychain reads/migration to non-interactive current or legacy app-scoped lookups.
- 2026-05-09: Renamed the app, project, module, bundle identifiers, docs, and runtime storage identity to HermesWhisper with legacy local data/keychain migration.
- 2026-05-09: Added a Hermes agent profile setting that maps to the API model and validates against `/v1/models`.
- 2026-05-09: Replaced Hermes request timeout arrows with a whole-minute text field.
- 2026-05-09: Added typed Hermes replies from the chat tab and response windows.
- 2026-05-09: Exposed Hermes copied text timeout as a configurable settings value.
- 2026-05-09: Added clickable Hermes clipboard context preview tags in chat history.
- 2026-05-08: Fixed bounded screen-capture waits, display-aware overlays, Groq streaming upload cleanup, and transcription cache stat locking.
- 2026-05-08: Made Hermes response-window foreground highlighting react immediately on mouse down.
- 2026-05-08: Removed clipped SwiftUI shadow artifact from Hermes response windows.
- 2026-05-08: Cleared Hermes reply recording state when a dictation is cancelled.
- 2026-05-08: Removed redundant Hermes chat intro copy and tightened the tab's top spacing.
- 2026-05-08: Made the Hermes chat tab fill and resize with the available window space.
- 2026-05-08: Restored Hermes Markdown block rendering and made formatted copy preserve rich/plain structure.
- 2026-05-08: Added Hermes LLM session titles, optional Hermes post-processing, clearer response-window focus/reply state, and raw/formatted copy controls.
- 2026-05-07: Restored Hermes response-window minimize by hiding the custom panel directly.
- 2026-05-07: Moved Hermes to the top of the main sidebar above History.
- 2026-05-07: Made Hermes response windows larger by default and manually resizable.
- 2026-05-07: Limited Hermes clipboard context to text copied within one minute before recording start.
- 2026-05-07: Added Hermes Active/Archive session lifecycle with confirmed clear-active and local delete actions.
- 2026-05-07: Recovered stale waiting Hermes sessions after app restart and made waiting sessions interruptible/replyable.
- 2026-05-07: Hid inactive native traffic-light controls on Hermes response panels in favor of the custom window buttons.
- 2026-05-07: Added persistent multi-session Hermes tasks with per-session chat, response windows, replies, and close/minimize controls.
- 2026-05-07: Reduced recording overlay visualizer sensitivity without changing captured audio.
- 2026-05-07: Anchored the Hermes chat tab to the latest messages when opened.
- 2026-05-07: Kept the Hermes response window visible while recording an immediate reply.
- 2026-05-07: Disabled OpenRouter reasoning by default for LLM post-processing requests.
- 2026-05-06: Added persistent Hermes chat history capped to the latest 50 messages by default.
- 2026-05-06: Raised the Hermes request timeout cap to 30 minutes.
- 2026-05-06: Added a Copy button to Hermes response windows.
- 2026-05-06: Added a Hermes Chat/Settings split with current-session chat history in the Hermes tab.
- 2026-05-06: Made Hermes response windows activate independently above other apps.
- 2026-05-06: Added Hermes context toggles for screen text, screenshot images, and clipboard text.
- 2026-05-06: Added current clipboard text context to Hermes voice turns.
- 2026-05-06: Attached active-window screenshots to Hermes voice turns when available.
- 2026-05-06: Added Backslash as a dedicated hotkey option and improved Hermes response Markdown list rendering.
- 2026-05-06: Moved Hermes setup into its own sidebar item with a dedicated hotkey.
- 2026-05-06: Added an HTTP ATS allowance and authenticated remote probe for Hermes API endpoints.
- 2026-05-06: Added Hermes agent voice-loop settings, API client, and response window integration.
- 2026-05-06: Prevented stop-request polling from briefly restoring recording state and replaying chimes.
- 2026-05-06: Improved screen-context OCR accuracy with lossless accurate captures and OCR-noise filtering.
- 2026-05-06: Added full-display OCR preprocessing that uses Apple Intelligence for screen-context terms with a local keyword fallback.
- 2026-05-06: Restored side-specific modifier hotkey detection from the changed key event so right Option taps register promptly.
- 2026-05-06: Disabled the stale legacy recording hotkey listener so only visible prompt activation keys trigger dictation.
- 2026-05-06: Tightened modifier hotkeys so alternate shortcuts with extra modifiers do not trigger HermesWhisper.
- 2026-05-06: Shortened post-insertion hotkey suppression so back-to-back dictation can restart promptly after paste.
- 2026-05-06: Made fast standalone modifier hotkey taps trigger immediately on release instead of requiring the guard delay.
- 2026-05-06: Refined the recording overlay visualizer with quieter metering, modern capsule styling, and compact icon controls.
- 2026-05-05: Updated FluidAudio to 0.14.4 and aligned Parakeet batch transcription with the current async ASR API.
- 2026-05-05: Added OpenRouter Voice transcription engine using `/audio/transcriptions` with selectable STT model IDs.
- 2026-05-05: Added xAI Grok Speech-to-Text cloud transcription engine and `XAI_API_KEY` setting.
- 2026-05-05: Updated Soniox real-time transcription to V4 and reduced finalization/UI update latency.
- 2025-11-20: Added OpenRouter routing priority setting (Auto/Latency/Throughput) to settings; Auto excludes the parameter from API calls.
- 2025-11-20: Active text field capture now skips when selected text exists (to preserve selection), still falls back to clipboard with selection collapse, and logs app/bundle when capture fails.
- 2025-11-14: Added architecture overview, updated testing framework to Swift Testing, clarified import conventions and error handling, corrected sidebar tab count (six tabs), added single-test command.
- 2025-11-13: Added microphone selection feature with persistent device override capability in sidebar menu.
- 2025-11-11: Documented the slimmed-down Dictation/Command surface, Groq/Parakeet transcription engines, and OpenRouter-only LLM stack.
- 2025-10-25: Linked `datamodel.md`, added maintenance notes and agent guidance.

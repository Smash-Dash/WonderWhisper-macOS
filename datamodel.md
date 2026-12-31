# WonderWhisper - Data Model Documentation

Note to agents and contributors: Keep this document up to date with any changes.

## Overview

WonderWhisper is a voice dictation and AI assistant application. This document provides comprehensive entity relationship diagrams and data model documentation for database schemas, service models, and UI data structures.

Local storage remains under `~/Library/Application Support/HermesWhisper/`. The WonderWhisper
rebrand intentionally retains the Hermes-era bundle identifier, UserDefaults domain, Keychain
service, and storage root so existing history, meetings, settings, credentials, and macOS privacy
grants continue to work without a large or destructive migration.

Exception, Debug builds only: a Debug build launched under a bundle identifier other than
`com.danekapoor.hermeswhisper` (a QA build, e.g. `com.danekapoor.hermeswhisper.qa`) uses
`$WW_QA_ROOT/Application Support/HermesWhisper/` (default `$TMPDIR/WonderWhisper-QA/...`) as its
storage root and its own bundle identifier as its Keychain service, and its UserDefaults domain
follows that bundle identifier (`AppConfig.qaBundleIdentifier`, `AppConfig.qaApplicationSupport`).
Release builds and unit tests never take this path.

---

## Table of Contents

1. [Core Domain Models](#core-domain-models)
2. [Entity Relationship Diagrams](#entity-relationship-diagrams)
3. [Storage & Persistence](#storage--persistence)
4. [Service Models](#service-models)
5. [UI State Models](#ui-state-models)
6. [Configuration Models](#configuration-models)
7. [Maintenance](#maintenance)

---

## Core Domain Models

### 1. Prompt & Configuration System

```mermaid
erDiagram
    PromptConfiguration {
        UUID id PK
        String name
        String systemPrompt
        String userPrompt
        Shortcut shortcut "optional"
        Selection selection "optional"
        String llmModelOverride "optional"
        String openrouterRoutingOverride "optional"
        OpenRouterReasoningMode openrouterReasoningOverride "optional"
        String voiceModelOverride "optional"
        String voiceLanguageOverride "optional"
        Bool screenContextOverride "optional"
        Bool clipboardContextOverride "optional"
        Bool selectedTextOverride "optional"
        Bool activeTextFieldOverride "optional"
        ScreenContextCaptureMode screenContextCaptureOverride "optional"
        Bool includeScreenImageOverride "optional"
        Bool triggerOnSelectedText
        Bool conversationModeEnabled
        Int conversationContextMessages
    }
```

**PromptConfiguration**: User-defined prompt templates that control how voice transcriptions are processed and formatted. Each prompt can have:
- Custom system/user prompts
- LLM/voice model overrides
- Context capture settings
- Hotkey bindings
- `conversationModeEnabled` and `conversationContextMessages`, decoded and saved but no longer used by a recording

---

### 2. Transcription History System

```mermaid
erDiagram
    HistoryEntry {
        UUID id PK
        Date date
        String appName "optional"
        String bundleID "optional"
        String transcript
        String output
        String audioFilename "optional"
        String screenContext "optional"
        String screenContextMethod "optional - AX, Image-Window, Image-Display, AppleIntelligenceTerms, LocalKeywordTerms"
        String screenImageFilename "optional"
        String screenImageMimeType "optional"
        Int screenImageWidth "optional"
        Int screenImageHeight "optional"
        String selectedText "optional"
        String activeTextField "optional"
        String llmSystemMessage "optional"
        String llmUserMessage "optional"
        String transcriptionModel "optional"
        String llmModel "optional"
        Double transcriptionSeconds "optional"
        Double llmSeconds "optional"
        Double totalSeconds "optional"
        UUID promptID "optional"
        HistoryCaptureOutcome captureOutcome "optional"
    }
```

**HistoryEntry**: Records of completed dictation sessions. Each entry captures:
- Raw transcription and processed output
- Optional `captureOutcome` stores `transcriptionFailed`, `silent` or `cleared` (intentional empty output). Ordinary successes and older records omit the field. RecordSync carries it in the existing envelope and still omits audio filenames. Older readers ignore the field. More → Recover Audio includes local failures and legacy blank records with audio. A successful retry replaces the same record and clears its failure.
- Application context (where dictation occurred)
- Audio recording reference
- Screen context and captures. Text context is a comma-delimited term list read from the target window, the terms sent to the cleanup model first (raw OCR in older entries); `llmUserMessage` holds exactly what was sent.
- Focused text field contents
- Performance metrics
- LLM prompts used (for transparency)
- `promptID`: the prompt the session ran with. The Timeline counts an entry as a command when it equals the Command prompt's ID; entries without it (saved before it existed) are dictations. Reprocessing keeps it.

**Storage**: Files persisted in `~/Library/Application Support/HermesWhisper/History/`
- `entries/` - JSON files (one per entry)
- `audio/` - M4A/WAV recordings
- `images/` - PNG/JPG screen captures

---

### 3. Retired Hermes chat files

The Hermes integration was retired in December 2026. Chat sessions it wrote under
`HermesChat/` (`sessions.json`, legacy `messages.json`) stay on disk; nothing reads or writes them.

### 3b. Beeper Monitoring State

`BeeperChatEntry` stores each monitored chat's opaque ID, display alias, enabled state, and optional
`snoozedUntil` deadline. Entries are JSON-encoded under the `beeper.chats` UserDefaults key. The
deadline persists across app restarts; older entries decode a missing deadline as `nil`.

Messages coalesced while a chat is snoozed or its response panel is held live only in a
`DictationViewModel` accumulator keyed by normalized chat ID. Each accumulator retains a count and
the newest message, not a second message history. It is deliberately not persisted: Beeper remains
the canonical inbox, and a restart resumes from the monitor's normal live baseline.

---

### 4. Meeting Notes System

```mermaid
erDiagram
    MeetingSession ||--o{ MeetingTranscriptToken : "contains"

    MeetingSession {
        UUID id PK
        String title
        Date startedAt
        Date endedAt "optional"
        Double recordedDuration "optional, accumulated capture time"
        Date recordingStartedAt "optional, current capture run"
        String detectedApp "optional"
        Bool automaticallyStarted
        String transcriptionEngine "optional, parakeet, soniox-separate, xai-grok, or retired soniox"
        String status "recording, processing, completed, interrupted, failed"
        String manualNotesMarkdown "optional, user-authored"
        String notesMarkdown "optional"
        String[] audioFiles
        String exportedMarkdownPath "optional"
        String errorMessage "optional"
        String[] attendees "typed by the user, empty when absent"
        Map speakerNames "MeetingSpeakerKey rawValue to name, empty when absent"
        Map speakerMerges "merged speaker rawValue to target rawValue, empty when absent"
        MeetingSpeakerSuggestion[] speakerSuggestions "pending name suggestions"
        String microphoneGateMode "off, normal or strict; absent before the gate existed"
        MeetingTimeRange[] microphoneMutedRanges "start/end seconds on the meeting timeline"
        MeetingAskTurn[] askTurns "finished Ask tab questions and answers, empty when absent"
    }

    MeetingTranscriptToken {
        UUID id PK
        String source "microphone, systemAudio, or mixed"
        Double startTime
        Double endTime
        String text
        String speaker "optional diarizer label on non-microphone sources"
    }
```

**MeetingSession**: One manually or automatically captured meeting. The manifest is saved
throughout recording so an app restart can recover an unfinished session as `interrupted`.

Storage is one folder per meeting, `Meetings/<uuid>/`: `manifest.json` (every field below except
`transcriptTokens`, plus `transcriptSummary` `{tokenCount, hasText}`), `transcript.json`
(`{sessionID, tokens}`), `manual-notes.md`, the CAF segments and, during a resume,
`.resume-checkpoint.json` (which also keeps the earlier `transcript.json` bytes so a discarded
resume restores them). A token change writes `transcript.json` atomically before `manifest.json`, so a
crash never leaves a manifest without its transcript. Metadata saves reuse a verified sidecar
and summary while device, inode, modification time and size match. Loaded tokens must also
match the verified in-memory revision, which changes on mutation and is never serialized.
Launch (`MeetingSessionStore.loadAll()`)
and MCP listings read manifests only; the app keeps each meeting as a summary
(`isTranscriptLoaded` false, `transcriptTokens` empty, never encoded) and loads one transcript
on demand (`loadTranscript(for:)`) when the meeting is opened, exported, resumed, summarized,
sent to a webhook or synced. Saving a summary writes the manifest only and never touches
`transcript.json`; a full encoding (a sync record) of a summary throws, so a summary can't
truncate a transcript here or on another Mac. Sync records stay full `MeetingSession`s with
`transcriptTokens` inline. Legacy folders (tokens inline in `manifest.json`, no
`transcript.json`) read unchanged and are never rewritten by reading; their next save moves the
inline tokens to `transcript.json` before the manifest that held them is replaced. When both
exist, a `transcript.json` that decodes for this meeting wins; a damaged or foreign one never
hides the inline tokens, and a summary save over it migrates them first (or refuses). The Timeline
observes only row metadata and searches titles, generated and manual notes, attendees and app.
After a successful read or save, a terminal meeting can return to a summary when idle. The
local and imported lists share a four-meeting, 50,000-token cache. Visible, selected, editing,
recording, resuming, processing and exporting or copying meetings stay loaded during a trim.
System and microphone audio are kept as separate one-minute, 16 kHz mono CAF segments. A private
Core Audio process tap captures system audio before output volume and device routing; manual meetings
use a global tap excluding WonderWhisper, while automatic meetings include only matching meeting-app
audio processes. ScreenCaptureKit captures the selected microphone. Parakeet Unified is the on-device
default and keeps source-specific inference. `soniox-separate` opens one Soniox stream per raw
source and diarizes only the system stream. `xai-grok` aligns both sources into 100 ms stereo
frames (`MeetingStereoAligner`, channel 0 microphone, channel 1 system) for one diarized
two-channel Grok stream. The retired single-stream `soniox` value still decodes for older
manifests and settings and runs as `soniox-separate`. The optional
`transcriptionEngine` manifest field keeps older meeting manifests decodable. `attendees`
(comma separated in the meeting detail view, trimmed, case-insensitive duplicates dropped)
decodes as empty from older manifests. `speakerNames`, `speakerMerges` and
`speakerSuggestions` also decode as empty from older manifests. A speaker is a
`MeetingSpeakerKey`: `microphone` (always the user), or `systemAudio`/`mixed` plus an optional
diarizer label, stored as `systemAudio:2`. Renames and merges never rewrite tokens.
`microphoneGateMode` records the microphone noise gate the meeting was recorded with and
`microphoneMutedRanges` the times the user muted the microphone in the companion (saved at
each press; a mute still on is saved with an end of 1e9 s and cut at the run's end on resume);
recovery from the saved segments applies both, so it leaves out what the live gate left out.
`askTurns` holds the live window's Ask tab chat: one `MeetingAskTurn` per finished answer (`id`,
`question`, `answer`, `askedAt`, `sources` as `{title, relativePath}` of the Obsidian notes the
answer named, `searchedNotes`). Vault excerpts are never stored. It decodes as empty from older
manifests, and an unreadable value decodes as empty rather than failing the meeting. A
resume keeps the mode the meeting was first recorded with. Saved microphone segments are padded
with silence across capture pauses so their sample positions match the live timeline. Older manifests
decode with no mode (recovered ungated) and no muted ranges; an unknown mode decodes as none.
`recordedDuration` sums the capture runs only (pauses
and the gap before a Resume excluded), so it can be much shorter than `endedAt - startedAt`.
Manual meetings capture all Mac system audio;
automatically detected meetings restrict system capture to the detected application scope.
Persisted `MeetingTriggerRule` values keep Slack and browser rules on strict Huddle/Google Meet
evidence; explicitly configured standalone applications may start from that scoped application's
microphone activity. Automatic Meet starts use a strict window plus dual-audio signal, while active-call
liveness accepts matching microphone activity or a matching call window with system output and
requires two minutes of complete absence before stopping. Stopping ends local capture and
dismisses the companion first;
the session remains `processing` while transcription, optional notes, and export finish in a
session-scoped background task. When a live transcription source fails, local Parakeet Unified
re-transcribes only the final overlapping CAF segment and later segments for that source, replacing
the incomplete tail while preserving earlier finalized tokens and the other source. A failed Grok
stream is recovered from both raw tracks. After transcription, when no system token has a speaker label
(Parakeet), the optional on-Mac speaker pass labels them from FluidAudio's offline diarizer. If the bounded live-ingestion queue fills, only live
transcription pauses; raw CAF capture continues and the affected tracks are recovered after Stop.
Two-channel alignment and PCM delivery use a dedicated serial ingress actor, independent of token
callbacks and MainActor transcript/context updates.

**MeetingTranscriptToken**: A timestamped local transcription token. Tokens keep the honest
microphone/system capture distinction and suppress matching acoustic echo at render time. System
tokens may carry a diarizer speaker label (Soniox, Grok 1-based, or the on-Mac pass); microphone
tokens never do. Tokens from the retired single-stream Soniox beta use the `mixed` source.
Soniox non-final tokens are shown only as a replaceable transient live tail. They are never persisted
or used for context; only final tokens are saved (in `transcript.json`).

Manual notes are atomically saved as a small local sidecar file while the user types, then committed
to the manifest on focus loss or meeting stop; an empty sidecar records an intentional clear. They
stay available after the meeting, appear as a distinct `## Manual notes` section in local exports,
and are never overwritten by generated Markdown.
Generated Markdown notes use OpenRouter only when the opt-in `meeting.notes.generate` setting is
enabled; when enabled, the saved manual notes and transcript are supplied together as meeting
evidence. A generated title replaces the initial
automatic/default title only if the user did not edit it while notes were being produced. Obsidian
exports are ordinary local `.md` files; the chosen export folder may be inside a vault. Live
context scans Markdown files from the nearest parent containing `.obsidian`. Ticket identifiers
such as `BC-1425` are detected immediately, tolerate spoken forms such as `B C 1425`, and surface
Jira or Linear links even when the vault has no matching note. Echo-filtered transcript windows are
debounced and rate-limited before a bounded recent transcript window is sent to OpenRouter to
extract specific people, projects, companies, systems, features, and other useful subjects. The
vault index ranks titles and Markdown contents locally with recency boosting; only bounded excerpts
from the top matches are sent to OpenRouter in one batched request for concise live briefs. Local
note paths are never included in cloud prompts. Indexing, searching, no-match, and request-error
states are visible in the meeting overlay.

---

### 4a. Meeting Webhooks

```mermaid
erDiagram
    MeetingWebhookEndpoint ||--o{ MeetingWebhookDeliveryRecord : "delivers"

    MeetingWebhookEndpoint {
        UUID id PK
        String name
        String url "never holds a moved MausBot secret"
        Bool isEnabled
        String[] headerNames "display only; values in Keychain"
        Bool hasSecret "display only; secret in Keychain"
        Bool splitIntoParts
        Int maxBodyCharacters "UTF-8 bytes of the whole body, 1000 to 1000000"
        String content "full | summary"
        Int partDelaySeconds
        Int noteDelaySeconds
    }

    MeetingWebhookDeliveryRecord {
        UUID id PK "deliveryId, Idempotency-Key, X-WonderWhisper-Delivery"
        UUID endpointID FK
        UUID noteID
        String event "meeting.note.completed | meeting.note.resent | webhook.test"
        String state "queued | sending | retrying | delivered | failed"
        Int attempts
        Int lastStatusCode "optional"
        String lastError "optional, never a reply body"
        UUID sendID "optional"
        Double sendOrder "optional"
        Int partIndex "optional"
        Int partTotal "optional"
        String partFingerprint "optional, SHA-256 of the part's chunk"
        String receiverOutcome "optional: ignored | captured | duplicate"
    }
```

**MeetingWebhookEndpoint**: One user-configured webhook, stored as JSON in
`meeting.webhooks.endpoints` (excluded from settings sync). Secrets live in the Keychain:
`meeting.webhook.<id>.signingSecret` and `meeting.webhook.<id>.headers` (JSON object of custom
header values). A MausBot address (`/hooks/wh_<id>`) pasted with its secret is saved without the
secret, which becomes an `Authorization: Bearer` custom header; endpoints saved earlier with the
secret in the URL are not migrated and keep working.

**MeetingWebhookDeliveryRecord**: One delivery of one note, or one part of a split send, to one
endpoint, kept newest first (200 records) in `meeting-webhook-deliveries.json` under the app
support root. Records never hold request or reply bodies, secrets or header values; split parts
keep SHA-256 fingerprints of the note and of their chunk (the same value the body sends as
`part.sha256`). `receiverOutcome` (added 2026-11-03, absent in older records) is what a 2xx reply
reported, read from at most 4 KB of it: `ignored` (the receiver's event filter skipped the event;
shown as an orange warning), `captured` (its automation is off and it kept the request as a setup
check; grey), or `duplicate` (shown as a normal delivery). All three are delivered states and are
never retried. The payload format is described in `AGENTS.md` and `docs/webhooks.md`.

---

### 5. Simple Mode System

```mermaid
erDiagram
    SimplePromptSettings {
        String rules
        String header
        String footer
        Bool enableScreenContext
        Bool enableClipboardContext
        Bool enableSelectedText
        Bool enableActiveTextField
        Selection selection "optional hotkey"
        Bool includeScreenImage
    }

    SimplePromptTemplate {
        UUID id PK
        String name
        String header "optional"
        String rules
        String footer
        String source "builtIn or custom"
    }
    
    SimplePromptTemplate ||--|| SimplePromptSettings : "applies header/rules/footer"
```

**SimplePromptSettings**: Simplified configuration for the two user-facing modes. Each mode can independently toggle OCR screen context, clipboard history, selected text, and the full active text field payload.
- **Dictation**: Voice-to-text formatting. Fresh installs default to Fn/Globe, screen context on, clipboard context off, selected text off, and active field context on. `rules` start as `DefaultInstructions.text()`; unedited earlier default rules and footers are upgraded on load.
- **Command**: Opens a Command session. Fresh installs default to Right Option, screen context on, clipboard context off, and active field context on. The selected text is always read, whatever `enableSelectedText` says. `rules` hold the page's Instructions and are sent as writing instructions; empty sends none. An unedited earlier default becomes `DefaultInstructions.text()` on load, in the spelling its sessions had. `header` and `footer` still decode and are kept, but are not used.

**CommandSession** (`CommandMode/`): one Command Mode session. It works in memory; `CommandSession.Kept` (turns, versions, answered exchanges, locks and facts) is what is stored of it, see "Command Mode sessions" under Storage.
- `turns`: `CommandTurn` (what was said and how it was read: content, instruction or mixed)
- `versions` and the current one: `CommandVersion` (the text and where it came from). Version 0 is the selected text, when there was one. They are only ever added, each with the version it was made from (`base`); the current one is the one on screen. A hand edit is a version. A looked-up fact changes the text in place (`isFilled`). `hasPastedText` marks a hand edit that was pasted or dropped in, for learning
- `exchanges`: what was asked and answered, sent back to the model as the session's memory
- `locks`: `CommandLock` (the exact words, the turn that locked them, the turns that let them go). `lockedPhrases` are those in force that the current draft has. Those taken off by hand are remembered with the last turn there was, and `CommandExchange.letGo` carries them, so that answering old words again does not lock them
- `CommandAnswer.form`: the whole text, or `CommandEdit`s with the `CommandScope` they were allowed. Edits name lines of `CommandDraftBlocks` by their labels (`b4`)
- `lookup`: `CommandLookup`, the web search of the newest answer: which gap of which version it is for, and whether it is searching, found, not found, failed or stopped. `CommandFact` holds the text and its `CommandSource` pages
- `references`: `CommandReference` (window text, messages, notes or an earlier draft for the writer), at most one of each kind. Not saved in History or with the session
- `state`: listening, transcribing, writing, ready, pasting, pasted, failed or closed
- `CommandPlace`: the process, window, title, focused field and selection a draft may be pasted into

A pasted session is one `HistoryEntry` with the Command `promptID`: `transcript` holds the turns, one per line, and `output` the pasted text.

**SimplePromptTemplate**: Reusable dictation prompt template. Built-in templates live in code; custom templates persist as JSON data and store the header, the prompt body (`rules`) and the footer. `header` is nil for the built-in templates and for those saved before it existed: choosing one leaves the header in use as it is. An empty header is not nil; it empties the header box, and the default header is sent. Headers are stored under a key of their own (`SimplePromptTemplateStore`).

**SimpleVoiceEngine**: User-facing toggle that selects the transcription backend.

| Case | Description | Underlying Model |
|------|-------------|------------------|
| `parakeet-local` | On-device Parakeet: Bark Clean (English, removes fillers), Unified (English), Ultra (multilingual), Nemotron Unified (multilingual, punctuated) or Unified Live (English, live text), per `parakeet.version` | `parakeet-local` |
| `qwen-local` | On-device Qwen3-ASR 0.6B (MLX 4-bit), offline file decode | `qwen-local` |
| `tinyasr-local` | On-device TinyASR (CPU): live text and file decode; the dictation language decides the pack | `tinyasr-local` |
| `groq-streaming` | Groq Whisper Large V3 Turbo over HTTPS chunks | `whisper-large-v3-turbo` (via Groq) |
| `openrouter-transcription` | OpenRouter speech-to-text endpoint for cloud voice models | `openai/gpt-transcribe` by default; retired OpenAI ids (`gpt-4o-mini-transcribe`, `gpt-4o-transcribe`, `whisper-1` and their snapshots, with or without the `openai/` prefix) are moved to it on load and at request time |
| `xai-stt` | xAI Grok Speech-to-Text over HTTPS multipart upload | `xai-stt` service endpoint |
| `soniox-streaming` | Soniox V5 real-time streaming with live preview | `stt-rt-v5` |

**TranscriptionChoice** (presentation only, never stored): one entry in the single Settings →
Transcription picker. `.parakeet(kind)` lists Bark Clean, Parakeet Unified, Parakeet Ultra and Nemotron Unified
by name and maps to `simple.voiceEngine` = `parakeetLocal` plus `parakeet.version` = `kind`;
`.engine(engine)` maps to every other `SimpleVoiceEngine` (Qwen and the cloud engines). The current
choice is read from those two stored values without writing either; an unset `parakeet.version`
stays unset until the user picks a Parakeet model. `DictationViewModel.selectTranscriptionChoice`
writes both in one synchronous main-actor step, then refreshes providers once.

**Session model snapshot**: a dictation resolves `parakeet-local` to the concrete model id
(`parakeet-bark-clean`, `parakeet-unified`, `parakeet-ultra`) when its configuration is built at
start, and `DictationController.apply` defers configurations that arrive while a session is
active to the next start. A picker change during a recording therefore applies to the next
dictation. An explicit prompt voice override keeps its own model.

**LocalModelStatus**: what Settings shows beside the selected on-device model, computed from
runtime state owned by `TranscriptionModelStatusCenter` (per model: download operation id,
progress and failure) and the dictation `ParakeetTranscriptionProvider`
(`ParakeetRuntimeSnapshot`: the model a load is downloading files for, with progress, the model
loading, the model resident, and the last load failure per model, with a sequence number so late
deliveries never overwrite newer state) and the shared Qwen runtime (`QwenRuntimeSnapshot`:
loaded, health, and `loadsStarted` as its load generation). TinyASR is one model for each pack
(`.tinyASR(pack)`, nil when no pack knows the dictation language), read from
`TinyASRRuntimeSnapshot` (pack loaded, pack loading, failures by pack); it alone can be deleted there. States: framework missing, not
downloaded, downloading, download failed, downloaded (files present, not loaded), loading, ready
(resident), load failed. Files on disk alone never read as ready. A completion whose operation id
is no longer current is ignored. A model that loads supersedes its older download failure, and a
fresh download hides a load failure until a newer load reports. Retry after a load failure
re-fetches (Parakeet TDT `force`; Qwen moves the failing weights to the Bin first). The effective model and any fallback come
from `ParakeetModelKind.effective(requested:barkCleanResident:isInstalled:)`, the same rule the
provider runs.

---

## Service Models

### Provider Settings

```mermaid
erDiagram
    TranscriptionSettings {
        URL endpoint
        String model
        TimeInterval timeout
        String language "optional ISO-639-1 or auto"
        String context "optional - request origin label"
    }
    
    LLMSettings {
        URL endpoint
        String model
        String systemPrompt "optional"
        TimeInterval timeout
        Bool streaming
        Double temperature
    }
```

**TranscriptionSettings**: Configuration for speech-to-text providers (Parakeet V3 local capture, Groq Whisper Turbo, OpenRouter speech-to-text, xAI Grok Speech-to-Text, and Soniox streaming)

**LLMSettings**: Configuration for language model providers (OpenRouter only; legacy Cerebras keychain support remains). OpenRouter chat requests send the reasoning level chosen in Settings (`llm.openrouter.reasoning`, default `omit`: no field) or on the prompt. For the Dictation prompt, `omit` is sent as `reasoning.effort = "none"`; this is resolved per request and never written back. Routing `auto` is likewise resolved per dictation cleanup request (`latency` up to 150 transcript words, `throughput` above) and sends no preference elsewhere.

---

### Hotkey & Input System

```mermaid
erDiagram
    Shortcut {
        UInt32 keyCode "kVK_ constant"
        UInt32 modifiers "Carbon modifier mask"
    }
    
    Selection {
        String value "enum: fnGlobe, leftCommand, rightCommand, etc."
    }
```

**Shortcut**: Key combination (e.g., Cmd+V) using Carbon API constants

**ActivationSuppressionWindow**: in-memory only. `HotkeyManager.suppressActivation(for:)` arms it
around the app's own synthetic paste so a prompt hotkey can't fire from it. The deadline is a
lock-protected `TimeInterval` on the uptime clock (`DictationClock.now`), sampled once per read;
the window is active strictly before the deadline and cleared once read at or after it.

**Selection**: Single modifier key for push-to-talk/toggle recording:
- `.fnGlobe` - Fn/Globe key
- `.leftCommand` - Left ⌘
- `.rightCommand` - Right ⌘
- `.leftOption` - Left ⌥
- `.rightOption` - Right ⌥
- `.control` - Either Control key
- `.commandRightShift` - ⌘ + Right Shift
- `.optionRightShift` - ⌥ + Right Shift
- `.f5` - F5 function key

---

### Mode & Enums

```mermaid
erDiagram
    ScreenContextCaptureMode {
        String value "image or text"
    }
    
    SimpleSidebarItem {
        String value "history, dictations, commands, meetings, dictation, command, vocabulary, memory, comparison, recovery"
    }
    
    SimpleVoiceEngine {
        String value "parakeetLocal or groqStreaming"
    }
```

---

## Entity Relationship Diagrams

### Complete System Overview

```mermaid
erDiagram
    DictationViewModel ||--|{ PromptConfiguration : "manages"
    DictationViewModel ||--|| HistoryStore : "uses"
    DictationViewModel ||--|| CommandModeController : "uses"
    CommandModeController ||--o| CommandSession : "runs"
    DictationViewModel ||--|{ FavoriteLLMModel : "tracks"
    
    HistoryStore ||--|{ HistoryEntry : "stores"
    
    MeetingCoordinator ||--o{ MeetingSession : "manages"
    MeetingSessionStore ||--o{ MeetingSession : "persists"
    MeetingSession ||--o{ MeetingTranscriptToken : "contains"
    
    PromptConfiguration ||--o| Shortcut : "has shortcut"
    PromptConfiguration ||--o| Selection : "has selection"
    
    DictationViewModel {
        UUID selectedPromptID FK "optional"
        String status
        Bool isRecording
        Float audioLevel
        SimplePromptSettings simpleDictationSettings
        SimplePromptSettings simpleCommandSettings
        SimpleVoiceEngine simpleVoiceEngine
        String transcriptionModel
        String transcriptionLanguage
        Bool llmEnabled
        String llmModel
        Bool screenContextEnabled
        ScreenContextCaptureMode screenContextCaptureMode
        Bool beeperEnabled
        String beeperChatID
        Bool beeperClipboardContextEnabled
        Double beeperClipboardTimeoutSeconds
        Bool beeperResponseMonitoringEnabled
        Double beeperResponsePollingIntervalSeconds
        Double beeperResponsePollingTimeoutSeconds
    }
    
    HistoryStore {
        Int maxEntries
        Bool hasMoreEntries
        Bool isLoadingMore
    }

    FavoriteLLMModel {
        UUID id PK
        String provider
        String model
    }
```

---

## Storage & Persistence

### Command Mode memory (#227)

`AppStoragePaths.appSupportRoot()/CommandMemory/memory.json` holds a local JSON object with
`version` 1, `records` (up to 256) and `forgotten` (Base64 deletion fingerprints). Dates use
Foundation reference seconds. Existing stores need no migration. Earlier apps ignore the folder.
A newer version stays untouched except on explicit erasure. Malformed files move to
`unreadable-<uuid>.json`. A directory lock protects opening, writing and removal. Saves and
erasure retry a busy lock up to 20 times at 25 ms intervals. After acquiring the lock, writers
check the loaded file before replacing it with a synchronised `pending-<uuid>` file. The directory
is private (0700) and files are 0600. A stale writer must reload before saving again. Explicit
Delete Everything ignores the loaded revision and refuses a linked directory. After an erase
failure the store stays empty and blocks writes and reload until a successful retry.
Repeated erasure is safe.

A learnt preference with a few fixed values (spelling, emojis, times, numbers, exclamation marks,
full stops, contractions, dashes, lists, "Keep it short") is stored in one fixed statement for each
(`CommandFixedPreference`), whatever words the model used, so that the same correction counts as
the same. Statements the user said or typed are stored as they are.

Each record has a UUID, a preference (kind, topic and statement), scope (one bundle ID or
everywhere), origin (said or learnt), status (candidate, active, suspended or dormant), pin,
creation and change dates, optional activation and last use, optional status before dormancy
for clock corrections, optional `exceptedApp` and evidence. Kinds are style, format, spelling,
vocabulary and app habit. Topics and statements are limited to 96 and 512 UTF-8 bytes
respectively. Each vote carries a session
UUID, paste date, app bundle ID and up to 120 characters of the user's correction. Only pasted
user corrections qualify. Only the last correction for each kind and topic in a session
counts. The learner keeps at most 32 votes per candidate and 64 combined.
Three different sessions on two local dates in the last 30 calendar days activate an app
preference. A contradiction resets candidate votes or suspends the effective app-specific
learnt preference. It leaves spoken instructions alone.

On a learnt Everywhere default, the first disagreement sets `exceptedApp` to that app's
bundle ID. Selection and learning skip the default there. Markdown lists the exception.
Repeated disagreements in that app stay local. A second distinct app disagreeing suspends
the default everywhere and clears the exception. Only an active learnt default or its
dormant copy can carry an exception. The original app can clear it by qualifying again for
the same preference or by explicit instruction. Editing the default, moving it to one app
or choosing Use Everywhere (including a merge) clears it too. Undo restores the prior scope
and exception.

After 90 unused calendar days, unpinned candidates and their evidence are removed and
other unpinned records become dormant.
An unpinned learnt row is removed 90 days after it was saved as dormant (`changed` holds that
date; ending an exception of a dormant row leaves it alone), however long it was unused before.
Somebody who comes back after half a year finds every row dormant and can pin or use several of
them; the first save does not remove the others.
A clock jump or unpinning first saves dormancy so the row can be recovered by pinning or
correcting the clock. The rows themselves need no migration. At capacity, an explicit
instruction can evict the oldest unpinned candidate, then the oldest unpinned learnt row already
saved as dormant. Other rows are protected. Without an eligible slot the caller receives `full`.
An active preference in two apps widens the learnt row unless its fingerprint was deleted.
An explicit app instruction stays local. Add replaces rows matching the kind, normalised
topic and exact scope (`recordsReplaced(by:in:)`). Before saving, the page shows these and every
other row that would change, among them the one evicted at capacity
(`CommandMemory.sideEffects`).
An edit changes text and scope together, preserving the ID and pin. It makes the row
explicit and keeps only evidence for the same statement and
an app in the new scope. An active row for that topic already in the destination scope blocks
a different statement.
Moving a matching statement to Everywhere merges into the existing row, retaining its ID,
either pin and supporting evidence. Pinning cannot revive a competing active row. Undo
replays background votes, including a vote blocked by the instruction being undone.

Deleting one ID preserves independent instructions and blocks learning the same kind and
statement across apps. It keeps the damaged files that were set aside (`unreadable-*`): they can
hold other memories, which the user can still recover. The deleted text can be in one of them too,
so the question says that when such a file exists (`CommandMemoryStore.setAsideFiles`).
The SHA-256 digest covers kind, a newline
and the lowercased statement with spaces normalised and Unicode precomposed. Common statements
remain guessable. An explicit instruction can still restore the preference. Delete Everything
removes this directory including temporary files, set-aside files and fingerprints. Undo is
in memory only. Neither History nor the user's own Markdown exports are affected.

### Command Mode sessions (#227)

`History/command-sessions/<session>_<entry>.json` holds one `CommandStoredSession`: `version` 1,
`id`, `date` (of the last paste or close), `appName`, `bundleID`, `session`
(`CommandSession.Kept`), `pasted` (text, date and app of the last paste; absent when there was
none), `learntVersions` (how many drafts the learning step has seen) and `entries` (the History
entries the session made). Dates use Foundation reference seconds. The second UUID in the name is the
session's newest entry. Window text, messages, notes, clipboard, field text and memories are never
in it.

The file lives as long as that entry. Retention, a deletion on this Mac and one that arrives by sync
remove it with the entry, a synced one to the Bin. Deleting an older entry of a session removes the
session too, because its words are in it. A file without its entry (an older version of the app
removed that) is never shown and is deleted when the list is next read. Files that do not decode,
have another version or do not fit together are left out. Sessions are not synced; earlier versions
of the app ignore the folder.

### File System Layout

QA Debug builds (see Overview) use the same layout under `$WW_QA_ROOT/Application Support/HermesWhisper/`.

```
~/Library/Application Support/HermesWhisper/
├── CleanupModels/         # Private clean-up model, one folder per model; `.verified` holds the checked revision
│   └── gemma-4-e4b/
├── CommandMemory/         # Local preferences, separate from History and sync
│   └── memory.json        # CommandMemory schema 1
├── History/
│   ├── entries/           # JSON files (HistoryEntry)
│   │   ├── <uuid>.json
│   │   └── ...
│   ├── audio/             # M4A/WAV recordings
│   │   ├── <uuid>.m4a
│   │   └── ...
│   ├── images/            # PNG/JPG screen captures
│   │   ├── <uuid>.png
│   │   └── ...
│   └── command-sessions/  # CommandStoredSession, one file per session
│       ├── <session uuid>_<entry uuid>.json
│       └── ...
├── ConversationHistory/   # Command Mode's old four-message memory, left in place and unread
├── Sync/                  # iCloud Records state (identity.json, *-state.json, *-state-imported/, deletes.log)
├── HermesChat/            # Retired Hermes chat files, left in place and unread
└── Meetings/
    └── <uuid>/
        ├── manifest.json          # MeetingSession and MeetingTranscriptToken[] (compact JSON)
        ├── manual-notes.md        # Atomically saved user-authored notes
        ├── .resume-checkpoint.json # Pre-resume manifest/notes bytes and file inventory
        ├── microphone-0001.caf   # One-minute 16 kHz mono segments
        └── system-0001.caf       # One-minute 16 kHz mono segments
```

Before resuming, the coordinator saves the latest edits even without retained audio.
`MeetingSessionStore` then atomically checkpoints the saved
manifest and optional manual-notes sidecar plus the directory's filenames. Audio is not copied:
capture appends new, non-overwriting CAF segments. Confirmed Discard aborts the active run and
removes only files absent from that inventory, then restores the original metadata bytes. A new
session instead deletes its directory. Normal Stop keeps the appended content. Checkpoints are
cleaned up after successful Stop or rollback; they do not migrate any existing meetings. Run IDs
fence abandoned transcription callbacks and storage writes. Discard cannot retract live cloud
requests already sent.

`MeetingSession.pendingDiscard` is optional (`runID`, `resuming`), absent on older manifests.
The coordinator persists the request before awaiting capture/provider cleanup; the store persists
it again in a failed, stopped session before deleting any files. Fresh discard deletes its manifest
last, keeping the retry request discoverable while audio is removed. A failed
discard stays retryable through the meeting detail's **Retry Discard**, including after relaunch;
Resume is blocked until it succeeds, and the store independently refuses to overwrite its checkpoint.
Successful rollback removes the checkpoint only after restoring the original manifest and notes.
Checkpoint removal is best-effort after that commit point: cleanup failure does not turn an
already-restored meeting into a failed discard, and a resolved leftover can safely be replaced.
Normal Stop removes its checkpoint after successfully persisting the completed meeting. The entire
manifest is restored, including title, attendees and speakers: confirmation says **all changes since
resuming**. Active-run allowlists reject retired writes without accumulating discarded-run tombstones.
Pending/in-flight discard blocks content edits, copying/export, webhook sends, summary generation
and speaker suggestions at both the UI and coordinator boundary. Async results also re-check their
source transcript before applying, so a result from discarded content cannot update the restored
meeting. A permanently missing/corrupt checkpoint cannot be reconstructed automatically: retry
preserves the earlier audio but needs a valid checkpoint restored from backup. Delete Meeting is
whole-meeting deletion, not a repair for that condition. Provider cleanup may still stall; the
durable pending request allows retry after relaunch, rather than promising bounded shutdown.

Qwen3-ASR 0.6B weights are not stored under Application Support. `Packages/QwenSpeech` caches them at
`~/Library/Caches/qwen3-speech/` (`aufklarer/Qwen3-ASR-0.6B-MLX-4bit`, about 1 GB). A CLI
`speech transcribe` download is reused.

TinyASR keeps its files in `SpeechModels/TinyASR/` under the app's Application Support folder:
`<pack>.tzf` for each downloaded pack (37 to 48 MB) and, for all of them, `silero_vad.onnx` and
`tinypar.tpar`. A pack is there when its three files have the exact sizes in `TinyASRPack`; a file only
gets its name after the SHA-256 of its download matched. A download in progress is in
`.download-<pack>/`. Deleting the last pack removes the shared files too.

### UserDefaults Keys

| Key | Type | Description |
|-----|------|-------------|
| `prompts.library` | Data | JSON-encoded `[PromptConfiguration]` |
| `prompts.selected.id` | String | UUID of selected prompt |
| `transcription.model` | String | Active transcription model |
| `transcription.language` | String | Transcription language code |
| `transcription.timeout` | Double | Network timeout (seconds) |
| `llm.enabled` | Bool | LLM processing enabled |
| `llm.model` | String | Active LLM model |
| `llm.temperature` | Double | LLM temperature (0.0-1.0) |
| `llm.localServer.baseURL` | String | Local OpenAI-compatible server for `local:` models (default `http://127.0.0.1:11434/v1`; http only for loopback). Per Mac, not synced |
| `llm.systemPrompt` | String | Last-selected system prompt text |
| `llm.userMessage` | String | Last-selected user prompt text |
| `llm.openrouter.routing` | String | OpenRouter routing priority (auto/latency/throughput). `auto` sorts by speed for dictation cleanup and sends no preference otherwise |
| `llm.dictation.providers` | Data (JSON) | The OpenRouter provider chosen for each dictation model (`DictationProviderChoices`: model ID to slug and shown name). Absent, or no entry for the model: automatic. Per Mac, not synced |
| `command.llm.model` | String | Command Mode's model, `vercel:` or `local:` prefix included. Absent: `openai/gpt-6.2-sol`, or dictation's model when that is a Vercel or local server model. Per Mac, not synced |
| `command.llm.reasoning` | String | Command Mode's reasoning level (an `OpenRouterReasoningMode`; absent: `low`). GPT-6.2 Sol and Kimi K3.2 Flash take `low` and `medium`; anything else is sent to them as `low` |
| `command.llm.routing` | String | Command Mode's OpenRouter routing priority (auto/latency/throughput; absent: `auto`, which sends `latency`) |
| `command.llm.timeout` | Double | Command Mode's LLM timeout in seconds, 5 to 120. Absent: 10, or dictation's while Command follows dictation's model |
| `command.lookup.enabled` | Bool | Command Mode may look up facts on the web (absent: on). Synced |
| `command.context.excludedApps` | [String] | Bundle IDs of apps in which Command Mode reads selected text only (absent: none). Synced |
| `command.memory.learning` | Bool | "Learn from my changes" on the Memory page (`CommandMemoryLearning`; absent: on). Off: no learning request is made after a Command Mode paste. Saved memories are still used. Per Mac, not synced |
| `command.memory.learning.timesTurnedOff` | Int | How often that switch was turned off (absent: 0), so that an answer asked for before is dropped even when the switch is on again. Per Mac, not synced |
| `llm.reasoningOff.rejectedModels` | [String] | Per Mac, not synced. `host\|model` of up to 32 models that refused `reasoning.effort = "none"`; their requests leave the field out (`ChatReasoningSupport`) |
| `screenContext.enabled` | Bool | Screen context capture enabled |
| `screenContext.captureMode` | String | Capture mode (image/text) |
| `clipboardContext.enabled` | Bool | Clipboard context enabled |
| `vocab.custom` | String | Custom vocabulary list |
| `vocab.spelling` | String | Text replacement rules |
| `parakeet.version` | String | Dictation Parakeet model: `bark-clean`, `unified`, `ultra`, `nemotron-unified` or `unified-live` (Unified streamed live; an older version reads it as `unified`); legacy `v3` reads as `ultra`, unknown values as `unified`. Unset means `parakeet.unsetDefault` when present (existing installs: `unified`), else `bark-clean` (new installs). Per-Mac, not synced (model selection stays on each Mac); never written by the launch migration. Meetings always use Unified. |
| `parakeet.unsetDefault` | String | Per-Mac, not synced. What an unset `parakeet.version` means on an install that ran a version before Bark Clean became the default: `unified`. Written once by the launch migration (`ParakeetModelDefaults`); absent on new installs. |
| `parakeet.barkCleanDefault.migrated` | Bool | Per-Mac, not synced. Set once the Bark Clean default migration has run on this Mac (new or existing install). |
| `parakeet.barkCleanRecommendation.pending` | Bool | Per-Mac, not synced. Shows the one-time "New recommended model" note in Settings → Transcription; set for existing installs not on Bark Clean, cleared by Dismiss or by choosing Bark Clean. |
| `parakeet.vocabularyBoosting.enabled` | Bool | Boost Vocabulary terms with CTC rescoring for Parakeet Bark Clean and Unified dictation and for meetings (default true). Synced through iCloud as a bool; Ultra does not use boosting. |
| `parakeet.keepInMemory` | Int | Per-Mac, not synced. "Keep model in memory": idle seconds before the selected dictation Parakeet model, the on-device Qwen model, on-device Cohere Nano or TinyASR is released, `3600` (1 hour), `1800` (30 minutes), `600` (10 minutes), `120` (2 minutes) or `0` (always keep). Unset or any other value reads as `600`. A recording, transcription or meeting in progress postpones the release; the key-down warm-up loads it again. |
| `qwen.injectVocabulary` | Bool | Inject Vocabulary-tab terms into Qwen decoder context (default true). Post-decode spelling correction still runs when this is off. |
| `audio.input.uid` | String | Preferred microphone UID; absent means follow the macOS system default |
| `audio.input.priorities` | Data | JSON-encoded ordered `AudioDeviceInfo[]` with stable UIDs and last-known names; the first available device is used before falling back to the system default |
| `audio.capture.legacyRecorder` | Bool | Per-Mac, not synced, hidden (no Settings row). `true` restores the old dictation capture (AVAudioRecorder, which switches the macOS default input to the chosen microphone). Unset or `false` uses device-bound capture. Kept for one release as a fallback. |
| `audio.input.keepWarmSeconds` | Int | Per-Mac, not synced. "Keep microphone warm" (Settings → Audio): seconds the dictation microphone stays open, recording nothing, after a dictation ends, `0` (off), `30`, `120` or `300`. Unset or any other value reads as `0`. Released early on sleep, display sleep, screen lock, a display change, a route change, a meeting starting, a change to this key, `audio.input.uid`, `audio.input.priorities` or `audio.capture.legacyRecorder`, and app quit. |
| `pasteShortcut.keyCode` | Int | Paste shortcut key code |
| `pasteShortcut.modifiers` | Int | Paste shortcut modifiers |
| `insertion.useAX` | Bool | Use accessibility API for insertion |
| `insertion.pasteFormatted` | Bool | Paste as formatted text |
| `dictation.deterministicFormatting.enabled` | Bool | "Spoken commands without cleanup" (Settings → General, default false). With LLM cleanup off, a transcribed sentence that is exactly "New line", "New paragraph" or "Scratch that" becomes a line break, a blank line, or removes the sentence before it; everything else is inserted as transcribed. Synced through iCloud as a bool; read at each dictation. |
| `audio.voiceProcessing.enabled` | Bool | Voice processing enabled |
| `history.maxEntries` | Int | Maximum history entries to keep |
| `simple.llm.enabled` | Bool | LLM enabled in simple mode |
| `simple.model.selected` | String | Dictation's model: an OpenRouter id, `vercel:…`, `local:…` for a server on this Mac, or `local:wonderwhisper-builtin/gemma-4-e4b` for the model inside the app. Per Mac, not synced |
| `simple.model.custom` | Array<String> | Custom OpenRouter model IDs |
| `simple.voice.engine` | String | Selected transcription engine (`parakeetLocal`, `qwenLocal`, `groqStreaming`, `openrouterTranscription`, `xaiSpeechToText`, `xaiStreamingSpeechToText`, `cohereTranscribe2`, `cohereTranscribe2Nano`, `cohereNanoLocal`, `tinyASRLocal`, or `sonioxStreaming`) |
| `transcription.openrouter.model` | String | Selected OpenRouter speech-to-text model ID |
| `simple.dictation.settings` | Data | Dictation prompt settings. On load, rules that exactly match an earlier default are upgraded once to the current default and saved; any other rules text is left as is |
| `simple.command.settings` | Data | Command prompt settings |
| `simple.dictation.promptTemplates` | Data | Custom dictation prompt templates, without their headers |
| `simple.dictation.promptTemplateHeaders` | Data | JSON object: the header of each custom template that holds one, by template id. Synced. Apart from the templates because an earlier version rewrites that list without fields it does not know. An entry is removed only when the user deletes its template; one without a template here stays, because sync can bring the template later |
| `simple.sidebar.selection` | String | Selected sidebar item. Defaults to `history` (the All Timeline); `dictations`, `commands` and `meetings` are the other Timeline filters. An older version reads `memory` (#227) as `history` |
| `qa.meetings.forceFullRecovery` | Bool | Debug QA builds only (compiled out of Release): rebuild the whole meeting transcript from retained audio at Stop |
| `qa.insertion.targetBundle` | String | Debug QA builds only (compiled out of Release): the only bundle id a QA build may paste into |
| `qa.meetings.failSonioxAsyncRecovery` | Bool | Debug QA builds only (compiled out of Release): make Soniox async recovery fail so local recovery runs |
| `meeting.transcription.engine` | String | Meeting transcription engine (`parakeet`, `soniox-separate`, or `xai-grok`; retired `soniox` reads as `soniox-separate`); defaults to local Parakeet when unset or unknown |
| `meeting.userName` | String | The user's name for the microphone in transcripts, notes and exports; "You" when empty |
| `meeting.speakers.localPass` | Bool | After a meeting whose call side has no live speaker labels (Parakeet), diarize the call audio on this Mac and label the call's speakers; defaults to true |
| `meeting.speakers.suggestNames` | Bool | Ask the summary model for names for unnamed speakers (attendee-constrained, quoted, accepted by the user); runs only with `meeting.notes.generate`; defaults to true |
| `meeting.autoDetection.enabled` | Bool | Detect configured meeting applications and start/stop capture automatically; opt-in and false when unset |
| `meeting.autoDetection.triggerRules` | Data | JSON-encoded `MeetingTriggerRule[]` containing bundle prefix, display name, strict Meet/Slack or explicit-microphone mode, and app-scoped capture rule; migrates legacy `meeting.autoDetect.apps` values |
| `meeting.notes.generate` | Bool | Opt in to sending the complete transcript to OpenRouter for Markdown notes after capture; defaults to false |
| `meeting.notes.model` | String | OpenRouter model used for final notes and suggested meeting titles; defaults to `openai/gpt-5.4-nano` |
| `meeting.notes.prompt` | String | Auto-saved custom instructions for final meeting summaries; defaults to the built-in stand-up-friendly structured notes prompt |
| `meeting.obsidian.vaultRoot` | String | Obsidian vault root used for local Markdown indexing and live-context links; migrates the root containing the legacy `meeting.obsidian.folder` selection |
| `meeting.obsidian.exportFolder` | String | Optional meeting-summary export folder inside the configured vault; falls back to the vault root and migrates the legacy `meeting.obsidian.folder` selection |
| `meeting.obsidian.folder` | String | Legacy combined vault/export folder key, migrated to the separate vault-root and export-folder settings |
| `meeting.obsidian.autoExport` | Bool | Export completed meetings automatically to the configured export folder, or the vault root when no override is set |
| `meeting.context.enabled` | Bool | Extract useful live subjects, search and rank the local Obsidian vault, and summarize bounded matching excerpts during a meeting |
| `meeting.context.model` | String | Fast OpenRouter model used only for live topic extraction and context briefs; defaults to `openai/gpt-5.4-nano` |
| `meeting.overlay.enabled` | Bool | Show the compact translucent transcript/context companion while recording; defaults to true |
| `meeting.ticketBaseURL` | String | Optional Jira browse base URL for live ticket links; defaults to Hapana Jira |
| `meeting.webhooks.endpoints` | Data | JSON-encoded `MeetingWebhookEndpoint[]` (non-secret fields only); excluded from settings sync |
| `hermes.*` (14 keys) | — | Retired with the Hermes integration (December 2026). Stored values stay on disk unread and are not synced; an older build's entries in the settings sync file are kept as they are |
| `codex.*` (9 keys) | — | Retired with the Codex integration (December 2026). Stored values stay on disk unread and are not synced; an older build's entries in the settings sync file are kept as they are |
| `beeper.enabled` | Bool | Enable the dedicated Beeper voice-send hotkey |
| `beeper.api.baseURL` | String | Beeper Desktop API base URL; defaults to `http://localhost:23373`, root and `/v1` URLs are both accepted |
| `beeper.chat.id` | String | Target Beeper chat ID for send-only voice messages |
| `beeper.chats` | Data (JSON `[BeeperChatEntry]`) | Monitored chat IDs, aliases, enabled state, and optional persisted snooze deadline |
| `beeper.shortcut.selection` | String | Dedicated Beeper activation key; accepts `backslash`, `f5`, and modifier-key selections |
| `beeper.postProcessing.enabled` | Bool | Clean Beeper dictations through the Dictation OpenRouter post-processing flow before sending |
| `beeper.context.clipboard.enabled` | Bool | Attach recently copied text to Beeper voice messages as clipboard context |
| `beeper.context.clipboard.timeoutSeconds` | Double | Beeper copied text freshness timeout; default 20 seconds, clamped from 1 to 600 seconds |
| `beeper.response.monitoring.enabled` | Bool | Watch the configured Beeper chat and show new incoming text replies in response windows |
| `beeper.response.polling.intervalSeconds` | Double | Beeper response polling interval; default 10 seconds, clamped from 2 to 60 seconds |
| `beeper.response.polling.timeoutSeconds` | Double | Legacy bounded-response timeout retained for compatibility; default 120 seconds, clamped from 10 to 600 seconds |
| `mcp.server.enabled` | Bool | Run the read-only MCP server for meetings; default false (nothing listens). A missing or non-Bool value reads as false. Never synced |
| `mcp.server.port` | Int | MCP server port on 127.0.0.1; default 7373, allowed 1024 to 65535; a missing, non-Int or out-of-range value reads as 7373. Never synced |
| `mcp.server.retiredTokenPending` | Bool | Set when a regenerated MCP token could not be saved and the old one could not be confirmed removed from the Keychain. While true, a stored token is never used and a new one is made instead; removed once a new token is saved. Not a secret. Never synced |
| `mcp.server.tailscaleHostname` | String | Optional Tailscale Serve hostname the MCP server accepts as `Host` and shows as the remote URL, with `:port` when Serve uses a port other than 443; default empty. Stored as typed (trimmed) and normalised when used (lowercase, no scheme, path or trailing dot; an invalid name or port is ignored). Versions before issue #258 ignore a value with a port; a non-String value reads as empty. Never synced |
| `settingsSync.enabled` | Bool | iCloud settings sync is on for this Mac (opt-in, default off). Never synced |
| `settingsSync.deviceID` | String | Random per-Mac ID written into the iCloud settings file. Never synced |
| `settingsSync.localState` | Data (JSON `SettingsSyncEngine`) | The whole per-Mac sync state: Lamport counter; per key the value fingerprint and version agreed with iCloud; pending local edits with immutable versions; un-agreed transaction observations and edited keys. Saved on every change. Never synced |
| `settingsSync.lastSyncedAt` | Date | Last successful sync, shown in Settings → General. Never synced |
| `settingsSync.counter` | Int | Round-3 standalone counter, now part of `localState`; deleted on launch. Was: highest counter issued or accepted. Each edit is stamped `max(counter, highest seen in the file) + 1`. Out-of-range values reset to 0; cleared when sync is turned off. Never synced |
| `settingsSync.clock` | Int (ms) | Schema-1 wall clock. No longer used; deleted on launch |
| `settingsSync.firstEnableMode` | String | Unfinished explicit choice (`preferCloud`, `preferLocal`, `initialUpload`), kept until a sync succeeds so a download wait, IO failure or relaunch can't change it. Never synced |
| `sync.historyAndMeetings.enabled` | Bool | Sync history and meetings is on for this Mac (opt-in, default off). See iCloud Records. Never synced |

### iCloud Settings File

When iCloud settings sync is on, the keys listed in `SettingsSyncRegistry.synced` are mirrored to
`~/Library/Mobile Documents/com~apple~CloudDocs/WonderWhisper/settings.json` (iCloud Drive →
WonderWhisper), including the bool `parakeet.vocabularyBoosting.enabled`. Added models, prompt
templates and the prompts in use sync; which model each Mac has selected (`simple.model.selected`,
`llm.model`, `llm.dictation.providers`, `command.llm.model`, `simple.voice.engine`, `transcription.model`, `transcription.openrouter.model`,
`parakeet.version`, `meeting.transcription.engine`, `meeting.notes.model`, `meeting.context.model`)
stays on each Mac. Keychain values are never read. Format (`SettingsSyncDocument`, schema 3;
`lastWriteAt` is display-only, integer milliseconds since 1970):

```json
{
  "schemaVersion": 3,
  "entries": {
    "vocab.custom": {
      "value": { "type": "string", "value": "Luis, Xinyi" },
      "counter": 42,
      "deviceID": "6F1C…"
    }
  },
  "devices": { "6F1C…": { "name": "Dane's MacBook Pro", "lastWriteAt": 1791456000000 } }
}
```

Value types are `bool`, `int`, `double`, `string`, `strings` and `data` (base64 of the same bytes
UserDefaults holds, e.g. JSON-encoded `SimplePromptSettings`). A missing `value` records a reset to
default (key removed). Unknown keys and unreadable entries are ignored but preserved; a file with a
newer `schemaVersion` is applied but never overwritten. Each sync reads, merges and writes inside
one `NSFileCoordinator` write, folding in unresolved iCloud conflict versions (`NSFileVersion`)
per key and marking them resolved only after the merged file is saved. Received values must match
the key's `SettingsSyncRegistry.Expectation` (type, range, decodable JSON) or this Mac keeps its own.
Ordering is by version `(counter, deviceID)`, never wall time. `deviceID` names the Mac that
made the edit, not the one that last wrote the file. Versions are compared only within one key.
A version belongs to a genuine local edit or an explicit first-enable/Repair choice and never
changes afterwards. Relays keep the original version; equal values keep the higher version.
Counters must be integers in `0...2^40`. At the ceiling sync shows a blocked error and never
reuses a version. Turning sync off and on, then choosing "Replace iCloud", can recover a Mac's
exhausted local clock when the file maximum is below the ceiling. If the file itself is at the
ceiling, restore an earlier backup first. Counters are never silently restarted or downgraded.

An undecodable entry is preserved verbatim in `settings.blocked-<key>.json` and blocks its key
until "Repair" or "Replace iCloud" writes this Mac's value above the file and conflict maxima.
Recovery requires confirmation that this Mac's copy wins on all Macs. Before overwriting, every
replaced cloud/conflict document, including healthy values, is saved byte-for-byte next to
`settings.json` as `settings.backup-<milliseconds>-<uuid>.json`. A failed backup aborts the write.

Schema-1 files are read with counter 0, keeping values but discarding wall-clock ordering.
Schemas 1 and 2 are migrated to schema 3 on write. Schema 3 prevents older schema-2 development
builds from rewriting the simplified format through the existing newer-schema write guard.
"Use iCloud" adopts every cloud key, resets included. "Replace iCloud" stamps the whole local
batch above every counter in the file and conflicts. The engine reserves batch counters before
the writing transaction; a newer file maximum triggers a read-only reservation retry. Genuine
edits and undos to keys awaiting a first baseline are tracked during IO and retries, then
versioned above the completed baseline. Old edits that could not be versioned at the ceiling
are never promoted after another Mac's Replace. `settingsSync.localState` persists the clock,
`latest`, agreed `records`, immutable `pending` versions, `unagreedObservations`, and
`unagreedEdits`.

Display dates must be finite and within ±10^15 ms. Only read and incorporated conflict versions
are resolved, after a successful write; remaining versions are removed only when none is pending.

### iCloud Records (history and meetings)

When **Sync history and meetings** is on (`sync.historyAndMeetings.enabled`, per Mac, default
off), each Mac publishes its own history entries and meetings, text and metadata only, to its own
folder in iCloud Drive and shows the other Macs' as imported copies:

```
~/Library/Mobile Documents/com~apple~CloudDocs/WonderWhisper/Records/
└── <folder id>/              # one per installation; only that Mac writes here
    ├── history/<uuid>.json   # envelope around a HistoryEntry (no audio or screenshot fields)
    ├── meetings/<uuid>.json  # envelope around a finished MeetingSession (no audio files or export path)
    └── tombstones/<uuid>.json # {"schema":1,"kind":"tombstone","id":"<uuid>"}: a user deleted it; never removed
```

Envelope (`RecordSyncEnvelope`, JSON, sorted keys):
`{"schema": 1, "id": "<uuid>", "owner": "<Mac name>", "modifiedAt": <date>, "record": {...}}`.
A file with a newer `schema` is ignored and never rewritten. A file that isn't downloaded
(`ubiquitousItemDownloadingStatus` is `notDownloaded`, or an older `.<name>.icloud`
placeholder) or can't be read keeps the copy already shown; only a readable listing without the
file drops it.

Local state, never synced, under `Application Support/HermesWhisper/Sync/`:
- `identity.json`: `{folderID, hardwareID}`. A copy on other hardware (Migration Assistant)
  mints a new folder id.
- `history-state.json`, `meetings-state.json`: `published` (own record id to the local date last
  published), `tombstones` and `importedIDs`, the index of other Macs' copies. Each copy (with
  its folder and file date) is its own file, `history-state-imported/<uuid>.json` or
  `meetings-state-imported/<uuid>.json`, so a change rewrites only the copies that changed.
  Each full imported meeting has a rebuildable `<uuid>.summary.json` beside it containing
  the owner, folder, file date, envelope modification date, a token-free manifest (base64
  JSON data), and the full file's inode, byte count and modification date. A missing or
  stale summary is rebuilt from the local full copy. New downloads are staged as
  `<uuid>.pending` until the winning version replaces the full copy atomically. An iCloud
  placeholder keeps the last readable version. Detail, copy and export load that version
  on demand. Tombstones and switch-off retire both files. Cloud envelopes are unchanged.
  `imported` is written empty so an older build still reads the file; a state from an earlier
  build (no `importedIDs`, copies inline in `imported`) is moved into per-copy files at its next
  save. Imported copies are a cache: never written into `History/` or `Meetings/`, never
  counted by the history limit (every imported copy is listed; `history.maxEntries` applies to
  this Mac's own entries only),
  cleared when the switch is turned off. A pass imports before it publishes this Mac's own
  records, so the cached and new copies show at launch and within seconds of a first enable;
  the state is also saved every 100 publishes, so a quit mid-publish keeps its progress. The
  state is written only when it changed and is loaded on first use off the main actor, and the
  lists are updated only when the imported copies changed.
  `tombstones`: ids of valid tombstones already seen, kept so an unlistable folder can't bring a
  deleted record back.
- `deletes.log`: one record id per line, appended (on a new line) and flushed before a user's
  delete removes anything while sync is on, then published as a tombstone. Append-only; lines
  that aren't an id are skipped. Since it only grows, an engine rereads it only when its size,
  date or file number changed since its last read.

Only a regular, downloaded tombstone file whose contents decode with the matching id counts;
anything else is ignored and left in place. A tombstone from any Mac hides the record
everywhere; the owner moves its own copy (with audio and screenshots) to the Bin and removes its
published file. A user's delete of an own record while sync is on also moves it to the Bin. If
the History or Meetings folder can't be fully listed or read, that kind is skipped for the pass. Retention, cleanup or a missing file
never creates a tombstone. Off, signed out (no iCloud Drive folder), offline or out of space,
nothing is written and nothing is shown.

### Keychain Storage

Secure storage via `KeychainService` for API keys. WonderWhisper deliberately continues using
the Hermes-era `com.danekapoor.hermeswhisper` service and can also read the original
`com.slumdev88.wonderwhisper.WonderWhisper-Mac` service for one-time migration. Reads fail
without showing macOS authentication UI. If macOS blocks legacy access, keys may need to be
saved once under the compatibility service. A QA Debug build (non-shipping bundle identifier)
reads and writes only the service named after its own bundle identifier, for both the current and
the original service, so it never sees the user's keys. Under the test runner `KeychainService`
uses the test-only service name `com.danekapoor.hermeswhisper.tests` and keeps secrets in
memory, so tests never read or write Keychain items.

| Key Alias | Purpose |
|-----------|---------|
| `GROQ_API_KEY` | Groq API authentication (Whisper Turbo) |
| `OPENROUTER_API_KEY` | OpenRouter API authentication |
| `XAI_API_KEY` | xAI API authentication (Grok Speech-to-Text) |
| `SONIOX_API_KEY` | Soniox API authentication |
| `COHERE_API_KEY` | Cohere API authentication (Cohere Transcribe 2 and Nano, dictation only) |
| `HERMES_API_SERVER_KEY` | Retired Hermes bearer token; left in the Keychain, unread |
| `BEEPER_ACCESS_TOKEN` | Beeper Desktop API access token |
| `meeting.webhook.<id>.signingSecret` | Meeting webhook signing secret |
| `meeting.webhook.<id>.headers` | Meeting webhook custom header values (JSON), including a moved MausBot `Authorization` header |
| `MCP_SERVER_TOKEN` | MCP server bearer token: `wwmcp_` plus 43 base64url characters (32 random bytes). Created when first needed, replaced by Regenerate, never written to UserDefaults, logs or files |

---

## UI State Models

### View Models

```mermaid
erDiagram
    DictationViewModel {
        String status
        Bool isRecording
        Float audioLevel
        PromptConfiguration[] prompts
        UUID selectedPromptID "optional"
        String systemPrompt
        String userPrompt
        SimplePromptSettings simpleDictationSettings
        SimplePromptSettings simpleCommandSettings
        SimpleVoiceEngine simpleVoiceEngine
        String simpleSelectedModel
        String[] simpleCustomModels
        Bool simpleLLMEnabled
        SimpleSidebarItem simpleSidebarSelection
        Bool beeperEnabled
        String beeperChatID
        String beeperBaseURLString
        Bool beeperClipboardContextEnabled
        Double beeperClipboardTimeoutSeconds
        Bool beeperResponseMonitoringEnabled
        Double beeperResponsePollingIntervalSeconds
        Double beeperResponsePollingTimeoutSeconds
        HermesResponseWindowState[] hermesResponseWindowStates
    }
```

---

## Configuration Models

### Application Configuration

```swift
struct AppConfig {
    // API Endpoints
    static let groqAudioTranscriptions: URL
    static let openrouterChatCompletions: URL
    static let openrouterModels: URL
    
    // Default Models
    static let defaultTranscriptionModel: String = "whisper-large-v3-turbo"
    static let defaultLLMModel: String = SimpleModeDefaults.defaultModelID
    
    // Default Prompts
    static let defaultSystemPromptTemplate: String
    
    // Keychain Aliases (active)
    static let groqAPIKeyAlias: String = "GROQ_API_KEY"
    static let openrouterAPIKeyAlias: String = "OPENROUTER_API_KEY"
    static let beeperAccessTokenAlias: String = "BEEPER_ACCESS_TOKEN"
    static let defaultBeeperBaseURLString: String = "http://localhost:23373"
}
```

---

## Maintenance

- Update this document whenever you change entities, fields, relationships, storage locations, configuration keys, or persistence formats.
- Record notable breaking changes inline near the affected section.
- After updates: adjust migrations (if applicable), update tests, and verify any storage paths referenced in code and in AGENTS.md.

### Changelog

- **v1.44 (December 29, 2026)**: Added `simple.dictation.promptTemplateHeaders`, synced: the header
  of each custom dictation template. Templates without an entry hold no header; no migration, and an
  earlier version ignores the key.
- **v1.43 (December 28, 2026)**: Added `llm.dictation.providers` (per Mac, not synced; absent until
  the user chooses a provider).
- **v1.42 (December 27, 2026)**: Added `History/command-sessions/` (Command Mode sessions with all
  their drafts, removed with their History entry) and `command.memory.learning.timesTurnedOff` (per
  Mac, not synced). Sessions from before this version have no file and are not listed. Learnt
  preferences with a few fixed values are stored in fixed words. No schema change to the memory.
- **v1.41 (December 27, 2026)**: Added `command.memory.learning` (per Mac, not synced; absent: on)
  and the sidebar value `memory`. A dormant learnt memory is now removed 90 days after it was saved
  as dormant instead of 180 days after its last use. No schema change.
- **v1.40 (December 26, 2026)**: Added `command.lookup.enabled` and `command.context.excludedApps`
  (synced, absent until changed), and the in-memory `lookup` and `references` of a `CommandSession`.
- **v1.39 (December 26, 2026)**: Added Command Mode's own LLM keys, `command.llm.model` (per Mac,
  not synced), `command.llm.reasoning`, `command.llm.routing` and `command.llm.timeout` (synced).
  All are absent until the user chooses; nothing is migrated and dictation's keys are unchanged.
- **v1.38 (December 10, 2026)**: Added `llm.reasoningOff.rejectedModels` (per Mac, not synced).
  `llm.openrouter.reasoning = omit` now means reasoning off for the Dictation prompt and
  `llm.openrouter.routing = auto` means speed-sorted routing for dictation cleanup; stored values
  are unchanged.
- **v1.37 (December 8, 2026)**: Retired the Hermes integration. Its `hermes.*` defaults, the
  `HermesChat/` files and the `HERMES_API_SERVER_KEY` Keychain item are no longer read, written or
  synced and stay in place; the response window has only the Beeper source and no voice reply.
- **v1.36 (December 8, 2026)**: Retired the Codex integration. Its `codex.*` defaults are no longer
  read, written or synced and stay on disk untouched; the response window has no Codex source.
- **v1.35 (December 8, 2026)**: Added Parakeet Unified Live (issue #93), a new `parakeet.version`
  value `unified-live` that streams dictation on device. No new keys and no schema change; an
  older version reads the value as `unified`.
- **v1.34 (December 8, 2026)**: History and meetings sync one way through iCloud Drive (issue
  #83): new key `sync.historyAndMeetings.enabled`, the `Records/<folder id>/` layout with
  `history`, `meetings` and `tombstones`, and local state in `Sync/`. See iCloud Records. No
  change to `History/` or `Meetings/`.
- **v1.33 (December 8, 2026)**: Settings sync no longer carries which model each Mac has
  selected (issue #83): the nine selection keys moved from `SettingsSyncRegistry.synced` to
  `excluded`. Added models, prompt templates and prompts in use still sync.
- **v1.32 (December 8, 2026)**: Added Cohere Transcribe 2 cloud dictation (issue #82). New
  `simple.voice.engine` values `cohereTranscribe2` and `cohereTranscribe2Nano` (stored model IDs
  `cohere-transcribe-2.0` and `cohere-transcribe-2.0-nano`, sent to the API as is) and the
  Keychain alias `COHERE_API_KEY` under the existing Keychain service. Dictation only; meetings
  are unchanged. No migration.
- **v1.31 (December 7, 2026)**: Added optional `MeetingSession.askTurns` (the live window's Ask
  tab chat, finished turns only) and the per-Mac `meeting.ask.searchNotes` preference ("Search my
  Obsidian notes", default on, excluded from iCloud sync). No migration; older manifests decode
  with an empty chat.
- **v1.30 (December 7, 2026)**: Added the read-only MCP server (issue #38). New UserDefaults
  keys `mcp.server.enabled` (default false), `mcp.server.port` (default 7373) and
  `mcp.server.tailscaleHostname` (default empty), plus the fail-closed flag
  `mcp.server.retiredTokenPending`, all excluded from settings sync, and the
  Keychain alias `MCP_SERVER_TOKEN` under the existing Keychain service. Older preferences
  without these keys read as the defaults; no migration. Meeting files are only read, never
  written. See `docs/mcp.md`.

- **v1.29 (November 9, 2026)**: Added the per-meeting `.resume-checkpoint.json` file for
  discard of only the resumed portion: original manifest/notes bytes and a file inventory,
  not audio copies. Optional `MeetingSession.pendingDiscard` (`runID`, `resuming`) keeps a
  failed discard retryable after relaunch and blocks overwriting its checkpoint. Active-run
  allowlists reject retired writes. Existing settings keys are unchanged; no migration.

- **v1.28 (November 2, 2026)**: No stored-key or schema changes. Settings → Transcription now
  has one picker (`TranscriptionChoice`) over the existing `simple.voiceEngine` and
  `parakeet.version` values, with model-specific status from `LocalModelStatus`. A dictation
  snapshots its resolved Parakeet model at start. Hotkey suppression uses an uptime deadline
  instead of a `Date`. QA builds (`AppConfig.isQABuild`) keep FluidAudio, CTC, diarizer and Qwen
  models under the QA scratch root and never change the default microphone or its gain.

- **v1.27 (November 2, 2026)**: Added Bark Clean (`parakeet.version` = `bark-clean`) as the
  new-install dictation default. Existing installs keep their model: the one-time launch migration
  pins the old default in the unsynced `parakeet.unsetDefault` instead of writing the synced
  `parakeet.version`, and flags `parakeet.barkCleanRecommendation.pending`
  (`parakeet.barkCleanDefault.migrated` marks it done). No schema change for sync.

- **v1.26 (October 8, 2026)**: Added `parakeet.vocabularyBoosting.enabled` to the iCloud
  allowlist as a bool. No schema migration; older apps preserve this key as unknown. Documented
  Unified/Ultra selection and legacy `v3` compatibility.
- **v1.21 (October 8, 2026)**: Added opt-in iCloud settings sync: allowlisted UserDefaults keys
  mirrored per key (last writer wins) to `iCloud Drive/WonderWhisper/settings.json`, plus
  `settingsSync.*` local sync state keys.
- **v1.21.1 (October 8, 2026)**: Added `settingsSync.clock` (hybrid logical clock), integer
  millisecond dates, per-key value validation, and transactional merges with conflict versions.
- **v1.21.2 (October 8, 2026)**: Added `settingsSync.firstEnableMode`; bounded timestamps and a
  24 h clock-skew horizon; conflict versions resolved only once incorporated.
- **v1.22 (October 8, 2026)**: Settings file schema 2. Wall-clock ordering and the skew horizon
  were replaced by a per-entry Lamport `counter` (`settingsSync.counter` replaces
  `settingsSync.clock`). Schema-1 ordering is discarded on read.
- **v1.23 (October 8, 2026)**: Entry `deviceID` now names the edit's writer and never changes;
  `settingsSync.localState` holds the whole `SettingsSyncEngine` (records, pending edits with their
  versions, counter); the relative 10^9 counter rule was dropped; undecodable entries are preserved.
- **v1.25 (October 8, 2026)**: Settings file schema 3 uses counter/writer versions, reserves
  transaction stamps before writes, and tracks first-baseline edits and undos. Repair/Replace
  require confirmation and preserve healthy overwritten cloud/conflict documents in backups.
- **v1.24 (October 8, 2026)**: Added the 2^40 counter ceiling, raw blocked-entry backups, and
  `latest` in engine state in place of a bare counter.
- **v1.20 (July 26, 2026)**: Added persisted per-chat Beeper snooze deadlines and an in-memory,
  chat-keyed response accumulator for burst coalescing and expiry/resume flushes.
- **v1.19 (July 16, 2026)**: Added Codex task creation, desktop-routed continuation, dated working directories, automatic desktop pinning, clipboard context, and ambient projectless-task response monitoring.
- **v1.18 (July 16, 2026)**: Added remembered microphone priority ordering with unavailable-device display and automatic fallback to the next available microphone or macOS system default.
- **v1.17 (July 16, 2026)**: Removed the ambient Beeper WebSocket setting and client; response monitoring now uses bounded polling to avoid accumulating short-lived network tasks.
- **v1.16 (July 13, 2026)**: Removed persisted provider override, LLM streaming, audio preprocessing, HTTP protocol preference, and legacy dictation-hotkey configuration; OpenRouter is now the concrete LLM path and the Groq legacy engine ID maps to batch upload.
- **v1.14 (July 12, 2026)**: Added a pre-output Core Audio process tap for route-independent system capture, timestamp-aligned adaptive echo reduction, and one-stream Soniox meeting transcription with speaker labels, while preserving two raw CAF tracks and a source-separated fallback.
- **v1.13 (July 11, 2026)**: Added durable user-authored manual meeting notes in the companion, final-note evidence, meeting history, and Obsidian exports.
- **v1.12 (July 11, 2026)**: Added Dia helper attribution, fast two-observation starts with dropout-tolerant active-call liveness and same-call suppression, opt-in dual-stream Soniox V5 meeting transcription with transient non-final captions and background finalization, rate-limited subject-aware live Obsidian retrieval with batched briefs and explicit index errors, and configurable Jira or Hapana Linear ticket links.
- **v1.11 (July 10, 2026)**: Added durable meeting sessions, dual system/microphone audio segments, source-tagged streaming Parakeet Unified tokens, automatic Slack/Google Meet detection, generated notes, Obsidian export, and optional live vault context.
- **v1.10 (June 1, 2026)**: Made Beeper response monitoring ambient for the configured chat and aligned response-window text replies with immediate focus, Return-to-send, and Shift-Return newline behavior.
- **v1.9 (May 31, 2026)**: Added Beeper voice integration settings, chat ID storage, shortcut selection, keychain token alias, copied-text context, bounded response polling, and experimental WebSocket-first monitoring.
- **v1.8.2 (May 19, 2026)**: Added reusable dictation prompt templates with custom template persistence.
- **v1.8.1 (May 19, 2026)**: Added `permissions` to `SimpleSidebarItem` for the macOS permissions checker tab.
- **v1.8 (May 8, 2026)**: Added Hermes LLM title generation, optional Hermes post-processing, clearer response-window focus/reply state, selectable message bodies, and raw/formatted copy actions.
- **v1.7 (May 7, 2026)**: Limited Hermes clipboard context to copied text captured within one minute before recording start.
- **v1.6 (May 7, 2026)**: Added persistent multi-session Hermes storage and per-session response windows.
- **v1.5 (May 7, 2026)**: Documented OpenRouter chat requests disabling reasoning by default.
- **v1.4 (May 6, 2026)**: Added persistent Hermes chat history storage capped to the latest 50 messages by default.
- **v1.3 (May 6, 2026)**: Raised the Hermes request timeout maximum from 600 to 1,800 seconds.
- **v1.2 (May 6, 2026)**: Added `HermesChatMessage` as the current-session Hermes chat UI model and documented Hermes as a first-class sidebar item.
- **v1.1 (Nov 14, 2025)**: Removed non-existent `ScreenContextPreprocessingMode`, added vocabulary & microphone to `SimpleSidebarItem`, clarified legacy keychain aliases, updated LLM provider documentation to reflect OpenRouter-only architecture.

### Simple Mode Defaults

```swift
enum SimpleModeDefaults {
    static let defaultModelID = "moonshotai/kimi-k2.6"  // stored retired defaults (kimi-k2-0905, kimi-k2-instruct) load as this
    
    // Predefined model options
    static let modelOptions: [SimpleModelOption] = [
        // Moonshot, Meta LLaMA, OpenAI, Google Gemini, Anthropic Claude, Mistral
    ]
    
    // The default rules of both modes are in DefaultInstructions.text()
}
```

---

## Data Flow Diagrams

### Dictation Flow

```mermaid
sequenceDiagram
    participant User
    participant DictationViewModel
    participant AudioRecorder
    participant TranscriptionProvider
    participant OpenRouterLLMProvider
    participant HistoryStore
    participant InsertionService
    
    User->>DictationViewModel: Trigger hotkey
    DictationViewModel->>AudioRecorder: Start recording
    AudioRecorder-->>DictationViewModel: Audio level updates
    User->>DictationViewModel: Release hotkey
    DictationViewModel->>AudioRecorder: Stop recording
    AudioRecorder-->>DictationViewModel: Audio file URL
    
    DictationViewModel->>TranscriptionProvider: transcribe(fileURL)
    TranscriptionProvider-->>DictationViewModel: Raw transcript
    
    alt LLM Enabled
        DictationViewModel->>OpenRouterLLMProvider: process(transcript)
        OpenRouterLLMProvider-->>DictationViewModel: Formatted output
    else LLM Disabled
        DictationViewModel->>DictationViewModel: Use raw transcript
    end
    
    DictationViewModel->>HistoryStore: append(entry)
    DictationViewModel->>InsertionService: insert(text)
    InsertionService-->>User: Text inserted in app
```

### Command Session Flow

```mermaid
sequenceDiagram
    participant User
    participant DictationViewModel
    participant CommandModeController
    participant CommandWriter
    participant InsertionService

    User->>DictationViewModel: Command key down
    DictationViewModel->>CommandModeController: beginTurn (freezes the place)
    User->>DictationViewModel: Key up
    DictationViewModel->>CommandModeController: receive(transcript)
    CommandModeController->>CommandWriter: one streamed request
    CommandWriter-->>CommandModeController: reading, scope and edits or draft
    CommandModeController->>CommandModeController: CommandAnswerResolver (one second request a turn at most)
    User->>CommandModeController: talk again, edit, show another draft (repeat)
    User->>CommandModeController: Return
    CommandModeController->>CommandModeController: CommandPasteGuard
    CommandModeController->>InsertionService: insert(draft), once
    CommandModeController->>HistoryStore: append(entry)
```

---

## Key Design Patterns

### 1. Provider Cache Pattern
- `DictationViewModel` maintains provider caches to avoid recreating HTTP clients
- Providers are keyed by configuration signature and keyed separately for streaming/file modes
- Cache invalidation on settings change

### 2. Debounced Updates
- Provider updates debounced (500ms) to prevent excessive recreation
- Navigation should not trigger provider updates (performance optimization)

### 3. File-Based Persistence
- History entries stored as individual JSON files
- Paginated loading (20 entries at a time)
- Background queue for I/O operations

### 4. Command Sessions Work in Memory
- `CommandSession` is a value; one is open at a time and the last can be opened again until quit
- Nothing of a session is stored until it is pasted or closed, or the app quits, except words that
  would otherwise be lost. Then it is kept with all its drafts beside its History entry

### 5. Simple/Pro Mode Abstraction
- Simple mode generates `PromptConfiguration` internally
- Settings persisted separately but rendered as prompts
- Seamless switching preserves pro settings

---

## Migration Notes

### Legacy Compatibility

- `organizeScreenContextOverride` (Bool) field removed; legacy key ignored during decoding
- `shortcut` field in `SimplePromptSettings` ignored during decoding (simple mode uses `selection` only)
- `ConversationHistory/` is no longer read or written (issue #224); existing files stay
- Legacy Cerebras, Ollama, and AssemblyAI keychain aliases are preserved but unused. The active
  `SONIOX_API_KEY` alias is used by dictation and the opt-in Soniox meeting beta.

---

## Performance Considerations

### History Store
- **Pagination**: Load 20 entries at a time to avoid blocking UI
- **Background I/O**: All file operations on background queue
- **Lazy metadata**: File dates fetched only when needed

### Provider Management
- **Cache warmth**: HTTP connections pre-warmed on init
- **Debouncing**: 500ms debounce on settings changes
- **Lazy initialization**: Providers created only when needed

---

## Security & Privacy

### API Key Management
- All API keys stored in macOS Keychain
- Never persisted to UserDefaults or JSON
- Retrieved on-demand via `KeychainService`

### Audio & Screen Captures
- Stored locally in Application Support directory
- No cloud sync or external transmission
- User controls retention via `maxEntries` setting; a save or a lower limit removes entries
  past it (and their audio and screenshots) from disk, loaded or not. Loading never deletes.

### Prompt Library
- User-created prompts stored locally
- System prompts embedded in app bundle
- No telemetry or external sharing

---

## Future Considerations

### Potential Schema Extensions

1. **Tags/Categories for Prompts**
   - Add `tags: [String]` to `PromptConfiguration`
   - Enable filtering and organization

2. **Multi-Language Vocabulary**
   - Extend vocabulary storage per language
   - Support language-specific custom dictionaries

3. **Prompt Sharing/Import**
   - Export prompt as JSON
   - Import community-created prompts

4. **Advanced History Filtering**
   - Filter by app, model, date range
   - Full-text search across transcripts

5. **Cloud Sync (Optional)**
   - CloudKit integration for prompt library
   - End-to-end encrypted conversation history

---

## API Contract Summary

### Core Protocols

```swift
protocol TranscriptionProvider {
    func transcribe(fileURL: URL, settings: TranscriptionSettings) async throws -> String
}
```

### Provider Implementations

- **TranscriptionProvider**:
  - `GroqTranscriptionProvider` (Groq Whisper API - batch)
  - `OpenRouterTranscriptionProvider` (OpenRouter speech-to-text JSON API)
  - `XAITranscriptionProvider` (xAI Grok Speech-to-Text REST API)
  - `XAIStreamingTranscriptionProvider` (xAI real-time Speech-to-Text)
  - `ParakeetTranscriptionProvider` (local Bark Clean, Unified or Ultra on-device)
  - `SonioxStreamingProvider` (Soniox V5 real-time streaming)

- **LLM processing**:
  - `OpenRouterLLMProvider` is the concrete OpenRouter implementation used throughout the app.

---

## Glossary

| Term | Definition |
|------|------------|
| **Prompt Configuration** | Template defining how voice input is processed and formatted |
| **Command session** | Spoken turns about one draft, from the first Command key press until it is pasted or closed |
| **Screen Context** | Information about active application and on-screen content |
| **Simple Mode** | Primary UI with Dictate and Command presets |
| **Push-to-Talk** | Hold hotkey to record, release to process |
| **Toggle Mode** | Tap hotkey to start/stop recording |
| **Provider** | External or local service for transcription or LLM processing |

---

**Document Version**: 1.29
**Last Updated**: November 9, 2026
**Maintainer**: WonderWhisper Development Team

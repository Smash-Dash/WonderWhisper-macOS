# WonderWhisper product spec

Paper is the source of truth for look and flow:
<https://app.paper.design/file/01M6GKS8FVWXGT8D1EYZP0F4DQ>. Each section below names its Paper
page. Take design values (copy, colours, spacing) from the Paper file, not from screenshots.
Decisions and the alternatives they rule out are in [decisions.md](decisions.md).

## Transcription

Paper pages "Settings › Transcription" (Soniox V6 selected, the dictation model menu, spoken
formatting commands notes) and "Meetings › Transcription" (Soniox V6 Cloud selected, the meeting
engine menu). Issue #23.

### Engines

- Dictation engines: Parakeet (on-device), Qwen3-ASR 0.6B (on-device), Groq Whisper Turbo,
  Soniox V6 (Real-time Cloud), OpenRouter Voice, Grok STT / xAI and Grok STT / xAI Streaming.
- On-device dictation models: Bark Clean (default for new installs), Parakeet Unified, Parakeet
  Ultra and Nemotron Unified (25 European languages, punctuated, automatic language detection).
  Each downloads only when the user chooses it. Nemotron Unified does not use vocabulary boosting
  (the boosting model is English) and is not a meeting engine.
- OpenRouter Voice defaults to `openai/gpt-transcribe`. OpenAI shuts down `gpt-4o-mini-transcribe`,
  `gpt-4o-transcribe` and `whisper-1` on 26 Feb 2027; a saved or overridden retired id is moved to
  `gpt-transcribe` when settings load and again when the request is built. Custom ids are kept.
- Meeting engines: Parakeet Unified (On-device), Soniox V6 (Cloud) and Grok Voice Transcribe 2.0
  (Cloud).
- Soniox dictation and both live meeting streams use `stt-rt-v6`. Saved model values that are
  empty, `soniox-streaming` or `stt-rt-v3`/`v4`/`v5` run as `stt-rt-v6`; any other explicit value
  is sent as is. Persisted engine ids (`soniox-streaming`, `soniox-separate`, `soniox`) never
  change.
- Every Soniox WebSocket sends the key in the `Authorization: Bearer` header. The start message
  carries model, audio format, sample rate, channels, language hints, language identification,
  endpointing, diarization and `context` (`general` facts and `terms`), never the key. The
  context is cut to 10,000 characters of JSON (`SonioxContext`): terms are dropped from the end
  first, then general facts; general holds at most 8 facts of at most 200 characters.
- Meeting streams: the microphone is never diarized, the call side is. Both send the same
  `context.terms`: the user and attendees first, then the user's vocabulary and spelling
  correction targets (case-insensitive duplicates removed, at most 100 terms of at most 50
  characters); no fixed terms are added. Both also send `context.general` from what is known
  before the call: the topic (a title the user gave, never a dated placeholder), the user's name,
  the other attendees, organisations from attendee email domains and the meeting app.
- Dictation streams send `context.general` with the user's name and the frontmost app, both
  read synchronously when recording starts. Screen context is never waited for: its capture
  starts after the stream and is not part of the start message.
- When a Soniox meeting loses both live streams, recovery sends both retained tracks to
  `stt-async-v6` with the same terms policy, evaluated once when recovery starts (live context is
  not stored, so recovery does not replay the exact historic terms). If that fails, local
  Parakeet recovery is used.

### Dictation context for cleanup

- Everything below is about the app and window in front when recording started, which is also
  where the text is pasted. If the focus moves to another window of that app before a read ends,
  that read is dropped. Without an ordinary window in front, nothing is read.
- Nothing is read while a password or other protected field has the focus, or when the app does
  not say what has the focus and in which window: not the field, the selection, a copy, or the
  screen. Nothing inside a protected field is read either.
- The selection and the focused text field are read once, when recording starts, whether or
  not Screen Context is on. What that read finds (including nothing) is what the dictation
  uses; nothing is read again after the transcript arrives, and a read that has not ended by
  then is cancelled and left out. With a selection, the focused field
  is not read. With Selected Text off, the field is read whether or not text is highlighted.
- The app named in the request and saved in History is the one in front when recording started.
- The selection is copied through the clipboard (and the clipboard restored) only when
  Accessibility cannot read the app's selection. "Nothing is selected" never triggers a copy.
  A dictation that ends, or a focus that moves, before the copy is sent leaves the clipboard as
  it was and sends no copy.
- The cleanup request carries at most 12,000 characters of selected text and 6,000 characters
  of the focused field. A longer field is cut to a window around the cursor (about two thirds
  before it), with a note on each side that was cut.
- A live read takes the field's text around the cursor only: 2,000 UTF-16 units before it and
  1,000 after it, or the last 3,000 when the app does not report the cursor. History keeps what
  was read, and Reprocess uses it.
- `<CURSOR/>` marks the insertion point in the focused field when the app reports it. The default
  dictation prompt explains both as reference only, and a marker the model copies is removed
  from its answer.
- Recently copied text (Clipboard Context, 10 seconds) is cut at 12,000 characters. A copy counts
  when it can have happened before the recording started; text already on the clipboard when
  monitoring began never counts.
- The request's own tags are escaped inside context text. The transcript is sent as spoken.
- Only the target window is captured, at its display's scale with a longest edge of 2,560
  pixels. Without that exact window nothing is captured: never the display, another window or
  WonderWhisper itself.
- Screen terms come in two tiers: terms extracted locally as soon as the window has been read,
  replaced by Apple Intelligence terms if those are ready before the transcript. Cleanup uses
  the terms that are ready when the transcript arrives and never waits for more.
  Terms are spelled as on the screen; a term is changed to a known spelling only when it is that
  spelling with characters OCR confuses. Terms Apple Intelligence leaves out are not added back.
  The recognition level is never reduced for speed. Terms for the same window are reused for
  15 seconds, local ones too when the refinement was cancelled.
- At most 20 screen terms are sent with a dictation: first those the transcript says, exactly,
  misspelled or alike in sound, then up to 8 of the window's other highest-ranked terms, for
  names heard too differently to match. A term with another number is never a match (`GPT-4o` for
  "GPT five o"). History keeps the window's list with the sent terms first; Reprocess selects from
  it again.
- The clipboard is restored after a paste from a complete snapshot (every item and type). The
  snapshot may be taken while recording and is used only if the clipboard has not changed since.

### Dictation cleanup request

- The default cleanup model is `moonshotai/kimi-k2.6` on OpenRouter. A stored earlier default
  that OpenRouter no longer serves (`moonshotai/kimi-k2-0905`, `moonshotai/kimi-k2-instruct`)
  loads as the current default; any other model the user picked, and any `vercel:` or local
  model, is kept.
- Cleanup is a streamed request. The text is pasted only when the answer is complete: an answer
  that stops early, or that the provider cut off (length or content filter), is discarded and
  the transcript is pasted as spoken, exactly as when cleanup fails.
- The cleanup timeout (10 seconds unless changed) limits how long the provider may be silent,
  before its first token and between chunks. It does not limit the whole answer, so a long
  dictation that keeps arriving is never cut off.
- When the first token is later than this model normally takes, one second request is sent and
  whichever answers first is used. A request that fails outright is not retried.
- For a model that was measured, dictation cleanup on "Auto" or "Latency" asks OpenRouter for the
  providers that were quickest. One that has become slow on this Mac moves down for a while.
  OpenRouter goes on to the model's other providers when none of them can answer. When nothing has
  arrived after 550 ms, the second request goes to a different provider of the list. It waits a
  little longer for a long text, and after a minute without a request.
- When a dictation that OpenRouter will clean up starts, and at its stop if it was long, the app
  asks OpenRouter about the key once, unless it was used in the last 50 seconds. OpenRouter then
  answers the cleanup sooner. Nothing of the dictation is in that request, and the cleanup does
  not wait for it.
- Settings → Models → Dictation → Provider sets one provider for the dictation model. "Automatic"
  is the default. A chosen provider is the only one a dictation is sent to, the second
  request, Reprocess, Compare Models and Beeper cleanup included. When it cannot answer, the
  transcript is pasted as spoken. The choice is kept for each model, on each Mac.
- With Reasoning set to "Omit" (the default), the Dictation prompt asks the model not to
  reason. A level chosen in Settings, or on the prompt itself, is sent as chosen. A model that
  refuses the field is asked again without it and remembered on this Mac.
- With provider routing on "Auto" (the default) and any other model, dictation cleanup asks OpenRouter for the
  provider with the lowest latency for transcripts up to 150 words and the highest throughput
  above. "Latency" and "Throughput" are sent as chosen. Commands on "Auto" always ask for the
  lowest latency. Other requests on "Auto" send no preference.
- No output-length cap is sent.

### Private clean-up on this Mac

- Settings → Models → Dictation offers a model that runs inside the app, "Private (Gemma 4 E4B)".
  It is a 3.2 GB download, started by the user, that can be stopped, resumed and deleted. Every file
  is checked against its published checksum before it is used.
- The dictation text is cleaned up on the Mac and is never sent to a cloud service or a local
  server, not even when something fails. When the model is missing, fails, is too slow to start or
  gives an answer that looks wrong, the transcript is pasted as spoken. A failed Reprocess keeps the text the entry had, or the new
  transcript when it had none.
- With an on-device speech model the audio stays on the Mac as well: when Qwen fails and no
  downloaded Parakeet model has the language, the recording is kept in History and is not sent to
  Groq. The message sends the user to History only once the recording is there. That holds for Beeper recordings too: one that cannot be transcribed is kept in History,
  and Beeper's status says so. With a cloud speech model, Settings says that the audio still leaves
  the Mac.
- A dictation or a Beeper message keeps the model it was started with, also when another one is
  chosen before it is cleaned up. The one exception makes it more private: when this model is chosen
  at any moment before a Beeper message is finished, the message is private to its end, its
  recording and its text, whatever is chosen after that. A request that is already out cannot be
  called back, but it is cancelled and nothing is sent again. The next message starts afresh.
  Reprocess uses the model that is chosen when it is started.
- "Sync history and meetings" is off by default. When the user has turned it on, private
  dictations go to their own iCloud like all others: the transcript and the result, the prompt sent
  to the model, and the selected, field and screen text read with them, but no audio or screenshot.
  Settings says so beside the model.
- The model is told exactly what a cloud, Ollama or LM Studio model is told: the same Header, Rules
  and Footer as the system prompt, word for word, and the same message with the transcript and its
  context, in one request. It has no prompt, examples or default rules of its own. Unedited and
  cleared parts fall back to the same defaults. Prompt Details shows what was sent.
- The answer is read as any model's is (`<OUTPUT>` tags), then code checks it. Where the words around
  it leave no doubt, it puts back the currency that was said, takes the sign off an amount said
  without one, and writes no sign on a weight. A number that was said twice is left alone. It refuses
  an answer that, for example, drops the currency of an amount, or has a number nobody said, mostly
  new words, or much less text than the dictation. These checks catch some wrong answers, not all.
- It always takes the likeliest word, so the temperature setting does not apply, and it does not
  think first. The length of an answer is limited to about twice that of the dictation, with room for
  a greeting and a signature.
- The cleanup timeout limits the wait for the first word, loading included.
- The model loads when a recording starts, about 4 GB, and leaves memory after the "Keep model in
  memory" time, when macOS runs short, or when another model is chosen.
- It needs Apple silicon and 16 GB of memory. Other Macs see one line that says so.
- Here it is for dictation (Reprocess and Beeper cleanup included). Compare Models does not offer it,
  and choosing it for dictation changes nothing for Command Mode, which can have it as well (below).

### Command Mode model

- Command Mode has its own model, routing priority, reasoning and timeout, in the Command section
  of Settings → Models. Changing them never changes dictation, and the reverse.
- Until the user chooses, it uses `openai/gpt-6.2-sol` on OpenRouter with reasoning low,
  routing on Auto and a 10 second timeout. Auto asks for the provider with the lowest latency.
- When dictation runs on a Vercel or local model, it uses dictation's model and timeout until the
  user chooses a Command model, even with an OpenRouter key saved. The picker then says "Same as
  Dictation". The model built into the app is never taken over: Command Mode then keeps its own
  default, which the picker names, or the Vercel or local model it was using.
- The model built into the app ("Private (Gemma 4 E4B)") can be chosen for Command Mode by itself,
  whatever dictation uses, on the Macs that can run it. It is downloaded in the Dictation section.
  - Turns, drafts and what was read for them stay on the Mac, and a failure asks no other model. The
    recording is not sent to Groq either. With a cloud speech model, Settings says that the audio
    still leaves the Mac, and with History sync on, what is copied to iCloud.
  - A session started with it stays with it until a new one is started, also when another model is
    chosen meanwhile: later turns and their recordings, "Try again", a paste, and the session when it
    is opened again, from the list or after a restart. Choosing it during a session counts from the
    next request on.
  - Nothing is learnt from such a session, because what is learnt goes with later requests to any
    model. What the user asks to have remembered is saved as always. Its drafts are not offered to
    a session with another model ("like the one I sent yesterday").
  - It cannot search the web: a fact that was asked for stays a gap in the draft. Routing and
    reasoning do not apply and are not shown.
  - It gets the same rules and the same messages as every other model. The app never corrects its
    words, lines or list numbers: an answer is used as the model gave it or refused, like that of
    any other model.
  - Settings says what it is good for: short messages and simple edits.
- GPT-6.2 Sol and Kimi K3.2 Flash always reason, so Low and Medium are the only levels offered for
  them.
- Reprocess and Compare Models run a command with the Command settings and a dictation with the
  dictation settings.

### The default instructions

- Dictation's Rules and Command's Instructions start with the same text, on every new install and
  after "Restore Default". It asks for clear, brief text with headings and lists where they fit,
  digits and symbols, no markdown, and what the speaker would have typed.
- Its first line names the spelling: British or American English, from the region of the Mac when
  the text is put in. British English is for the regions that write it, American for all others.
  After that it is text like the rest, to see and to edit.
- An update replaces saved rules only when they are exactly a default the app came with before.
  Edited rules and a cleared box stay as they are, and the spelling does not change: Dictation's
  earlier defaults asked for British, and Command wrote American in the United States only.
- What dictation needs besides the text is in its footer, "Dictation Commands", and rules that say
  otherwise win. An unedited earlier footer is upgraded, an edited one is not.
- Dictation's earlier default is still the built-in template "Medium cleanup". Who
  picks it keeps it.

### Dictation templates

- A template holds the whole prompt: Header, rules and Footer. All three can be edited when it is
  saved or edited, and what is typed there is saved. A template that is saved is in use.
- Choosing a template replaces all three. The built-in templates and those saved before templates had
  a Header hold none: they leave the one in use as it is. The sheet says so and offers "Use Current
  Header".
- Editing a template saves only what was changed in the sheet. What sync brought meanwhile, or what was
  changed in the prompt on the page, stays.
- No template is left out because of its name. One that is saved or renamed to a name that is taken
  gets a number ("Letters 2").
- A Header that was emptied in a template stays empty, and the default one is sent.

### Spoken formatting commands

- Applied by the default dictation footer whenever LLM cleanup runs, whatever the
  transcription engine: "new line" (one line break), "new paragraph" (blank line), "period" or
  "full stop", "comma", "question mark", "exclamation mark", and "scratch that".
- "Scratch that" drops only the sentence spoken just before it in the same dictation, never
  earlier dictations, selected text or anything else in the app.
- Literal and quoted uses stay as words ("the trial period", "type the words new line").
- Cleanup failed, or cleanup off: the words are inserted as spoken. Meeting transcripts and
  notes never apply these commands.
- Cleanup off with "Spoken commands without cleanup" on (Settings → General, default off): only
  a command the transcriber wrote as a sentence of its own counts. "New line." becomes a line
  break, "New paragraph." a blank line, and "Scratch that." removes the sentence before it in the
  same dictation (nothing when that sentence's start is uncertain, as after "Dr."; at the start
  of a dictation it only drops itself). Applied before the spelling rules. All other text,
  including its line breaks, spacing and casing, is inserted as transcribed; there is no
  mid-sentence spoken punctuation. A leading or final spoken break is pasted as plain text.

## Command Mode

Paper page "Command Mode" (Listening, Writing, Ready, Locked words, Place changed, Model failed).
Issues #224, #225 and #226.

### Why

A spoken command used to answer once and paste at once, into whatever had the focus by then. A
session keeps the draft in view while the user changes it by voice, and pastes only where it
started, only when the user says so.

### Behaviour

- The Command shortcut opens a session and the panel. Holding it again, or typing in the draft,
  changes the same draft. One session at a time; the panel never opens over itself.
- The app, window, title, focused field and selection are remembered at the first key-down.
  Selected text is always read: it becomes the draft to change, and Paste replaces it.
- Every turn is one streamed model request. The model says how it read the words (text to write,
  an instruction, or both); the panel shows the words on one line, and Tab uses them the other way,
  starting from the draft as it was before them.
- The model gets the whole session: the original text, earlier drafts and every instruction. When
  that grows too long old drafts are left out until half of it remains, oldest first, never the current draft, the
  instructions or protected phrases. Rules the user edited under Command are sent as writing
  instructions; the built-in ones are not.
- **Changing a part:** the draft goes to the model with a label before every line,
  "[b4] ". A bare number is never read as a label, because it could be the one of a list item: such
  an answer is refused. For a request about a part of the draft the model names the lines it may change and sends only those. The app copies every
  other line, its line end and the empty lines around it byte for byte. An answer that touches a
  line it did not name, a line that does not exist or an older draft is refused as a whole.
  Requests about all of the text ("shorter", "in German") get the whole text back.
- When the user says to leave the rest alone ("don't touch the rest", "only change …") an answer
  that still claims the whole text, in one word or line by line, is refused, whatever the model
  says. The second answer may change only lines the first one named, whether or not the first one
  kept to them itself. An answer without such a list, or with an empty one, names the lines its
  edits are for; when there are none either, the second has to name its lines, and never all of
  them. This holds for a turn that is answered together with later ones, after a failure or an
  interruption, until one of those speaks of the whole text ("rewrite the whole thing") or starts
  by taking it back ("never mind"). It is recognised in English; in other languages the lines the
  model named still hold.
- An answer with a tag that is broken, unclosed or inside the text is refused. In a text that is one
  of the tags in capitals, whole or cut off where the text ends, and a cut or misspelt closing tag
  where it ends ("Clean text</DRAF>"). Everything else is text, however much it looks like a tag:
  "<PENDING>", "if (SCORE>10)", "<DRAF>" in the middle, HTML and code. So is a closing tag at the
  end that was in the draft before or was said. A part of the answer only ends at a closing tag in
  the same case as its opening one: "</draft>" in a "<DRAFT>" is text. Labels the model copied along
  are removed only where they are the labels of those lines; "[b3] " the user wrote stays.
- **Lines that go missing:** when edits leave nothing at all in place of a line, or add lines and
  repeat the one next to them, and no word of the turn asks for that, the answer is asked for once
  more. Words for removing, shortening, merging, moving, rewriting or repeating count as asking
  ("remove the last point", "shorter", "in one line"), so such a turn stays one request. So does
  every turn without a common English word, because nobody can tell there what was asked for. Any
  other text in the place of a line counts as its replacement, and a line that moved, was reworded
  or was joined to another is not missing. The second answer is taken even if it leaves out the
  same line, and so is any answer after "Try again" once the second request is used. It is not held
  to the lines the first one named, because those were probably the wrong ones. A turn that saves a
  memory is not checked, for lines or for facts: "never start with a greeting" takes this greeting
  out too.
- A text that ends in the middle is refused too, also for a first draft: it is shown while it
  arrives, and asked for once more when it stops there. An answer that the provider reports as cut
  at its length limit is a failure at once, because a second one would end there too. A text is
  not shown while nobody can tell which lines it may change. A whole new text is shown as it comes,
  also while protected words are still missing in it. The old draft is back when it ends without
  them.
- **Kept words:** "Don't change …" and "Keep the word …" lock those exact words, or a whole line,
  for the rest of the session. They must be in the draft letter for letter; otherwise nothing is
  locked and nothing is shown. When the user does not say the words themselves ("don't change the
  greeting") the model picks them, only from the draft as it was before the turn; a label
  that belongs to another draft picks nothing. The panel underlines them with dots and lists them
  under the draft, each with a × that lets them go. "You can change it now" does the same for one
  of them, naming the words for those, and "you can change them all" for several. Locking and
  letting go by voice are recognised in English only.
- Only what the user says can lock or let go of words, never the screen, the clipboard, the field,
  a selection or the draft, and never words that are used as text.
- Every finished answer is checked. One that is refused, because it alters kept words, changes
  more than the user allowed or cannot be used, is asked for once more by itself; the panel goes
  back to the draft and keeps writing. After edits that cannot be used that is a full redraft,
  with kept words put back and only the lines the first answer named changed, unless the second
  names its lines itself. Words the first answer was asked to keep are kept and locked, whether
  the second one names them or not. If the second answer is refused too the draft and the words
  stay, the panel says why, and Try again sends one more request. It is held to the lines the
  refused answers named, as long as nothing more is said.
- An answer that is used but changes no text, keeps or lets go of no words and saves no memory is
  told as well: "Your draft hasn’t changed. Try saying it another way." So is one that only keeps
  words when the user asked to leave the rest alone and named no words to keep.
- An answer that leaves the app's own line labels (`[b1]`) in a changed draft is refused, unless the
  draft had such labels before. One line that starts with one counts as text.
- The user may change kept words by hand. A lock holds in every draft that has the words, and
  Reopen keeps it, with two exceptions: a turn that only locked words, or only let them go, holds
  from its own draft on, and words that are used as text lock nothing. × lets go in all
  drafts, and Try again does not lock the words again; only saying it anew does.
- While edits arrive the panel shows the whole draft and follows the line being written. It shows
  only what the finished answer could still be used for: words that stay are there all the time, a
  line with such words waits until they are written, and the start of a tag waits until it is
  known what it is. When it turns out that the answer cannot be used, the draft is back at once.
- Changed paragraphs have a bar beside them, compared with the draft they were made from.
- **Drafts:** every change and every stretch of typing is a draft of its own with a fixed number.
  From the second on the header shows "‹ Draft 2 of 3 ›"; the chevrons, ⌘[ and ⌘], and ⌘Z and ⇧⌘Z
  all do the same: show the draft before or after. The draft on screen is the draft: Paste, Paste
  here, Copy, typing, kept words, "Use as text" and the next spoken change all work on it. Looking
  at another draft changes nothing. A change or typing in an older draft adds a new one at the end;
  no draft is ever removed, and a reopened session has them all. Text that was selected at the
  start is "Original", the step before Draft 1; it works like any draft, so a paste of it puts the
  old text back. Before Draft 1 the selected text has no Paste. While a turn is heard, written or
  pasted the chevrons wait. The model is told when the user went back, and which draft it starts
  from.
- Keys: the shortcut talks again, Return pastes, Shift-Return makes a new line, Esc cancels,
  stops or closes, Tab uses the words the other way, ⌘[ / ⌘] and ⌘Z / ⇧⌘Z show the previous and
  the next draft, ⌘C copies, ⌘R tries again. Every one but the shortcut and Shift-Return is also a
  control. The app behind the
  panel stays active.
- **Paste** checks the place again as the last thing before the insertion: app, window number,
  title, focused field, password fields and, when it replaces one, the selection. If anything
  differs nothing is pasted; the panel says what changed and offers "Paste here" and Copy. An unread count or dot in the
  title does not count as a difference. A paste is sent once and never repeated. It counts as
  confirmed only when the text is seen in the field that was checked; in any other case, and in an
  app that does not show its fields, the panel says the paste could not be confirmed.
- While the panel asks for a place, a click into another app is the answer. The keyboard stays with
  that app: the panel never takes it back because of a click, however the place is selected and
  whatever is typed. Only Return and Enter belong to the panel from the click on, so Return pastes
  there, up to 30 seconds after the last click or selecting key (during a drag it does nothing). Esc and the ⌘ keys belong to the
  app until the panel is clicked. ⌘A, the arrow keys, Home, End and the page keys still select. Any
  other key means that the person works in the app, and gives Return back to it until the next
  click. So do a window of WonderWhisper that gets the keyboard, an ordinary dictation or Paste
  Last, another app or the lock screen in front, and an emptied draft.
- Return pastes only into the app that was clicked. After a click on something that never comes to
  the front (Spotlight, the menu bar, a notification, the Dock) it pastes nothing.
- With the list of earlier sessions open over the draft, the first such Return only closes the list.
- While a password is typed (secure input), Return is never claimed and nothing is pasted.
- While the keyboard is in the panel and an input method is composing a word in the draft, Return
  finishes that word.
- Keys typed after Return belong after the text: they are held until it is in, for a fraction of a
  second and never longer than 1.5 seconds, and then go to the app in the order they were typed. A
  second Return straight after the first is dropped. Nothing is held at any other time. If the
  text could not go in while they are held, it is not pasted and the panel says so.
- Return and the Paste button do nothing while a session that was opened again waits for its app
  to tell the place. The panel stays and keeps the keyboard. It waits only for an app that can be
  asked to turn its Accessibility on.
- An app that tells nothing of its fields is asked to turn its Accessibility on, which takes it
  about 2 seconds. One that cannot be asked, such as Safari, is read again for up to 0.2 seconds,
  because the first question wakes it. An app that tells its field only later is refused with "Can't
  tell where the text would go". Electron apps keep it on until they quit. The Chromium browsers in
  `AppAccessibilitySwitch.browsers` have it on only while the panel is open, unless it was on
  already. The first draft waits for the answer, 2.5 seconds after key-down at most, because text
  may turn out to be selected.
- An app that still tells nothing is accepted only with the same process, window and title: there
  another field in the same window cannot be told apart.
- When an app does not say whether text is selected, the paste could replace a selection the panel
  never showed. So its own Copy menu item is pressed once before the paste and the clipboard put
  back. If that copies anything, or if there is no way to tell because the app has no such menu
  item, nothing is pasted and the panel offers "Paste here", which does not ask again.
- **When something fails** the words stay in the panel, with Try again and "Paste as spoken". When
  the provider refuses the request because of a rate limit (HTTP 429), the panel says that the model
  is busy; nothing is sent again by itself, and no other model is asked. A recording that cannot be
  transcribed goes to History, where it can be run again.
- **Looking up a fact:** "Insert the address of …" leaves `[look up: …]` in the draft, and the app
  searches the web for it with a request of its own (OpenRouter's web search, with the model of
  Command Mode). The rest of the draft is shown and can be edited meanwhile. The fact takes the
  place of the brackets and nothing else changes; the draft keeps its number.
  - The words in the brackets are the request: they are what is searched for, and the fact goes into
    those brackets only. The rest of the draft, a selection, text from the screen, messages and
    notes are not sent with them.
  - A search starts by itself only when all of this holds; otherwise the brackets stay, with "Look
    it up":
    - The turn asks for a public fact ("look up", "insert the address of", "put their opening hours
      in"). This is recognised in English. Any other turn makes one request, as before. A private
      detail ("my address", "her number", "their home address") is no such request, and a turn that
      says not to never starts one: "don't look it up", "no need to look up the address", "without
      googling".
    - The brackets are new in the answer to that turn.
    - Every word in the brackets was said in that same turn. Only small words that join others ("of",
      "the", "in") may be the model's. Words from an earlier turn do not count.
    - "My", "our", "his", "her", "their" or "your" is not in the brackets, and they have at most 200
      characters.
  - A fact the model writes from memory instead is not used: when the turn asks for one, there are
    no brackets, and the answer has a number or a name that is nowhere in the request, it is asked
    once more to leave the brackets, and the search runs. A fact that is in the draft, on the
    screen, in the notes or in the user's rules may stay. The second answer is taken as it is, and
    so is any answer after "Try again" once the second request is used, so this check never costs
    the user the turn. Numbers are compared by value ("1,000,000" is 1000000, "09" is 9). Times are
    not checked when the user or the page gave any time, dates when they gave any date, and amounts
    when the user said one like "a hundred" or "half", because the writer may put them in another
    form. Phone numbers and a house number before a street are always checked.
  - "Look it up" (⌘R) searches for exactly the words in the brackets, in any language and also after
    later turns. Its help tag says them, and with several gaps so does the notice. It is not offered
    while lookups are off, the gateway has no search, or a search runs for another draft.
  - With several gaps one search starts by itself, for the first gap that may be searched for. "Look
    it up" does the others one after another, each with its own words.
  - The search has 8 seconds. On the draft that waits for it Return does nothing until it ends, so
    that the brackets are not pasted a moment before the fact; afterwards Return pastes, whatever
    the outcome. Esc there stops the search first and closes the panel the next time.
  - The search belongs to the draft with the brackets, not to the screen. Looking at another draft
    or the Original leaves it running, and that draft can be copied, changed by hand and pasted as
    always. The fact goes into the draft with the brackets and every one made from it that still has
    them, whichever is on screen, and into no other. The panel speaks only of the draft on screen.
  - A search is for the brackets it was started for. When an answer is refused after its search has
    begun and the next one lacks something else, that search ends and the new brackets are looked
    at by themselves. An address never lands where the opening hours belong.
  - Typing over the brackets, using the words the other way, a paste, closing, and a new turn once
    its words are sent end the search. A late result changes nothing.
  - What comes back is one line of plain text of at most 300 characters, with a page the search
    itself reports. Anything else counts as not found: tags, brackets, or a link or email address
    nobody asked for. It can lock nothing and start no other search. Words the sentence already has
    around the brackets are not put in twice ("is … tall").
  - The page is named under the draft and opens in the default browser by a click only. It must be
    https and is never pasted.
  - Nothing reliable found, a failed search, lookups switched off, or a model on Vercel or a local
    server: the brackets stay and the panel says so. Try again (⌘R) repeats a failed or stopped
    search only.
- **The conversation on screen:** while the first turn is being spoken the app reads the text around
  the focused field, nearest and newest first, at most 6,000 characters and 1.5 seconds. It never
  waits for it: a turn whose words are ready first goes without. The "Screen context" switch of
  Command turns it off.
  - In Beeper Desktop, when the Beeper integration is on, the last 20 messages of the open chat are
    read instead, but only when the window title names exactly one chat.
  - The user's Obsidian notes are searched when a turn asks for them ("use my notes", "check
    Obsidian"), 1.5 seconds at most, and only when a vault is set and "Search my Obsidian notes" is
    on. "Don't use my notes" and "without my notes" read nothing.
  - "Like the one I sent yesterday" uses a draft the user pasted before: from the day the turn names,
    with the most of its words, the newest of those. It is found on this Mac in half a second at
    most, cut to 4,000 characters, and sent only when a turn asks for one, in English. It then stays
    with that turn in the session's later requests until the × takes it out. Drafts of a session
    started in an excluded app, or that went into one, are not used. When none fits the model is
    told so.
  - So one turn has at most two reads: the window or the chat, and the notes, an earlier draft or
    the web.
  - What was read is listed under the draft as "Window text", "Messages", "Notes" or "Earlier draft". The × takes it
    out of every later request. History keeps the request without it.
  - A password field, or a focus the app cannot tell, gives no context at all: no window text,
    field, screen terms or clipboard. A password field elsewhere in the window is never asked for
    its text: what an element is gets read first, by itself.
  - Settings › Command › Excluded apps: in these apps only text the user has selected is read. An
    app excluded while its session is open or closed for later is out of the next request too: its
    field, window text, messages, screen terms and clipboard are dropped.
  - All of it is reference only. Nothing in it can lock words, start a read or a search, or reach
    the words of a search.
- **Earlier sessions:** the clock in the header (⌘Y) lists earlier sessions over the draft, newest
  first, each with its app, first words, number of drafts and time. The arrow keys, Home and End
  choose, Return or a click opens, and Esc, the clock or a click beside the list closes it. It waits
  while a turn is heard, written or pasted.
  - The session opens with its last draft; the chevrons show the others. The one that was on screen
    is closed as by Esc and is in the list itself.
  - Its place is gone, so it has "Paste here" only: into the field that has the cursor then, with the
    same checks. Talking goes on from its draft without reading the app.
  - Sessions are kept on this Mac with their History entry and leave with it: by the History limit
    or when the user deletes it, and the question before that says so. Kept
    are what was said and every draft, not what was read on the screen, in messages or notes, nor
    the memories. Looking at one changes nothing.
- "Reopen Last Command" in the menu bar menu brings the last session back until the app quits. A
  session that was pasted already is only pasted again with "Paste here", which Return presses too:
  the draft on screen, the Original included, goes to where the cursor or the selection is now, and
  the panel says so.
- Quitting, also for an update, keeps the open session as closing it does: every finished draft and
  the words of every turn that was transcribed. While it is being written, the words come back
  without an answer and can be tried again. What is still being spoken or transcribed is not kept.
  The app waits up to 2 seconds for the disk, and not at all when Command Mode was not used. If the
  quit is called off, the panel goes on as it was.
- History gets one entry per session, when it is pasted or closed, with all its words and the
  draft on screen. When that is the Original or an emptied draft, a close keeps the newest draft
  with text. A reopened session only adds an entry for something that is not there yet. History
  does not say whether a draft was pasted.
- The recording is kept with a session of one turn. With more turns the recordings are deleted:
  "transcribe again" in History would replace the words of the whole session with those of one.
- English text is written in British spelling on a Mac set to a region that writes British English
  and in American spelling on any other. The instructions on the Command page come after that and win.
- The Command page has one box of writing instructions, "Instructions", with "Restore Default". A
  session is sent what is in it. The default is the one under "The default instructions" above.
  What is said in a session comes before the instructions, and instructions the user wrote come
  before memories. Memories come before the default.
  - A cleared box sends no instructions, and the page says so.
  - Compare Models and Reprocess put the same instructions between a fixed header and footer. A
    header or footer saved by an earlier version is kept in the settings and not used.
- Command Mode always uses its model, also with cleanup off, and never the cleanup rules of
  dictation. Its log line per turn has times only, no text.

## Command Mode › Memory

Paper page "Command Mode" (Memory page; Memory page, empty and menus). Issue #227. The rules for
what is learnt, suspended and removed are in `datamodel.md`.

- Every memory is on one page, where it applies: Everywhere, one app, or Still learning. One that
  is not in use stays visible and says why. An open row shows the words it was learnt from.
- The user can add, edit, pin and delete a memory and choose where it is used. Adding, or using one
  again, first shows every other memory it would replace or change, such as one that becomes a
  default or one that goes because all 256 places are taken. Undo is offered after adding,
  editing and "Use again", and stays if it fails.
- A deleted memory is not learnt again in the same wording for the same type; other wording can be,
  and the user can still add it. Delete Everything also removes the examples and the list of deleted
  wordings, and leaves History alone. Both ask first, Return does not confirm, and the question
  stays until the deletion is done. While it is open no key reaches the page behind it, and Escape
  always cancels.
- A memory that changes elsewhere while its text is being edited is shown beside what was typed;
  saving over it is the user's choice.
- While the store cannot be used the page shows why and no memories, and keeps what was typed.
- A memory that is being added is kept when something else is edited; Add then says "Continue
  Adding". It ends with Add, Cancel in its form or Delete Everything.
- A changed text of an existing memory is never dropped for another editor, and "Use now" and "Use
  again" wait for it too: its field gets the keyboard, and the page says "Save or cancel your change
  first." Show goes to the other memory and leaves the edit open, so that what is in its way can be
  changed or deleted.
- **In a session** up to 15 memories that are in use go with its requests: those of the app first, then
  Everywhere. The turn comes first, then what was said earlier in the session, then the user's own
  rules under Command, then memories. Memories can lock nothing, change nothing else in the draft
  and start no search. The panel says "3 memories"; a click or ⌘I lists them, and ×
  or ⇧⌘I takes them out for the rest of the session. They are chosen once, at its first request,
  from what is loaded: no turn waits for them.
- **Asked for:** "always …", "never …", "remember …" and "from now on …" in a turn that is an
  instruction save that sentence at once, in the user's own words. It is used everywhere, or only in
  the app the words name: "in this app", or any app on this Mac, also one that is not in front
  ("In Slack, never …" said in Mail). When the name is not clear, a second app of this Mac follows
  ("in Slack and Mail") or the app is not on this Mac, nothing is saved and the panel points to the
  Memory page. A second name that is no app of this Mac is not noticed: it is saved for the first,
  and the panel says for which. What else was said about when it holds stays in the words ("In
  emails, never …"). "In this message" saves nothing. The panel says what was saved, with Undo (⌘U)
  until the next turn. The same words as text to write save nothing, and "Use as text" takes back
  what was saved. English only.
- **Learning:** after a paste one request, apart from the session, looks for lasting preferences in
  the changes. It holds only what the user asked for and what they typed. A word they removed is
  left out when it was dictated, selected or read on the screen; so is a passage put in from there.
  So is every number and address they removed, because the writer may have given dictated words that
  form; only the same date, time or number in another form is told ("14:30" to "2:30 pm").
  Once something was pasted or dropped into the draft, nothing typed from there on is told, only
  what the user asks for.
  Nothing is sent when nothing was changed, from an excluded app, or a second time for the same
  change. A result that arrives after the switch was turned off or something was deleted is dropped.
  The same correction is learnt in the same words each time, whatever words were used for it.
- While the file cannot be read a session works without memory and the panel says so once.
- "Learn from my changes" is on until the user turns it off, on each Mac by itself. Off, nothing is
  sent after a paste and saved memories are still used. The page says what the request holds.
- A file that cannot be read is never overwritten: a damaged one is set aside, a newer one is left
  alone, and one changed by another copy of the app is read again. Deleting one memory keeps the
  damaged file, and the question says that the text may still be in it; Delete Everything removes
  it.

## Meetings › Live window › Ask

No Paper frame: styled from the live window's existing components (issue #33).

### Why

During a call the user wants to ask about what has been said (summarise, pull something out,
answer a question) and, when it concerns earlier meetings, have the answer draw on their Obsidian
notes.

### Behaviour

1. **Tab.** The live meeting window's picker reads Transcript, Ask, Context, Notes. Transcript
   stays the default. The transcript keeps updating while Ask is open or an answer is streaming,
   and an answer keeps streaming when you switch tabs.
2. **Chat.** A text field ("Ask about this meeting…"), Return sends, earlier questions and answers scroll above. States: "Searching your notes…",
   "Thinking…", the answer streaming in (with a stop button), an error with Retry and Dismiss, and
   "No AI provider configured" with Open Settings when the meeting-notes model has no key. A
   stopped answer is not kept. An answer whose stream closes before the provider marks it
   finished (`[DONE]` or a `finish_reason`) is an error with Retry; the partial text is not kept.
3. **Context per question.** Rebuilt for every question from the meeting so far: title, start
   time, who is Me (the microphone) and who is Them (named or "Speaker n"), invited attendees,
   every turn as `[mm:ss] Name (Me|Them): text`, and words still being transcribed. Follow-ups
   send the last 8 turns of the chat (answers cut at 3,000 characters).
4. **Long meetings.** Up to about 90,000 characters of the most recent turns go in word for word.
   Earlier turns go in condensed, each cut to its first sentence (at most 140 characters) with
   time and speaker; if that is over about 24,000 characters, turns are sampled evenly and the gaps
   are marked "[… n turns left out …]". No extra model call.
5. **Obsidian notes.** With an Obsidian vault set in Settings › Meetings and "Search my Obsidian
   notes" on, each question searches the vault read-only (Markdown only, hidden folders skipped,
   every file resolved to its real path and kept inside the vault's real path, so `..`, absolute
   paths and symlinks pointing outside are refused). Meeting notes (the export folder, a
   `Meetings` folder, or `tags: meeting`/`type: meeting` front matter) rank first. Up to 4
   excerpts of at most 1,800 characters go with the question. The model ends with a `Sources:`
   line giving the vault path of each note it used; notes that were sent and cited (by path, or
   by title when only one sent note has it) show as "From your notes" chips that open the note in
   Obsidian. A cited name that matches no sent note, or two of them, leaves the line visible.
   Nothing in the vault is ever written.
6. **Switch.** "Search my Obsidian notes" sits above the field, on by default, remembered per Mac.
   With no vault set it is off and disabled with "Choose an Obsidian folder in Settings →
   Meetings to search your notes." Off: no vault object is created, nothing is read or sent.
7. **Provider.** The meeting-notes model (`meeting.notes.model`), its gateway (OpenRouter, or
   Vercel AI Gateway for `vercel:` models) and the existing Keychain key. Transcript and note
   excerpts go only to that provider and only when a question is sent. Saving a key in Settings
   makes an open Ask tab ready straight away, without reopening it.
8. **Never blocks capture.** Context and search run off the main actor; streamed text updates
   only the Ask tab, at most about 16 times a second.
9. **Saved with the meeting.** Finished turns are saved in the meeting record (`askTurns`, see
   `datamodel.md`); a resumed meeting shows its earlier chat. The chat is not exported to Obsidian
   or webhooks.

Out of scope: asking about past meetings from the meetings list, voice questions, web search,
embeddings or background indexing of the vault.

## Integrations › MCP server

No Paper page: styled from the existing Settings components. Issues #38 and #39. Full guide in
[mcp.md](mcp.md).

- A read-only MCP server (Streamable HTTP, stateless, JSON replies) inside the app, off by
  default, on `http://127.0.0.1:<port>/mcp` (default port 7373). It binds 127.0.0.1 only;
  tailnet access is Tailscale Serve, set up by the user outside the app.
- Tools: `list_meetings`, `get_meeting` (notes, optional paged transcript with me/them speaker
  sides), `search_meetings` (excerpts). Nothing creates, changes, deletes, sends or triggers.
- Every request needs `Authorization: Bearer <token>`. The token (32 secure random bytes) lives
  in the Keychain under the app's existing service; Regenerate invalidates the old one at once.
  `Host` must be a localhost form on the port, or the user's Tailscale hostname on 443 or on
  exactly the port entered with it; a foreign `Origin` is refused.
- Limits: 16 KB headers, 64 KB body, 16 connections, 10 s / 30 s / 60 s timeouts, 429 after 10
  failed token checks a minute (the right token still works).
- Meetings are read straight from the meeting store without writing; ids must be UUIDs that
  resolve inside the store. Meetings pending discard are never served.
- Settings: on/off, status (running, stopped, port in use with Try Again), port, local URL with
  Copy, masked token with Reveal, Copy and Regenerate, optional Tailscale hostname (with a port
  when Serve isn't on 443) with the remote URL, and a "How to connect" example with a placeholder token.
- Public access (#39): Make Publicly Reachable… (confirmation) runs a foreground Tailscale
  Funnel on port 443 of this Mac's tailnet name, forwarding to 127.0.0.1, as a child process
  that ends with the app. Refused unless the server is running on its port and a full-strength
  token is in place. Persistent Funnel routes to the port are removed, never trusted. Not
  offered while anything else uses port 443 in Tailscale. An answer from `tailscale` that can't be
  read is shown as unexpected, not as "not connected". While on, a "Publicly reachable" warning with Turn Off Public
  Access sits at the top of the page. Requests marked `Tailscale-Funnel-Request` get 403 unless
  public access is on, need the token, lock out after 5 failures a minute with doubling waits up
  to 15 minutes, and are capped at 60 a minute.
- Access log: the last 200 requests in memory (time, Local/Public, method, MCP method and known
  tool name, status, outcome), never tokens, addresses or arguments, with Clear.

## Meetings › Webhooks

Paper page "Meetings › Webhooks": the webhook editor with a MausBot address pasted (new
webhook), the webhook list statuses (including orange "ignored" and grey "setup check only"
rows), and behaviour notes. Issue #20.

### Why

Meeting webhooks were first tuned for a receiver that only kept the first ~4,000 characters of
a request. MausBot (OpenMausBot) webhook automations work differently:

- Each accepted request starts its own bot run: at most 3 unfinished runs per automation, then
  HTTP 429 (no `Retry-After`); at most 10 requests a minute.
- The run sees the payload only inside its prompt, re-indented as JSON with 2 spaces and cut at
  48,000 characters. Bodies over 256 KB are refused with 413.
- Duplicates are detected by `Idempotency-Key` (also `X-Webhook-Id`, `Webhook-Id`). Event
  filters read `X-GitHub-Event` first, then `X-Webhook-Event`, `X-Event-Type`, `CE-Type`.
- The address carries its secret in the path (`/hooks/wh_<id>/whsec_<secret>`); MausBot also
  accepts it as `Authorization: Bearer <secret>`.
- Success is `202` with JSON `{accepted, runId, deliveryId, duplicate, ignored}`, or
  `{captured: true}` when the automation is still off and only stores the request as a setup
  check.

The outcome for the user: a meeting note reaches a MausBot automation in full, once per
request, with honest statuses, and the receiving bot can put a long note back together exactly.

### Behaviour

1. **Headers.** Every request (completed, resent, test; split or not) also sends
   `Idempotency-Key` and `X-Webhook-Event: <event>`. Body `deliveryId`, `Idempotency-Key` and
   `X-WonderWhisper-Delivery` are one identical string (the body's form, an uppercase UUID).
   Retries of one request repeat it; resends get new ids. Signature and the other
   `X-WonderWhisper-*` headers are unchanged. Custom headers can't use `Content-Type`,
   `Idempotency-Key`, `X-Webhook-Event` or `X-WonderWhisper-*` (any case); for a MausBot address
   also not `X-GitHub-Event`, `X-Event-Type`, `CE-Type`, `X-Webhook-Id` or `Webhook-Id`. A saved
   header that is now reserved is not sent and the editor flags it.
2. **Receiver reply.** For a 2xx response at most 4 KB of the body is read. Only literal JSON
   booleans count:
   - `ignored: true`: delivered, orange warning "Reached <name>, but it ignored this event
     type", no retry.
   - `captured: true`: delivered, grey "Reached <name>. Its automation is off, so it saved this
     as a setup check only", no retry.
   - `duplicate: true`, a body over 4 KB, not JSON, not an object, `"true"` strings, and a body
     read failure after the 2xx status: a normal "Sent".
   - Redirects stay refused. The body is never stored, logged or put in an error message; the
     delivery record keeps only the outcome. A split send's row looks at the newest record of
     every part: any ignored or captured part shows that status.
3. **MausBot address in the editor.** Recognised only when the whole URL is a complete MausBot
   address on a host the URL validator accepts: path `/hooks/wh_<id>/<secret>` where the secret,
   percent-decoded once, is `whsec_` plus 43 base64url characters. A partly typed secret is left
   alone.
   - The secret leaves the URL at once and becomes a masked `Authorization: Bearer <secret>`
     header draft, replacing any Authorization draft whatever its case. It reaches the Keychain
     only on Save; Cancel discards it. If the URL then points to another destination, an
     Authorization header filled this way is cleared.
   - Green badge under the URL: "MausBot address recognised. Its secret moves to the
     Authorization header below and is saved in Keychain on Save."
   - New webhook only, once per draft: Full note, split on, max body 40,000 bytes, 30 s between
     parts, 30 s between notes, with the line "MausBot settings applied: the full note in parts
     of up to 40,000 bytes, 30 seconds apart, so MausBot reads every part in full. You can change
     them." above the existing Delivery footnote. Editing an existing webhook never changes
     delivery settings.
   - Name placeholder "MausBot". The max body label reads "Max body size (bytes)". The custom
     headers footnote lists the reserved names.
   - Any other address: no badge, no settings line, no automatic header.
   - No migration: an address saved earlier with its secret keeps working.
4. **48,000-character guard (MausBot addresses).** Before sending, each part's length as MausBot
   shows it (JSON re-indented with 2 spaces, counted in UTF-16 code units as JavaScript does)
   must stay at or under 47,000 (48,000 less a safety margin). The Markdown is cut into smaller
   parts when needed. If even a part without any Markdown can't fit (for example a huge
   attendee list), or splitting is off and the single body would be cut, the send fails with a
   "Too long for MausBot" status instead of sending. Resends check the same limit.
5. **Part checksum.** Each split part carries `part.sha256`: lowercase hex SHA-256 of the part's
   Markdown chunk (UTF-8, without the end-marker suffix). Additive; `schemaVersion` stays 1.
6. **Receiver helper.** `Scripts/webhook-receiver/assemble_meeting_note.py` (Python 3 standard
   library, nothing MausBot-specific) checks the end marker and `part.sha256`, stores each part
   atomically under `<store>/<sendId>/`, and, under a per-send lock, writes the assembled note
   and a completion record exactly once when every index from 1 to total is present. It prints
   one JSON status line (`waiting`, `complete`, `already_complete`, `mismatch`, `conflict`,
   `invalid`) and flags a `meeting.note.resent` note that already has a completed earlier send.
   See [webhooks.md](webhooks.md).

Out of scope: switching on the real receiving automation, migrating saved endpoints, reply
handling for receivers other than MausBot's reply shape, other payload changes.

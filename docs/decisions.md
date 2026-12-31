# Decisions

Product and technical decisions, newest first, with what they rule out. The behaviour itself is
in [spec.md](spec.md).

## 2026-12-31: TinyASR as an on-device engine with live text (issue #275)

| Choice | Rejected | Why |
|---|---|---|
| The library is checked in, built by a script from one commit, and can be rebuilt to the same bytes | Build it with Rust in every app build; a download at build time | CI, releases and other people's Macs need no Rust and no network for it. |
| Only its C functions are visible, and Rust's standard library is built to abort | Link Rust's ordinary library | FluidAudio brings a Rust library as well. The two runtimes clash by name, and an app can hold only three unwind handlers. |
| The dictation language decides the pack | A list of 16 packs in the model menu | A pack is only a set of languages. The user has already said which one they speak. |
| Auto-detect means English | Upstream's language detector (`tinylid`) | It needs a few seconds of speech, so live text would wait or start in the wrong language. The model can't change language half-way. |
| Packs are deleted in Settings | Only shown in Finder, as for the other models | Changing the language leaves packs behind. |
| Speech without words is decoded once more on its own | Take the library's text as it is | The model leaves out a whole, well-heard sentence now and then (6 of 24 synthetic clips, before this). Of 180 real recordings none had one, and none was decoded again without need. |
| "..." at the very end is removed | Keep it | The library adds it to speech it takes for unfinished, even to "Yes". |
| Screen terms go to this engine only | To every engine that takes terms | What is on screen is never part of a request to a speech service. |
| Its own live text, not the segments of issue #241 | Cut at pauses like Cohere Nano | It decodes while the user speaks already, and is done 0.1 to 0.3 s after the stop. |

## 2026-12-29: The private model gets the prompt every model gets (issue #250)

| Choice | Rejected | Why |
|---|---|---|
| The same Header, Rules, Footer and message as for a cloud, Ollama or LM Studio model, from the same code | A prompt of its own, with example turns, a short version of the default rules, a line about the language and spoken times written as digits | Owner's decision. What the user sees and edits in Settings is what the model is told. |

## 2026-12-29: MCP over private Tailscale Serve on any one port (issue #258)

| Choice | Rejected | Why |
|---|---|---|
| The port is typed with the hostname, and only that port is accepted | Accept the name on every port; read the port from Serve's settings | One place to fill in, and the check stays exact. A port read from Serve could change without the user knowing. |
| Set `TAILSCALE_BE_CLI=1` for every `tailscale` command | Prefer a Homebrew install, or talk to Tailscale's local API | It is how the Mac app's own binary is told to be the command line, and most people have only that one. |
| An answer that can't be read is "unexpected", and nothing is concluded from it | "Not connected", or "no public route" | The first sent users to the wrong place; the second could let go of a port that a public route still reaches. |
| Public access stays on port 443, and isn't offered while that is in use | Offer Funnel's other ports | Cloud agents accept only 443. The app never replaces a route it didn't make. |

## 2026-12-29: Private clean-up with a model inside the app (issue #250)

This takes back the decision of 2026-12-08 (issue #94) not to include a model.

| Choice | Rejected | Why |
|---|---|---|
| One model, Gemma 4 E4B in a 3.2 GB build | Smaller models, or a choice of several | Smaller ones ignored custom instructions too often. With the prompt it had then, 70 of 80 instruction texts were right and kept their meaning; with the shared one, 42. |
| One request that cleans up and follows the instructions | Clean up first, then apply the instructions | Two requests take twice as long. |
| Downloaded by the user, pinned to one commit and checked file by file | In the app itself; the newest version | The app stays small, and what runs is what was tested. |
| The transcript is pasted when anything fails | Fall back to a cloud model or local server | Who chooses this wants nothing to leave the Mac. |
| No cloud engine for the recording either, once the speech model is on the Mac | Keep the Groq fallback of Qwen | The audio says as much as the text. |
| Words guessed ahead from the dictation, six at a time | One word at a time | The text is the same, and 89 words took 0.8 s instead of 1.5 s (M4 Pro, synthetic text, the prompt of then; 1.1 s with the shared one). |
| The prompt is read when the recording starts, and what stays the same is kept for the next one | Read it all after the key is released | Most of it is the same from one dictation to the next. |
| A cap of 512 MB on the memory MLX keeps for reuse | MLX's own limit | Without one the app grew to 9 GB. |
| Currency and checks of the answer in code | Ask the model | A small model gets them wrong too often. |
| Not for Macs under 16 GB | Offer it with a warning | It takes 4 GB beside the speech model and the user's apps. |
| Command Mode keeps its own model | Follow dictation, as with a local server | It was tested for cleaning up, not for writing. Owner's decision. |
| Stored as `local:wonderwhisper-builtin/…` | A prefix of its own | An earlier version of the app tries the server on this Mac with it, and never a cloud service. |

## 2026-12-28: One default text for Dictation and Command, one box for Command (issue #248)

| Choice | Rejected | Why |
|---|---|---|
| One box, sent to a session as it is | Header, Rules and Footer | Since sessions, only edited rules were sent. The page showed three texts that did nothing. |
| A default text in the box | An empty box with a hint | A new user gets well-structured drafts at once, and can see and change what asks for them. |
| A cleared box sends nothing | Going back to the default | An empty box is a choice, and the default is one click away. |
| Replace saved rules only when they are exactly an earlier default | Offer the new text to everybody | What somebody wrote is theirs. |
| The same default text for Dictation and Command | One for each | It was written for both, and one text is easier to know and to change. |
| What only dictation needs is in its footer: language, spoken commands, corrections, mentions | Adding it to the text; keeping the long rules | Without these 4 lines the text translated German, wrote out "scratch that", kept corrections and missed mentions. A fifth, for short chat messages, changed nothing. |
| The spelling is part of the text, from the region of the Mac | A setting | It is one word that anybody can see and change. |
| American spelling, except in regions that write British English | British everywhere but in the United States | A public app needs one fallback, and software usually falls back to American. |
| An update keeps the spelling a saved default had | Following the region then too | Text that suddenly changes its spelling looks like a fault. |
| The earlier dictation rules stay as a template, and picking it is a choice that later updates respect | Removing it | Who liked them gets them back with one click. |
| Memories come before the default and after rules the user wrote | The same order for both | The user asked for a memory. Nobody asked for the default. |
| A fixed header and footer for Compare Models and Reprocess | Using what an earlier version saved | They still send one request without a session. A saved text that no page shows would steer them unseen. |

## 2026-12-28: No wait for a key that was not used for a minute (issue #246)

| Choice | Rejected | Why |
|---|---|---|
| A dictation that will be cleaned up through OpenRouter uses the key once at its start (`GET /api/v1/key`), unless it was answered in the last 50 s | Only open the connection | After 60 s without a request, the first byte came 307 ms after the provider was ready instead of 70 ms, in 24 of 24 dictations and on an open connection. The `GET` took that away in 5 of 5 tries, a `HEAD` without the key in none. Each answer starts a new minute. |
| Once more at the stop when the last answer is over 50 s old | A timer that keeps the key in use | A long recording outlasts its first one. The `GET` takes about 0.3 s, which the release tail and the transcript cover. The cleanup never waits for it, and nothing is sent while nobody dictates. |
| Only the key is sent, only to OpenRouter's own address, and a redirect is not followed. What comes back is not read | Ask for something useful on the way | The answer holds account data the app does not need. |
| A cleanup that leaves with a cold key gets its second request 0.3 s later | 550 ms always | All 20 dictations after a pause sent a second request, and none of them answered first. The slowest began after 0.82 s. |
| A first request that fails for a passing reason after the usual time and before the later one brings the second forward at once. When the timeout would come before the later time, the usual one holds | Only wait longer | The longer wait would otherwise lose a second request that used to be on its way, and the transcript would be pasted as spoken. |
| The time of such an answer counts for nothing. A lost race counts without those 0.3 s, and silence and being passed over count in full | Take 0.3 s off every answer | The key's share varied from 0.25 to 0.5 s, so what is left would say little. A provider that does not answer has still failed. |
| The second request's time grows by 0.2 ms a word, half a second at most | A larger step for long texts | Long texts were not the reason for the second requests. The dictations of 150 to 280 words all came more than a minute after the last request. The provider's own time grew by 0.04 ms a word, the whole wait by 0.2 at most. Nothing over 280 words was measured. |

## 2026-12-28: Transcribing while recording, and working through the release tail (issue #241)

| Choice | Rejected | Why |
|---|---|---|
| Cut the recording into segments that never overlap, at pauses | Overlapping windows merged by their words | A merge can drop or repeat words. With nothing overlapping there is nothing to merge. |
| A pause of 500 ms after 8 s, else the quietest 100 ms by 28 s | Shorter segments | Each cut takes context from the engine. 28 s stays inside its 35 s window with the release tail added. |
| A pause counts only after something was clearly louder | The noise floor alone | When the user talks from the first sample the floor is the voice, and steady sound looked like a pause. |
| Any doubt transcribes the whole file | Repairing the one segment | The whole file is the known result. It costs time, never words. |
| No segments for an automatic or unknown language, Japanese or Chinese | Letting each segment detect its own | A short piece can be taken for another language than the whole. |
| Work starts once 60 ms captured after the stop are quiet | Decoding at the stop itself, or on quiet from before it | A pause before the stop says nothing about what comes after, and nothing may leave the Mac on it. |
| No early work when that quiet starts later than 60 ms after the stop | Starting whenever it gets quiet | A decode that starts late cannot pay off, and one runs at a time, so a miss would only cost time. |
| Early work needs a proven room: 200 ms in a row at -45 dBFS or less, 20 dB below 100 ms of voice, and nothing much quieter anywhere | The release tail's noise floor | Without a pause the floor is the voice itself, and a soft word looked like the room. A lost hit is cheap, a lost word is not. |
| An early transcript counts only if every sample after it is within 3 dB of that room and 4 dB of the lowest noise floor | Within the tail's 6 dB, or -40 dBFS; 3 dB of the floor | A soft "s" can be 5 dB above a noisy room, and one louder frame can lift the room by 3 dB. The floor is about 2.5 dB below an ordinary room, so 3 dB from it turned away over half of the made-up dictations. |
| Audio without a capture time after the stop rules out early work | Leaving it out | The quiet on both sides of it looked like one stretch. |
| The second press of a toggle is the end of the dictation, as a release is | Waiting for the key to come up | That press already ends the recording. |
| No segments for Command Mode, conversations and transcription-only recordings | Cutting them and not using it | They keep the path they had. |
| A silent segment is "not decoded", and a recording with no other text is transcribed whole | An empty text | The gate judges the whole recording, and a part it would reject can be speech once the rest is known. |
| One decode at a time inside the engine | One at a time inside a dictation | After Escape the next dictation started its decode beside the old one. |
| An early answer counts only for a request whose text and settings have the same bytes | Comparing the transcripts; comparing the provider order too | Screen terms, settings or the model can change during the tail as well. The measured order follows recent answers and says nothing about the request. |
| A cleanup counts in the provider ranking, first-token budget and hedge count once it is used | Counting every answer, or how long a cancelled one had waited | Being thrown away is not slowness. |
| The early request waits for one of the gate's own complete windows that is 1 dB louder than it asks | Running the gate on part of the recording | The gate can pass or reject soft speech only on the whole recording, and a rejected clip must never leave the Mac. |
| `asrMs` and `llmMs` are what was waited for; early work has its own fields | The full duration of each | The stages must still add up to the total. |
| Noise floor = the second quietest frame once a room is shown, else the quietest | The quietest single frame (2026-12-08); an average of 5 adjoining frames | One stray dip put the floor far below the room, and room noise then held the tail to its 600 ms cap. An average has the voice in it when there is little room to hear, and the tail then ended in the middle of a word. Two low frames can be all the room there is between words. |
| If the last 30 s show a room and a voice on their own, the tail's floor is the louder of their quietest frame and the whole recording's floor; else it is the latter | Always the whole recording; always 30 s; the second quietest frame of the 30 s | A room that got louder ran every tail to its cap. A voice without a break for 30 s became the floor itself, and so did a soft last word after it. |

This replaces "Speculative cleanup is measured, not run" (2026-12-10) for engines with segments.
Streaming engines still only measure.

## 2026-12-28: A fast, steady provider for the cleanup of a dictation (issue #242)

| Choice | Rejected | Why |
|---|---|---|
| A measured model has a short list of its quickest providers, sent as `provider.order` | OpenRouter's `sort: latency` | The sort drew 14 different offers in 168 requests. Whole answers took 558 ms at the median and 1,105 at the 90th percentile. |
| DeepSeek V4.1 Flash 1214 starts with Morph, Particle AI and Wafer, each in its fast tier | Fireworks ultrafast first; the bare provider names | 449, 486 and 512 ms at the median, 695, 862 and 794 at the 90th percentile, 120 made-up dictations each, with the same text quality. A bare name is a provider's slower standard offer. One night's 26 minutes: to be checked again in the daytime. |
| The order changes with what this Mac saw lately: the last 4 results of each provider, halved every 20 minutes, against the measured time | A list that never changes | The gateway moves on when a provider fails, not when it is slow. Fireworks was the quickest and ten minutes later took more than twice as long, once 38.9 s. |
| Results are compared by their weighted median, and an earlier provider keeps its place until another is over 25% quicker | The mean; always the quickest one | One stall must not turn the order over, and small differences would change the provider, and lose its prompt cache, every time. A provider that turned slow is left after 2 or 3 slow answers and tried again later. |
| A result is a time for a typical answer with a weight, whatever it came from | Only finished cleanups | Another sign of a provider's speed can be added without a change to the ordering. |
| A lost race, silence and being passed over count against the provider that was asked | Count answers only | The slowest requests are the ones that never give an answer of their own. |
| The time this Mac took to read an answer that had arrived is left out of a result | Count what the user waited | A busy Mac would push the quickest provider down. |
| No test request to find the quickest provider while the user speaks | Send one to each provider | Over 89 rounds its time said nothing about the next request (rank correlation -0.16 to 0.27), and choosing by it gave 487 / 849 ms (median / 90th percentile) against 467 / 608 for Morph first. |
| Results are kept in memory | On disk | They are worth nothing after an hour. |
| Fallbacks stay on for the list | `provider.only` | A provider that is down or gone is passed over, so an old list never costs a dictation. |
| A list belongs to one exact revision. The `~…-latest` alias has the list of the revision it stood for when it was measured | Lists for a model family | Another revision runs on other machines. When the alias moves on, the list still only orders, and is to be measured again. |
| No other model has a list yet | Lists from the first pass | It had 9 answers per provider, too few to rank them. |
| The list is for Auto and Latency at any length. An explicit Throughput keeps its sort, and a model without a list is asked for as before | Replace every routing | Throughput is the user's own choice. The listed providers are the quickest for long dictations too. |
| A list the gateway refuses (400, 403, 404 before any token) is dropped until the app is opened again, and the same dictation is sent as before | Fail; remember for good | An account can forbid a fast tier, and OpenRouter then refuses the whole request. |
| The first request's refusal is remembered when the second one fails later without any text, and the dictation is sent once more without the list | Go by the last failure | The refusal says that the plain request would work. Otherwise the raw transcript was pasted for nothing. |
| A stall counts against the provider that stalled | Always the first one | The second one may have won and then broken off. |
| With a list, the second request goes to another provider after 550 ms without a first token (later for a long text or a cold key, issue #246) | A delay measured from past answers; the same request again; two requests every time | A measured delay grows with the slowness it is there for. The same request often meets the same slow provider. Two every time gained under 30 ms for twice the price. There is still one at most, and `[LLMHedge]` counts them. |
| A provider the user chooses is the only one (`provider.only`), for the second request, Reprocess, Compare Models and Beeper cleanup too. When it fails, the raw transcript is pasted | Prefer it and fall back to another | Whoever picks one provider may do so for where the text goes, and a dictation must not leave for another company unasked and unseen. Automatic is there for whoever wants the text cleaned up above all. The dictation itself is never lost. |
| With a chosen provider the request carries `service_tier: default` | Leave the tier open | A bare name can stand for flex and priority offers too. A tier named in the choice wins: 24 of 24 real requests to fast tiers with the field were served in that tier, at its price and no slower. The measured list names its tiers and is sent as it was measured, without this field. |
| The choice is kept per model and per Mac | One choice for all models; sync it | The names differ from model to model, and which model is used stays on each Mac. |
| Settings says "Automatic", not "fastest", and shows prices in the menu only | "Automatic (fastest)"; the price in the closed control | For most models OpenRouter chooses. Two prices without the hint that names them say nothing. |
| A chosen provider that is gone stays selected and Settings says so | Go back to automatic | The text would go somewhere else without being asked. |
| `[LLMNet]` names the provider, reduced to letters, digits, `-`, `.` and `_`, 40 at most | Log what the gateway sends | The field comes from outside and must not carry anything else into the log. |
| `[LLMNet]` says how long the first text and the end had been on this Mac before they were read. The arrival is what URLSession reports of the task (`countOfBytesReceived`, the metrics' response end) | Only the times our code read them; a stream reader of our own | With Swift's task threads blocked for a second, an answer that arrived at 312 ms was read at 1,007 ms and looked like a slow provider. The reports kept the right time. The reader itself is as quick as another client's, so it stays. |
| URLSession's reports are followed until the request's metrics arrive or its reader stops, and never after | Until the reader stops | A request cancelled while it opens can be closed before its task exists, and a watched task must not outlive its watcher. |
| Text held back behind an unread part counts from that part's arrival | Its own arrival | URLSession hands over the next part only when the last one has been read, so its own arrival looks like no delay at all. The number can be a little high, but a delay of ours is never hidden. |
| Reasoning stays off with `effort: none` | Another way to turn it off | No DeepSeek provider wrote a reasoning token in 2,331 answers. |
| The default header and footer stay as they are | Two shorter versions | They saved no time that could be measured, and missed names and @mentions more often (9 of 40 mentions, now none). |
| The answer is still taken at `finish_reason`, never at `</OUTPUT>` | Stop at the closing tag | The finish came 0.2 ms after the last text at the median and 17 ms at the 90th percentile (2,731 answers). A dictation can contain the tag, and a cut-off answer would look complete. |
| No `session_id` | Send one, to stay with a provider that has the prompt cached | OpenRouter does not use it with `provider.order`. |

## 2026-12-27: Command Mode uses memory and earlier sessions (issue #227)

| Choice | Rejected | Why |
|---|---|---|
| Memories are chosen once a session, from what is loaded | Choose for each turn; wait for the file | The start of the messages stays the same, so the model's cache works, and no turn waits. |
| "Always …" is recognised in the user's words, and the answer to the same turn says whether they were text | A request of its own; the model's word alone | It costs no time, text on the screen can save nothing, and dictated sentences are not saved. |
| What is saved are the user's own words | The model's wording of them | The user reads back what they said, and Undo needs no explaining. |
| A memory asked for is used everywhere unless the words name the app | In this app only | "Always sign off with Sam" says nothing of an app. The panel says where it is used, with Undo. |
| An app that is named but not clear saves nothing, and the panel says so | Save it everywhere; ask | "In Slack, never use full stops" would change every app. A question would stand in the way of the draft. |
| Learnt preferences with a few values have one fixed wording, in the prompt and again in Swift | Trust the prompt; compare meanings with a model | The store counts equal words. "Be concise" and "Make it shorter" have to be the same, at no cost, and the app cannot rely on a model for it. |
| What the user said is not reworded, even when it is one of those values | The fixed wording for all | They read back their own words. Only its topic comes from the list. |
| The learning request leaves out removed words that came from elsewhere, and all of them for a session from an earlier day | Send the edit as it is | A removed word can be from the dictation or the screen, and the page promises that neither is sent. |
| A mixed turn is no evidence for learning | Send it whole | Its words are partly text. |
| The topic is found in the preference from a fixed list | Take the model's topic | A topic decides which memory is replaced and which examples count together. |
| Sessions are files of their own beside the History entry | Put them into the entry; a store of their own | Entries are synced and read at launch, and would grow. A store of its own would need rules for deleting that have to match those of History. |
| A session leaves with any of its entries that the user deletes | Only with the last one | The words of that entry are in the session. |
| An earlier session is only pasted with "Paste here" | Look for its old window | The old place can look the same and be another conversation. |
| An earlier draft needs words such as "like the one I sent" | Any mention of a sent message | "Did you get the email I sent yesterday?" is text to write. |

## 2026-12-27: The keyboard after a click in another app (Command Mode, issue #236)

| Choice | Rejected | Why |
|---|---|---|
| The panel never takes the keyboard back because of a click | 150 ms after each click; once the double-click time has passed | The first took it from whoever typed right after a click: of 6 letters 3 to 5 went into the draft. The second needs to see the keys, and while a password is typed the system shows them to nobody: the rest of the password would have gone into the draft. |
| Only Return and Enter are claimed, as a system shortcut, from the click on | Let the app have them; an event tap | A Return after the click would put a new line into the app. A shortcut catches only the keys it names, a tap sees them all. |
| The claim ends with the first sign that Return is meant for something else, and with secure input | Keep it until the paste | A Return in another app, a form or a dictation would paste the draft there. |
| The claim also ends 30 seconds after the last click or selecting key, sleep included | No limit; listen for sleep, lock, Spaces and user switches | Not everything shows, and a list of notifications is never complete. A Return much later is hardly meant for the panel. |
| Return pastes only while the app whose window was clicked is in front; if that app is not known, nothing is claimed | Take the app that is in front | After a click on Spotlight or a menu bar item, the draft would go to the app behind it. |
| Esc and the ⌘ keys go to the app until the panel is clicked | Claim them too | They mean something in every app. |

## 2026-12-27: The Memory page (issue #227)

| Choice | Rejected | Why |
|---|---|---|
| One store for the app, opened 5 seconds after launch or when somebody first asks | Open it at launch; one store per user of it | Launch and the first dictation wait for nothing. A second store makes the first one stale at its next save. |
| "Use now" and "Use again" say the memory again under its own ID | A new store change that only sets the status | The store stays as reviewed. The memory keeps its pin and can be undone; it loses its examples, because it is now something the user asked for. |
| The question before a deletion is a card in the page, and Return does nothing | A system alert | It is the Paper design, and an alert confirms with Return. |
| A topic is optional when a memory is added; without one it is about its own text | Require it | Most people have no topic in mind. The form still shows what a chosen topic would replace. |
| Changes from the page wait for each other | Ignore a press while another change is saved | A confirmed deletion must never be lost, and the store saves in order anyway. |
| The preview applies the change to a copy and compares | List the rows with the same topic and place | Adding can also turn a memory learnt in one app into a default, or end an exception. |
| Deleting one memory keeps a damaged file that was set aside, and the question says so | Remove it with every deletion, for privacy | It can be the only copy of other memories. Delete Everything removes it. |
| What was typed for a new memory waits while another one is edited, behind "Continue Adding" | Ask before leaving it | Nothing is lost and nobody has to answer a question. |
| Outlines around controls ignore clicks (`surfaceOutline`) | A thin border as an overlay | On macOS 26 such a border takes every click inside it at some heights. Undo and Dismiss were dead there, but not on macOS 27, where the tests run. |
| No memories are shown while the store cannot be used | Show them without their controls | The banner says that none is used, and nothing done to them could be saved. |
| The learning switch stays on each Mac | Sync it | Memories are not synced either, and turning off a request must not depend on iCloud. |

## 2026-12-27: Command Mode's default model (issue #226)

| Choice | Rejected | Why |
|---|---|---|
| Default `openai/gpt-6.2-sol` with reasoning low | Stay with `moonshotai/kimi-k3.2-flash` | In runs with real models Sol had 96 of 96 turns with edits right, Kimi 82 of 90 in the last run it could finish. The draft was ready after 0.93 s against 0.80 s (medians). OpenRouter lists four companies that serve Sol and one that serves Kimi: in the second run 133 of Kimi's 162 requests were refused with HTTP 429, and nothing could take over. Sol costs more: $2 and $10 per million tokens in and out, against $0.30 and $1.20. |
| Only where no model was chosen | Move everybody | A choice stays a choice, Kimi included. Dictation keeps its own model. |
| After a rate limit the panel says that the model is busy | Send the turn to a second model; wait and send it again | A default with several providers rarely runs into one. Such a limit counts per minute, so a short wait would mostly end in the same answer. |

## 2026-12-26: Command Mode's web lookup and context (issue #226)

| Choice | Rejected | Why |
|---|---|---|
| A lookup is a request of its own, with the fixed rules and the search words only | Give the writer the search tool | The writer has read the screen, messages and notes. With the tool it could send any of that to a search. It would also cost every turn time. |
| The words in the brackets are what is searched for, and the result goes there only | A search request beside the brackets (`<LOOKUP>`); the spoken sentence when the wording cannot be used | Two things can say different things: opening hours landed in the gap for the address, and a sentence took along what else was said in it. The user sees the brackets, so they see what is sent. |
| By itself a search starts only for words of that very turn | Words of the whole session | A page on the screen could name a town the user had spoken of earlier, and the search went there. |
| A search needs a cue in the words of that turn, or a click on "Look it up" | Search whenever the writer asks; a longer list of cues in every language | The same reason: the writer's wish can come from the screen. A click is a clear yes and needs no list. |
| "Don't look it up" rules out a search for the whole turn, and "don't use my notes" the notes | Drop only the words after "don't"; a longer grammar | "Don't look it up, just leave a gap for the address" names the address again. When in doubt nothing is sent or read, and "Look it up" is one click away. Only small words may stand between the "don't" and the cue, so "don't forget to look it up" still asks. |
| A search of a refused answer goes on only for the same words | Its result goes into the first new gap of the accepted answer | A refused answer can have started a search for something else. A second search costs less than an address in the place of the opening hours. |
| What an element is gets read before its text, in a request of its own | Ask for all of it at once and drop a password | An app should never be asked for a password. It costs one more round trip for each piece of text, inside the same 1.5 seconds. |
| A fact from the model's memory is recognised by its numbers and names, and asked for again | Trust the rule in the prompt; refuse at once; show a warning | A model that is sure of itself ignores the rule (2 of 18 facts in the first run with real models). Both were right, but nothing would say that nobody checked. It costs a second request only then. |
| Times, dates and spoken amounts are not checked once the request holds one | Know every way to write them | "Use 24-hour times" makes 09:00 of 9 am. Asking again for a right answer costs time in a turn where nothing was wrong. |
| The check for facts from memory only asks once more and never refuses a turn | Refuse a second answer that still has the fact | It can be wrong, and the model that is now the default wrote no such fact in either run. A turn that ends with nothing is worse than a guess that gets through. |
| Lines are labelled "[b4]", and only that is read as a label | "4\| "; the same with a clearer rule | In the first run with real models one took the numbers of a list for those of the lines and lost its first item, 2 times in 3. A list number can no longer pass for a label. An answer with bare numbers costs a second request. |
| A line that is lost or doubled is asked about once, unless a word of the turn asks for it | Ask after every removal; refuse it; leave it to the bar beside the change | "Remove the last point" is common and has to stay one request. A lost line in a long list is easy to miss. |
| Only a line with nothing in its place counts as lost, and only in a turn in English | Compare the number of lines; ask in every language | An ordinary edit must never cost a second request. A line that another one replaced wrongly gets through; the bar beside the change shows it. |
| The second answer is taken when it leaves the line out again | Refuse it | No list of words is complete. Twice the same answer most likely means that it was asked for. |
| "My address" and "her number" start no search by themselves, said in the turn or in the brackets | Treat them like any address | No page has them, and a private person's details are not looked up unasked. |
| "Look it up" sends the words in the brackets as they are | Only words that were spoken; the turn that left the brackets | The user sees them and says yes. Nothing they cannot see goes along, not even invisible characters. |
| Exa by name, five results, one use | OpenRouter's choice of engine | OpenRouter documents the limit on searches for Exa; a provider's own search mostly ignores it. |
| The answer is not streamed | Fill the gap as it arrives | OpenRouter documents the source pages for whole answers only, and a fact without its page is not used. |
| The model names its page, and it counts only when the search reports the same one | Take every page; take the model's word | The search can report pages the answer does not rest on, and a model can invent an address. |
| Return waits for the search | Paste with the brackets; paste as soon as the fact arrives | Someone who presses Return too early would send "[look up: …]" to a person. A paste by itself later could land when the user is elsewhere. Esc frees Return at once. |
| The fact is put into the same draft | A draft of its own | A draft nobody asked for between two turns would only be in the way. |
| A search belongs to the draft with the brackets and those made from it | End it when another draft is shown; fill the draft on screen | Looking at another draft changes nothing, a search included. Drafts keep their numbers, so a later one need not come from the one with the brackets, and the same words there can mean something else. |
| One search at a time in a session | One for each draft | It has 8 seconds at most, and the panel has one line for it. |
| A new turn ends the search when its words are sent | Fill the gap in the answer to the new turn | That answer is a new draft, in which the gap may mean something else. |
| Window text is read outwards from the field, backwards from the end of long lists | The whole window from the top; more OCR | The message being answered is next to the field. Of a list of thousands only the last page is asked for. |
| Window text is read after the selection and the field, and dropped when it is late | Wait for it; add it to a later turn | The main worry is speed. What the paste guard needs comes first. |
| A chat in Beeper needs exactly one chat with the title of the window | The most recent chat; a partial match | Beeper does not say which chat is open. Another person's messages in a reply are worse than none. |
| History keeps the request without window text, messages and notes | Keep all that was sent | Other people's words would be copied into every entry, and with sync to every Mac. |
| Excluded apps still have their selection read | Read nothing there | Selecting text and asking for a change is an explicit act, and without it Command Mode would do nothing in these apps. |

## 2026-12-26: Command Mode's enforced edits and kept words (issue #225)

| Choice | Rejected | Why |
|---|---|---|
| The model states the lines a request covers, before its text, and the app holds it to them | A classifier or a first request; rules in the app that guess the lines | One streamed request per turn. Which paragraph is "the one about parking" only a model can tell, but once named the limit is the app's. |
| The user's own words ("leave the rest alone") refuse an answer that claims the whole text | Trust the stated lines alone | The model could otherwise lift the limit by stating "all". The words are matched in the app, at no cost. |
| That holds until a later turn speaks of the whole text or starts by taking it back | Let it end with its turn; let the model's reading as "text to write" end it | A turn that failed is answered together with the next one, so the user still expects it. What the user said is undone only by what the user says. |
| A block is one line | Paragraphs and list items by Markdown rules | A line has one meaning in every text and rejoins exactly. A list item is one line; a paragraph with hard breaks is several, which a range covers. |
| Line ends and empty lines are the app's, never the model's | Send them along | Models normalise them, and CRLF would be lost. |
| One bad edit refuses the whole answer | Use the good ones | Half a change can say something the user never asked for. |
| A lock needs the request to say so, the model to name the words, and the words to be in the draft | The model's word; a list of locks kept by the model | Text on the screen can tell a model to lock or let go. The panel must not claim what the app cannot check. |
| Compare kept words byte for byte, and count them | Ignore case or accents | "Exactly as they are" is what the user asked for. Two occurrences stay two. |
| One automatic second request a turn, for any refused answer | One for each reason; leave every refusal to Try again | Most refusals are a slip in the form that a second answer puts right. More than one would keep the user waiting for a model that does not get it. |
| A redraft after unusable edits is held to the lines the first answer named | Let it change everything | The request was about those lines, whatever form the answer takes. |
| An answer with a broken tag, or a tag inside its text, is refused | Use what can be read | An unclosed scope would read as "all", and a tag would end up in the user's text. Text that is about these very tags must arrive escaped. |
| A text without its end tag is refused and asked for once more, first drafts too; one the provider reports as cut at its length limit is not asked for again | Take it, as only the end tag may be missing | Half a mail looks like a whole one, and nobody would notice before it is sent. The length limit would cut the second one as well. |
| A scope binds the second answer even when the first one's edits went outside it | Drop a scope that its own edits contradict | Which lines the turn is about was said clearly; the edits were the mistake. Without it a second answer that named one line more changed that line. |
| In a text only the exact names in capitals and a cut or misspelt closing tag at its end are a mistake | Look for everything that resembles a tag; refuse every "<" | "</DRAF>" was pasted into a document. Looking for all misspelt tags refused "<PENDING>" and "if (SCORE>10)": refusing what the user wants is worse than a rare slip of the model. |
| The panel shows of an arriving answer only what the finished check would let through by then | Show everything and correct it at the end | It showed other words in place of ones the user had just asked to keep. A whole new text is the exception: until it ends the words can still come, and waiting for them would hide all of it. |
| "Try again" after unusable answers asks for the scope and holds the answer to the one named before, for the same words only | Start from nothing; hold every later answer to it | A whole text without a scope was refused at once when the rest had to stay. A scope that was wrong is gone once the user says more. |
| Return on a session that was pasted already is "Paste here" | Paste again only where it started | The user has seen the first paste and opened it again to use it somewhere, the Original too. The panel says that it goes to the cursor. |
| Words the user did not say themselves are locked only from the draft they were looking at | Also from the new draft | The model could take text from the screen into the draft and lock it there. |
| A lock holds in every draft; one from a turn that did nothing else holds from that turn's draft on | Tie every lock to its draft | "Don't change that" is a rule for the session, as the user expects after going back one draft. Going back before a turn that only locked words is the way to be without it. |
| What holds in a draft is worked out from the drafts it was made from | Switch locks on and off while the user moves | Looking at an older draft and coming back must change nothing. |
| A new draft always goes to the end, whatever it was made from | Drop the drafts after the one that was changed, as Undo does; a tree of drafts | The user wants to go back, copy or paste an older draft, and not lose the newer ones for it. A row with fixed numbers can be read at a glance. |
| The selected text can be pasted once there is a draft | Copy only, as with Undo before | After a paste it is the way to put the old text back. Before the first draft there is nothing to go back from. |
| Undo and Redo are the same as the two chevrons | A second history for undo | Two ways through the same drafts that end in different places cannot be explained. |
| The model gets the panel's draft numbers, 0 for the selected text | Count from 1 with the selection | A user who sees "Draft 2 of 3" may say it. |
| The user may change kept words by hand | Make them read-only | It is their text; the lock is for the model. |

## 2026-12-26: Command Mode sessions (issue #224)

| Choice | Rejected | Why |
|---|---|---|
| A pure `CommandSession` value decides what is allowed; `CommandModeController` carries it out | State spread over the view model and the panel | Late answers, double Return and closing at a bad moment are plain tests. |
| A borderless non-activating panel that becomes key | Activate WonderWhisper; a global event tap for the keys | The app behind keeps its active state, field and selection. A tap would see every key the user types. |
| The panel takes the keyboard only when the recording has ended and the selection is read | At key-down | Reading some selections needs a copy, which goes to whatever has the keyboard. |
| The place is checked after the panel has left the screen, and read once more as the last thing before the insertion | Check at Return, then hide; insert on the first reading | Only then does the app itself say where its focus is. Reading the field and the selection takes a moment, in which the user can go to another field of the same app. |
| Any difference refuses, titles included, except a leading "(3) ", dot or asterisk and Slack's " - 2 new items" | Compare titles exactly; ignore every number | In Slack or a mail app the title is the only sign of another message, but its unread count changes by itself and would refuse most pastes there. "Report (1)" and "Report (2)" still differ. |
| Ask an app that exposes nothing to turn its Accessibility on (`AXManualAccessibility`) | Accept it on window and title alone | On a cloud Mac a paste after Tab went into another field of the same Electron window, which only its Accessibility can tell. It costs that app some work until it quits. |
| Turn on `AXEnhancedUserInterface` in known Chromium browsers, only while a session is open | Paste there on window and title alone; leave it on | Chrome knows no other switch. Without it a paste went into another field of the same tab, and a selection was replaced unseen. The switch claims a screen reader is running and window managers misplace such windows, so it is put back at once and never touched when it was on already. |
| Look for a selection the app does not tell of with its Copy menu item only | Command-C as well | A remote desktop can pass Command-C on as Control-C, which stops a program there. The menu item copies in the app itself or does nothing. |
| No Copy menu item, or no answer from it, refuses once and offers "Paste here" | Paste and list it as a known limit | Selected text was overwritten unseen. One more Return is cheaper than lost text. |
| Hold the keys typed after Return with an event tap until the text is seen in the field, 1.5 s at most, then pass them on in order | Check again just before the insertion and accept what is left; keep the keyboard in the panel for longer | Tab 64 ms after Return moved the focus between the last check and the paste. An app only says where its focus is once it has the keyboard, and the paste itself is a key event in most browsers, so the panel cannot keep the keyboard until then. The tap needs no permission that pasting does not need already. |
| A marker event ends the hold: everything that comes before it in the tap is passed on ahead of what comes after it | Post the kept keys and switch the tap off | Keys typed at that moment would overtake the kept ones, and so did all but the first of the kept ones themselves on a cloud Mac. |
| The marker is the release of F20 | A key code that no keyboard has | macOS drops such an event without a word. |
| Take the address off a kept key that WonderWhisper had been given already | Pass on every event as it came; put the key together anew | macOS sends the first back to WonderWhisper. Of the second it drops the release, so the app saw a key go down and never come up. |
| Read an app that cannot be asked for its Accessibility again for 0.2 seconds, but not when a session is opened again | Refuse, or accept what it tells at the paste | The first question after Safari was started finds no field and wakes it; the answer is there about 25 ms later. A field told only at the paste could be another one, and so could one clicked during a longer wait. |
| Keys that go on without the marker are posted to the session, so the shortcuts see them twice | Post them behind the taps | There an accent typed after a Tab came apart in Chrome, 7 times out of 7. It only happens when the marker is lost or WonderWhisper quits in that moment. |
| Pass on the release of a key pressed before the hold, and drop a second plain Return | Hold and pass on everything | A release that comes late leaves a key stuck. The second Return of a double press would send the message in a chat. |
| Refuse the paste once the keys may go on before it is in, and accept no Return while a reopened session waits for its place | Hand the held keys over and hold again | A Tab in the first hold moved the focus, and the paste followed it into the next field. |
| The hold comes after the shortcuts in the order of event taps | In front of them | In front, they got each key late or twice, and a key still waiting in one of them got past the hold. |
| Do not hold modifiers | Hold them like keys | Each key carries its own. A held release looked to the shortcuts like a modifier kept down, which starts a recording. |
| Empty WonderWhisper's own event queue into the hold before its tap runs | A monitor beside the tap | A release could reach the tap before its press left the queue, which left the key down. |
| A paste is confirmed only in the field that was checked, read through its own element | Read whatever has the focus | After a move of the focus that is the wrong field, and it was called confirmed. |
| An unanswered or unreadable field refuses; an app that says it has none is accepted on process, window and title | Treat both the same | Silence for a moment is not the same as an app without Accessibility. |
| Never send a paste again | Retry when it cannot be read back | It may have landed. |
| Using the words the other way adds a draft after the current one | Replace the current one | Undo returns to the first reading. |
| "Paste as spoken" only while nothing is written; a failed change pastes the draft as it is | Paste the instruction | "Make it shorter" is not what the user wants in their message. |
| The answer is tagged text (`READING`, `DRAFT`) | JSON; tool calls | The draft can be shown while it streams, on every gateway. |
| A missing public fact is a gap in the draft | Reply only with a lookup request, as in the evaluated prompt | Without web lookup (issue #226) the user would get nothing for the rest of what they said. |
| Command turns use the recording and transcription path of a dictation and stop there | A second recorder; the cleanup path with other prompts | Every engine, recovery and microphone fix applies to both, and dictation's requests and paste stay as they were. |
| Closing saves the words and the draft to History | Only pasted sessions are saved | Reopening ends when the app quits, and someone who spoke for minutes must find the text again. |
| Quitting saves the open session without closing it, and waits 2 seconds at most for the disk | Close it; wait until it is done | A quit can be called off, and then the panel has to go on. A disk that hangs must not keep the app from quitting. |
| Only a session of one turn keeps its recording | Keep the first turn's; join them | History can transcribe an entry again, and would replace every later turn with the first. The words are in the entry. |
| Spelling follows the Mac's region (which regions: issue #248) | British for everyone | The app is public. Digits and no dashes stay: the Command rules the app ships say so too. |
| A long session is cut to half the limit, and what was left out stays out | Leave out just enough each time | The start of the request then stays the same between two cuts, so prompt caches keep working. |
| `ConversationHistory/` files stay, unread | Delete or migrate them | They are the user's, and four messages without their drafts are no use to a session. |

## 2026-12-26: Command Mode's own model settings (issue #223)

| Choice | Rejected | Why |
|---|---|---|
| New `command.llm.*` keys, absent until the user chooses | Copy dictation's values into them at the first launch; move dictation to new keys | A copy would freeze today's dictation model as a Command choice nobody made. Dictation's keys and requests stay exactly as they were. |
| Default `moonshotai/kimi-k3.2-flash` with reasoning low (changed on 2026-12-27, see below) | Follow the dictation model | A command writes new text and gains from a little reasoning; cleanup wants none. |
| With dictation on a Vercel or local model, Command follows dictation's model until one is chosen, even with an OpenRouter key saved | Use the default whenever an OpenRouter key is saved; always follow dictation | Someone who keeps dictation local or on Vercel must not have commands sent to OpenRouter by an update. |
| Routing "Auto" asks for `latency` | No preference, as for other requests; switch to `throughput` over 150 words as dictation does | The default model was chosen for its speed, which was measured with `latency`. The length is not known when a session resolves its settings, and commands are mostly short. |
| While it follows dictation, an unchosen timeout is dictation's too | Always 10 s | A user who raised the timeout for a slow local model needs it for commands on that model as well. |
| Kimi K3.2 Flash is offered Low and Medium only, and any other stored level is sent as low | Send the stored level; retry without the field when it is refused | It always reasons. Its lowest level is low, and a request without the field runs at its maximum. |
| One resolver returns plain values (`CommandLLMSettings`) | Let each caller read the keys | The session module (issue #224) and today's path cannot disagree, and a session can keep the values it started with. |
| The Command model stays on each Mac; reasoning, routing and timeout sync | Sync all four | The rule dictation already follows: keys and local servers differ per Mac. |
| Reprocess and Compare Models use the settings of the entry's kind | The prompt selected at that moment | A dictation run again after a command must not use the Command model, and the reverse. |
| Two sections, Dictation and Command, in Settings → Models | A Command page; one section with a switch | Both are visible at once, so it is clear which one a change affects. |

## 2026-12-22: Real-time-safe system audio tap (issue #214)

| Choice | Rejected | Why |
|---|---|---|
| The IOProc copies mono audio into a preallocated lock-free ring that a 20 ms timer empties | Dispatching each buffer from the callback; waking the reader from the callback | Core Audio's IO thread must never wait. A timer needs no call from it, and the ring holds over 0.5 s at any supported rate. |
| Drop the newest whole buffer when the ring is full, and count its frames | Overwrite the oldest audio | The reader may be copying the oldest audio. An exact count lets the saved file keep its length. |
| One ring per IOProc run, with a fixed rate | A shared format the callback reads | Queued audio always keeps the rate it was captured at. |
| Read the channel layout from every buffer | Compare it with the tap's format | Everything is mixed to mono, so any consistent layout is usable and a mismatch need not lose audio. |
| The tap's own serial queue sleeps while it waits for the device, woken by a notification or a cancel | Polling on a Swift concurrency thread; a fully event-driven start | The caller never blocks and the start stays one readable sequence. A check every 50 ms covers a notification that never comes. |
| A newer rebuild cancels the running one and waits for it to finish | Let both run and discard the stale one | Two taps never run at once, so audio cannot be delivered twice or out of order. |
| Never free a ring whose IOProc could not be destroyed | Free it anyway | A leak of about 2 MB in a case that should not happen is better than a write to freed memory. |

## 2026-12-22: Screen terms chosen for the transcript (issue #215)

| Choice | Rejected | Why |
|---|---|---|
| Pick terms after transcription, by what the transcript says | The same top 40 for every dictation, which keeps the prompt prefix stable for provider caching | Most of the 40 were buttons and file names, and on a dense window the name that was said could be number 41. |
| Keep up to 8 terms nobody seems to have said | Matched terms only | `voy check` for `Wojciech` cannot be matched. On the benchmark, 16 of 16 such names reach the model with the quota and 10 without it. |
| Rank the quota by the extractor's own order, names first | Distance from the cursor | Recognised text reaches the extractor without positions, and its order interleaves columns. |
| Compare letters, then a rough sound key with all vowels alike | Soundex or Metaphone | They keep or code the first letter and ignore where vowels are, so `see oh marra` and `Xiomara` differ and unrelated words match. |
| Different digits never match | Count a digit as one edit | `GPT-5o` and `GPT-4o` are one edit apart and are different models. |
| Cut a phrase to the part that was said | Send the extracted phrase | Phrases run across columns (`Weather Project Meridian Cutover Cycle`). |
| Test with synthetic screens through the real extractor, no time limits | Hand-written term lists; asserted latency | Hand-written terms hide extraction misses, and wall-clock limits fail on a busy runner. |
| The prompt keeps its order | Move the terms to the end | A separate change that needs its own measurement. |

## 2026-12-22: One target window and one privacy gate for context (issue #207)

These replace the 500 ms wait for screen terms, the display-sized capture and "History keeps the
full field" from issue #164 below.

| Choice | Rejected | Why |
|---|---|---|
| Freeze the process and front window before the recorder starts; an Accessibility read counts only while the focused element is in that window, before and after it | Read again at key-up; follow the focus | The text is pasted into the key-down target, so context from any other window is wrong. |
| Capture the target window alone, or nothing | Fall back to the display or to the app's largest window | A display holds other people's messages, and the largest window is not always the one typed in. |
| Longest edge 2,560 pixels | Full Retina size; one pixel per point | Text at one pixel per point is misread, and a full 5K picture holds up text recognition. |
| An app that does not say what has the focus is treated like a password field | Capture anyway | The screen would then be read exactly when nothing is known about it. "No focused element" counts as not saying: apps that hide their page answer that with a password field in focus. Such an app gives no context at all. |
| Compare the focused element's window number with the target's, through the private `_AXUIElementGetWindow` looked up at run time | Compare window titles or frames; compare the app's front window | The public API has no window number for an element. Two windows can share a title and frame, and the front window is not always the one with the focus. If macOS drops the function, reads are blocked, not guessed. |
| Search for the Copy menu item before clearing the clipboard, then ask the gate again and press | Clear, then search and press | The search takes long enough to cancel or change windows in. The clipboard was then already empty and Copy went to the wrong window. |
| A cursor offset outside the document is unknown | Move it to the nearest end | It would put `<CURSOR/>` where the cursor is not. |
| Secure keyboard entry blocks unless an ordinary text field has the focus | Ignore it; always block | A browser that hides its page still turns it on for a password. Terminal can leave it on all the time. |
| Read 3,000 UTF-16 units around the cursor; the whole value only when the app has no range read | Fetch the document, then cut it | A document of several megabytes was copied between processes to use a few thousand characters. |
| Use the context that is there when the transcript arrives; make sure only that a cancelled copy has given the clipboard back | Wait up to 500 ms for terms, or for the start read | Context improves a dictation and is not worth delaying it. Pasting during a copy would lose the user's clipboard. |
| Cache local terms as soon as they exist | Cache only a capture that ran to the end | The end is usually cancelled, so the finished terms were thrown away. |
| WonderWhisper's own windows are never captured | `sharingType = .none` on its overlays | One rule covers every window, and the overlays stay visible in the user's own screen sharing. |

## 2026-12-22: Shared live transcript display (issue #209)

| Choice | Rejected | Why |
|---|---|---|
| One display model on the coordinator for the companion and the meeting page | A cache in each view | Both grouped the whole transcript on the main thread for every token batch. |
| Publish a finished computation even when newer tokens have arrived, if they were only appended | Publish only when nothing changed since | In fast speech something always has changed, so the display would never move. |
| Decide "only appended" where the tokens are changed, and order results with a counter | Compare revisions afterwards | The token revision is a random id. It can tell two states apart but not which is newer. |
| Drop a running computation after a correction, late insert, rename or merge | Publish it as well | It would show a word or a name the user has just seen replaced. |
| At most one rebuild a second, also after a rename | Rebuild at once for edits | One simple limit on the work. A finished meeting still updates at once. |
| Regroup the whole transcript each time | Freeze the part older than 2.75 s | Echo matching has no limit on the pause between matching words, so older text can still change. |

## 2026-12-22: Screen context repairs (issue #203)

| Choice | Rejected | Why |
|---|---|---|
| Repair a screen term to a correction hint only when both are the same characters, or characters OCR confuses (0/o, 1/i/l, 5/s, 8/b, 3/e, I/l) | Edit distance of 1 or 2 | One letter is the difference between `Grok` and `Groq`, `Mark` and `Marc`, `GPT-5o` and `GPT-4o`. A missed repair costs less than a wrong name. |
| Roman numerals: I, V and X alone, or a well-formed numeral of 4 or more letters | Any word of the letters IVXLCDM | That rule dropped `LLM`, `CLI`, `XML`, `CI`, `CD` and `ID`. |
| Use the refined terms alone | Fill up to the limit with local terms | The refiner saw the local terms and left some out on purpose. |
| No "Key Terms" line in the screen text | Filter it out later | Only the extractor reads that text, so the line added a false term and counted 6 real ones twice. |
| Date a copy by the interval between two looks at the pasteboard | Accept any small negative age; stamp the copy with the recording start | The interval says exactly which copies can be older than the recording, with no guessed tolerance, however long a stream takes to open. |
| Escape only the message's own tags, as `&lt;` | Escape every `<`; remove the tags | Code on the clipboard must reach Command mode as written. |
| `<CURSOR/>` only when the app reports the insertion point; removed from every answer | Assume the end of the text; trust the prompt | A guessed position misleads, and edited prompts and Command mode never explain the marker. |

## 2026-12-22: Continuous meeting resampling (issue #205)

| Choice | Rejected | Why |
|---|---|---|
| One converter per source and epoch | A new converter for every 100 ms | A converter that starts and ends in silence every 100 ms leaves a seam ten times a second. |
| Compare each buffer's time with the anchor plus all frames since | Compare with the previous buffer only | A device clock that runs slow is corrected in 30 ms steps instead of drifting for the whole meeting. The microphone already worked this way. |
| Keep audio with an earlier or invalid time and let it follow on | Drop it, or move the timeline back | No audio is lost, and saved and live audio never overlap. |
| The first batch of an epoch is 25 ms longer | Keep every batch at 100 ms | The converter holds back 10 to 21 ms, so equal batches would deliver every live chunk 100 ms late. |

## 2026-12-10: Streamed dictation cleanup, speed defaults and shadow measurement (issue #166)

| Choice | Rejected | Why |
|---|---|---|
| Dictation cleanup is a streamed request; the answer is taken at `finish_reason` and the stream is still read to `[DONE]` (at most 5 s more) | Keep the one-piece request; stop reading at `</OUTPUT>` or at the finish | A streamed answer shows when the first token came, which is what the deadlines below need. Reading to the end keeps the HTTP/2 connection reusable and lets the usage chunk arrive; the paste does not wait for it. |
| The cleanup timeout limits silence, not the answer: one limit for the first token and the same limit between chunks, both the existing timeout value (10 s unless changed) | A cap on the whole response; new settings for the two limits | The 10 s cap cut off long dictations that were arriving steadily. Nothing that worked before fails sooner, and a long answer now takes as long as it needs. |
| The shared chat session's backstop on a whole request is one hour, up from five minutes; each request's own timeout is unchanged | Keep five minutes; a second session for streamed requests | URLSession applies that limit to a healthy stream too, so five minutes was still a cap on a long answer from a slow provider. A second session would not share the connections opened at recording start. |
| Only a `data:` line counts as activity | Count every byte | A gateway keeps a stuck request open with `: keep-alive` comments. Counting them would never time out. |
| One hedge: a second identical request when no first token has come within the measured delay (p95 of the last 20 first-token times for that host and model, times 1.25, at least 1 s; 2.5 s until there are 8). The first to produce a token is kept and the other cancelled | Hedge every request; a fixed delay; retry after a failure | A second request costs tokens, so it is sent only when the first is slower than this model normally is. An outright failure (an error status, a dropped connection) is not retried: the raw transcript is pasted at once, as before. |
| A partial answer is a failure: a stream that ends without a finish, or finishes with `length` or `content_filter`, pastes the raw transcript | Paste what arrived | Half a cleaned dictation reads as complete and silently loses the rest. |
| An endpoint that ignores `stream` and answers with one JSON body is still understood | Treat it as a failed stream | Local and custom OpenAI-compatible servers do this. Its error body and its `length` or `error` finish are handled the same way. Nothing was streamed, so it has no first-token time and does not feed the hedge delay. |
| With Reasoning on "Omit", the Dictation prompt asks for reasoning off (`effort: none`); a prompt's own reasoning setting and any explicit level are sent as chosen | Change the stored setting; apply it to every prompt | Thinking before a cleanup answer is the largest avoidable wait. "Omit" is what an untouched install has, so it is the only value read as "not chosen". Other prompts keep the provider default. |
| A model that refuses reasoning off (HTTP 400 naming the field) gets the request once more without it, and is remembered on this Mac (`llm.reasoningOff.rejectedModels`, 32 models) only after that second request worked | Fail the cleanup; remember on the first 400; forget at relaunch | Temperature already works this way, in memory. Remembering before the retry worked would blame the field for an unrelated 400, and forgetting at relaunch would cost every first dictation a round trip. |
| Routing "Auto" sorts by speed for dictation cleanup: `latency` up to 150 transcript words, `throughput` above. An explicit Latency or Throughput is sent as chosen, and Auto still sends no preference for everything else (commands ask for `latency` since issue #223) | One sort for every length; change the stored setting | A short answer is mostly time to first token, a long one mostly tokens per second. Other requests (commands, meeting notes, replies) were not measured and keep OpenRouter's own choice. |
| Default model and no `max_tokens` unchanged | Cap the output to bound time | A cap truncates a long dictation (issue #90), which is now a failure anyway. The limits on silence bound the wait instead. |
| Speculative cleanup is measured, not run: the live transcript at the stop, 150 ms later and at capture stop is compared, byte for byte after the same vocabulary corrections, with the final transcript, and three booleans are logged | Start the cleanup early now | Starting early only helps if the early transcript is the final one. The log answers that with no extra request and no text in it. Measured for Soniox and xAI streaming with cleanup on. |

## 2026-12-09: Post-recording latency, the changes that cannot alter output (issue #164)

| Choice | Rejected | Why |
|---|---|---|
| Read the selection and the focused field once, when recording starts, whatever the Screen Context setting; "read, found nothing" is final | Read after transcription when nothing was cached | A nil result was read again after the transcript arrived, and with Screen Context off every read happened there: an Accessibility round trip, or 600-900 ms for the copy fallback, between the transcript and the paste. |
| Copy fallback only when Accessibility cannot read the selection (unsupported attribute, no value, not implemented, cannot complete, failure) | Fall back whenever no text came back | "Nothing is selected" is an answer. A synthetic Command-C for it costs most of a second and borrows the clipboard. |
| A read of the selection is cancelled with its dictation and checks before it clears the clipboard, asks for a copy or retries; the old clipboard goes back only while the change count is the one its own clear or copy left | Let a read that started with a cancelled recording finish; restore whenever the count read just before matches | The read runs beside the recording now, so Escape can come while it is queued or waiting. It would then clear the clipboard and send Command-C to whatever app is in front, and a restore that re-reads the count overwrites a copy the user made meanwhile. |
| `SCScreenshotManager` image straight into Vision, with the stream capture's size and pixel format, `.accurate` | A stream started and stopped for one frame, encoded to PNG and decoded again; a smaller or faster read | The stream and the PNG round trip were pure overhead. Size and recognition level are unchanged, so the words found are the same. A failed screenshot falls back to one stream frame. |
| Store the quick local terms as soon as the screen is read; the Apple Intelligence terms replace them only if they are back before the transcript | Wait up to 500 ms for the refined terms, then use nothing | The wait usually ended with no terms at all. Quick terms now are worth more than refined terms too late. |
| Cancelling a capture cancels its Vision request and the model call | Let an abandoned capture finish in the background | An abandoned capture kept the neural engine busy while the next step needed it. |
| Reuse screen terms for the same window (process, window number, title, frame) for 15 s | Capture on every dictation; a longer or app-keyed cache | A second dictation into the same window moments later sees the same screen. Any change of window, title or place captures again, and only a capture that ran to the end is kept. |
| Warm the cleanup and upload connections with one unauthenticated `HEAD` per host at recording start and at the stop, at most once per 20 s | Send a real request early; keep-alive pings | Opens DNS, TCP and TLS without a key, a body or any cost at the provider, in a detached task that recording never waits for. |
| Keychain values cached in memory for 5 minutes, dropped on every save or delete | Read the Keychain for every request; cache forever | A request no longer pays a Keychain round trip, a change made in the app shows at once, and one made outside it within minutes. A missing key is never cached. |
| Capture-stopped callback runs alongside transcription and is waited for before the session ends | Await it before transcription; never wait for it | The main-actor hop no longer delays ASR, and `finish` still returns only after Escape has been disarmed. Its time is reported but is not a stop-to-paste stage, since it overlaps them. |
| Release tail woken by the 200 ms floor, the 600 ms cap or a new frame | A 10 ms poll | The tail ends when it may, with nothing added. The floor is the full remaining time slept, so it is never shorter (decision of 2026-12-08). |
| xAI and Parakeet live finalize while the silence gate reads the file; Soniox still waits for the gate | Overlap every streaming engine | Soniox reports stream errors to the user from inside its finalizer, and a clip the gate discards must never surface one. The other two only return text, which an abort throws away. |
| An xAI finalizer knows its stream and stops after any wait once that stream is no longer current; a silent clip still aborts without waiting for it | Wait for the finalizer before the session ends; trust that it ends with the abort | Started early, a finalizer can still be suspended when a silent clip aborts the stream, and resume after the next recording has begun one on the same provider. It then read that stream's state and closed it. Waiting for it would hold a silent dictation on the network. |
| Controller state is pushed on one ordered stream; what has no controller event (Beeper statuses, end of startup, the start grace period) re-applies the last state itself | Poll the controller; a 200 ms timer re-applying the last state | A stage shows the moment it starts, and "inserted" always precedes "Idle" because both travel on the same stream. The timer woke the app 5 times a second while idle (issue #170); the Beeper flags' `didSet`, the end of startup and one 1.5 s recheck cover the same cases. |
| Clipboard snapshot taken while recording, used only if `changeCount` is unchanged at the paste | Snapshot at the paste; a lighter snapshot | Reading a large clipboard took time between the transcript and the paste. The snapshot is the same complete one, and a clipboard that changed is read again. |
| Paste script compiled once on its own thread; a -1743 denial is remembered for 5 minutes | Compile per paste; a System Events no-op while recording to test the permission | Compiling was most of the script's cost. The permission is read with `AEDeterminePermissionToAutomateTarget` (never prompts); nothing is sent to System Events until the paste itself, so no consent prompt can appear mid-dictation. |
| Press Paste through the Edit menu, found by title on every paste | Search every menu; keep the menu element between pastes | The item is in Edit in practice, and a stored element goes stale when focus changes. The whole menu bar is still searched when Edit has no match. |
| Cap `<ACTIVE_TEXT_FIELD>` at 6,000 characters around the cursor and `<SELECTED_TEXT>` at 12,000 | Send whole documents; keep only the head | A long note or source file made the request slow for nothing. The text near the cursor is what the dictation continues, and the head rarely is. History keeps the full field. |
| System prompt, `<CONTEXT>`/`<INPUT>` order and `max_tokens` untouched | Trim or reorder now | They can change output, so they are judged against the golden set in Phase 2. |

## 2026-12-09: Stage timings and a golden set before any latency change (issue #162)

| Choice | Rejected | Why |
|---|---|---|
| Measure every stop-to-paste stage and log the remainder as `unaccountedMs` | Optimise the stages already suspected | The slow steps after transcription (context reads, the screen-context wait, the capture-stopped hop) were not timed at all; a remainder near zero proves the breakdown is complete. |
| One monotonic clock for every stage, injected into the controller | `Date()` for the model stage; real waits in tests | A wall-clock adjustment mid-request skewed `llmMs`. An injected clock lets a test script each stage and assert exact values. |
| Network timings on their own `[LLMNet]` line, from a per-task delegate | Fields on `[Timing]`; a session delegate | The chat client serves meetings and commands too, and a per-task delegate leaves the shared session and its requests as they were. |
| `[LLMNet]` names the gateway class, never the host or URL | Log the endpoint | A custom or local endpoint's address is the user's own. |
| `insert` returns the paste method | A second call to ask for it | The method is known exactly where the paste is issued, with no shared state. |
| A golden set of invented transcripts, checked by fixed rules, with a pinned fingerprint | Real dictations; an LLM judge | The repository is public, and a deterministic check gives the same verdict on every run and machine. Runs over different revisions of the set are not comparable, so a change must be deliberate. |
| The release tail, the missing `max_tokens` and the pipeline's order are untouched | Fold quick wins into this change | Measurement comes first so each later change can be judged against it. |

## 2026-12-09: Update indicator in the sidebar, scheduled checks without alerts (issue #152)

| Choice | Rejected | Why |
|---|---|---|
| Sparkle gentle reminders: scheduled checks never open Sparkle's alert; the sidebar capsule and the menu bar's "Install Update…" show the update | Let Sparkle show its alert when it judges the app in focus | The alert popped up over the user's work; the menu bar item keeps the update visible when the main window is closed. |
| The sidebar's check is a quiet background check with feedback in place | Sparkle's visible check window | A quick check should not open windows; "Check for Updates…" in the menu bar still uses Sparkle's window. |
| Offline scheduled checks show nothing; only a check the user started shows the warning | A persistent error icon | A laptop that is often offline would show a warning all day. |
| The update control shares the Settings row | A row of its own | The sidebar footer keeps its height. |

## 2026-12-09: Public MCP access with Tailscale Funnel (issue #39)

| Choice | Rejected | Why |
|---|---|---|
| Tailscale Funnel run by the app, server still on 127.0.0.1 | Binding another interface, or a tunnel of our own | Tailscale already terminates TLS on port 443 with a real certificate; the server never listens beyond loopback. |
| Static bearer token, sent by Claude.ai's "API key" sign-in as `Authorization: Bearer` | OAuth 2.1 with dynamic client registration in the app | The simplest option the major cloud connector accepts. An authorization server in a menu bar app is a large new attack surface; OAuth-only connectors (ChatGPT) wait for a follow-up. |
| Public requests identified by `Tailscale-Funnel-Request` | By `Host`, or treating everything as public while Funnel is on | Tailscale sets the header on Funnel traffic and strips client copies, so a public client cannot pass as local; tailnet and local agents keep the normal limits. |
| 403 for Funnel requests unless public access is on in the app | Trusting any Funnel that exists | A Funnel set up by hand, or left from an earlier session the app could not confirm, serves nothing until the user turns public access on here. |
| Foreground Funnel as a child of the app, under a `/bin/sh` watchdog | `tailscale funnel --bg` | A `--bg` route outlives the app: after a quit or crash another local account could bind the freed port and catch the connector's token (Codex security review). A foreground route ends with its process. A normal quit waits for it with the listener still bound; after a crash the watchdog ends it on a best-effort basis, seconds at most after the port is freed. |
| Persistent routes to the MCP port are removed, never trusted; no stored "public" setting | Showing a found route as on, or re-running Funnel at launch | Public access is never turned on except by the user in this session. |
| Doubling lockout for public failures, right token still passes | A lockout that blocks everyone | Funnel names are in certificate logs, so strangers will knock; a global hard lockout would let them shut out the real agent. |
| Access log in memory, known names only | A file log, or logging arguments | Nothing secret or user-written reaches disk or the UI; it resets on quit. |
| Only a route to the MCP port is removed | `tailscale funnel reset` | Never undoes the user's other Serve or Funnel set-ups. |

## 2026-12-08: Dictation start no longer waits for the speaker mute (issue #98)

| Choice | Rejected | Why |
|---|---|---|
| Send mute and unmute to a serial queue; recording starts at once | Mute, poll for it and sleep 100 ms before recording | The wait cost 100 to 250 ms at every start and up to 150 ms at every stop. |
| Keep the mute switch and unmute only what the app muted | A volume fade with readback checks | The app cannot tell its own volume writes from the user's by reading the level back; QA found the fade left volumes wrong in ordinary use. |
| Bluetooth LE skipped like classic Bluetooth | A wider headphone classifier | Smallest change that covers AirPods on LE; other routes behave as before. |
| A meeting that starts mid-dictation lifts the mute at once | Hold it until the dictation ends | The meeting records system audio. |
| Start chime keeps its old order (plays as recording starts, after the mute request) | Chime first, mute after it | Muting after a ~130 ms chime would let music into the opening words; the chime was already muted this way before. |
| Unmute on quit (500 ms cap) | Nothing at quit | Quitting mid-dictation must not leave the output muted. |

## 2026-12-08: Spoken commands without cleanup, opt-in (issue #95)

| Choice | Rejected | Why |
|---|---|---|
| Three commands, only with cleanup off and the setting on (default off) | Keep commands LLM-only (decision of 2026-11-04) | Cleanup off is the fast, private, offline mode; raw output stays verbatim by default. |
| A command counts only as a whole sentence ("New line.", "Scratch that.") | Mid-sentence spoken punctuation with literal-use guards | Tested phrases such as "Use comma as the separator", "period cramps" and "scratch that area" kept breaking; the transcribers already punctuate. |
| "Scratch that." removes nothing when the sentence's start is uncertain | Guess the boundary | Removing too much is worse than leaving a sentence. |
| No continuation casing and no caret read | Lower-case after mid-sentence text read through Accessibility | It lowered names after "and", broke non-English spacing and put Accessibility waits on the paste path. |

## 2026-12-08: Disk-space check before local model downloads (issue #96)

| Choice | Rejected | Why |
|---|---|---|
| Refuse a download unless twice the largest model (1 GB) plus 32 MB is free, read as capacity for important usage | Per-model sizes | Every local model is 0.56 to 1 GB; one figure needs no upkeep. |
| Unknown capacity never blocks | Fail closed | A volume that cannot report space should not lose model downloads. |
| No HTML sniffing, retry, staging or progress throttle of our own | Build them in the app | FluidAudio 0.18.5 already retries dropped connections, rejects HTML bodies, checks published sizes and moves each file into place; Qwen checks its safetensors headers; progress already skips sub-1% changes; files are replaced only after a load failure. |

## 2026-12-08: Meeting and Compare pages (issue #80)

| Choice | Rejected | Why |
|---|---|---|
| Meetings is a Timeline filter; a meeting opens in place of the list with a Back link | Keep the list beside the detail | One way to browse everything; the reading column needs the width. |
| Back names where it returns ("Meetings" or the day) and is ⌘[ | A generic "Back" | Says where you are going, as in the Paper frames. |
| Resume Recording and Retry Discard move into the meeting menu; Export stays filled | Keep them as labelled buttons | The approved header has one filled action and a menu. |
| The recording and error status moves above the Meetings page | Keep it in the removed list | It still shows where meetings live, and start failures also alert from the header. |
| Compare from an entry shows what it was ("9:41 am dictation in Mail") and Back | A bare page | It says which recording is being compared and how to return. |
| The Timeline stays mounted, hidden, under a meeting or Compare opened from it | Save and restore its scroll and open card | Back returns to the same place, open card and search with no restore code; the list was already in memory. |
| Search hides on those pages (⌘F does nothing) and keeps its query for Back | Search the meeting | The meeting page has nothing the Timeline search applies to. |
| A stopped meeting's row reads "Finishing…" with a small spinner until it is saved | Duration until done | Otherwise a meeting still being transcribed looks finished. |
| In notes, only one to six hashes and a space make a heading | Any leading hash | "#follow-up" and "#129" are text people write. |

## 2026-12-08: Main window shell (issue #80)

| Choice | Rejected | Why |
|---|---|---|
| A Timeline of dictations, commands and meetings by day replaces History; the sidebar filters it (All, Dictations, Commands, Meetings) | Separate History and Meetings lists | The owner approved the Timeline home; one place shows what happened today. |
| An entry is a command when its saved `promptID` is the Command prompt's; entries without one are dictations | Guess from the output or the LLM messages | Exact for new entries, and old files decode unchanged. |
| A header drawn in the page under a hidden title bar | Toolbar items | Toolbar items draw a band and their own bezels; the approved header has neither. |
| Compare Models moves to the header's More menu | Keep them in the sidebar | The sidebar holds only the Timeline filters and the pages that set up each mode. |
| Meetings stays the existing list and detail until the meeting page is redrawn | Redraw it now | Keeps this change to the shell; the meeting page follows separately. |
| Render tests draw borderless windows far off every display | Titled windows placed off screen | AppKit moved titled windows back on screen during the run. |
| Loading a History page never deletes: a page fills the list only to the limit, and only a new entry applies retention on disk | Trim to the limit after every load | An entry saved while a page was being read could make that load delete an older saved entry and its audio. |
| Entry menus offer Delete (with the meeting page's confirmation), and Compare Models only for this Mac's entries | Compare for synced entries | Synced entries are read-only, like Reprocess: they are never sent to a model from another Mac. |

## 2026-12-08: Dark neutral theme (issue #80)

| Choice | Rejected | Why |
|---|---|---|
| Fixed surface colours per appearance (dark: black sidebar, #0A0A0B window, #121214 cards, #1F1F22 hairlines; light: the neutral light values) | System window and fill colours | The owner chose the darkest of the drawn levels; system colours are grey, not black. Light appearance stays and follows the same rule. |
| Lists keep native selection (click, arrow keys, VoiceOver) and stop drawing the highlight, and rows draw a lighter tone of their surface | Accent highlight; rows as buttons with no list selection | The accent highlight is blue and its white text is unreadable on a light tone; buttons would lose keyboard selection. |
| Switches keep the system accent; checkboxes, progress and links take a neutral tint, filled actions use `PrimaryButtonStyle` | A neutral app accent colour | A neutral accent would also grey the switches, and the accent-filled default button puts white text on it. |
| Focus rings, text selection and native menus keep the system accent | Override them | They are drawn by AppKit from the user's system accent; overriding them means replacing native controls. |
| Floating panels keep system fills (`panelCardFill`, `panelSeparator`) | The window card colours | They sit on material over other apps, not on the window background. |

## 2026-12-08: Detected meetings record the call app's microphone (issue #97)

| Choice | Rejected | Why |
|---|---|---|
| On System default, a detected meeting records from the input the call app is using (`kAudioProcessPropertyDevices`) | Always the system default | Me should be the voice the call hears, for example AirPods picked inside Zoom. |
| A microphone the user chose always wins | Call app first in every case | An explicit choice is respected; no new setting. |
| Manual meetings unchanged | Guess which app is the call | Without a detected app there is no reliable call process to ask. |
| If the call app's microphone fails to start, that run is ended and the meeting starts once on System default, with no gain change; a later stream restart looks the call app's microphone up again; a user stop or permission error never falls back | Leave the failed attempt running; raise the gain of a device the user did not pick | Only the stream that recorded counts, and a fallback should not touch an input's volume. |

## 2026-12-08: Retire the Codex and Hermes integrations (issue #120)

| Choice | Rejected | Why |
|---|---|---|
| Remove the Codex integration (and Hermes after it); keep Beeper | Keep them behind the Experimental badge | Not used, and both depend on third-party apps whose local interfaces keep changing. The app should be as light as possible. |
| Leave the retired features' UserDefaults keys, files and Keychain items on disk, unread | Delete them on upgrade | Deleting user data is irreversible and buys nothing; an older build or a downgrade still finds them. |
| Settings sync lists the retired keys as excluded | Keep syncing them, or strip them from the file | The merger keeps entries it does not sync, so older builds on other Macs still read their values. |
| Keep the shared floating response window and its `Hermes*` type names for Beeper | Rename it in the same change | Renaming is churn across many files and conflicts with the main-window rebuild; it can follow on its own. |

## 2026-12-08: Meeting microphone stream restarts instead of ending the meeting (issue #97)

| Choice | Rejected | Why |
|---|---|---|
| Restart only the ScreenCaptureKit stream on a stop that is not the user's or a permission's, 5 tries over about 9 s | Stop the meeting on any stream error | Device and route changes can end the stream while the meeting goes on; the tap, writers and timeline keep running. |
| The restart budget resets only when the installed stream delivers a microphone buffer | Reset after a successful start, or after some uptime | A stream that starts but never delivers cannot renew its own budget. |
| One `MeetingStreamRun` per meeting owns its stream, replacement, recovery task, stall timer and failure count behind a four-case state (running, recovering, starting, ended); start creates it, stop ends it, and an ended run ignores everything | A run token plus loose fields on the service; per-case flags | Loose fields let one run corrupt itself (a user stop that still restarted, a failed stream that kept counting, stop skipping the files); a state the run owns makes those impossible. |
| A microphone stall (6 s without buffers) is recovered like a stream error, and running out of attempts ends the meeting with what was recorded saved | No stall check, or retry forever | Buffers flow even in silence or mute, so five failed restarts mean the microphone is not recording; saying so beats recording nothing. |

## 2026-12-08: Keep microphone warm, opt-in (issue #112)

| Choice | Rejected | Why |
|---|---|---|
| Opt-in, off by default: after a dictation keep the same engine and microphone running for 30 s, 2 or 5 minutes, with a tap that drops every buffer | Nothing open between dictations, always; keep it open from launch | A Bluetooth headset switches to call mode each time its microphone opens, which delays the start. Keeping the input running is the only thing that skips the switch; holding the device without running it does nothing. Off keeps the light default. |
| Reuse only when the next dictation resolves to the same microphone, bound the same way, with the engine still running; a fresh file, tap, first-audio gate and session every time | Reuse whatever is open; keep the old writer | The warm path differs from a cold start only in start time. Any mismatch or failure releases it and starts cold. |
| Any microphone, not only Bluetooth; the settings subtitle names the costs (microphone indicator on, headset music in call quality) | Bluetooth only; automatic caps when media plays | The owner picks the time; a wired mic gains little but nothing breaks. |
| Release when the time runs out, measured from the moment capture turns warm and checked again at reuse (an expired hold always starts cold), or on sleep, display sleep, screen lock, user switch, any display change (covers a lid closed onto an external display), a route change, a meeting starting, a microphone setting change and quit | Release on the timer only | An open microphone should never outlive the reason for it. Releases run on the thread that triggers them, never behind the recording's file close. The deadline counts from just before the tap swap; a release event during the swap cancels the hold. A warm start opens its file first and only then takes the hold and swaps the tap in one short step, so an expiry during preparation wins and the start goes cold. The setting is read at the hold itself, and a meeting's start releases the microphone before it opens it and blocks new holds until it ends. With the setting Off nothing of this is built. A legacy-recorder flag set outside the app is caught at the next start; a route change that keeps the engine's format and a screen saver that neither locks nor sleeps the display wait for the timer. |

## 2026-12-08: Meeting call audio survives output changes (issue #97)

| Choice | Rejected | Why |
|---|---|---|
| Rebuild the system audio tap after a default-output change or wake, stopping the old tap first | An overlapping in-place swap | Stop-then-start cannot duplicate audio; the short gap is padded in the saved file and stays visible in transcript times. |
| Event triggers only | A callback or digital-silence watchdog | Telling a broken tap from a quiet call needs output-activity probes that only real hardware can validate; churn during silence would cost gaps and CPU. |
| Keep the IOProc as is (replaced on 2026-12-22, issue #214) | A lock-free ring buffer rewrite | No observed defect; any glitch would touch only our own capture. |
| Three retries, then a warning in the meeting overlay and status | Stop the meeting, or fall back to ScreenCaptureKit audio | The microphone keeps recording; a later output change or wake tries again. |

## 2026-12-08: Local server LLM cleanup (issue #94)

| Choice | Rejected | Why |
|---|---|---|
| A local Ollama or LM Studio server, reached through its OpenAI-compatible API; its models are favorites with a `local:` prefix | Run a model inside the app with MLX | Nothing resident in the app and no new linked dependency. A built-in model needs MLXLLM compiled in, roughly 500 lines, about 1 GB resident for a 1.5B model, and small models over-edit the cleanup prompt. |
| No key, no app headers and no OpenRouter `provider`/`reasoning` fields to the local server | Reuse the gateway request as is | A local server needs none of them, and a key must never go to a host the user typed. |
| Plain http only to localhost, 127.0.0.1 or ::1; any other host must be https and typed by the user | Allow LAN http | A cleanup request carries the transcript and screen context. |
| The base URL stays on each Mac; local favorites sync like every added model; selection is per Mac (#83) | Sync the URL | A host and port belong to one Mac. A synced local favorite selected on a Mac without the server only falls back to the raw transcript. |
| No built-in on-device model for now (owner's decision) | Build MLX cleanup next | It would link the large MLXLLM library and hold about 1 GB while in use, against the lightness goal; the local server route covers the need. |
| The existing cleanup timeout and raw-transcript fallback, with a readable "not running" or "did not answer" error | A separate local timeout or a reachability probe before each dictation | A refused connection fails at once; a probe would add a request to every dictation. |

## 2026-12-08: Local live streaming dictation (issue #93)

| Choice | Rejected | Why |
|---|---|---|
| Parakeet Unified Live: FluidAudio `StreamingUnifiedAsrManager`, 2.08 s tier (`70_13_13` int8), as a Parakeet model choice | Parakeet EOU 120M (160 ms), Nemotron streaming (English, 560 ms and up), the 1.12 s or 0.32 s Unified tiers | Same weights and punctuation as Unified; decoder, joint and vocab are shared, and meetings already download this encoder. Measured on synthetic speech: same text as batch Unified on 42 s and 5 s clips, first live text about 2 s in, about 2% of one core while recording. The 1.12 s tier came in only 0.4 s sooner, with a 591 MB extra download. |
| A model in the existing Parakeet picker (download, status row, Retry) | A separate "live preview" toggle | No new setting: choosing the model is the opt-in. Batch Bark Clean stays the default. |
| Only the streaming model loads while it is selected | Keep batch Unified loaded for a final batch pass | Each Unified encoder holds about 580 MB of Neural Engine memory. The stream matched batch, so a batch pass would double memory for no measured gain. |
| The empty-stream fallback runs the backup recording through the same streaming model | Fall back to batch Unified | One model in memory; the stream over a whole file is the same decode. |
| A load failure keeps the files; Retry loads them again | FluidAudio's purge-and-refetch loader | Same rule as Cohere Nano: never delete a model automatically. |
| No vocabulary boosting yet | Boost the stream | Boosting a stream is configured per manager and cannot be turned off without reloading it; left out to keep this small. |
| While a dictation that started a live session runs (until its final text, WAV fallback included), a model change loads nothing, now or later; History Reprocess is off while any dictation records or finalises | Defer the load and run it after the session | One decoder at a time, with no queued work to race the fallback; the new model loads on next use like any cold model. |
| No prewarm decode | Prewarm like the batch models | The first chunk decodes while the user is still speaking, so there is no cold decode to hide. |
| A live session started with the recording owns that dictation: a stop-time selected-text voice override changes neither the provider nor the settings used for the result or the WAV fallback | Let the override pick another model at stop | The stream has already heard the whole recording; switching at stop would load a second model for a worse or slower result. |

## 2026-12-08: History and meetings sync one way (issue #83)

| Choice | Rejected | Why |
|---|---|---|
| Each Mac publishes its own history entries and meetings into its own folder (`iCloud Drive/WonderWhisper/Records/<folder id>/`) and only reads the others' | One shared library every Mac edits (#84, #108) | A single writer per folder means no merge can overwrite or drop another Mac's records. #84 lost records on a first enable with different history limits; #108 is superseded. |
| Other Macs' records are a cache kept apart from own records, never saved into History or Meetings and never counted by retention | Copy imported records into the local library | Retention and cleanup can only ever act on this Mac's own records, so a small limit on one Mac can't remove anything from another. |
| A user's delete on any Mac (own or imported) writes a tombstone into that Mac's folder, journaled and flushed before anything is removed; tombstones are never removed and delete always wins; the owner moves its copy and audio to the Bin | Deletes stay local; or the owner unlinks | Deleting a dictation on one Mac and seeing it reappear from another is the worst outcome. The Bin keeps an accidental delete recoverable. Tombstones come only from an explicit delete, never from retention or a missing file. |
| Imported meetings are read-only (no edits, resume, exports or webhooks); delete still works | Edit another Mac's meeting | An edit would need a second writer for the owner's file, which is exactly what the one-way design removes. |
| History has no delete action yet, so history tombstones only come from a future delete action; meetings already have one | Add history delete in this change | Keeps this change to the sync itself. |
| Turning the switch off removes imported copies from this Mac (they are a cache and rebuild on the next enable); own records are never touched; deletes made while off stay on this Mac | Keep stale copies while off | A Mac with sync off shouldn't keep showing another Mac's records that may since have been deleted. |
| The folder id is random and stored with the Mac's hardware UUID; a Migration Assistant clone mints its own | Use the computer name or copy the id | Two Macs writing one folder would break the single-writer rule. |
| A file that isn't downloaded or can't be read keeps its cached copy; only a readable listing without it drops a record. Envelopes carry `schema`; a newer schema is ignored and never rewritten | Treat unreadable as deleted | An evicted or half-synced file must never look like a delete. |
| Text and metadata only | Sync audio and screenshots | Size and privacy; recordings stay on the Mac that made them. |

## 2026-12-08: Model selection stays on each Mac (issue #83)

| Choice | Rejected | Why |
|---|---|---|
| Sync added models, prompt templates and the prompts in use, but not which model is selected | Sync the selection too, as before | On-device models are downloaded per Mac and a Mac may want a lighter model; the owner asked for the models and prompts, not the choice. A Mac keeps whatever selection it has at upgrade. Entries an older build already wrote to `settings.json` are left untouched, so older builds keep syncing them among themselves. |

## 2026-12-08: Cleanup guardrails (issue #90)

| Choice | Rejected | Why |
|---|---|---|
| Keep the raw `<INPUT><TRANSCRIPT>` envelope | JSON-escape the transcript | Every request, and so every existing prompt's results, would change; custom footers describe the raw form. |
| No `max_tokens` on cleanup | A cap of about 1.15× the input | Reasoning tokens count against it on OpenRouter, list formatting runs longer than the input, and prompts that expand text would be cut silently. |
| One do-not-answer line and a question example in the default dictation footer; an unedited saved default upgrades once, an edited footer never | A new rule for every prompt | Only users on the default prompt change; anyone who edited the footer keeps exactly what they wrote. |
| In dictation cleanup only, strip leading think blocks under one closed rule: the sent text has no think tag, the answer starts with one or more `<think>…</think>` blocks containing no "<", and what follows is non-empty with no think tag | Parse tags case by case, or strip for every caller | Case-by-case parsing kept missing shapes; one check either holds or leaves the answer untouched. Command, meeting notes and Ask can legitimately show a think block, and text the user dictated is never removed. |

## 2026-12-08: Adaptive release tail (issue #91)

| Choice | Rejected | Why |
|---|---|---|
| Never shorter than 200 ms, compared in whole nanoseconds rounded down | Finish early after quiet around the release; a float comparison with slack | A user who resumes after a pause would lose the start of the word the fixed tail keeps. |
| Keep recording past 200 ms while speech is still running (5+ speech frames, gaps up to 40 ms), until the last 160 ms of audio time is covered by quiet frames with strictly increasing timestamps no more than 25 ms apart, or 600 ms | A fixed 200 ms; counting quiet frames | A user who releases mid-word lost the end of it. Equal, backwards or overlapping timestamps proved 20 ms of quiet as 160 ms, so they never count. |
| Noise floor = the clip's quietest frame with signal, a dead band between quiet (floor + 6) and speech (floor + 10) | A percentile floor, one threshold | A percentile rose onto a soft trailing "s" in tests and would have cut it; the minimum only errs towards keeping audio. |
| Frames stamped with the tap's host time; the tail is measured from when the stop reaches the controller | Arrival time, the physical key-up | Arrival is a tap late; measuring from the stop keeps the standard path never shorter than before, even behind a chord guard. |
| Fixed 200 ms on the legacy fallback, a custom tail, or without frame levels | Adapt everywhere | Unchanged behaviour wherever the rule has no data. |

## 2026-12-08: Quiet-speech silence rescue and digital-silence notice (issue #91)

| Choice | Rejected | Why |
|---|---|---|
| Below -50 dBFS, still transcribe when 12+ windows (180 ms) run at `max(-66, noise floor + 12)` dBFS, one quiet window bridged | Lower the fixed threshold | Soft speech on a low-gain mic in a quiet room sits at -51 to -60 dBFS; a lower fixed line would let room noise through on louder mics. The contrast and length rules keep clicks and hum out. |
| Tell the user when a clip of 0.4 s or more is exact zeros | Drop it silently like any silent clip | A real mic always carries noise; exact zeros mean the mic sent nothing (muted, lid closed, stuck), and the user would otherwise retry into the same dead mic. |
| No sample-rate renegotiation on digital silence | Switch the device's nominal rate and back to unstick it | It changes a system-wide device setting under any call or app using that mic, and its benefit is unproven now that each dictation opens a fresh engine. |

## 2026-12-08: Start chime waits for real audio (issue #91)

| Choice | Rejected | Why |
|---|---|---|
| Play the start chime when the mic delivers its first buffer; a Bluetooth headset's first buffer at -70 dBFS or louder, capped at 2.5 s | Chime the moment recording is requested | A headset streams silence while it switches to call mode; a chime before that invites the user to talk into nothing. |
| Recording starts exactly as before; only the chime moves | Hold the recording until the mic is live | Holding would lose audio and add latency; the backup WAV already captures everything. |
| No late chime after a cancel or stop | Play it anyway | A chime after the user gave up is noise. |
| Leave the chime player as is | Rework `SoundFeedback` (long-lived engine, idle release, output route listeners) | It works today; a rework is a separate change with its own risk. |
| Legacy capture fallback chimes at start as before | Gate it too | The fallback is the old behaviour on purpose. |

## 2026-12-08: Bluetooth and closed-lid microphone routing (issue #91)

| Choice | Rejected | Why |
|---|---|---|
| Following the system default, dictation passes over a Bluetooth headset for the built-in or a wired mic | Record from the headset | Opening a headset's mic switches it to low-quality call audio, cutting music to mono for the length of the dictation. |
| No Settings toggle; choosing the headset in Preferred order is the way to use it | A "Use Mac microphone instead of Bluetooth" switch | Same outcome with no new setting; an explicit choice always wins. |
| A closed lid skips the built-in mic, explicit or default; when it is the only real input the start fails as an unavailable mic | Record from it anyway | A MacBook disconnects its mic with the lid closed, so it records silence. |
| A stand-in that fails to open fails the start; only a mic the user chose falls back, by the same rules | Retry on the system default | The default may be the headset or closed-lid mic the rules passed over. Gain is only raised on the mic actually opened. |
| Virtual and Continuity inputs never stand in | Treat them like wired mics | They are often aggregates or a phone that is not at hand. |
| Route at each dictation start (and when Settings opens) | IOKit lid and Core Audio device listeners | Each dictation already resolves its mic; listeners would only refresh an open Settings pane. |
| Only the device-bound capture path routes | Route the legacy fallback too | The fallback is the old behaviour, unchanged on purpose. |

## 2026-12-08: Device-bound dictation capture (issue #91)

| Choice | Rejected | Why |
|---|---|---|
| One `AVAudioEngine` per dictation, bound to the chosen mic through `kAudioOutputUnitProperty_CurrentDevice` | Keep `AVAudioRecorder` and switch the macOS default input | Switching the default took up to 1 s at start and again at stop, and moved every other app's microphone. |
| One tap feeds the backup WAV, the streaming sink and the meter | `AVAudioRecorder` plus a second engine for Soniox/xAI | Two input streams on one device for streaming engines; one pass is lighter and keeps file and stream identical. |
| Backup WAV written incrementally on the audio queue | Keep samples in memory and hand them to the silence gate and local models | Real timing logs show audio prep at 0-1 ms; a memory path would add a second API to every engine for no measurable gain. |
| `AVAudioEngine` on the input unit | A raw Core Audio HAL IOProc stack | The HAL route needs its own format, ring-buffer and route recovery code; the engine already handles them. |
| Route change mid-recording: restart the tap on the new format (at most 3 times, older taps' buffers dropped); if that fails, end the dictation and keep what was recorded | Stop on any change; or leave the dictation running with no input | Opening a Bluetooth mic can change its format right after start; stopping would end those dictations, and a silent running dictation hides the failure. |
| Stop is one sequence on the audio queue; the stream is detached only after the file is closed | Detach the stream, then stop the file | A buffer queued between the two steps reached the file but not the stream. |
| Hidden `audio.capture.legacyRecorder` fallback for one release | A Settings row, or no fallback | Real hardware varies; this gives a way back without adding UI. |
| Multichannel input: one channel per session (channel 1, or the louder one in the first buffer with signal, then locked), after `AVAudioConverter` normalises any layout to planar Float32; the file, stream, meter and gates all use it | The converter's downmix; averaging the channels that carry signal | The downmix wrote silence for discrete layouts; averaging cancelled opposite-polarity channels and stepped in level when a channel woke up. |

## 2026-12-08: Cohere Transcribe 2 Nano on device (issue #82)

| Choice | Rejected | Why |
|---|---|---|
| Nano through FluidAudio's `CoherePipeline` (Core ML, Neural Engine) | A GGUF runtime (CrispASR), an MLX port, or Python `mlx-audio` | A library route in the package that already runs Parakeet: no second native runtime, no port. Measured on an M4 Pro: about 150 ms per 5 s utterance warm and a 515 MB download. In the app process it adds about 650 MB of footprint while loaded, which the idle unload gives back. |
| FluidAudio pinned to revision `5ce73147` (main, 7 Dec 2026) | Wait for a tagged release | Cohere support is merged but not released. **This pin is a revision on an unreleased Beta: move it to the first tagged FluidAudio release that contains `CoherePipeline` with `.transcribe2Nano`.** The other upstream changes since 0.18.5 are TTS work and a Phonon-2.5-only encoder placement change the app does not use; the Parakeet benchmark is unchanged. |
| No full 2B model on device | Offer Transcribe 2 (2B) locally | FP16 only (INT8 breaks it): about 4 GB to download and 4.2 GB resident, against the app's lightness goal. The 2B model stays a cloud engine. |
| Same idle unload as Parakeet ("Keep model in memory", busy check, key-down reload) | Keep Nano resident while selected | It must not sit in memory unused; reusing the existing setting adds no new preference. |
| Verbatim transcript mode | `clean` | Matches what the other engines return; cleanup is the LLM step's job. |
| Download from Settings; a dictation with no model fails with a clear message | Download on the first dictation | A 515 MB download inside a dictation would stall it for minutes. |

## 2026-12-07: Ask tab in the live meeting window (issue #33)

| Choice | Rejected | Why |
|---|---|---|
| Retrieval step: search the vault per question and send the best excerpts | Give the model search/read tools | The app's AI client has no tool-call support; adding it would mean a tool loop on two gateways for one feature. Retrieval is one bounded request whose vault reads are fully under the app's control. |
| Long meetings: recent turns verbatim, earlier turns condensed and evenly sampled, all local | Summarise the earlier part with an extra model call | No added latency or failure point, deterministic and testable; the recent part, where most live questions point, stays exact. |
| Meeting-notes model and key | A new Ask model setting | No new setting or key; the notes model is already chosen for meeting content. |
| A separate `MeetingAskController` | Chat state on `MeetingCoordinator` | Streaming text would republish the coordinator and redraw the transcript per token. |
| Save finished turns in `MeetingSession.askTurns` | Keep the chat in memory only | One optional field decoded with a default is cheap and backwards compatible; a resumed meeting keeps its chat. |
| Confine reads by real path (`realpath`) | Prefix checks on the joined path | Catches `..`, absolute paths and symlinked files and folders that point outside the vault. |
| "Search my Obsidian notes" remembered per Mac, not synced | Per meeting, or synced | A privacy choice tied to a per-Mac folder; a user who turns it off expects it to stay off. |
| Ask is the second tab | Last tab | The issue asks for it beside the transcript. |
| An answer stream is complete only on `[DONE]` or a `finish_reason`; a close before either is an error with Retry | Treat any clean close as done | A gateway that drops mid-answer would otherwise save a truncated answer as if it were whole. `finish_reason` still counts so providers that close without `[DONE]` keep working. |
| Cite notes by vault path; a title counts only when one sent note has it | Cite by title | Two notes can share a filename in different folders; a path never guesses. |

## 2026-12-07: Interface redesign on one design system (issue #54)

| Choice | Rejected | Why |
|---|---|---|
| Settings as a sidebar of pages | Keep 8 toolbar tabs | 8 tabs barely fit at 680 pt and collapse to an overflow chevron; a sidebar scales, and it is the layout the reference pointed at. |
| Keep the grouped `Form` as the settings card | Custom card views | The system form already gives native cards, keyboard navigation, VoiceOver and Increase Contrast; the components only enforce the text budget on top. |
| Long help in an info popover | Footers and two-line subtitles | Most of the text on a page was help few people read twice; one click away keeps it without the noise. |
| Notes / Transcript switch only for finished meetings with notes | A switch on live meetings too | Live transcript following (#37) stays exactly as it was. |
| Rendered evidence (offscreen, composited when capture is already allowed) | Hands-on QA windows during the day | Opening Settings brings a window forward over the user's work; renders show the real views at real sizes in both appearances. |
| Keep `Radius.panel` (16) for floating windows | Fold it into `card` (10) | The overlays sit beside system windows, whose corners are larger than a card's; 10 pt looked boxy next to them. |
| Live meeting header on two rows only when the title would be cut | Always two rows, or truncate the title | One row keeps the panel short at the default size; the second row appears only when the meeting name would not fit beside the controls. |

## 2026-12-07: Read-only MCP server for meetings (issue #38)

| Choice | Rejected | Why |
|---|---|---|
| Own minimal Streamable HTTP server on Network.framework | The official Swift SDK (`modelcontextprotocol/swift-sdk` 0.12.1) | The SDK's HTTP server transports need a separate HTTP server (its example uses SwiftNIO) and bring swift-log, swift-system and eventsource. Three read-only tools with JSON replies need little JSON-RPC; fewer dependencies and less surface. |
| Dual-era: `2026-07-28` stateless plus the `initialize` handshake of `2025-03-26` to `2025-11-25` | Only the newest version | Most agents still speak the handshake versions; supporting both on one stateless endpoint costs little. |
| JSON replies only, no sessions, one request per connection | SSE streams, `Mcp-Session-Id`, keep-alive | Nothing to stream and nothing server-initiated; less state for a hostile client to hold. |
| Bind 127.0.0.1, remote access via Tailscale Serve outside the app | Listening on all interfaces, or running `tailscale` from the app | The app never exposes itself on the network; the user controls the tailnet set-up. |
| One bearer token, behind an `MCPAuthenticating` protocol | OAuth, several tokens | Simple to set up now; another scheme can be added later without touching the server. |
| Failed-auth limit is global and the right token passes during it | Per-client limit, or blocking everyone | Behind Tailscale Serve every request comes from 127.0.0.1; a bad client must not lock out the real agent, and the 256-bit token cannot be guessed. |
| Read meeting files directly and read-only | `MeetingSessionStore.loadAll()` | `loadAll()` rewrites the manifest of a meeting still recording as interrupted. |
| Fixed default port 7373, user-editable, failure shown | Picking a free port | Agents are configured with a URL; a silent port change breaks them. |

## 2026-12-07: Latest transcription models (issue #32)

| Choice | Rejected | Why |
|---|---|---|
| OpenRouter Voice default `openai/gpt-transcribe`, retired ids mapped to it | Keep `gpt-4o-mini-transcribe` until shutdown | OpenAI shuts the GPT-4o transcribe family and Whisper 1 down on 26 Feb 2027 and names `gpt-transcribe` as the replacement. Faster in our smoke test (1.1 s vs 1.8 s); about 1.5x the per-minute price. |
| Map retired ids at load and at request time | Load-time only | Prompt overrides and synced settings can still carry an old id. Settings' model field and the menu bar's custom ID prompt take free text, so bare ids such as `whisper-1` are mapped too. |
| Groq, xAI and Soniox unchanged | Pin xAI's model id in dictation | All already on the provider's latest; xAI dictation omits `model`, which means its best model. |
| FluidAudio 0.18.5 | Stay on 0.18.0 | Decoding and vocabulary fixes for the models we ship; no API change and no file-set change, so no re-download. |
| Add Nemotron Unified as an opt-in model | Phonon-2, Phonon-2.5, Parakeet Redux, Bark 3.0 verbatim, Nemotron 3.5 Transcribe Lite, Cohere, SenseVoice, LFM3-Audio | Nemotron Unified is the only candidate that is clearly better at something (punctuated multilingual dictation on the Unified pipeline). The others are near-duplicates of Ultra or Unified, less accurate for dictation, or need a new pipeline. |
| Nemotron in automatic language mode | Feed the app language as its prompt | Automatic mode transcribed en/de/fr/es correctly; a fixed prompt would need a reload per language change. |
| Default stays Bark Clean | Make Nemotron the default | Bark Clean is better for English dictation; Nemotron wins only off English. |

## 2026-11-04: Soniox STT v6 for dictation and meetings (issue #23)

| Choice | Rejected | Why |
|---|---|---|
| Switch to v6 now | Wait for the 15 Dec 2026 auto-route | We see the format changes in testing rather than in users' dictation. |
| Spoken commands applied by the cleanup rules | A local parser on the transcript | Telling a command from a literal word ("trial period") needs context; a parser would misfire. |
| Raw output stays verbatim | Applying commands without cleanup | Raw mode promises the words as heard. |
| Upgrade only exact previous defaults | Overwrite all saved rules, or never upgrade | Keeps every customisation while unedited installs get the new rule. |
| Auth header fix in this issue | A separate issue | Same file and the same live sessions to test; deadline 15 Jan 2027. |
| Key in the header only, no `api_key` in the start message | Send both during the transition | A live v6 session confirmed the header alone authenticates, and a wrong header key is refused. |
| Agent features unused | Turning on agent text input | They need the agent's own reply text, which dictation and meetings do not have. |
| Recovery terms rebuilt at recovery time from the session's names | Persist the live terms with the session | Same builder policy as the live streams without a new stored field; names, the main win, come from the session either way. |

## 2026-11-03: Meeting webhooks for MausBot automations (issue #20)

| Choice | Rejected | Why |
|---|---|---|
| Add `Idempotency-Key` and `X-Webhook-Event` alongside the existing headers | Rename the `X-WonderWhisper-*` headers | Existing receivers and signature checks keep working. |
| One delivery id string in body and headers | Leave header and body casing different | A receiver comparing them, or a bot reading MausBot's "Delivery ID", sees one value. |
| Move a pasted secret into a Keychain header | Keep it in the URL | URLs sit in plain preferences; header values stay in Keychain. (Endpoints are already left out of settings sync.) |
| Don't migrate saved endpoints | Migrate on load | A saved secret-in-URL address works; migration adds a Keychain write that could lose a working secret, for no gain. |
| MausBot defaults 40,000 bytes / 30 s / 30 s plus a formatted-length guard | Today's 3,800 / 7 s / 30 s, or no split | Few runs per note; 30 s apart usually stays under 3 unfinished runs (retries cover the rest); the guard catches notes where bytes alone would still be cut. |
| `ignored` and `captured` are delivered with a status, no retry | Treat as failure and retry | A retry gets the same answer; the fix is on the receiver. |
| Read at most 4 KB of a 2xx body, never store it | Ignore bodies, as today | Needed to tell these outcomes apart; the cap and no storage keep it safe. |
| Ship a receiver helper and `part.sha256` now | Leave assembly to each receiver after release | A run only sees its own part; without durable assembly a long note arrives as unrelated fragments. The checksum lets the helper prove the bot copied each part exactly. |
| An unsplit send to a MausBot address that would be cut fails with "turn on Split" | Split it anyway | Splitting changes the payload shape the user chose to turn off; failing is honest and the fix is one toggle. |
| Take the status as soon as the response headers arrive (per-task `URLSession` delegate) | `URLSession.bytes(for:)` | A connection that drops after a 2xx status must still count as delivered; the async bytes call can throw before handing back the status. |

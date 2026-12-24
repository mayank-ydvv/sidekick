# Changelog

## 0.10.0 — Look & feel modeled on HeyClicky (2026-10-02)
Measured from the running HeyClicky app (window captures, frame-by-frame timing), then rebuilt in Sidekick's own code.

| Area | Change |
|---|---|
| Cursor shape | blue `#327AF4` play-glyph triangle with a soft glow, at (+35, +25) pt from the pointer; sharper tip so its direction reads at any angle |
| Cursor follow | spring with a slight overshoot that settles in about 0.3–0.45 s |
| Cursor states | waveform bars while listening, faded triangle + spinner while thinking, glow pulse while speaking |
| Pointing | turns toward the target, flies there, lands with its tip on it, and stays until you move the mouse; no pulse ring or label |
| Notch status | closed notch has flared ears and widens to 352 pt to show Listening (cyan) / Thinking (magenta) / Speaking (orange) / Dictating / Working, or one-line messages, with a soft glow |
| Text bubble | the bubble next to the cursor is now optional and off by default |
| Notch timing | hover opens after 0.4 s and closes 0.06 s after leaving; peek 450 × 198 pt, full panel 907 × 626 pt |
| Peek | a messages list of Suggestions, buddies and recent chats (avatar, name, badge, time, preview, unread dot, file thumbnail) |
| Chat | 290 pt sidebar with a light-blue selected row; centered avatar + name pill; light-blue user bubbles with a tail; grey reply bubbles; typing bubble with "thinking · Ns" |
| Input | big blue "Hold Control + Option to talk" pill (release to send) next to a "Type…" pill, with the mascot peeking above; ⌃⌘A opens straight into the focused text field |
| Avatars | buddies are fluffy pastel clouds with "^^" eyes; Suggestions is a gradient sparkle |

**Hidden verification switches**
- `-debugCapturable YES`: lets screen capture see the overlays. Off by default, so the buddy stays out of screen shares.
- `-pointDemo YES`: makes the buddy point at the Apple menu, triggered by a distributed notification.

**Tests**
- 164 unit tests and 26/26 UI test checks pass.


## 0.9.2 — Suggestions: shortcuts, model note, voices, mic switching, UI tests (2026-10-01)
- **Settings → shortcuts**: record new hotkeys for push to talk, dictation, the always-on triple-tap key and the Home chord.
  - Changes apply live, and Sidekick's hotkeys are paused while you record.
  - Validation: at least two modifiers for holds, no duplicates, and no ⌘⇧ / ⌘⌥.
  - Warnings for ⌃⌥ while VoiceOver is on (also shown in the menu bar) and for fn on external keyboards.
  - All help text and spoken hints use your bindings.
- **Model note**: the bubble and the chat show when a different model answered and why, e.g. "lite model · fast model hit its free-tier limit · back in ~40s".
- **Voice by language**: each reply's voice is picked from its first sentence and kept for the whole reply.
  - Devanagari → a Hindi voice; Latin-script Hinglish → an Indian-English voice; other languages → the best installed voice for that language.
  - Your chosen voice is kept when it fits the language.
- **Mic switching**: on `AVAudioEngineConfigurationChange` (AirPods connected, USB mic unplugged), capture restarts on the new device and keeps what was already recorded. If the restart fails, the bubble says so.
- **Automated UI test run**: `./build.sh uitest` drives the installed app with synthesized keyboard and mouse events. It covers the hotkeys, ink, dictation, always-on, the notch (chord, hover, typing, resize, pop-out), the tutorial click, typing plus correction learning, mic switching and voices. It runs dry: no API calls and no typing into other apps. The exit code is the number of failures.
- 162 unit tests in total.


## 0.9.1 — Bug-hunt fixes (2026-10-01)
Found by running every feature against the live Gemini API (`-featureTest`, `-geminiProbe`) and by a code review.

**Gemini and models**
- The fast model rejected `thinkingLevel: minimal` (400). The client now steps down minimal → low → … and remembers what each model accepts. The default is now `low`.
- Free-tier quotas:
  - `limit: 0` (Pro isn't on the plan) → `quotaUnavailable`, no retries.
  - Temporary limits ("retry in 48s") → `rateLimited`, with a correct message.
- Model fallback chain: smart → fast → cheap for talk, chat, agents and `web_search`.
  - Talk gives up on a model after 6 s with no first token and remembers the failure for a while.
  - Agents wait out short rate limits instead of failing.

**Memory and language**
- The memory updater no longer learns preferences from Sidekick's own replies or from what's on screen. It only learns what the user states.
- Replies follow the language of the user's words, not the language on screen.

**Hotkeys and overlay**
- Releasing extra modifiers no longer starts push-to-talk or counts as a ⌃ tap.
- After the event tap times out, it resyncs with the real modifier state.
- Ink capture can't leave the overlay blocking clicks.

**Dictation**
- Dictation always hands the mic-level callback back, so the talk ring keeps moving.

**Notch and chat**
- Auto-close checks the panel's real first responder, so it no longer closes while you type or stays stuck open.
- Edge-resize no longer compounds.
- Pressing Enter while a reply streams keeps the draft and attachments.

**Agents and skills**
- Proactive suggestions are truly read-only, limited to a tool allowlist.
- A busy agent now tells you, instead of silently dropping a buddy or voice task.
- Skill drafting uses the cheap model and shows errors.

**Tests**
- 154 unit tests in total.


## 0.9.0 — Phase 9: polish (2026-10-01)
- **Quiet mode**: Sidekick goes silent when another app holds the mic (CoreAudio listener), during screen sharing, or in Focus (best effort). No voice, no unprompted bubbles, and routines are deferred.
- **Proactive suggestions** (off by default): a read-only headless agent runs in the morning (and optionally the afternoon) and shows 2 task cards in Peek — approve, adjust or dismiss. It backs off after 3 days of being ignored (1 → 2 → 4 → 7 days).
- **Settings by voice**: a `[SETTING]` tag plus a settings map in the prompt, so you can say "talk slower". Every change waits for a spoken "yes".
- **General settings**: launch at login (SMAppService), a quick-peek-on-hover toggle, a quiet-mode toggle, and an onboarding tutorial (the buddy circles the Apple menu and waits for your click).
- **Polish**: friendly one-line errors (offline, timeouts, unreachable server). Motion tokens fall back to short fades when Reduce Motion is on.
- **Notch performance**: content is laid out once at its final size and only the mask animates. The shadow fades instead of growing, and the content stays mounted between opens. The 30 Hz mic timer was removed.
- Result: 48 → 59.1 fps, idle CPU 0.6%.
- **`-selfTest`**: measures the spec §3 numbers inside the real app.
- **Instruments (Time Profiler, 75 s self-test run)**:
  - The run covered launch, Whisper load and warm-up, 3 transcriptions, 5 screenshots, 4 notch open/close cycles, and idle time.
  - The main thread was busy about 1.9 s in total (≈2.6% average). Most of that is SwiftUI graph updates during the notch morphs.
  - **0 potential hangs.** No single Sidekick function dominates: `NotchUIState` mutations ≈59 ms; JPEG encoding ≈16 ms over 5 captures.
- **Tests**: 148 unit tests in total. New ones cover settings changes (validation, clamping, yes/no), the `[SETTING]` tag, suggestion back-off doubling up to 7 days, the suggestion JSON parser, and friendly errors.
- **Packaging**: an original app icon (generated by `scripts/make-icon.swift`), `scripts/make-dmg.sh` (local or Developer ID signing plus notarization), and a README.


## 0.8.0 — Phase 8: buddies, routines, skills, notes, MCP (2026-10-01)

### Added
- **Buddies**: persistent named agents. Each one has a role, a folder (`~/Sidekick/Buddies/<name>/`) with `MEMORY.md` (the last 40 dated lines of what it did), its own conversation, and an original generated avatar (5 shape styles × 8 hues, derived from the name).
  - Two defaults: General Helper and Tutor.
  - Create them by asking ("make me a buddy that…"), through the agent's `buddy_create` tool, or in Settings → buddies.
  - Typing in a buddy's chat runs that buddy as an agent. Results come back as unread.
  - Archive and unarchive them; archived ones still show when you search.
- **Routines**:
  - Schedules accept `daily 21:00`, `9pm`, `weekdays 9:30am`, `weekly mon 08:00`, `friday 1800`, `every 3 hours`, or 5-field cron with lists, ranges and steps.
  - `RoutineScheduler` keeps one timer for the earliest due run, using a **min-heap** (O(log n)).
  - It re-checks on wake and when the network comes back. Missed runs while offline retry in 15 min and don't count as failures. A routine pauses after **3 real failures**.
  - Runs are **headless**: no card, no questions, and anything needing approval is declined and mentioned in the summary. The result lands in the buddy's chat as unread, so the notch shows a dot.
  - Settings → buddies: add routines (with a live preview of the parsed schedule), enable / pause, run now, delete.
- **Skills library**: markdown files in `~/Library/Application Support/Sidekick/Skills/` with `name`, `description` and `triggers` frontmatter.
  - 10 starter skills: concise answers, beginner explanations, code reviewer, email in my style, Hinglish mode, patient tutor, meeting notes, design critic, productivity coach, careful with facts.
  - Enabled skills go into voice, chat and agent prompts (capped at 2000 characters). Skills with triggers only apply when your message mentions one.
  - Settings → skills: toggle, edit, delete, "create a skill" (describe it → the fast model drafts it → you edit), import or export `.md`.
- **Notes wiki**: `~/Sidekick/Notes/`, one file per topic. Saving appends with a date and auto-links mentions of other topics as `[[Topic]]`.
  - Agent tools `wiki_save` / `wiki_search` handle "save this…".
  - Assistant messages have a "save to notes" action. Notes are listed in the sidebar and open in a reader view.
- **MCP client**: JSON-RPC 2.0 over **stdio** (newline-delimited; launched through a login shell so `npx`/`uvx` work) and **Streamable HTTP** (JSON or SSE replies, `Mcp-Session-Id`, an optional bearer token).
  - It runs initialize → `tools/list`, and each server tool becomes an agent tool named `mcp_<server>_<tool>`.
  - Tool schemas are sanitized for Gemini.
  - Tools that aren't marked `readOnlyHint` **always ask** before running.
  - Settings → connections: add (stdio command or URL, env vars stored in the **Keychain**), see status and tool count, reconnect, remove.
- **Notch chat**: the sidebar shows buddies (with avatars and unread dots) and notes. Peek shows buddies with unread dots and each one's 3 newest files, which you can drag out or click to open.
- **Delete all data** now also clears buddies, skills, notes and MCP servers and their tokens.

### Tests
- 140 unit tests in total. New ones cover schedule parsing and next-run math (daily, weekdays skipping weekends, cron steps), min-heap order, skill parsing and triggers, the prompt cap, skill library save/toggle, wiki auto-link/append/search, buddy names and avatars, MCP tool parsing and schema sanitizing, SSE parsing, tool naming, env parsing, and a **live stdio round-trip against a small Python MCP server**.


## 0.7.0 — Phase 7: computer use + always-on voice (2026-10-01)

### Added
- **Computer-use tools for agents**, Accessibility first:
  - `ui_read`: a screenshot of the frontmost app plus a numbered list of up to 200 actionable elements from a breadth-first walk of the focused window, with centers in 0–1000 (y, x) and the top-level menus. Only the newest screenshot stays in context.
  - `ui_click`: `AXPress` by element id; falls back to a synthesized click at the element (or at y,x), then warps the real cursor back.
  - `ui_type`: AX set-text into an element or the focused field, checked by reading the field back; falls back to typing unicode key events. It refuses secure (password) fields and text that looks like a card number or one-time code.
  - `ui_key` ("cmd+l", "return", "down", …) and `ui_menu` ("File > New Folder", walked through the AX menu bar and pressed directly).
- **Per-task permission**: "allow sidekick to use your mac for this task?" is asked once, on the first `ui_*` action of a run.
- **"controlling" banner**: a red "sidekick is controlling your mac · esc to stop" pill shows whenever synthesized mouse or keyboard events are sent. It doesn't appear in screen shares. Esc aborts the agent.
- **`open_url` accepts app deep links** from an allowlist (spotify, music, maps, slack, notion, figma, zoommtg, msteams, mailto). `file:` and `javascript:` are never opened.
- **Always-on voice**: triple-tap ⌃, or use the menu item.
  - It runs its own audio engine; macOS allows several input clients at once.
  - `UtteranceSegmenter` starts an utterance after 120 ms of voice, ends it after 600 ms of silence, and caps it at 30 s.
  - Each utterance takes a fresh screenshot and goes through the normal talk pipeline.
  - Listening pauses while Sidekick is thinking or speaking (so it doesn't hear itself), while you dictate, or while push-to-talk is active.
  - The buddy shows its ring while listening. The first time, it says headphones work best.
- **Agent prompt** gained a short "how to operate apps" rule.

### Tests
- 125 unit tests in total. New ones cover the segmenter (one utterance, short pauses, blips, 30 s cap), AX formatting, menu paths, key combos, the sensitive-text guard, dropping old screenshots, and the app-link allowlist.


## 0.6.0 — Phase 6: agents + tools (2026-10-01)

### Added
- **`[AGENT task="…"]`** (from a voice turn) starts an **agent run**. A **5-second cancel window** opens first: a countdown card with a cancel button. Esc or saying "cancel" also stops it.
- **`AgentRunner`**:
  - a Gemini **function-calling loop** on the smart model: at most 25 steps, 90 s per step, 60 s per tool
  - the model's turns are echoed back exactly as received, so Gemini 3 thought signatures survive
  - a built-in `ask_user` tool for missing info; answer in the card or by voice
  - says a one-sentence summary out loud when done
  - each run is saved in `agent_run` (steps and files as JSON), and the summary plus file list goes into the voice chat
- **Agent card** (top right, glassy):
  - slides in; steps tick off with check/cross animations and the step list collapses
  - an approval prompt shows the exact action, with allow / don't buttons, or say "yes" / "no" with ⌃⌥
  - files appear as QuickLook thumbnails: click to open, drag out to other apps
  - a follow-up box once the run is done, and a single bounce on completion
- **Tools**: each has a name, a JSON schema and a confirmation rule.
  - `open_app` and `open_url` (http(s) only)
  - `web_search` uses Gemini Google Search grounding and returns sources; `fetch_url` returns readable text
  - `files_list` / `files_read` / `files_write` are sandboxed to the output folder plus the folders you approve in Settings; the check blocks `..`, symlinks and prefix tricks. Overwriting a file needs approval.
  - `create_csv` (RFC 4180), `create_markdown`, and `create_xlsx` (a real OOXML file zipped with `/usr/bin/zip`; numbers stay numeric). They never overwrite: a name collision becomes "name 2.ext".
  - `notes_create` / `notes_search` (Apple Notes via AppleScript)
  - `calendar_list_events` / `calendar_create_event` and `reminders_list` / `reminders_create` (EventKit, full access asked on first use)
  - `run_shell` **always** asks first and shows the exact command; zsh, 30 s limit, runs in the output folder
- **Outputs** are saved in `~/Sidekick/Buddies/General Helper/`.
- **Settings → general**: a list of extra folders agents may use.

### Tests
- 114 unit tests in total. New ones cover path sandboxing, CSV escaping, unique names, overwrite approval, the XLSX contents (unzipped and checked), HTML → text, grounding sources, function-call parsing with thought signatures, timeouts, and the registry schema serializing to JSON.


## 0.5.0 — Phase 5: memory + notch home (2026-10-01)

### Added
- **Database**: GRDB 7.11 (vendored via `scripts/fetch-vendor.sh`). A single SQLite file in WAL mode, `sidekick.sqlite`, holds every spec §6 table:
  - `buddy`, `conversation`, `message`, `routine`, `agent_run`, `dictionary`, `usage_daily`, `setting`
  - `message_fts`, an FTS5 table kept in sync with messages
- **Memory**: `MemoryStore` keeps `PROFILE.md` and `VOLATILE.md` under `~/Library/Application Support/Sidekick/Memory/`. VOLATILE lines are date-stamped and expire after 7 days. Both files go into every voice and chat prompt, capped at about 800 tokens.
- **`MemoryUpdater`**: after a conversation, the cheap model returns a minimal line diff (`+`, `-`, `~ old => new`), applied in O(lines).
  - It runs 30 s after a conversation, or 2 s after phrases like "remember / forget / my name is / keep answers…".
  - Lines that look secret are rejected: cards, passwords, OTPs, API keys.
- **Notch app**:
  - finds the real notch from the screen's auxiliary top areas, or draws a virtual 180×32 pill on displays without one
  - hover check is O(1) on the top 6 pt band within ±20 pt of the notch; opens after a 120 ms dwell and closes after 350 ms outside unless pinned, typing, a menu is open, or you scrolled up during streaming
  - ⌃⌘A or clicking the notch opens it; Esc closes it
  - it never steals focus: a non-activating panel that becomes key only to type
- **Morph animation**: one spring (response 0.38, damping 0.82) grows the black shape out of the notch. Content fades in 80 ms later with scale 0.96→1 and blur 6→0, staggering header → messages → input 30 ms apart. Closing fades content out in 120 ms, then springs back.
- **Panel sizes**: Peek 420×150, Compact 720×520, and Expanded, which you resize by dragging the edges, is remembered, and resets on double-click. Pop-out turns the panel into a movable window whose frame and state persist; tuck-back returns it to the notch.
- **Chat UI** (original design):
  - collapsible sidebar: new chat, FTS search with debounce and prefix matching, history grouped Today / Yesterday / Previous 7 days / Older, a sliding selection pill, hover fades, rename / archive / delete (with confirm), and a show-archived toggle
  - header: editable title, Auto / Fast / Smart picker, pin, pop-out, close
  - empty state: a greeting using your name from memory, plus 4 suggestion chips based on the frontmost app
  - messages: your messages in bubbles on the right, replies full-width as markdown — headings, lists, quotes, tables, and code blocks with syntax highlighting, a language label and a copy button
  - streaming: only the streaming row re-renders, and `IncrementalMarkdown` re-parses only the open tail. There is a blinking caret, typing dots, and a Stop button.
  - auto-follow only when you're already at the bottom; otherwise a floating "jump to latest" button that pulses once when clicked
  - top and bottom fade masks on the message list
  - hover actions on messages: copy (icon morphs to a check), regenerate, edit & resend, read aloud, thumbs up/down
- **Input bar**: grows with your text (Enter sends, ⇧Enter adds a newline). Attach files with the button, by drag & drop, or by pasting images. There is an "include my screen" toggle, a hold-to-talk mic with a level ring, and a gentle shake on errors.
- **Shortcuts**: ⌘N, ⌘K, ⌘[ / ⌘], ⌘⇧S, ⌘,, and Esc.
- **Chat details**:
  - after the first reply, the cheap model writes the chat title
  - push-to-talk turns are saved (text only) in a daily "voice chat"
  - drafts are kept per chat
  - a dot on the notch shows unread chats
- **Settings**: new memory tab (edit both files, show in Finder, delete all memory). The usage tab has a monthly chart with Swift Charts, backed by `usage_daily`. A privacy section has "delete all data".
- **Moved to SQLite**: usage and the dictionary now live in the database. Legacy JSON is imported once.

### Measured
- The notch sits over the real notch: 179×32 pt on this MacBook Air.
- Idle CPU is 0.1% once warm. Launch peaks around 4% while Whisper loads.

### Tests
- 102 unit tests in total. New ones cover memory diff, secrets, expiry, markdown, the incremental parser matching a full parse for any chunk size, the highlighter, notch geometry, chat sections, and the DB (CRUD, FTS sync after delete, usage upsert, dictionary).


## 0.4.0 — Phase 4: dictation (2026-10-01)

### Added
- **Dictation hotkey**: hold **fn ⌃** to dictate into any app. Double-tap it for hands-free mode, which stops on another tap, after 3 s of silence, or after 8 s if nothing was said.
- **HUD**: a waveform pill at the bottom-center of the screen. It is click-through and doesn't appear in screen shares.
- **`TextCleaner`**:
  - removes fillers (um, uh, erm…)
  - turns spoken "comma / period / full stop / question mark / new line / new paragraph" into punctuation, without doubling punctuation Whisper already added
  - tidies spacing and capitalizes sentences
- **AI polish**: an optional Flash-Lite cleanup with a 3 s timeout. It is off by default; with it off, dictation never calls Gemini.
- **`TextInserter`**:
  - inserts through Accessibility (`kAXSelectedTextAttribute`) and reads the field back to confirm the value actually changed
  - falls back to paste: saves the clipboard, sets the text, sends ⌘V, and restores the clipboard after 300 ms, unless you copied something in the meantime
  - goes straight to paste for Electron apps (detected by their bundled framework) and Chromium browsers
  - adds a leading space when continuing right after a word
- **`PersonalDictionary`**:
  - after an insertion, an AX value-changed observer watches the field for 20 s
  - `CorrectionLearner` diffs the field in UTF-16 offsets and learns a small word fix, but only one inside the inserted text, not a rewrite, and checked with an edit-distance limit
  - learned spellings bias Whisper (initial prompt) and are applied as a whole-word replacement map
  - Settings → dictionary lets you view, add and remove entries
- **Screen-aware writing**: the talk prompt now has a `[TYPE text="…"]` rule. Ask with ⌃⌥ — e.g. "write a reply to this saying I'll be late" — and the draft is typed into the focused field.
- **Shared mic**: the talk and dictation hotkeys share one `AudioCapture` and won't start while the other is using the mic. Esc cancels dictation.
- **Hotkeys**:
  - the hotkey state machine now reports a clean `.tap` separately from `.cancelled`
  - `TapCounter` detects double and triple taps
  - the event tap supports several bindings at once

### Tests
- 85 unit tests in total.


## 0.3.0 — Phase 3: teaching + spatial context (2026-10-01)

### Added
- **Teaching mode**: a `TeachingSession` state machine runs explain → point → wait for click → verify → next.
  - The lesson starts when a reply contains `[WAIT_CLICK]`.
  - When the reply finishes, the coordinator waits for any pending AX snaps, then watches your next click.
  - A right click shows a green check, the buddy bounces, it says "nice!", takes a fresh look and asks for the next step.
  - A wrong click re-points at the target, with one spoken hint ("not quite, it's over here"). Re-pointing stops after 3 misses.
  - Spoken commands: "skip", "go back" and "stop" (plus Hinglish variants). These are handled locally, with no model call.
  - The bubble shows "step n of m".
- **`ClickObserver`**: NSEvent global and local `leftMouseDown` monitors, installed only while waiting for a click. They need no extra permission.
- **User ink**: while ⌃⌥ is held, you can drag on the screen to draw a red trail. The overlay accepts mouse input only during the hold. The strokes are burned onto the outgoing screenshot (red, 6 px) and the prompt says the marked area matters. The trail fades 1.5 s after release.
- **App skills**:
  - 21 starter skill files: Finder, Safari, Chrome, VS Code, Cursor, Xcode, Terminal/iTerm, Figma, Notion, Google Docs/Sheets/Slides, Excel, PowerPoint, Keynote, DaVinci Resolve, Final Cut Pro, FL Studio, Logic Pro, Photoshop, Canva, Slack, Gmail.
  - Each file lists what it matches (bundle ids and/or domains) in `match:` frontmatter. A site match beats the browser's own skill.
  - User files in `~/Library/Application Support/Sidekick/AppSkills` override bundled ones.
- **`ModelRouter`**: in auto mode it picks fast by default and smart for "think hard / explain in detail / detail mein…" or for questions of 45+ words. You can force fast or smart in Settings → ai.
- **`[ESCALATE]`**: if the fast model emits it, the stream is cut, Sidekick says "let me think about that." and the same turn is retried on the smart model, with its own thinking level and a larger output limit.

### Tests
- 69 unit tests in total. New ones cover the lesson cycle, hit testing, voice commands, router rules, the skills index, site-over-browser precedence, user overrides, every bundled skill having match keys, and ink burned at the right pixels.


## 0.2.0 — Phase 2: buddy overlay + pointing (2026-10-01)

### Added
- **Buddy cursor**: an original droplet-shaped buddy with eyes, whose tip points up-left. It follows the cursor, offset bottom-right, with a soft eased follow. Moods:
  - idle: breathes and blinks
  - listening: a ring reacts to your voice level
  - thinking: orbiting dots
  - speaking: an animated mouth
  - pointing
- All of this runs as Core Animation on the render server; the app itself uses 0.0% CPU at idle.
- **Overlays**: one click-through overlay panel per display. They sit above menus, don't appear in screen shares, and rebuild when displays change.
- **`TagParser`**: a single-pass streaming parser for `[POINT]`, `[CIRCLE]`, `[ARROW]`, `[HIGHLIGHT]`, `[STEP]`, `[WAIT_CLICK]`, `[ESCALATE]`, `[AGENT]` and `[TYPE]`. It handles quoted values containing `]`, escapes, loose number formats and malformed tags. 500 fuzzed chunkings are tested.
- **Annotations**:
  - hand-drawn ink with a wobbly, overshooting loop for circles
  - curved arrows with arrowheads, rounded highlight boxes, and pulse rings for points
  - a 300 ms draw-on animation, auto-fade after 6 s, and label pills
- **Pointing**: the buddy hops along a curved arc to its target and bounces on arrival. It returns after 4 s, or once the mouse moves more than 200 pt.
- **AX snapping**: a target snaps to the nearest actionable element within 40 pt, such as a button, menu bar item, field, link or tab. It probes 17 points around the target and uses the element's frame for circles.
- The cursor bubble now rides alongside the buddy.
- Settings → general: "show buddy" and "dock buddy in the notch".
- Menu → "show me the buddy": circles the Apple menu. It works without an API key.
- `Motion.swift` holds the shared animation tokens from spec §7b.
- Settings decoding is tolerant: new keys keep their defaults, and saved settings are never wiped.
- Latency logging: per-stage timings go to the unified log (`log show --predicate 'subsystem == "com.mayankyadav.sidekick"'`).

### Changed (speed)
- `./build.sh install` now builds Release.
- The TLS connection to Gemini is pre-opened when ⌃⌥ is pressed.
- The TTS voice is pre-warmed at launch.
- Speech starts at the first comma after about 24 characters, instead of waiting for a full sentence.

### Tests
- 56 unit tests in total.


## 0.1.0 — Phase 1: core talk loop (2026-10-01)

### Added
- XcodeGen project (`project.yml`): a menu-bar app (`LSUIElement`), not sandboxed, with WhisperKit 1.1 via SPM. `build.sh` builds it from the CLI.
- Onboarding window:
  - live status for the 4 permissions, polled once per second only while the window is visible
  - Gemini key check that costs nothing, then saved to Keychain
  - Whisper download/warm-up progress
- Push-to-talk on hold ⌃⌥: a `CGEventTap` with a 150 ms hold threshold, pre-roll capture, and cancel when another key is pressed. Esc is consumed only while Sidekick is busy.
- `AudioCapture`: AVAudioEngine → 16 kHz mono into a pre-allocated 120 s ring buffer, publishing an RMS level about 30×/s. Energy VAD trims silence.
- `WhisperKitSTT`: loads once, warms up, stays resident. Auto language detection, with an optional fixed language. Whisper markers like `[BLANK_AUDIO]` are stripped. If nothing is heard, it shows "didn't catch that" and makes no API call.
- `ScreenCapturer`: captures the display under the cursor with ScreenCaptureKit, excluding Sidekick's own windows. Long side is 1280 px, JPEG at 0.7, kept in memory only. Also collects the front app, window title and browser URL.
- `GeminiClient`: REST + SSE streaming. The latest screenshot is sent with the request; history is text only, capped at 10 turns. Retries 429/5xx with backoff. Retries without the thinking config if the model rejects it.
- `SentenceSplitter`: incremental, O(n). Strips tags, markdown and URLs from what gets spoken.
- `SystemTTS`: a sentence queue that starts speaking at the first full sentence. Pressing the hotkey interrupts it (barge-in), and Esc stops it instantly.
- `CursorBubble`: a click-through, non-activating panel that doesn't appear in screen shares. Shows the listening ring, transcript and streamed reply.
- `CostMeter`: per-model prices, daily totals, a warning at 80% and a hard stop at 100% (configurable).
- Settings with 4 tabs (general, voice, ai, usage). The general tab shows timings from the last run.
- 42 unit tests: ring buffer, VAD, hotkey state machine, sentence splitter (300 fuzzed chunkings), SSE parser and request body, prompt builder, cost meter, coordinate mapper, transcript cleaning.

### Measured (M-series Mac, Debug build)
- Whisper `small`, 3.7 s clip: first decode after warm-up 365 ms, then about 335 ms (budget for a 5 s clip: 700 ms).
- Load + warm from cache: about 6 s at launch, in the background.
- RSS with Whisper `small` loaded: about 210 MB (budget: 600 MB). Idle CPU: 0.0%.

## 0.11.0 — Natural voice
- Soft, human-sounding offline voice (Kokoro "Heart" by default; 8 soft female voices in Settings → Voice, with "hear a sample"). Hindi replies use the Priyamvada voice.
- Voice turns always speak; typed chat never does. Tests no longer flip the saved "text only" setting.
- Agent tasks run quietly (no card unless they need you), with an "auto-approve" setting (risky shell commands still ask).
- Buddy cursor: red, evenly rounded like HeyClicky's, moves in lockstep with the pointer, hides with it when idle or typing.
- Warmer, conversational personality in voice, chat and agent replies.

## 0.11.1 — Full test sweep fixes
- Web search works on used-up free keys (DuckDuckGo fallback when Gemini search grounding is out of quota).
- One shared, persisted memory of used-up models (voice, chat, tasks, search) — no more waiting on them every request.
- Backup model: 12 s stall watchdog + one fresh retry instead of a 30 s hang.
- Math cleanup no longer touches inline code or Windows paths; "do it anyway" task safety net only fires when the reply really carries out the command.
- Natural voice survives headphone/speaker changes; frees its model after 10 idle minutes and reloads when you start talking.
- Memory facts are no longer double-dated (which also broke the 7-day expiry).
- Voice transcripts fix the app's own name ("side cake" → "Sidekick").
- New: open_path agent tool; typed chat auto-attaches the screen when the message is about it; resize grips on the notch panel.

## 0.11.2
- Calendar & Reminders access (granted; Settings → General shows status with an "allow" button).
- Always-on "Concise answers" and "Fact checker" skills switched off; keyword skills stay on (they only apply when relevant).
- PROFILE.md is sectioned: About me, Work & projects, Preferences, People, Interests & habits. Old flat files are migrated on the next update.

## 0.11.3
- One-word answers work: short clips are padded to 1.5 s for Whisper (and retried as English if empty). Measured: "yes / yeah / no / okay / do it / yeah sure" 1/24 → 24/24, including quiet speech.
- Yes/no detection matches whole words and phrases (Hindi too); "now"/"know"/"book" no longer count as answers.
- Saying yes to an offer ("want me to open…?" → "yeah sure") always starts the task.
- Notch messages show in full on a strip below the camera notch (two lines for long ones) instead of being cut at 32 characters and hidden.

## 0.11.4 — Open things in the app you asked for
- open_url / open_path take an app ("open github on chrome" opens Chrome, not the default browser); a browser named in the task is honoured even if the model forgets it; missing apps are reported instead of silently using another one.
- App lookup understands short names and aliases (chrome, vs code, word, edge…) and finds apps anywhere via Spotlight.
- Bare domains ("github.com") open as https links.
- Test hook fix: an optimized-build crash in the talk probe (array ternary in an async function) — pattern not used in app code.

## 0.11.5 — Better listening and typing
- Whisper gets vocabulary hints: names read off the screen while you speak (Vision OCR, ~90 ms), names from memory and the personal dictionary. Measured on spoken test sentences: "Ravi Sharma", "Priya Mehta", "WhatsApp", "Rahul" now spelled right (were "raw sharma", "VHARTS app", "Rahool"). One-word answers skip hints (still 24/24).
- Agent typing: one character per event from a private event source with no modifier flags, after held modifiers are released — no more all-caps or shortcut keystrokes; works in apps that read only the first character of a multi-character event.
- ALL-CAPS text from the model is typed in normal case ("Ravi Sharma", "Hey") unless the user asked for capitals; typed text is shown in the task steps.
- Talk/agent prompts know transcripts can mishear names and short words; agents retry searches with shorter/similar spellings.

## 0.11.6 — "Correct what I wrote" replaces instead of appending
- New [REPLACE] action: corrections replace your selection, or the whole field you were writing in, instead of being typed next to it.
- The focused field's text (never password fields) is read when you press the talk keys and given to the model; the prompt asks for minimal fixes only (misspellings + grammar, same words/meaning/tone).
- Chromium/Electron apps (Chrome, the Claude app, Slack, VS Code…): accessibility is switched on for the app so its fields can be read; otherwise select-all + paste in that field.
- Only replaces in the app you spoke from; if you switched apps, the corrected text goes to the clipboard instead.
- Fixed synthetic shortcuts (⌘A, ⌘V, agent key presses) releasing with modifiers still "held" — this left ⌘/⇧ stuck (likely cause of earlier all-caps typing) and stalled pastes.

## 0.12.0 — Dynamic Island
- Now Playing from any app (Music, Spotify, YouTube in a browser…) via a tiny helper loaded by the system perl (MediaRemote is closed to third-party apps since macOS 15.4): album art + artwork-tinted waveform in the closed notch; hover card with scrubber, play/pause, next/previous, source app.
- Volume & brightness keys show their level in the notch (instead of the system pop-up); falls back to macOS when a device can't be controlled.
- AirPods/Bluetooth connect & disconnect with battery %, charging and low battery, mic/camera in use, ongoing calls with duration (FaceTime, Zoom, Teams, WhatsApp, Discord, Slack, Meet…), screen recording (with Stop), Focus changes (needs Full Disk Access).
- Timer and stopwatch (voice: "set a 10 minute timer for pasta", "start a stopwatch"), music by voice ("next song", "pause the music"), next-meeting countdown with a Join button and a "starting now" alert.
- File shelf: drag files onto the notch, drag them out later or AirDrop them.
- Screens without a notch get a matching one: MacBook-notch width, exactly the menu bar's height, attached to the top edge.
- Settings → General → Dynamic Island toggles for each group.

## 0.12.1
- Calls are detected only when the calling app itself is using the microphone (CoreAudio per-process input), so a screen recording with the mic while WhatsApp is open no longer shows a WhatsApp call; it shows as a recording.
- Island animations: the shape grows smoothly out of the notch and then the content fades in from a blur; on the way out the content fades first and the shape folds back slowly; switching items crossfades.

## 0.12.2
- Bluetooth alerts only for headphones/speakers and keyboards/mice/trackpads, never for iPhones, Watches, iPads or Macs (they connect silently for Handoff/Continuity); only after the device stays connected 2.5 s; not repeated within a minute; no keyboard/mouse alerts right after wake; disconnect alerts only for announced audio devices that stay disconnected.

## 0.12.3
- Fixed "still warming up my ears" forever: the speech model now loads from disk without a network check (launching at login before Wi-Fi made the load fail), retries automatically with backoff and after wake, and pressing the talk keys while it isn't ready triggers a reload. Clearer message during the one-time ~1 min optimization after an update.

## 0.12.4
- First words no longer cut off: the audio output wakes when you press the talk keys, stays awake 30 s between replies, and the first sentence gets a short lead-in of silence when the output just woke (longer for Bluetooth headphones).
- Faster replies when Gemini is slow: if the fast model hasn't started answering within 1.5 s (or fails), the lite model is raced in parallel and whichever answers first is used.

## 0.12.5 — Listening survives days of uptime
- Microphone capture heals itself: a failed start or a "running but deaf" engine (common after sleep / device changes) is rebuilt and retried; the engine is rebuilt after wake; if the mic still can't be used the notch says so instead of failing silently.
- Talk-key listener watchdog: checked every 15 s and after wake; re-enabled, or recreated if macOS switched it off.
- Hidden `-healthProbe` check: permissions, key listener, microphone level, speech model.

## 0.12.6 — Faster replies, no surprise Hindi
- Voice questions that aren't about the screen ("how are you", "capital of Japan") go without the screenshot (saves 1–2.5 s); screen-related wording, ink, lessons and short follow-ups still send it.
- When the fast model loses the race to the lite model it is skipped for a while (10 min backoff, doubling), so following questions don't wait for it. Measured first token: 0.8–1.4 s (was 3.5–11 s).
- Stray symbols Whisper invents from noise ("ॐ ॐ Hi…") are removed, and a message only counts as Hindi when most of its letters are Devanagari — English questions get English replies.
- Lone filler words ("and", "so", "um", Whisper's "Thank you." from silence) are treated as "didn't catch that" instead of getting an answer (yes/no still work when something is waiting for one).

## 0.12.7
- The volume level only appears in the notch right after you press a volume/mute key — not when apps, calls (audio ducking), AirPods connecting or switching speakers change the volume.

## 0.12.8
- Hover-panel island controls (play/pause, next/previous, timer buttons) ignore clicks during the first 0.8 s after the panel appears, so a click aimed at the page/tab underneath can't pause audio.
- The Now Playing progress bar seeks only on a deliberate drag, not a click.
- The hover hotspot is the notch itself (±4 pt, was ±20 pt), so moving to the menu bar or a browser tab beside it doesn't open the panel.

## 0.13.0 — Notch hub (Perch-style)
- Hovering the notch opens a tabbed hub: Home (music, weather via Mac location + Open-Meteo, calendar week strip with next event / Join), Chat, Notes, Timer (countdown presets + stopwatch), Snippets (saved texts + clipboard history kept in memory only, password-manager copies skipped), Tray (AirDrop + drag-and-drop files) and Settings; camera mirror on Home. Tabs sit in the notch band beside the camera.
- New opening animation: the shape grows out of the notch with a soft spring (~0.6 s), then the content eases in from a light blur and slides into place, tabs a beat later; closing fades the content first, then folds the shape back. Tab switches crossfade.

## 0.13.1
- The notch panel opens and closes from the centre of the notch: window resizes are now done with screen updates held and a synchronous layout, so there's no one-frame flash from the left while the panel grows on both sides. Verified at 60 fps (centre constant at the notch while growing and shrinking).
- Choosing Chat while the notch is closed opens the chat (not the small panel).

## 0.13.2
- Screenshots never include Sidekick's own windows: the window list is fetched fresh for every capture (a list cached at launch, before the panel existed, let the chat panel cover the content behind it). The model now sees what's behind the panel, e.g. quiz questions hidden under the chat.

## 0.14.0 — Free AI providers (Groq, OpenRouter)
- Settings → AI → "free ai": paste a Groq and/or OpenRouter key (checked with the provider, then stored in the Keychain). Voice and chat answers try Groq first (`qwen/qwen3.8-27b`, sees screenshots, reasoning off for speed), then OpenRouter (`google/gemma-4-31b-it:free`, with OpenRouter switching to other free vision models when it's busy), then Gemini.
- A provider that fails before writing anything (bad key, free limit, slow, overloaded) is skipped for a while (rate limit: its retry-after; errors: 30 s doubling; bad key: 1 h) and the next one answers. PDFs and very large images go straight to Gemini.
- Free answers are recorded at $0 in Usage, and the note under the reply says who answered (e.g. "groq · qwen3.8-27b (free)"). Racing Gemini's fast and lite models is skipped while a free provider is answering.
- Tasks (agents) and web search still use Gemini, since they rely on its tool calling and Google Search.
- `-probeFakeFreeKey groq|openrouter` (with `-talkProbe`) checks the hand-off with a rejected key.

## 0.14.1
- Settings uses a sidebar instead of a tab bar: with ten tabs the window was too narrow, and macOS folded the whole tab bar behind a "»" button, so only "general" was reachable. The AI section is now "ai & keys".
- The notch's Settings tab has an "AI & free keys" button that opens Settings straight on that section.
- Provider key and model boxes no longer show the model name twice.

## 0.14.2
- Free-provider keys: pasting a full Groq / OpenRouter key saves it right away (no button needed); a "paste key" button reads the clipboard when the box is empty; a key pasted in the wrong box is saved under its own provider, and a Groq/OpenRouter key pasted in the Gemini box no longer replaces the Gemini key.
- The key is read back from the Keychain after saving; a failed write shows an error instead of "key works". Save attempts are logged (length only, never the key).
- Groq replies are capped at 2,048 tokens: its free tier counts the requested reply length against 8K tokens/minute, so chat's 8K request was refused.
- Background jobs (memory notes, chat titles) stay on Gemini so they don't use the free providers' limits.
- The Gemini key box shows "(saved)" only for a Gemini key.
- `-pasteProbe YES` pastes a fake key into the real Settings groq box and logs the save flow; `-keychainProbe YES` checks Keychain write/read/delete.

## 0.14.3
- A key pasted into a model box (instead of the key box) is moved to the Keychain under its provider, and the model goes back to the default; the model line is now plain text with "change", so a paste can't land there by accident.
- An empty reply from a free provider is retried once on the same provider and no longer benches it.
- Groq rate limits: a short "retry in ≤ 4 s" is waited out instead of falling back; the cooldown follows Groq's retry-after; Sidekick tracks Groq's per-minute token budget from its response headers and sends a request that won't fit (e.g. a second screenshot question within a minute) straight to the next provider.
- `-chatProbe "q1|q2"` runs a throwaway chat (deleted afterwards) through the chat pipeline.
- Measured with real keys: Groq first token 0.25–1 s (text) and ~1 s with a screenshot; OpenRouter 2–4 s; chat answers via Groq in 0.8–2.4 s, recorded at $0.

## 0.15.0 — Clearer listening
- Voice and dictation are turned into text by Groq's Whisper large-v3-turbo (with the Groq key; Settings → voice → "listen with groq", on by default). Measured ~0.22 s per clip; "hi sidekick, what's up" came out right where the on-device small model wrote "Hi Sidekick WhatsApp" / "High sidekick of hearts up". If Groq is off, has no key, hits its limit or fails, the on-device model is used (Groq is rested: limit → its retry-after, errors → 20 s doubling, bad key → 1 h).
- The on-device model always gets "Sidekick" as a hint now (it was dropped for clips under 1.5 s and when no other names were on screen, so Whisper guessed "I think it's").
- "Hi/Hey Sidekick WhatsApp" as a whole sentence is read as "what's up?" ("open WhatsApp" is untouched).
- Talking works before the on-device model has finished loading when Groq listening is on.
- `-sttProbe … -sttCompare YES` prints on-device, on-device + hint and Groq side by side; `-sttGroqDown YES` checks the fallback.

## 0.16.0 — Out of the way during videos
- The buddy cursor hides whenever the Mac pointer is hidden by any app — a playing video, a game, a web player using `cursor: none` — and comes back with the pointer. Checked 5× a second from WindowServer's cursor-visible flag and from whether the current cursor image is fully transparent. While Sidekick is listening, thinking or speaking the buddy stays visible.
- The notch hides while an app is in native full screen on the notch screen (read from the window server: the notch screen is showing a full-screen Space; an auto-hiding Dock or a maximised window doesn't count), and comes back when you leave full screen. It still appears while Sidekick is busy or when you open it with the hotkey; hovering the hidden notch does nothing. Two matching readings 0.5 s apart are needed, so Space-switch animations don't make it flicker.
- `build.sh` stops git from climbing above the project (the vendored GRDB has no `.git`, and Xcode's `git describe` could hang on a parent repo).
- AirPods: the voice no longer cracks or cuts off right after you talk. Push-to-talk on a Bluetooth headset no longer wakes the speaker early (it would start in the call profile), the first words wait ~2.4 s until the headset has switched back to music quality, and if the output changes mid-reply the sentences not heard yet carry on on the new output instead of the reply stopping.
- Setup accepts a Groq, OpenRouter or Gemini key (it used to check every key against Gemini); the menu says "needs an ai key" instead of "needs a gemini key".
- Settings → general is grouped into sections and no longer shows the debug timing table; settings → ai puts the free providers first, checks the Gemini key before saving it (with the result shown), and keeps model ids and prices under "advanced".
- "Delete all data" also removes the Groq and OpenRouter keys, quick notes, snippets, clipboard history, the shelf list (not the files) and the cached weather (which includes your city).
- Creating a buddy shows why it failed instead of doing nothing.
- The network error no longer blames Gemini when another provider was answering.
- Hidden test switches (`-talkProbe`, `-verbose`, …) are only read from launch arguments, never from saved settings.
- Version 0.16.0; the microphone and screen-recording prompts mention dictation and always-on listening.
- No more password prompts: API keys and connection tokens moved from the macOS Keychain to `~/Library/Application Support/Sidekick/secrets.json` (owner-only: folder 0700, file 0600). The Keychain tied "Always Allow" to each exact build (Sidekick has no Apple developer team), so every update asked for your password once per key. Keys from older versions are moved over, and removed from the Keychain, on the first launch.

## 0.17.0 — A cleaner look
- One look everywhere: five text sizes (nothing below 11 pt, so small print stays readable), shared colours for success / warning / error, and the same corner radii on every card (`UI/Theme.swift`).
- Everything is lowercase now, matching the rest of the app: the notch hub, the Dynamic Island, weather, timers, the chat, voice names and error messages. Names of people, apps, files and songs keep their own spelling.
- The notch hub has five tabs instead of eight: home, chat, notes, clipboard (snippets + copy history) and tray, plus a small gear. Home shows music, weather, a timer card (tap it for presets and the stopwatch) and the calendar; the camera mirror moved to the gear page.
- A cleaner chat: replies read like a page (no bubbles), your messages sit in a soft grey bubble, and the text is a little bigger. One message box with the mic inside it (hold to talk; with an empty box it sends when you let go), a clear send button and an "include screen" toggle. The sidebar has a "chats" title, a new-chat button, a "buddies" heading and a quiet grey highlight; the header shows the chat title on the left and the model as a small "auto ▾" menu. Fixed: "jump to latest" showing on an empty chat, and suggestions naming hidden background apps.
- Settings has six sections instead of ten, each with a coloured icon: general, voice & shortcuts, ai & usage, memory & words, buddies & skills, connections. Sections with two pages switch between them at the top.
- No more permission prompts while developing: plain `./build.sh` builds are signed with the same stable identity as the installed app, so running one never asks for Bluetooth, location or microphone access again.
- A fun new setup: four short steps (welcome → permissions → ai key → try it) on a glowing animated background, with a floating sidekick, big rounded type and a looping mini-demo of the notch listening and answering. The last step lights up the talk keys while you hold them and celebrates when it hears you. It opens at whatever is still missing, so returning users skip straight to it. Reduce motion keeps everything still.
- For your first three launches the notch shows "hold ⌃⌥ anywhere to talk to me" (your own keys), and stops once you have talked. It is an island notice, so it never pops the notch over a full-screen video.
- Reduce motion now also stops the typing dots, the blinking reply caret and the recording pulse.
## 0.18.0 — On-device ai, meeting notes, ai commands and auto-updates
- Works with no api key: on macOS 26+ with Apple Intelligence turned on, Apple's on-device model answers voice and chat, free, private and offline. It also steps in when every saved provider is down or you're offline. It reads text only, so it says when a question needs the screen. Setup lets you skip the key step, and settings → ai & usage shows whether it's ready.
- Smarter dictation: it matches the app you're typing in (casual in Slack and Messages, proper in Mail, literal in terminals and code editors), and understands voice edits. "Scratch that" removes what you just dictated, and "make that shorter", "make it more formal" or "translate this to hindi" rewrite your selection or your last dictation. Turn it off in settings → general.
- Meeting notes: on a call, press "take notes" on the notch (or say "take notes on this call"). Sidekick records your mic and the call's sound, transcribes as it goes, and when you stop writes a summary, decisions, action items and open questions into the notes tab, with the transcript. It never starts by itself, keeps no audio, and needs no new permission.
- Siri and Shortcuts: say "ask sidekick" to Siri, or use Sidekick's actions in Shortcuts and automations. Ask Sidekick returns the answer as text, Run a Sidekick Task has the agent do something, Start and Stop Meeting Notes control note-taking, and Save a Sidekick Note adds to the notes tab.
- Browser actions: tasks can list your open tabs, switch to one, read the page you're on, fill in forms and click links or buttons in Safari and Chromium browsers. It never types passwords, card numbers or codes, and always asks before a click that sends, buys, posts or deletes, even with auto-approve on.
- AI commands: select text anywhere and press a key. ⌃⇧⌘G fixes grammar, ⌃⇧⌘S makes it shorter and ⌃⇧⌘T translates to English in place; ⌃⇧⌘U summarizes and ⌃⇧⌘E explains in a small card under the notch (copy, paste, or ask more in chat). With nothing selected they work on the clipboard. Keys, names and instructions are editable, and you can add your own commands in settings → shortcuts.
- Bullet points from the AI no longer start with extra spaces.
- The notch opens again when an app or video is full screen: it stays out of the way there, but hovering it (or ⌃⌘A) opens it.
- Automatic updates: Sidekick checks GitHub for a new version once a day. When one is ready, the notch says so with an "update" button, and it installs in a few seconds. Every update is signed, so only this project can publish one. Settings → general → updates has the version, a "check now" button and an off switch; the menu bar menu has "check for updates…".
- Releases: `scripts/release.sh` builds the DMG, signs the update feed and creates the GitHub release with notes from this changelog. Notarization switches on when a Developer ID is set.
- Instant app commands: "open apple music", "launch safari", "switch to slack" or "quit spotify" (by voice or in chat) happen right away on your Mac instead of going through the AI and a task, which took several seconds. A model that rejects a thinking setting is remembered across launches, so it no longer costs an extra request after every restart.
- In full screen the notch still stays hidden, but the volume, brightness and other alerts show for a moment, so you can see the level.
- Opening settings closes the notch panel instead of leaving it on screen.
- File pickers (attach a file, add to the tray, add a folder, import a skill) open in front instead of behind the notch.

## 0.19.0 — Cursor designs and circling
- Cursor designs: settings → cursor has 18 ready-made looks (classic, neon, cute and playful: hearts, a ghost, the cloud buddy, a pixel arrow, rainbow, emoji…) and a "make your own" editor: shape, colours, theme (solid, gradient, rainbow, neon), trail (glow, sparkles, bubbles, hearts, pixels), size, glow and a white edge. Save your own designs. A live preview follows your mouse. Circles Sidekick draws use your cursor's colour.
- Circle to ask: while holding ⌃⌥, move the mouse around something (no click needed) and ask "what is this?". The circle is drawn as you go, and Sidekick is told exactly where you circled. Dragging still works too.
- Circle while dictating: hold the dictation key, circle something on screen and say what you want ("reply saying yes, Tuesday works", "summarize this"). Sidekick writes it and types it where you are. Without a circle, dictation works as before.
- "Where is … written?": Sidekick finds the text on your screen right away (no AI round trip), flies over and draws a circle around it with the cursor. The circle stays until you move your mouse. Circles from AI answers stay until you move the mouse too.

## 0.20.0 — Built-in guide
- A guide in settings: every feature (asking, pointing, circling, "where is", teaching, dictation, voice edits, circle and write, ai commands, notch chat, tasks, always-on listening, meeting notes and cursor designs) has a short looping demo of what to press, say and do, drawn with your own keys and cursor design. Numbered steps you can click to jump to, tips, and a cheat sheet of your keys.

## 0.20.1 — The notch always opens
- The notch no longer disappears when an app like WhatsApp, a browser or an editor is full screen. It only gets out of the way for a full-screen video (the app in front is the one playing), and stays hidden if you pause it. Hovering the notch in full screen is also checked from the pointer position, so it opens even when macOS doesn't send mouse events there.
- Fixed the notch sometimes not opening at all until Sidekick restarted. Hiding it for a full-screen video took its window off the screen, and when it came back during a full-screen switch macOS could pin it to a single desktop, so hovering "opened" it out of sight. The notch window now never leaves the screen (it just turns see-through and click-through), and Sidekick checks twice a second that it is on the desktop you're looking at, rebuilding it if not.
- Hovering anywhere on the notch opens it, not just the top few pixels, and hover is also checked from the pointer position near the top edge, so a missed mouse event can't stop it opening.

## 0.20.2 — Tasks that stop, and jump to what's playing
- Fixed tasks that kept going after they were done. Asking "open Apple Music and play my first favourite song" started the song, then the task agent pressed play/pause again (pausing it) and kept checking the screen for minutes. A "play …" task now ends the moment something starts playing. Any task stops if it keeps looking at the screen without doing anything, or repeats a step that already ran, and no task works for more than 5 minutes.
- Saying "stop" or "cancel" now ends a task that's already running (before, it only worked in the first seconds). Esc still works too.
- Each task step is logged and saved as it happens, and a task left running by quitting Sidekick is marked as interrupted.
- Click the music card in the notch to go straight to what's playing: the app (Music, Spotify…), or, when it's playing in a browser, the exact tab, even in another window. Sidekick matches the song or video title against your tab titles, and falls back to a music or video site's tab (YouTube, Netflix, Spotify…). It used to need a double-click and only brought the browser forward.

## 0.20.3 — Hears you, and marks what you ask
- Hears the whole sentence with AirPods and other Bluetooth headphones. Their microphone needs a second or two to switch to call mode, which cut off the start of what you said and made everything sound worse. Sidekick now listens with the Mac's own microphone while they're connected (you still hear it in them, and music keeps its quality). There's a switch in settings → voice. With another microphone that switches while you're talking, Sidekick asks you to say it again instead of answering half a sentence.
- Text on your screen helps it hear better, not only names, and naming several things that are on screen no longer makes it ignore the sentence.
- "Mark where … is written", "circle …", "highlight …" and "underline …" draw on the screen right away, also for lists ("mark cart, total and help"). If a word was misheard, Sidekick marks the closest text and asks if that's the one, and if it can't find it, it tells you what it heard. It never just says "sure" without drawing anything.
- Circles are always drawn and stay for a moment, even if you move the mouse straight away. Moving it while the cursor was still on its way used to cancel the circle before it appeared.
- If macOS fails to read the text on your screen (it can, right after an update, while it prepares its text model), Sidekick tries again and then uses the quick reader. Before, it carried on as if the screen were empty, so "where is …" found nothing and names were heard wrong.

## 0.20.4 — The camera mirror is the right way round
- Fixed the camera mirror showing you the wrong way round the first time you opened it after starting Sidekick. It now always works like a real mirror. Photos you take with it are still saved the normal way round, so text in them is readable.

## Unreleased
- Fixed menu bar items right beside the notch not taking clicks after a full-screen video had hidden the notch once. It stayed that way until Sidekick restarted.
- Apps in the notch: open any app's real window under the notch with ⌥Space or by saying "open notes in the notch", use it, and it goes back to exactly where it was. Pick favorites for ⌃⌘1–9, the size, and how it closes. Off until you turn it on in settings → apps in the notch. If Sidekick or your Mac stops while a window is there, it is put back the next time Sidekick starts. Built on the open-source app Dropy (MIT).
- Apps in the notch also open from other desktops, through a hidden screen that exists only while it's needed. Netflix and other protected video won't play next to one, so it's removed when a video starts and never made while you're watching. "Keep favorites ready" leaves your last favorite waiting there, so it opens faster. Both have a switch.
- Apps in the notch work over a full-screen app: the window is shown live there, and the mouse is handed to it while it's over the window. macOS shows its recording indicator meanwhile; nothing is saved or sent. It has its own switch.
- Choose how apps come out of the notch: rapid, balanced or smooth, or make your own in the animation studio. Drag the curve or draw it, watch it play, try it on the real notch, and share it as a short code. Codes from Dropy work too. Animations are small files, so an AI or `Sidekick animation help` in a terminal can make them as well.
- Apps in the notch open and close more smoothly. Moving the app's window no longer makes Sidekick wait, and Sidekick remembers the size each app really takes, so the outline doesn't jump at the end.
- A full check of the app fixed a long list of problems:
  - Tasks: a command that prints a lot, waits for an answer or starts something in the background no longer hangs the task. A cancelled task can't write into the next one. More commands that delete or send things ask first, and a long command can be read in full before you allow it. Files can't be saved outside the task's folder through a link. Searching Apple Notes finds notes again. Tables keep codes like "007" as they are.
  - Connections: a tool server that quits is started again instead of using the processor or closing Sidekick, and two servers with the same tool name both work.
  - Voice: when headphones disconnect while you talk, Sidekick says so and goes back to the Mac's microphone. Long corrections are no longer cut off, and a long text is never replaced when only its beginning was read. If the smart model is busy, the fast one answers.
  - Dictation: "the trial period" and "10 mm" stay as you said them. Words removed from the dictionary stay removed.
  - AI commands keep links and square brackets, and never replace your text with a cut-off answer.
  - Chat: a reply no longer shows up in another chat when you switch while it's being written. Pictures from a browser can be pasted and dropped. A reply that was cut off says so.
  - Routines and timers: "every day at 9am" and "every monday at 8:00" work, no minute is skipped, and timers and morning suggestions are right after the Mac slept.
  - Notch: the low battery alert no longer misses its moment, the resize arrows don't stay behind, calendar events load without holding up the notch, and calls are noticed with headphones connected later.
  - Apps in the notch: when an app stops answering while its window is moving back, Sidekick now finishes the move once it answers. The animation studio stops playing when you close it, and opens where you left it.
  - Shortcuts: closing settings while recording a shortcut no longer switches all of Sidekick's keys off.
  - Your files: changes you make by hand to your memory files are kept, a notes page, saved keys or quick notes that can't be read are set aside instead of overwritten, a new skill never replaces one with the same name, and deleted skills and your buddies' files go to the Trash.
- Over a full-screen app, the cursor in the notch now changes between the pointing, open and closed hand.
- Setup now says plainly that your voice is turned into text on your Mac, or by Groq if you add a Groq key. It used to say audio always stays on your Mac.
- The guide draws the space key as one key, and its demo names the right button color.
- Setup and the README say more exactly when Sidekick looks at your screen.
- Setup no longer says input monitoring is needed for teaching: you can skip it.
- Apps in the notch: opening an app right after switching "other desktops" on or off no longer closes it again.
- Apps in the notch: the list of windows is tidy again. The search icon no longer covers the text, the list starts at the top, and the panel is only as tall as it needs to be.
- Apps in the notch: closing is smooth. When you click another window it stays in view while the notch folds away right away; before, a black square with an icon covered it and stood still for a moment.
- Apps in the notch: the menu in the notch window says "put it back" instead of "close", and the guide says that the window's own red button really closes it.
- The README covers apps in the notch, with a picture, and the features added since 0.20.1.

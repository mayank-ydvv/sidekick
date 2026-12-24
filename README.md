# Sidekick

<img src="docs/icon.png" width="128" alt="Sidekick icon">

**An AI buddy for macOS that lives next to your cursor and in the notch.** Hold **⌃⌥** and just talk: Sidekick hears you
with Whisper, looks at your screen, thinks with free AI (Groq, OpenRouter) or Google Gemini, answers out loud in a soft, natural
voice, points at exactly where to click — and can do the task for you.

Built in Swift + SwiftUI/AppKit for Apple-silicon Macs. Everything except the AI calls (and, if you add its key, Groq
speech-to-text) runs locally.

### ⬇️ [Download Sidekick for Mac](https://github.com/mayank-ydvv/sidekick/releases/latest/download/Sidekick.dmg)
macOS 14.2+ on Apple silicon · free · updates itself · [all releases](https://github.com/mayank-ydvv/sidekick/releases) ·
[first-launch steps](#download)

<p align="center">
  <img src="docs/demo.gif" width="800" alt="Demo: asking out loud from the notch, hovering the notch, a chat answer streaming in, and a one-key summary of selected text">
  <br><sub>Ask out loud, hover the notch, chat, and run AI commands on selected text. (Drawn by the app with sample data.)</sub>
</p>

---

## Screenshots

<p align="center">
  <img src="docs/screenshots/notch-home.png" width="760" alt="The notch opened: music, weather, a timer and today's calendar">
  <br><sub>Hover over the notch: music, weather, timers and your next event.</sub>
</p>

<p align="center">
  <img src="docs/screenshots/chat.png" width="760" alt="Chat in the notch, explaining a Swift error with code examples">
  <br><sub>Chat right from the notch, with code blocks, history and search.</sub>
</p>

<p align="center">
  <img src="docs/screenshots/notch-apps.png" width="760" alt="Drawing of a Notes window hanging from the notch over a web page">
  <br><sub>Open any app's window under the notch, use it, and it goes back where it was. (A drawing from the built-in guide.)</sub>
</p>

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/ai-command.png" alt="A summarize card showing three bullet points">
      <br><sub>Select text anywhere and press a key: summarize, fix grammar, shorten, translate.</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/notch-notes.png" alt="Quick notes in the notch">
      <br><sub>Quick notes, a file tray and clipboard history live in the notch too.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/welcome.png" alt="The welcome screen">
      <br><sub>A short welcome walks you through setup.</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/settings-shortcuts.png" alt="Settings: keyboard shortcuts and AI commands">
      <br><sub>Every key and AI command can be changed.</sub>
    </td>
  </tr>
</table>

<sub>The demo and screenshots use sample data. Retake them with `./scripts/readme-shots.sh`.</sub>

---

## How to use it

Almost everything starts with keys you **hold down while you talk**, then let go. A quick tap doesn't start anything.
Settings → **guide** shows a short animated demo of every feature, drawn with your own keys.

| Do this | What happens |
|---|---|
| Hold **⌃⌥**, ask your question, let go | Sidekick looks at your screen and answers out loud |
| Hold **⌃⌥**, move the mouse around something, ask, let go | It answers about what you circled |
| Hold **⌃⌥**, say "where is … written?", let go | It finds that text on screen and circles it |
| Hold **⌃⌥**, say "open github on chrome", let go | It does the task in the background |
| Hold **fn⌃**, speak, let go | Your words are typed into the app you're in |
| Double-tap **fn⌃** | Hands-free dictation (stops after 3 s of quiet) |
| Hold **fn⌃**, circle something, say "reply saying yes", let go | It writes the text and types it in |
| Triple-tap **⌃** | Always listening on or off |
| **⌃⌘A**, or hover the notch | Notch chat |
| **⌥Space** (once turned on) | The app you used last drops down from the notch; again, or a click elsewhere, puts it back |
| Select text, press **⌃⇧⌘G / S / T / U / E** | Fix grammar, shorten, translate, summarize, explain |
| **esc** | Stop whatever Sidekick is doing |

Every key can be changed in settings → voice & shortcuts.

## What it can do

### 🎙️ Talk to your Mac
- **Hold ⌃⌥ and ask anything** — "what's on my screen?", "how do I export this as PDF?", "open github on chrome".
- **Sees your screen** when you ask it something. The screenshot is kept in memory and never written to disk
  ([exactly when](#privacy)).
- **Answers out loud** with a natural offline voice (Kokoro "Heart" and 7 other soft voices; a Hindi voice for Hindi replies).
  Talk to it → it talks back. Type to it → it replies in text only.
- **Talks like a friend**, not a robot: warm, short, follows up — and always replies in the language you used
  (English, Hindi or Hinglish).
- **Understands short answers** — "yes", "yeah sure", "haan", "no", "do it" all work, including after it asks
  "want me to…?".
- **Circle to ask** — while holding ⌃⌥, move the mouse around the thing you mean (no click needed) and ask
  "what does this mean?". Sidekick sees exactly what you circled. Works with the dictation key too: circle an email,
  say "reply saying yes, Tuesday works", and the reply is typed where you are.
- **Hears you with AirPods** — Bluetooth microphones cut off the start of what you say, so Sidekick listens with the Mac's
  own microphone while you keep hearing it in them. There's a switch in settings → voice & shortcuts.

### 👉 Points, draws and teaches
- A small red cursor follows your pointer (and hides with it while you type). When an answer involves a place on screen
  it **flies there and points**, snapping to the real button via the Accessibility tree. It can also circle, highlight and
  draw arrows.
- **"Where is … written?"** — it finds the text on your screen instantly, flies over and draws a circle around it.
  Move your mouse and the circle goes away. "Mark cart, total and help" draws on all of them at once, and circle, highlight and
  underline work too.
- **Cursor designs** — pick from classic, neon, cute and playful looks (hearts, a ghost, a pixel arrow, rainbow, emoji…)
  with trails like sparkles and bubbles, or make and save your own in settings → cursor.
- **Teaching mode** — "teach me to make a pivot table" runs a step-by-step lesson that waits for you to click the right
  spot, then moves on.

### 🤖 Does things for you (agents)
- Say "open the mac folder", "play lofi on Spotify", "make a CSV of…", "add a meeting tomorrow at 5" — Sidekick runs a
  task in the background and tells you when it's done.
- **Tools**: open apps / folders / files / links **in the app you name** ("on chrome", "in VS Code"), web search (with a
  keyless fallback), read web pages, create files (CSV, XLSX, Markdown), Apple Notes, Calendar, Reminders, shell commands,
  and full **computer use** through Accessibility (read the UI, click, type, press keys, use menus).
- **Safety**: it never types passwords, card numbers or codes; risky shell commands (delete, sudo, …) always ask first;
  everything else can run without prompts if you allow it in Settings. Esc stops a task.
- **Buddies & routines** — named agents with their own folder and memory that run on a schedule
  ("every weekday at 9, summarise my calendar").
- **MCP** — connect Model Context Protocol servers (stdio or HTTP) to give agents more tools.

### 💬 Notch chat
- Hover the notch (or press **⌃⌘A**) for a chat window that grows out of the notch. Resizable, can pop out into a window.
- Markdown with code blocks and tables, readable math (no raw LaTeX), attachments, full-text search, pinned chats.
- **Automatically looks at your screen** when your message is about it ("solve the first question on my screen").
- The same panel has your music, weather, next event, timers, notes, clipboard history, a file tray and a camera mirror.
  Click the music card to jump to what's playing, even to the exact browser tab.
- Live activity in the notch while it listens, thinks, speaks or works; messages appear in full just below the notch.

### 🪟 Apps in the notch
> New, and not in the download yet: it comes with the version after 0.20.4. Until then,
> [build Sidekick yourself](#build-it-yourself) to try it.

- Drop **any app's real window** down from the notch with **⌥Space** (or "open Notes in the notch") and use it as usual.
  Press the keys again, click somewhere else or say "close the notch app", and it goes back to exactly where it was.
  The window's own red button closes it for real, as it does anywhere else.
- **Turn it on** in settings → apps in the notch (it needs the Accessibility permission). There you also pick the size, how it
  closes, and whether the keys open the app you used last or a list of your windows you can search.
- **Favorites** open with ⌃⌘1–9. Add or remove them in the same settings.
- **Other desktops and full screen**: it brings over a window from another desktop, and works over a full-screen app. Each has
  its own switch, and both need "Displays have separate Spaces" on in System Settings → Desktop & Dock.
- **Your own motion**: pick how apps come out of the notch, or draw it in the **animation studio** and share it as a code.
- Every move is written down first, so a window goes home even if Sidekick or the Mac stops halfway.
- **Good to know**: while protected video like Netflix is playing, windows from other desktops stay where they are, so the video
  keeps playing. If you quit Sidekick with an app open over a full-screen one, its window can end up on your first desktop.

### ⌨️ Dictation
- Hold **fn⌃** to dictate into any app (double-tap for hands-free). Cleans up filler words, learns from your
  corrections and keeps a personal dictionary.
- Matches the app: casual in chats (no full stop on one-liners), proper sentences in email, literal in terminals and
  code editors.
- Voice edits: say "scratch that" to remove what you just dictated (or "…, scratch that, …" mid-sentence), or
  "make that shorter" / "make it more formal" / "translate this to Hindi" to rewrite your selection or your last dictation.

### 📝 Meeting notes
- On a call, hover the notch and press **take notes** (or say "take notes on this call"). Sidekick records your mic and
  the call's sound, transcribes every 30 s, and when you stop writes notes (summary, decisions, action items with
  owners, open questions) into the notch's notes tab with the full transcript. It only starts when you ask; tell the
  other people you're taking notes.

### ⌨️ AI commands
- Select text in any app and press a key: **⌃⇧⌘G** fixes grammar, **⌃⇧⌘S** makes it shorter and **⌃⇧⌘T** translates
  to English, all in place (⌘Z undoes). **⌃⇧⌘U** summarizes and **⌃⇧⌘E** explains in a small card under the notch.
  With nothing selected they use your clipboard. Change the keys or write your own commands in settings → shortcuts.

### 🌐 Browser actions
- Tasks can see your open tabs (Safari, Chrome, Arc, Brave, Edge, Vivaldi), switch to one, read the page you're on
  (including pages you're logged into), fill in forms and click links or buttons. Sidekick never types passwords,
  card numbers or codes, and always asks before clicking anything that sends, buys, posts or deletes.

### 🗣️ Siri & Shortcuts
- Say "Ask Sidekick" to Siri, or use Sidekick's actions in the Shortcuts app and automations: **Ask Sidekick**
  (returns the answer as text), **Run a Sidekick Task**, **Start / Stop Meeting Notes** and **Save a Sidekick Note**.

### 🧠 Memory
- A plain-markdown profile you can read and edit, organised into **About me, Work & projects, Preferences, People,
  Interests & habits**, plus short-term context that expires after a week. It only stores what *you* said — never
  secrets.

### 🎓 Built-in guide
- Settings → **guide**: pick a feature and watch a looping demo of exactly what to press, say and do, with numbered
  steps you can jump to, tips, and a cheat sheet of your keys.

### Also
- Skills library (code reviewer, tutor, meeting notes, Hinglish mode, …) that switch on when relevant.
- Quiet mode during calls, screen sharing and Focus; optional morning suggestions; always-on listening (triple-tap ⌃).
- Free AI first: with a [Groq](https://console.groq.com/keys) and/or [OpenRouter](https://openrouter.ai/settings/keys) key,
  voice and chat answer through them (Groq: ~0.3–1 s), tracking their free per-minute limits and falling back to the next
  provider, then Gemini. Tasks and web search use Gemini.
- No key needed: on macOS 26+ with Apple Intelligence turned on, Apple's on-device model answers when you have no key
  or every provider is down. It is free, private and works offline, but reads text only (no screen vision, tasks or web search).
- Smart model routing with automatic fallback when a Gemini model is rate-limited or out of free quota.

---

## Shortcuts

| Action | Default |
|---|---|
| Talk (push-to-talk) | hold **⌃⌥** |
| Mark the screen | drag while holding ⌃⌥ |
| Dictate | hold **fn⌃** (double-tap for hands-free) |
| Open / close notch chat | **⌃⌘A** |
| Always-on listening | triple-tap **⌃** |
| App in the notch (when turned on) | **⌥Space**, favorites **⌃⌘1–9** |
| Stop / cancel | **Esc** |

All shortcuts can be changed in Settings → voice & shortcuts.

---

## Getting started

### Download
**[Download Sidekick.dmg](https://github.com/mayank-ydvv/sidekick/releases/latest/download/Sidekick.dmg)** (always
the newest version; older ones are on [Releases](https://github.com/mayank-ydvv/sidekick/releases)), open it and drag
Sidekick into Applications. Sidekick isn't notarized by Apple yet, so the first time macOS says it can't check it for
malware: open **System Settings → Privacy & Security**, scroll down, click **Open Anyway** next to Sidekick and confirm.
After that it opens normally and **updates itself**: it checks once a day, and the notch shows an "update" button when
a new version is ready (settings → general → updates has "check now" and an off switch). Every update is signed with
the project's key, so only this project can publish one.

### Build it yourself
**Requirements:** macOS 14.2+ on Apple silicon, either Xcode 16+ with `brew install xcodegen` or just Apple's Command Line
Tools (`xcode-select --install`; `build.sh` uses them by itself when Xcode isn't there), and either Apple Intelligence turned
on (macOS 26+: Sidekick then works with no key) or an AI key — a free
[Groq key](https://console.groq.com/keys) is the quickest start and adds screen vision; [OpenRouter](https://openrouter.ai/settings/keys) and
[Gemini](https://aistudio.google.com/apikey) (free tier) work too. Tasks (agents) and web search need the Gemini key.

```bash
git clone https://github.com/mayank-ydvv/sidekick.git
cd sidekick
./scripts/setup-signing.sh      # one time: stable local signing identity, so permissions survive rebuilds
./build.sh install              # builds a Release app into /Applications (fetches GRDB + the voice engine)
./scripts/fetch-voices.sh       # optional: natural voices (~400 MB)
open /Applications/Sidekick.app
```

On first launch, onboarding asks for **Microphone, Screen Recording and Accessibility** (Input Monitoring is optional) and an AI key
(Groq, OpenRouter or Gemini — stored in a private file only your account can read), and downloads the Whisper model. Calendar & Reminders access can be granted in Settings.

### Releasing (maintainers)
`./scripts/release.sh` builds the DMG, signs the Sparkle update feed with the key in
`~/Library/Application Support/Sidekick Release/` (keep a backup — without it, installed copies can't take new updates)
and creates a draft GitHub release with notes from this version's `CHANGELOG.md` section; `--publish` makes it public.
With a Developer ID, set `DEVELOPER_ID` and `NOTARY_PROFILE` and the DMG is notarized too (see `scripts/make-dmg.sh`).

---

## How it works

```
hold ⌃⌥ ─► mic (AVAudioEngine, 16 kHz ring buffer) ──► silence trim ─► Whisper (WhisperKit, on-device)
        └► screenshot (ScreenCaptureKit, in memory) ─┐                          │
                                                     ▼                          ▼
                              Gemini (streaming SSE) ◄── prompt: profile + context + skills + screen
                                     │
              ┌──────────────────────┼─────────────────────────┐
              ▼                      ▼                         ▼
     sentence splitter → voice   [POINT]/[CIRCLE]/[STEP] →   [AGENT] → background agent (Gemini
     (Kokoro via sherpa-onnx)    overlay + AX snapping       function calling + tools + computer use)
```

| Area | Tech |
|---|---|
| UI | SwiftUI + AppKit, Core Animation overlays, a notch panel |
| Speech to text | Groq Whisper large-v3-turbo when a Groq key is set (optional), else [WhisperKit](https://github.com/argmaxinc/WhisperKit) (Whisper `small`, on-device) |
| Text to speech | [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) + Kokoro / Piper voices, fallback AVSpeechSynthesizer |
| AI | Groq / OpenRouter (OpenAI-compatible streaming, free tiers) and the Google Gemini REST API (streaming, thinking levels, function calling, search grounding) |
| Storage | [GRDB](https://github.com/groue/GRDB.swift) (SQLite + FTS5), a private secrets file, markdown memory files |
| Input | CGEventTap hotkeys, Accessibility (AX) for snapping, typing and computer use |

```
Sidekick/
  App/        app delegate, environment, the voice pipeline (TalkCoordinator), test hooks
  Core/       AI client & prompts, agents & tools, audio, STT, TTS, screen, memory, chat, dictation, MCP, …
  UI/         notch, chat, overlay cursor & annotations, settings, onboarding
  Resources/  prompts, skills, per-app tips
NotchApps/      apps in the notch: moves other apps' windows in and puts them back (from Dropy)
SidekickTests/  590+ unit tests
```

---

## Testing

```bash
./build.sh test        # unit tests (NO_XCODE=1 ./build.sh … builds without Xcode even if it's installed)
./build.sh uitest      # drives the real UI with synthetic input (dry run: no API calls)
/Applications/Sidekick.app/Contents/MacOS/Sidekick -selfTest YES     # performance self-test
/Applications/Sidekick.app/Contents/MacOS/Sidekick -featureTest YES  # exercises every feature against Gemini
```

### Performance (Release build, M-series MacBook)

| Budget | Measured |
|---|---|
| Whisper `small`, 5 s clip < 700 ms | 336–395 ms |
| Screenshot < 150 ms | 32–84 ms |
| Notch animation 60 fps | 59.6 fps |
| Idle CPU < 3% | 0.04% |
| First spoken word after the reply starts | ≈ 0.4–0.5 s |

---

## Privacy

- Screenshots exist only in memory. They are taken when you use a hotkey, talk with always-on listening, ask about your screen,
  follow a lesson, or an agent is working. An app opened over a full-screen app is shown live; that isn't saved or sent either.
- Audio is transcribed on your Mac, unless you add a Groq key and keep "listen with groq" on (Settings → voice & shortcuts): then
  voice clips are sent to Groq to be turned into text. Voices are synthesized on your Mac.
- Chats, memory, notes and settings stay on your Mac. API keys and tokens live in `~/Library/Application Support/Sidekick/secrets.json`, readable only by your user account (not the Keychain, which asked for your password after every update because the app has no Apple developer team).
- Answers from Apple's on-device model never leave your Mac.
- Meeting notes keep no audio: only the transcript and the notes, saved on your Mac. Call audio is transcribed on your Mac
  (or by Groq if "listen with groq" is on), and the call's sound is captured with the screen recording permission.
- Network calls go only to the AI providers you add keys for (Gemini, Groq, OpenRouter), the MCP servers you add, and
  web pages an agent opens for you.

---

## Credits

Apps in the notch is built on [Dropy](https://github.com/solnikhil/Dropy) by its authors (MIT, see [`NotchApps/`](NotchApps/README.md)).

WhisperKit (MIT) · GRDB (MIT) · sherpa-onnx (Apache-2.0) · Kokoro-82M (Apache-2.0) ·
Piper "priyamvada" voice (CC BY-NC-SA 4.0). The voices are downloaded separately and are not part of this repository.

More detail: [`SPEC.md`](SPEC.md) (the build spec), [`DECISIONS.md`](DECISIONS.md), [`CHANGELOG.md`](CHANGELOG.md).

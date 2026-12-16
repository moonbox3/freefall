<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/freefall-logo-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/freefall-logo-light.png">
    <img src="assets/freefall-logo-light.png" alt="Freefall" width="320">
  </picture>
</h1>

<p align="center">
  <a href="https://github.com/walidboulanouar/freefall/actions/workflows/ci.yml"><img src="https://github.com/walidboulanouar/freefall/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14 or later">
</p>

<p align="center"><b>The #1 open-source alternative to OpenAI Skydive. Talk, it clicks.</b></p>

<p align="center">
  <img src="assets/freefall-hook-talk-small.gif" alt="Freefall in motion: you say what you want, and the Freefall companion flies to the right spot on screen and does it." width="420">
</p>

Freefall is a voice and screen agent for macOS that works with any model: OpenAI, Anthropic, Google Gemini, OpenRouter or a model running on your own machine. It streams your screen and your voice, starts acting while you are still talking, and hands quick judgments to a fast decision model so the big model only plans.

## Try it in 60 seconds

You need macOS 14 or later, the Command Line Tools (`xcode-select --install`, no Xcode) and Python 3.11+ or [uv](https://docs.astral.sh/uv/).

```bash
git clone https://github.com/walidboulanouar/freefall && cd freefall
make app                      # Python brain in .venv + Freefall.app, one command
open app/build/Freefall.app
```

The app starts its own brain. Onboarding asks for three permissions, lets you pick a model and paste its key (saved in your login Keychain), tells you plainly what it will send and to whom (see [What leaves your computer](#what-leaves-your-computer)), then runs a **dry run**: Freefall plans steps on your real screen and shows where it would act, and clicks nothing. No key yet? Pick **Demo**, a scripted model that needs no key and no network.

Terminal only, no app:

```bash
make demo                     # scripted dry run, no key needed
make doctor                   # what is missing, and how to fix it, in plain words
```

## Native macOS build

Run `make native` to build the Swift app and CLI with the Rust session engine
and WebRTC. This build needs Swift 6 and Cargo (Rust 1.85 or later). It
downloads checksum-pinned WebRTC and transcribe.cpp frameworks on the first run. The build
does not install Python, run a model or start capture. Run `make native-test`
for the Rust, Swift and synthetic local WebRTC checks.

The native build defaults to `native://planner` for OpenAI unless you saved
a Brain URL. It uses the Responses API directly and needs no local server.
The default OpenAI model is `gpt-5.4-mini`. Saved model names take precedence.

In Background or Guide, select **Show cursor demo** to watch Freefall’s orange
arrow move across the display. You can also type “Show me a demo” or say it
during a native Live session. The demonstration never clicks, types or sends
a screenshot. While Live is on the arrow stays visible between actions. It
never follows your system pointer.
Try “Move your virtual cursor to the top right corner” or “Point to the Search
button”. Native cursor movement only draws on the overlay. When an action needs
approval, Freefall can preview its target before sending input. The countdown
expires without acting. Live transcripts stay off the pointer.

Use Background to act without moving your mouse. Drive uses the system
mouse and keyboard and requires **Settings → Safety → Allow Drive mode**. Use `/cursor ring`, `/cursor drop` or `/cursor arrow` to change
its appearance for the session.

In **Settings → General → Brain**, choose a provider, set the model,
enter one of these addresses and press Return. Start in Dry-run.

| Brain URL | Provider | Input |
|---|---|---|
| `native://planner` | Local (Ollama), OpenAI Responses, Anthropic, Gemini or OpenRouter | Text, optional local speech and screen images |
| `native://openai` | OpenAI Realtime over WebRTC | Typed requests, push-to-talk or Live microphone, and screen images |
| `native://ollama` | Local at 127.0.0.1 port 11434 | Text, optional local speech and screen images |

The native planner runs in the Mac app without a Python process. It uses
the selected provider's Keychain key with a fixed API endpoint. For Realtime
select OpenAI and use `gpt-realtime-2.1`. A non-Realtime model name in
that field selects `gpt-realtime-2.1` for this endpoint. Realtime uses
OpenAI API billing and does not use your ChatGPT plan. A connected Live
microphone sends audio to OpenAI until you stop it. Use a downloaded
Ollama vision model for on-device planning.

With `native://openai`, Freefall captures screen changes locally and sends
JPEG images on planning and verification turns. It does not publish a video
track to OpenAI. Freefall uses OpenAI Realtime for both voice input
and visual planning. The session requests OpenAI `gpt-4o-mini-transcribe`
transcripts and uses semantic turn detection to allow natural pauses.
The action planner still controls authorization and confirmation. Spoken
replies use your separate Settings → Voice preference.

To check OpenAI Realtime without using your microphone or screen, run
`app/build/Freefall.app/Contents/MacOS/Freefall --check-openai-realtime`.
This optional, billable test uses the saved OpenAI key and sends a synthetic
voice sample and a generated image to `gpt-realtime-2.1`. It checks the
proposed coordinates without executing them. On a Mac with Google Chrome
installed, `--check-openai-app-lookup` tests a conversational request using
the same synthetic setup. It checks the model’s app selection and local
lookup without launching Chrome.

### Websites and applications

In native mode, say or type “Navigate to bing.com”, “Go to bing dot com”
or “Open https://example.org/docs”. Freefall sends a single HTTP or HTTPS
address directly to the default browser without typing or asking the model
to find the address bar. Bare domains use HTTPS. A successful handoff
means macOS accepted the address. It does not prove that the page loaded.
Dry-run simulates the handoff. Guide and Private mode do not open websites.
For longer tasks the model can select a URL already in your request.


“Go to my T3 Code” or “Switch to TextEdit” looks up a local application
using running apps, application folders and Spotlight. Freefall recognizes
a unique release variant such as T3 Code (Nightly). If several variants
match, specify the full name. “Open Chrome” brings Google Chrome forward
without mouse or keyboard events. Say “Open Chrome in the background” to
preserve focus in Background mode. With **Ask before each desktop action**
off, an explicitly requested and locally resolved app opens without a prompt.
For longer requests, the model can ask macOS to look up an app named in
the instruction. An app name that appears only in a screenshot cannot
authorize this lookup. Freefall checks the foreground app and passes the
result with a fresh frame to the next turn. Private mode stays restricted
to its shared app.

### Test a dry run

Open the Freefall menu and choose **Dry-run**. **Test cursor** plans a scroll
at the center of the display and moves only Freefall’s overlay. It needs no
screen pixels or API key. Typing `scroll down` in Dry-run uses the same preview.
**Test screen** asks the selected provider about a button in the shared view.
It needs Screen Recording access for the current build. If capture fails, the
app shows the failure or reports a missing first frame after eight seconds.
No real input is sent by either test.

### Local voice and direct controls

Run `make voice-model` once for the optional 503 MiB
[Cohere Transcribe 2.0 Nano Q8 model](https://huggingface.co/handy-computer/cohere-transcribe-2.0-nano-gguf).
For `native://planner` or `native://ollama`, explicitly enable **Settings →
Voice → Use local Cohere transcription** after installing the weights.
Installation alone leaves local transcription off. OpenAI Realtime never
loads this recognizer or falls back to it. The decoder looks in `app/.native/models` beside the
build tree. For a moved app, install with
`app/scripts/voice-model.sh "$HOME/Library/Application Support/Freefall/Models"`.
An explicit `FREEFALL_SPEECH_MODEL` file path overrides both locations.
The model is separate from the app. Realtime keeps its own audio route.

Transcription runs locally on these two endpoints. **The selected planner
can still receive final text and screenshots** for unmatched tasks or visual
verification. Choose Ollama to keep planning local too. Existing recording
settings still apply. Live detects speech in 10 ms frames, starts decoding
during a pause, and only commits a final utterance. Push-to-talk waits for
release and rejects silence and recordings over 25 seconds. Partial speech
can prepare a local Accessibility lookup. It cannot open apps, contact
predicted sites, or dispatch an action.

Try “Click the Search button”, “Point to the Save button” or “Type Hello”
in a synthetic document with Accessibility enabled. Direct matching uses
English and Spanish commands, unique labels and the current capture scope.
It supports pressing controls, focusing fields, pointing and inserting
text into a focused editable selection. Other tasks use the normal planner.
Guide and Dry-run remain non-acting. Freefall rechecks the process, target
and selection after confirmation. It checks focus, selection, checkbox state
or exact text locally where possible. A successful press without local proof
gets a fresh screenshot for verification only. Failure stops the task.

`make bench-early` compares early and completed move/scroll commands on
synthetic Ollama streams, using only the dry-run executor. It simulates
confirmation disabled in both arms. The 0, 10 and 50 ms response tails are
injected delays, so the result measures the dispatch window, not inference
speed. Production continues to wait for complete model responses.

The parser, voice detector and intent predictor adapt
[Cloudglide](https://github.com/zqkra/cloudglide/tree/97b8dc0838dcf9b111ec3e71e0823beb988981f3).
See [third-party notices](app/Resources/Notices).

### Native CLI

The native CLI defaults to Dry-run. For remote providers set the corresponding
API key in the environment. Use a test document with no sensitive content.

```sh
app/build/freefall-client connect --native-model qwen2.5vl:7b --mode dry-run \
  --capture app --target-app TextEdit --text "Show where I could change the font" --once 30

app/build/freefall-client connect --native-realtime gpt-realtime-2.1 --mode guide \
  --capture app --target-app TextEdit --overlay --text "Point to the font menu" --once 45
```

For HTTP APIs use `--native-provider vendor:model` with vendor `openai`,
`anthropic`, `gemini` or `openrouter`. For Background and Drive, each
desktop action requires confirmation by default. Headless runs without an
overlay decline confirmations unless you explicitly set a policy. Drive
also requires takeover monitoring and drive consent. Disabling prompts
leaves hard denies in place. Native mode supports a subset of the Python
command grammar. It asks for one action at a time and checks a newer screen
image before deciding what to do next. A separate verification turn checks
the final result. Use `/steer` and `/resume` in the app as described below.

The standard WebSocket workflow remains available for ChatGPT-plan access,
MCP, Gemini Live and other Python-specific integrations. Changing the Brain
URL back to `ws://127.0.0.1:8765/v1/session` restores it. The custom H.264
peer and the OpenAI Realtime API use different signaling and media formats.

For a compatible WebRTC peer, see the [media protocol](protocol/README.md#native-media).
The project does not include a hosted WebRTC inference service.
### Local development signing

By default, local builds are ad-hoc signed. To reuse one Apple Development
identity across rebuilds, run these commands from your checkout. Replace
`FINGERPRINT` with the 40-character hash beside your Apple Development
certificate in the first command’s output.

```sh
security find-identity -v -p codesigning
git config --local freefall.developmentSigningIdentity FINGERPRINT
make native
```

The app, embedded frameworks, fixture and CLI use the same signing identity
and hardened runtime. Local development signing skips the timestamp service
and notarization. macOS may ask for permission again when the identity changes.
If the configured identity expires or is missing, the build stops before
replacing the bundle. Use `git config --local --unset freefall.developmentSigningIdentity`
to return to ad-hoc signing. An explicit `FREEFALL_SIGN_ID` still takes
precedence for timestamped Developer ID releases.

## How it works

<p align="center">
  <img src="assets/freefall-feature-how-it-works.png" alt="How Freefall works: the screen stream and voice feed a planner model that writes one command per line, a fast decision model answers quick questions, each line passes a safety gate and goes to the executor on your Mac, and fresh frames flow back. Esc twice stops everything; touching the mouse or keyboard pauses it.">
</p>

```mermaid
flowchart LR
    S[Screen stream<br/>change-gated, timestamped] --> P
    V[Voice<br/>partial transcripts] --> D
    D{Decision model<br/>for me? done? risky?} --> P
    P[Planner model<br/>one command per line] -->|each line as it is written| G
    D --> G
    G[Safety gate<br/>rules, risk, confirmation] --> E[Executor<br/>mouse and keyboard]
    E --> M[Your Mac]
    M -->|fresh frames| S
    U[You: Esc twice,<br/>mouse or keyboard] -.->|stop or pause| E
```

## Features

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/freefall-readme-hero-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/freefall-readme-hero-light.png">
    <img src="assets/freefall-readme-hero-light.png" alt="Talk, it clicks. A spoken request, &quot;Find Jev in Directory&quot;, and the Freefall cursor moving to the search field of a contacts app on a Mac.">
  </picture>
</p>

- **Native macOS app.** A menu-bar app with one-click continuous listening and optional push to talk (hold ⌃Space), an on-screen companion that shows where it is about to act, and four input modes: Dry-run, Background (works inside another app while your pointer stays put), Drive, and Guide (explains, points and draws, never acts). See [The macOS app](#the-macos-app).
- **Spoken replies.** Every reply is spoken as it arrives, on your Mac with no key and no network. An OpenAI voice is optional. ⌃Space or Esc stops it at once.
- **Any model.** One `vendor:model` string picks the planner: OpenAI, Anthropic, Gemini, OpenRouter, Ollama, LM Studio, vLLM or any OpenAI-compatible server. Or your ChatGPT plan, with no API key, through the Codex CLI you already signed in with. No vendor SDKs; every adapter is a thin HTTP client.
- **Continuous screen.** ScreenCaptureKit capture that only sends changed frames, downscaled and timestamped. Retina and multi-display aware. Hide any app from capture with `--exclude-app <bundle id>`.
- **Voice in.** Live microphone or a WAV file. Partial transcripts are checked while you speak, and the agent starts as soon as the request is complete.
- **Instant commands, no model.** "Scroll down", "next tab", "zoom in", "press cmd+t", "click", "type hello", "open Safari", and "again" or "a little more" after a scroll run in about a millisecond with no model call and no key, through the same safety gate and mode as everything else. Anything else goes to the model. See [Command grammar](#command-grammar).
- **Commands run as they stream.** The planner writes one command per line (`click`, `type`, `press`, `drag`, `scroll`, ...) and each line runs the moment it is complete.
- **Fast decision model.** Bounded questions (is this speech for me, is the step done, is this action risky, is the plan stale) go to a typed decision backend: OpenAI Decisions, structured output from any provider, TypeSafe, or an offline heuristic.
- **Realtime and computer-use models.** OpenAI Realtime, Gemini Live and Gemini Computer Use are supported providers.
- **Live mode (preview).** An always-on voice and screen session: one realtime model hears you, watches the screen and acts through tools while you talk. See [Live mode](#live-mode-preview).
- **Six clocks.** Every action logs observation, transport, inference, dispatch, app response and feedback time to local JSONL. `freefall replay` prints the table; `freefall bench` measures capture and provider latency.
- **MCP server.** `freefall mcp` lets other agents (Claude Code, Codex, Cursor) watch the screen, start tasks and send commands through the same safety gate. See [Use it from other agents](#use-it-from-other-agents-mcp).
- **Brain server.** `freefall serve` runs the planner, decision model, safety gate and task list behind a local WebSocket. The macOS app streams frames and audio to it.
- **Out of your way.** The app acts in Background mode by default and asks only before sending, deleting, paying or entering a password. Esc twice stops everything. The command line stays dry-run unless you pass `--live`. See [Safety](#safety).

### Control an active native session

- Say “actually, select the second result” or type `/steer select the second result`.
  Ambiguous speech pauses work. A missing receipt requires review before
  another action. Escape twice still stops input.
- [Queue, memory and recovery](docs/native-tasks.md) — `/queue`, `/next`,
  `/tasks`, `/note`, `/attach`, `/snapshot`, `/resume`, and `/resolve`.
  Text context is scoped to your settings. Only explicit image commands
  send a saved reference. Verify the active provider and account before reuse.
- [Choose a display](app/Displays.md) — `/display preview` shows local
  thumbnails. Select a display to continue from a fresh picture.
- [Canvas and pointer](docs/native-canvas.md) — `/ink` draws and edits
  marks. `/cursor` changes the virtual cursor or its pacing.
- [Record locally](RECORDINGS.md) — `/record next` arms video for one task.
  Audio requires a separate mic option. Recording is off by default.
- [Measure performance](docs/parity/README.md) — clock definitions, offline
  tests and a repeatable ten-scenario evaluation.

The planner watches for changes during generation. It can replace a stale
request with a newer picture and reject outdated results. A streamed target
marker is only a preview. Execution requires a completed validated command.
Only known pre-input target rejections trigger bounded replanning. A
negative verification, denied action or uncertain receipt never triggers
blind repetition. Live services may charge for the extra inference calls.

## Command line

`make app` (or `make brain-only` to skip the app) puts the `freefall` command in `.venv`. To install by hand instead:

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -e ".[dev]"            # add ,voice for the microphone: ".[dev,voice]"
```

Grant Screen Recording, Accessibility and Input Monitoring to the terminal you run it from, then check your setup. `doctor` shows permissions, which API keys it can see (names only, never values), the selected model and whether its key is available (here, and in the app), and which models answer, then lists what to fix in plain words, with the exact System Settings page to open:

```bash
freefall doctor
```

Dry run on your real screen. It prints the commands and the OS events they would cause, and injects nothing:

```bash
export OPENROUTER_API_KEY=...       # and OPENAI_API_KEY for the decision model
freefall run --dry-run --text "search for Jev in the browser" \
  --provider openrouter:anthropic/claude-haiku-5.5 --decider openai:gpt-6-luna
```

When the dry run looks right, go live. Freefall asks you to confirm first. Press **Esc twice** within one second to stop everything; touching the mouse or keyboard pauses the agent.

```bash
freefall run --live --text "search for Jev in the browser" \
  --provider openrouter:anthropic/claude-haiku-5.5 --decider openai:gpt-6-luna
```

Talk instead of typing:

```bash
freefall run --voice --provider gemini:gemini-3.1-flash-lite           # microphone
freefall run --voice-file hello.wav --provider gemini:gemini-3.1-flash-lite
freefall replay runs/                                                  # timing table of the last run
```

## Live mode (preview)

Live mode keeps one realtime multimodal model connected: it hears you continuously, sees the screen as it changes (about one frame per second while you talk, fewer when idle) and acts through tool calls while you are still speaking. It is separate from the `--live` flag, which only turns off dry-run.

- **Tools.** `act` runs command lines, `find` resolves a described target from the target app's accessibility tree first and falls back to a grounding model, `check` asks the decision model whether something is done, `say` shows text in the speech bubble, and `task` hands longer multi-step work to the regular planner.
- **Same safety.** Every action goes through the same gate as the rest of Freefall: confirmation for sends, deletes, payments and credentials, the Dry-run, Background and Drive modes, and Esc twice. Raw coordinates are only accepted near something `find` returned.
- **Privacy.** Live streams your voice and the whole screen to the Live model while it is on. In Private mode only the app you pick is captured and read: accessibility lookups read that app only and anything outside its windows is masked out of the frames. Password field values are never read in either mode.
- **Providers.** `live_provider` in `freefall.toml`: `gemini-live:<model>` (default) or `openai-realtime:<model>`. `qwen:<model>` (Qwen Omni realtime) is experimental and untested: the CLI can use it, the app never offers it. `fake:fixture` runs offline for tests.

Click the **mic** or turn on **Live** in Freefall, or headless with `app/build/freefall-client connect --target-app FixtureApp --mode background --live`. `freefall bench live` compares Live mode with the planner loop on `FixtureApp`.

Live mode is a preview. Results with real models are still being measured, and the synthetic Realtime check covers a single request.

## The macOS app

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/freefall-app-popover-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/freefall-app-popover-light.png">
    <img src="assets/freefall-app-popover-light.png" alt="The Freefall menu-bar popover: a field to ask Freefall to do something with a Control-Space hint, the Dry-run, Background and Drive mode switch, and a running task, Search for Jev, with its finished steps, a Press Search step waiting 3 seconds, and a Stop button." width="360">
  </picture>
  <img src="assets/freefall-app-onboarding-light.png" alt="Freefall onboarding, step 4 of 6: Pick a model, with a provider menu, the model name, a field to paste the key into the Keychain, and a link to use the Demo model instead." width="440">
</p>

Freefall for Mac is a menu-bar app in `app/` (Swift, macOS 14 or later). It captures the screen, streams it with your voice to the Freefall brain, and runs the brain's commands. Build it with the Command Line Tools; Xcode is not needed.

```bash
make app                             # .venv brain + app/build/Freefall.app, ad-hoc signed
make app-debug                       # same with a faster debug build
```

When nothing answers at the brain URL (`ws://127.0.0.1:8765/v1/session` by default), the app starts the brain from this folder's `.venv` (or with `uv run`) using the model you picked, and stops it when you quit. Keys are stored in the login Keychain. Freefall gives the local Python brain its keys at launch. Native planners authenticate directly with the selected provider. Saving a key or picking another model restarts that brain, so a pasted key works right away. If something is missing, the popover says what to run. The brain's log is `~/Library/Logs/Freefall/brain.log`.

To run the brain yourself (another port, a remote machine, your own keys from the environment), start it first and the app uses it as is, or turn off "Start the brain automatically" in Settings. Keys saved in the app are not sent to a brain you started; export them before `freefall serve`:

```bash
freefall serve --provider openrouter:anthropic/claude-haiku-5.5 --decider openai:gpt-6-luna
```

**Click the mic once** to listen continuously. Speak, pause, and speak again without touching the keyboard. Click the stop square or switch off **Live** to stop listening. Closing the window leaves Live on. For a single request with Live off, hold ⌃Space from any app and release to send.

**Permissions.** Onboarding walks you through each one and opens the right System Settings page.

| Permission | Why |
|---|---|
| Screen Recording | frames for the model |
| Accessibility | pressing buttons, focusing fields and inserting text; posting input; noticing when you touch the mouse or keyboard |
| Microphone | open during Live mode or while ⌃Space is held |
| Input Monitoring | only if macOS refuses the listen-only input tap without it |

**Four modes.** Pick one in the popover.

<p align="center">
  <img src="assets/freefall-feature-modes.png" alt="Three modes. Dry-run shows what it would do and clicks nothing. Background works inside the target app and your pointer never moves. Drive uses your real mouse and keyboard, and you move to take over. Esc twice stops everything.">
</p>

| Mode | What it does | Your pointer | When you touch the mouse or keyboard |
|---|---|---|---|
| Dry-run | Plans the input and shows the companion at the target. Posts nothing. | untouched | the current command stops |
| Background (app default) | Acts in the app it is working on through Accessibility (press, focus, insert text), else sends input to that app only. Another app can stay in front. | never moves | nothing: keep working in other apps |
| Drive | Uses the real mouse and keyboard, like a person. Needs "Allow Drive mode" in Settings. | moves | you take over: the command stops and held keys and buttons are released |
| Guide | Answers "how do I...?" out loud, then flies the companion to the right spot with a label and can circle, highlight or draw an arrow. Never clicks or types: the app refuses every acting command in this mode. | never moves | nothing: you are meant to follow along |

In every mode, **Esc twice** within one second stops everything. Actions that need your confirmation show a countdown pill with Cancel and Now:

<p align="center">
  <img src="assets/freefall-app-confirm-light.png" alt="A confirmation pill over a Directory window: Press Search in 30 seconds, with Cancel and Now buttons, while the paused Freefall companion waits on the Search button." width="600">
</p>

The companion shows what Freefall is doing at a glance:

<p align="center">
  <img src="assets/freefall-app-states-dark.png" alt="The Freefall companion in seven states: Idle follows your cursor, Listening shows rings that follow your voice, Thinking shimmers, Working flies and leaves a trail, Paused is amber and still, Error shakes once with a plain message, Done has landed and verified.">
</p>

Background mode is tested end to end against `FixtureApp`, a small test app in the package: Freefall typed into its search field and pressed Search, the result label read back "Results for Jev" through Accessibility, and the frontmost app stayed the same.

For scripts and CI there is a headless client with the same stack and no UI:

```bash
app/build/freefall-client doctor           # permissions, displays, keyboard layout
app/build/freefall-client connect --brain ws://127.0.0.1:8765 --mode background --target-app FixtureApp
```

Swift tests run offline (no capture, no microphone, no posted input; one test starts the brain from `.venv` on a free local port when it exists):

```bash
cd app && ./scripts/test.sh                # use this rather than plain `swift test` with only the Command Line Tools
```

## Use it from other agents (MCP)

`freefall mcp` serves MCP over stdio. For HTTP, set `FREEFALL_MCP_TOKEN` to a random secret generated with `openssl rand -hex 32`, start `freefall mcp --http 127.0.0.1:8766`, and send `Authorization: Bearer <token>` on every request to `http://127.0.0.1:8766/mcp`. Put your provider keys in the environment the server starts in. If a client cannot find `freefall`, use the full path from `command -v freefall`.

Claude Code:

```bash
claude mcp add freefall -- freefall mcp
```

Codex (`~/.codex/config.toml`):

```toml
[mcp_servers.freefall]
command = "freefall"
args = ["mcp"]
```

Cursor (`.cursor/mcp.json`):

```json
{ "mcpServers": { "freefall": { "command": "freefall", "args": ["mcp"] } } }
```

Tools:

| Tool | What it does |
|---|---|
| `freefall_observe` | Latest screen frame plus label, mode and tasks |
| `freefall_run_task` | Start a task (`text`, `mode`, optional `provider` and `decider`); returns a task id |
| `freefall_task_status`, `freefall_tasks` | Follow one task or list them |
| `freefall_act` | Send command lines, validated and passed through the safety gate |
| `freefall_decide` | Ask the decision model typed questions about the current frame |
| `freefall_point` | Hand one mouse step (`Click the "Apply" button`) to the optional pointer lane |
| `freefall_stop` | Stop the planner and cancel pending commands |
| `freefall_set_mode` | Switch between `dry-run`, `background`, `drive` and `guide` while idle |

Run `freefall serve` with the app connected and the MCP server drives the app through the same brain. With no app connected, it captures the screen itself and runs in dry-run only.

## Use any model

| Provider string | Uses |
|---|---|
| `openai:<model>` | OpenAI Responses API, streamed |
| `openai-realtime:<model>` | OpenAI Realtime over WebSocket |
| `anthropic:<model>` | Anthropic Messages API, streamed |
| `gemini:<model>` | Google Gemini, streamed |
| `gemini-live:<model>` | Gemini Live API (audio and frames in) |
| `gemini-computer-use:<model>` | Gemini Computer Use, actions converted to commands |
| `openrouter:<model id>` | any model on OpenRouter, e.g. `openrouter:anthropic/claude-haiku-5.5` |
| `ollama:<model>`, `lmstudio:<model>`, `vllm:<model>`, `openai-compatible:<model>` | local or self-hosted servers |
| `chatgpt:` or `chatgpt:<model>` | your ChatGPT plan, no API key: runs the Codex CLI you installed and signed in with (`codex login`), locked down (no shell, apps, web search or MCP servers, read-only, ephemeral) to one tool that returns command lines. In the app: Settings > Models > Use my ChatGPT plan |

Decision models (`--decider`): `openai:gpt-6-luna` (OpenAI Decisions API), `structured:<provider string>` (JSON answers from any provider above), `jev` (TypeSafe), `jev:openrouter:typesafe/jev-1.14` (Jev through OpenRouter's Decisions API, same OpenRouter key as the planner), `local` (offline heuristics, used when no key is set).

Keys are read from environment variables (`OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, `OPENROUTER_API_KEY`, ...) at call time and never written to disk. Use another variable name with `--key-env anthropic=MY_CLAUDE_KEY`. See `.env.example`.

Pointer lane (optional): with `FREEFALL_POINTER=dexter` and `FREEFALL_DEXTER_URL=ws://host:port/ws` pointing at a running Dexter-1 server, the planner can write `point "Click the \"Apply\" button"` and a small pointer model finds the target. The clicks, scrolls and drags it returns go through the same safety gate and modes. It only sees frames of the one app the client targets. On an M1 Pro (MLX) a step takes about 0.95 s; a 4090-class GPU is built for about 0.13 s. `freefall doctor` checks the connection. The instruction text and the app's frames go to that server: for a remote one use `wss://` or an SSH tunnel and set `DEXTER_SERVER_KEY` (server) and `FREEFALL_DEXTER_KEY` (Freefall); `ws://` to another host is refused unless `FREEFALL_DEXTER_ALLOW_CLEARTEXT=1`.

## Why it feels fast

- **Continuous screen, not screenshot turns.** Frames stream in as the screen changes, so the planner always sees a recent picture without waiting for a capture step.
- **Commands dispatched line by line.** The first click runs while the model is still writing the second line.
- **Quick judgments on a decision model.** Yes/no and pick-one questions go to a model built for them instead of the planner. On one screenshot, five typed judgments took 736 ms on the OpenAI Decisions API versus 2,619 ms to first text on the Responses API (single run, not a benchmark).
- **Risk checks overlap with streaming.** Each command is assessed as soon as its line arrives, so safety does not wait for the whole reply.

## Freefall compared

<p align="center">
  <img src="assets/freefall-feature-compare.png" alt="Freefall compared with the two products in the table below on open source, models, platforms and price. Freefall: MIT, any model, macOS, free apart from your model usage.">
</p>

| | Freefall | OpenAI Skydive | HeyClicky |
|---|---|---|---|
| Open source | Yes, MIT | No | No (an old MIT snapshot exists) |
| Models | Any: OpenAI, Anthropic, Gemini, OpenRouter, local | OpenAI only | Chosen by the vendor |
| Platforms | macOS | macOS | macOS and Windows |
| Price | Free, you pay your model usage | ChatGPT Pro, from $100 a month | Free tier, $20 and $100 plans |

Details for other products as of December 2026.

## Command grammar

```
move X Y            click X Y [left|right|middle] [xN]     double X Y
drag X1 Y1 X2 Y2    scroll X Y DX DY                        type "text"
press KEY[+KEY]     hold KEY | release KEY                  wait MS
hold mouse [left|right|middle] | release mouse
inspect X Y W H     say "short spoken reply"                done "summary"
task add "..." | task activate ID | task done ID | note "..."
point "Click the \"Apply\" button"   (pointer lane, when configured)
press #N            type #N "text"      focus #N             (accessibility element N)
open "Safari"       open "Downloads"                        (open an app or a folder)
point X Y ["label"] | point #N ["label"]                     (Guide mode: show, never act)
circle X Y R        arrow X1 Y1 X2 Y2   highlight X Y W H    clear   (ink on the overlay)
```

**Instant commands.** These requests skip the model: the brain matches them first and sends the lines above through the same safety gate and mode.

| Say or type | Runs |
|---|---|
| scroll up / down [N], scroll down a bit | `scroll` at the pointer (push to talk) or the screen centre |
| next tab, previous tab | `press control+tab`, `press control+shift+tab` |
| zoom in, zoom out | `press cmd+=`, `press cmd+-` |
| press cmd+t, press return | `press ...` |
| click, double click, right click | at the pointer when you release ⌃Space |
| type hello, type "see you at 5, ok" | `type "..."` (quote text that reads like a task) |
| open Safari, open the Downloads folder | `open "..."`: Background opens without taking focus, Drive brings it forward, Dry-run only checks the name |
| again, a little more | repeats the last scroll (or half of it) within 15 seconds |

Coordinates are screenshot pixels; the executor maps them to screen points. When the app limits itself to one target app, each turn also lists that app's accessibility elements as `#N`, and the model can act on an element by its number instead of guessing pixels. The app checks the element again right before acting and refuses if it changed.

## What leaves your computer

While Freefall runs, it streams your screen to the model you pick, like other screen agents. The first time, one screen says so before any frame is sent: "Freefall sends your screen, your voice and the text of the app you are using to <provider>, while it is running." You accept it once. While it is connected, the menu bar shows what goes where: "Screen → OpenAI" while it works for you, "Shared with OpenAI when you ask" while idle, and "OpenRouter (Google model)" when a router passes your request on.

| What | Whole screen (default) | Private mode (one app) |
|---|---|---|
| Screen frames | Every window on the display you use | That app's windows only, the rest black |
| Voice | While you hold ⌃Space, or always while Live is on | Same |
| Accessibility text | The app being acted on; never password fields | That app only; never password fields |

| Who gets it | What | How often |
|---|---|---|
| Your model (OpenRouter, OpenAI, Anthropic, Google) | Newest frame, task, accessibility text | Once per planning turn |
| Live model (Google by default, or OpenAI) | Voice and screen | While Live is on: about 1 frame a second while you talk |
| OpenAI, if its key is saved | Push-to-talk audio; the action and frame for the safety check | Per push to talk; per click or typed text |

A local model keeps it all on your Mac. Settings > Privacy switches between the whole screen and Private mode.

## Safety

Freefall acts for you and stays out of your way, and you can always stop it:

- **Background by default in the app.** It acts in your apps while your pointer stays put. Dry-run (plans, posts nothing) and Drive (real mouse and keyboard, its own opt-in in Settings) are one click away. The command line stays dry-run unless you pass `--live` and confirm.
- **Asks only before what you cannot undo.** Sending a message or email, deleting, purchases and payments, and entering credentials ask first. Everything else runs without a prompt. Settings > Safety turns confirmations off entirely.
- **Esc twice stops everything.** Press it twice within one second; held keys are released. `--live` refuses to start if it cannot listen for this.
- **Your input wins.** In the CLI and in the app's Drive and Dry-run modes, moving the mouse or typing stops the agent. In Background mode you keep working in other apps while it acts, and Esc twice still stops it. With a gamepad, head pointer or other assistive pointer, set Settings > Safety > Pointer tolerance to Assistive: pointer drift no longer counts as taking over, while a deliberate move, a click or a key still does.
- **Passwords stay out.** Password and secure field values are never read or sent.
- **No telemetry.** Timing logs stay on your machine under `runs/`. Frames go only to the model providers you choose; use a local model if that is not acceptable.
- **MCP stays local.** HTTP binds to `127.0.0.1` and requires a bearer token. Anyone with the token can use the same brain and see screen images. Share it only with trusted clients.

Report vulnerabilities privately; see [SECURITY.md](SECURITY.md).

## FAQ

**Do I need an API key?** Not to try it: the Demo model is scripted and runs offline, and a local model through Ollama needs no key. For real work, one OpenRouter key gives you most models; OpenAI, Anthropic and Gemini keys work directly.

**Where do my keys go?** The app keeps them in your login Keychain. Built-in planners authenticate directly with their selected provider. For Python, Freefall passes the ones the brain needs (your model's key, the Live model's key, and OpenAI's for voice) to the brain it starts, as environment variables of that one process. A brain you start yourself, and the command line, read your environment instead. Keys are never written to files or logs, and provider errors that echo a key back are scrubbed before they are shown or logged.

**What leaves my Mac?** Your whole screen while Freefall runs (or one app's windows in Private mode), your voice while you hold ⌃Space or while Live is on, and the text of the app you are using, sent to the providers you picked. See [What leaves your computer](#what-leaves-your-computer). There is no telemetry. Pick a local model if nothing should leave the machine.

**Will it take over my mouse?** Only in Drive mode, which you have to allow in Settings. Dry-run posts nothing, and Background acts in your apps while your pointer stays put. Esc twice stops everything in every mode.

**Do I need Xcode?** No. The Command Line Tools build and test everything.

**The app says it cannot find its brain.** Run `make app` in the Freefall folder (it records where the brain lives), then click Retry. `make doctor` explains anything else that is missing.

**Windows or Linux?** Not yet. Freefall is macOS 14 or later. Windows is in progress: an experimental, untested Windows CLI exists for contributors, see [issue #63](https://github.com/walidboulanouar/freefall/issues/63).

## Roadmap

- Signed and notarized app downloads, so you do not need to build the app yourself.
- MCP server: more tools and remote brains.
- More providers and decision backends.
- Published latency benchmarks across models.

## Contributing

Pull requests are welcome. Tests run offline with no network and no real input. Read [CONTRIBUTING.md](CONTRIBUTING.md) for setup and the rules that keep this safe to run on people's machines.

```bash
make test                     # Python tests, then Swift tests (CI runs the same on macOS)
```

## License

MIT. See [LICENSE](LICENSE).

The optional pointer lane talks to [Dexter-1 0.8B](https://huggingface.co/SteelmanLabs/Dexter-1-0.8B) by Steelman Labs, whose model and [server code](https://github.com/Steelman-Labs/dexter) are licensed under Apache 2.0. Neither is bundled; you run the server yourself.

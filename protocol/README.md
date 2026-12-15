# Freefall protocol

`freefall-protocol.v1.json` is the client-brain wire contract as JSON Schema
(draft 2020-12). One WebSocket per session at `ws://127.0.0.1:8765/v1/session`.
Each text frame is one JSON envelope `{type, id, session, ts, data}` and
validates against the schema; binary frames carry media with a 13-byte header
(`x-media`).

## What the file holds

- `$defs/Envelope`: the envelope, the list of event types, and which `data`
  schema each type uses. Brain frames always carry `id`, `session` and `ts`.
- One `$defs` entry per payload, with `x-events` (the event names that use it),
  `x-direction` (`client-to-brain` or `brain-to-client`), `x-swift` (the
  Swift type) and `examples`.
- `x-media`, `x-modes` (`dry-run` is the default), `x-capabilities`,
  `x-client-errors` and `x-observed-via`: the enumerations clients share.

Unknown fields are rejected (`additionalProperties: false`), so a field added
on one side and not here fails the tests.

## Who checks it

| Implementation | Test |
|---|---|
| Python brain | `tests/test_protocol_spec.py`: the events the brain receives and emits match the spec, emitted keyword fields are known, every frame of a fake dry-run session validates, the media header and modes match |
| Swift client | `tests/test_protocol_spec.py` reads `Protocol.swift` (events, fields, JSON types, what may be null); `ProtocolSpecTests.swift` decodes every example into the Swift types |
| Rust clients | `clients/core/tests/spec.rs`: events, media header, modes, client payload keys, brain examples parse |

`make test-protocol` runs all three.

## Changing the protocol

1. Edit the schema first, with an example for any new payload.
2. Update the brain, the Swift client and `clients/core/src/protocol.rs`.
3. `make test-protocol`. A new optional field keeps v1; removing or renaming a
   field, or changing what a field means, needs v2 at a new path.

## Rules every client keeps

- Dry-run is the default mode: plan every event, post nothing.
- Full-screen capture is the default; Private mode binds to one app instance
  (pid plus start time) and fails closed (no window, no frame; a foreign frame
  or a reused pid stops capture for good).
- Accessibility reads only the bound target. Secure text fields and everything
  under them are never read or listed. Another app's name never goes to the
  brain (`client.state.frontmost_app` is the target's name or null).
- Esc twice stops everything (`computer.input.nack` with scope `escape`).
- A client without UI denies every `confirm.request`.
- The brain listens on loopback only unless the user opts into a remote brain.

## Observation and command ordering

The macOS client advertises two protocol v1 capabilities. Clients without
them keep the older command and media flows.

- `capture.ticks` pairs each binary JPEG with its matching `media.frame.meta`
  before publishing it to the planner. A complete ScreenCaptureKit frame can
  include `sample_ticks` (host display time). Idle heartbeats omit the field.
  Successful input returns `observed.completed_ticks` as a decimal string
  from the same Mac clock. A verification image must be later in sequence,
  on the original display and sampled strictly after completion. Never
  compare these ticks with Python monotonic seconds. If no image qualifies,
  the outcome stays unverified. The legacy path can only compare receipt
  times.
- `command.lifecycle` enables `computer.command.progress` with the proposal
  ID, original frame sequence, phase and character count. Streaming begins
  with `begin` and optional `delta` events. A parsed line reaches `ready`
  before the safety check. Only `computer.commands` can authorize dispatch
  after that check. The client consumes each ready entry once. A proposal
  ends as `cancelled`, `failed`, `unknown` or `acknowledged`. An acknowledgement
  only describes dispatch. Task completion still needs a separate decision
  about the effect. Progress contains no partial typed text.

The brain advertises `session.created.continuations`. In `input.text.append`,
`continuation` can be `resume` (idle session) or `steer` (matching active
`task_id`). With capture ticks, `after_ticks` records the client's request
time as decimal text. Both operations require a new frame. Optional
`receipts` are untrusted context, never commands. Steering cancels the old
job and its pending requests before replanning. The Mac stores a pending
step before execution and writes the outcome to local History. It scopes
task IDs to the connection and never restores old coordinate references,
confirmation grants or raw command queues. Recovery is explicit and does
not restore a provider's private conversation or a Live audio stream.

## Native media

The functional default is still the v1 WebSocket. The native build can also
connect to a trusted Freefall peer with a Brain URL of the form
`rtc+https://host/path`. The app names that host in the disclosure. Choosing
this endpoint lets that peer receive screen media and participate in the
command protocol. Use only an endpoint you trust to implement Freefall's
policy, confirmations and command validation. The normal Python WebSocket
server cannot answer SDP offers.

1. The client POSTs a complete SDP offer to the corresponding HTTPS endpoint
   as `application/sdp`. Return a successful HTTP response containing the
   SDP answer. Redirects are refused. There is no trickle signaling or
   configured TURN service. Deployment must provide reachable candidates.
2. The client offers a send-only H.264 screen track and ordered
   `freefall.v1` data channel. The channel carries UTF-8 JSON envelopes and
   binary audio with the existing media header. Opening the channel starts
   the normal session handshake. Control congestion ends the session.
3. Video replaces the JPEG messages. Frame metadata includes
   `video_time_ns`, the timestamp supplied to the WebRTC source, alongside
   the original sequence, geometry and capture ticks. WebRTC can drop frames
   or remap timestamps. The receiver must correlate decoded pictures to
   metadata before issuing coordinate actions. Never assume that data
   channel and RTP arrival order match. If the receiver cannot establish a
   mapping, it must abstain. The local loopback test covers H.264 decode
   and reliable control delivery, not provider-specific correlation.
4. ScreenCaptureKit samples are coalesced before encoding. Normal selection
   targets 4 FPS. After an input acknowledgement a complete later sample
   is requested immediately, with a half-second burst up to 15 FPS by
   default. Explicit CLI `--fps` applies to both. These are capture settings,
   independent of provider image limits. Private mode applies the window
   mask before native video submission and checks the target process again.

The Rust session library is linked statically by `make native`. Its C ABI
operates on a connection-owned handle, command IDs and frame sequences.
It invalidates old display generations, records 64 frame IDs and checks
command transitions. Swift retains platform resources, coordinate mappings
and execution authority. The plain Swift package retains a compatible
fallback. The Python planner still handles provider selection, execution
policy, verification and task recovery in the standard workflow.

The OpenAI Realtime planner reuses one connection per task. Each text/image
turn provides its own input with conversation set to `none`. Abandoning a
response closes that connection before another turn. Direct audio requests
use a separate connection. Existing Live adapters keep their own sessions.

## In-process planning

The Mac app translates native requests into the same client events as its
WebSocket adapter. The planner owns one active task, a revocable provider
turn, a frame sequence, and at most one pending approval or receipt. Swift
runs the task loop. The Rust ledger in the native build checks command
transitions and observation generations. Python is outside this path.

Dry-run simulates a bounded plan. Guide accepts presentation commands only.
Acting modes accept a single command per inference turn. Movement, key
presses, typing, clicks, scrolling and dragging pass through a local policy
before the existing executor. Confirmations default on for every effectful
command because there is no native risk classifier. Unsafe shell text and
unsupported commands are denied even with confirmations off. The native
grammar allows a single modifier around a click or drag. The modifier
is applied as an event flag and cannot be left held. Named app opening
requires review in acting modes and excludes paths. Unpaired holds, arbitrary
file paths and task controls are never accepted from the model. The user can stop or redirect work. Late model responses, approvals
and receipts cannot authorize another task.

After input, a higher sequence and a capture timestamp strictly later than
the receipt are required on the same display. An idle callback does not
qualify. A completion claim triggers a separate check against the image.
If a newer changed sample arrives while verifying, the old reply is revoked
and the newer observation is checked, with a bounded retry budget. Only an
affirmative current result finishes an acting task. This is model-based
verification, not proof of a remote side effect. A task can run for up to
32 planning turns or three minutes. Stop, denial and timeout do not retry
commands. Recovery reuses the Mac's scoped History receipts.

### OpenAI Realtime

The `native://openai` adapter uses the
[unified WebRTC interface](https://developers.openai.com/api/docs/guides/voice-webrtc?voice-api=realtime)
at the fixed OpenAI calls endpoint. The user's own API key authenticates the
multipart SDP and session request. Keys are never included in the SDP or
forwarded to a Freefall peer. Redirects are refused. The app waits for the
`session.created` event. The `oai-events` channel carries isolated
`response.create` requests with text, a JPEG data URL, and a turn identifier.
Only the matching completed response can produce a plan. JPEG recompression
preserves coordinates. A turn larger than the local 256 KiB event budget
fails instead of silently resizing the workspace.

The app retains microphone ownership. The peer negotiates receive-only audio.
Freefall submits explicitly captured mono 24 kHz PCM via audio buffer events.
Push-to-talk commits on release. Live uses server voice activity detection
with automatic responses disabled. Completed transcriptions become typed
goals. An active task cannot be silently replaced by a voice transcript.
Spoken replies use the user's existing Mac speech settings. Screen input is
sent as selected images for planning and verification, not continuous H.264
to OpenAI. See the [Realtime conversation guide](https://developers.openai.com/api/docs/guides/realtime-conversations).

The offline integration test uses two loopback peers, synthetic media, mocked
provider events and a test-only offer handler. It does not prove OpenAI
account availability, cloud inference quality or live desktop performance.

### Native streaming and revisions

Ollama streams NDJSON. Responses, Anthropic, Gemini and OpenRouter use
server-sent events. The adapters also accept complete JSON. Tentative
fragments never authorize input. Only a valid terminal result is parsed as
a command. Optional target_x and target_y in command progress drive an
inert overlay. Timing is described in [the measurement guide](../docs/parity/README.md).

Native Realtime references a committed audio item when the transcript
directly starts a request, then retires that reference. Speech detection
can suspend unposted work before the correction transcript arrives.
Steering sends a parent_task_id for the scoped successor. A typed native
continuation can include up to 8 KiB of explicit context and one optional
64 KiB historical JPEG. Only the current image supplies coordinates. The
external v1 WebSocket keeps its original smaller receipt contract.

Large visual changes can supersede an in-flight native planning request.
The planner coalesces changes and limits replacements to two per action.
It uses up to three stale-target or verification retries. The standard
image APIs do not receive a continuous video track. Switching displays
is user-directed, cancels unposted work and requires the selected display's
fresh picture. Previous coordinates cannot be used after the switch.

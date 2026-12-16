# What the Skydive client does

Static reconstruction of the arm64 client, version 26.1213.1002518 (build 1002518). The comparison baseline is Freefall `319daf9`. The findings describe this release only.

## What changed the implementation

1. **Parsing and execution.** A command has a syntax, an action and an execution outcome. Motion has an optional speed. A preview is not a completed command.
2. **Prompt construction.** The client builds local context. The model needs geometry, timing and a short account of acknowledged actions to interpret a new image.
3. **Command delivery.** Stream updates refer to a command and capture. Cancellation is an alternative outcome. It does not follow every ready event.
4. **Cursor.** Display interpolation and input timing are separate concerns. A long movement need not scale linearly with distance.
5. **Freefall.** The new parser and prompt builder share a frozen view of the screen. Both runtime backends validate command updates and the overlay uses a demand-driven clock. Freefall retains its own permission, confirmation and input policies.

## Evidence boundaries

The SHA-256 of the installed executable was `c6dfa0abf5501b8c53484a120be7c5f487249180c50e381c9316dc7205dcf172`, unchanged after inspection. REA Mach-O inventory evidence was `ev_a0067ef2391897e763ac8b9e568cc134cf9ecbff86d085091c8a526f8970dc72`. The REA Ghidra bridge rejected the handshake. The batch result `ev_0b4687811b1ca5560438fef8e90fbb27fbfc4705467203771648c7740d14bada` reported unknown procedures and is not a successful decompilation.

A separate local Ghidra 12.1.4 read-only headless pass produced pseudocode for 65 selected function ranges. Boundaries came from the Mach-O function starts. Cross-checks used ARM64 disassembly, packed Swift string constants, field descriptors and resource inventory. The offsets below are hexadecimal file offsets. In the inspected text sections the unslid address is the offset plus `0x100000000`. Do not reuse offsets across builds. Swift async continuations, indirect branches and inferred types are incomplete. The decompiler reported an unreadable address in the large batch consumer at `385db0`. Its conclusions below rely on the corresponding instructions. No Skydive session, account data or network traffic was inspected.

### 1. Command to input

- **P1.** At `a91d08–a91d6c` the caller installs a continuation at `a944a8` and branches to `a62bb0`. The wrapper stores input and schedules `a62cdc` via Swift task switching. The parser scans to whitespace (`a62d34–a62d6c`), recognizes prefixes and tests individual verbs. For example, the packed little-endian constant `0x65766f6d` is the move verb. Calls at `a62fdc`, `a63138` and `a6322c` enter motion, scrolling and sleep parsers.
- **P2.** The motion parser at `a65120` checks a supplied speed for finiteness and a lower bound of one. It calls `a64b08` at `a655f4`. The coordinate helper checks finite values, plus/minus prefixes and picture bounds. `a66394` lowercases a button name and recognizes left, right and middle. `a664f8` handles a nonnegative monotonic wait reference. These are different operations from a relative delay.
- **P3.** The continuation at `a944a8` selects a normal or error continuation. `a94b9c–a94bbc` dispatches an enum via a jump table. Separate delivery paths create mouse events (`ac6dac`, `ac7ca8`), attach Unicode text (`aaa958`, `ac2634`), and select system or per-process event posting (`4af46c–4af494`). The symbolic shortcut table includes Spotlight (`b3845c`). These are capabilities. They do not establish which backend ran for a specific request, or that Skydive uses Spotlight for every launch.
- **Freefall.** [NativeTurn](../../app/Sources/FreefallClient/NativeTurn.swift) shares decoding for previews and the final reply. Timed and relative moves are overlay-only. A relative axis needs a scoped virtual cursor, and a move never becomes a hardware click. A modified gesture remains one atomic action. Unsupported syntax fails closed. The full Skydive grammar, arbitrary held input and speculative typing were not imported.

### 2. Local context and prompt inputs

- **C1.** `20c1fc` selects geometry builders and conditionally appends custom text and drawing context. `3d6054` and `4f54d0` trace a user preference with an empty default. The presence of an override does not identify the complete system prompt.
- **C2.** The call at `589f08` builds context. At `58a114–58a124` a Swift string enters the bootstrap initializer at `b88830`, which stores it at offsets 24 and 32. The serializer checks a 32,768-byte limit at `b88cb8`, encodes the context at `b8a1ac–b8a1e0` and sets the request body at `b8af28`. This establishes a local data path to a request, not the server's final prompt.
- **C3.** The template assembled at `20e230` includes timing, held modifiers and recent confirmed commands. `3ce864` calls the cursor guidance builder. `410d98` composes partial-execution feedback. A display-change recovery fragment at `42d498` calls for fresh evidence.
- **Freefall.** Each model turn now carries image size, frame sequence, monotonic age when available, display extent in points, in-scope virtual pointer and up to eight acknowledged inputs. Typed payloads are represented by byte count in the receipt history. The original instruction and current screenshot can still contain private data. Freefall does not add saved paths or the user's physical pointer to this new context.

### 3. Transceiver and command lifecycle

- **T1.** `b985b4` decodes an event family. The commands path at `b98e88–b98f84` reads a batch and updates. `379410` initializes the expected sequence at one. `387ec4` calls `29bc88`, which advances only on equality. The values at `b93a18` and the four-way branch at `3909ac–390bc0` agree on begin, delta, ready and cancelled.
- **T2.** Begin caches validity. Delta needs compatible state. Ready can take a fresh-check path even without a prior begin. A terminal-ID check filters repeats. Cancellation cleans pending state and can cancel a matched typing task (`389e7c`). The typing path at `372f8c` checks 8,192 bytes of accumulated literal text. The decoder at `bb7a20` checks 65,536 bytes on one input path. These are not universal media limits.
- **T3.** Calls at `390a34`, `391d04`, `393f34` and `396748` reach a display fence at `460240–460358`. After initial generation it rejects a switch in progress, requires valid time bounds and checks the referenced timestamp against first/latest times with a 50 ms margin and against the prior display cutoff. This is not a 50 ms maximum frame age.
- **T4.** `29805c` builds command feedback and `298918–298980` labels and serializes results. Sites at `39a7d4`, `39a888`, `391e9c` and `39193c` distinguish success, user interruption, stale skip and invalid command. A successful post alone does not prove the user's goal was met.
- **Freefall.** The [session ledger](../../app/Sources/FreefallClient/SessionLedger.swift) and [Rust implementation](../../clients/runtime/src/lib.rs) bind updates to ID, frame and generation. A bounded record of the last 1,024 dispatched IDs blocks replay across cancellations. Partial coordinates cannot produce a target. If the final target differs, the provisional ID is cancelled. Freefall uses local frame sequences and its own begin/ready protocol. The public Realtime API does not provide Skydive command batches. The client does not invent server timestamps or authorize an action on a delta.

### 4. Motion, display work and interruption

- **M1.** `aa7d1c–aa7d38` indexes the speed table at `db1a58`. The ordinary timed branch at `aca5a8–aca614` computes seconds as `600 × log1p(distance / 100) / log(7) / rate`, calibrated at 600 desktop points. The two rates are 5,200 and 2,600 points/s. Explicit timing has a distance/rate branch. Very fast, remote and held input have separate conditions.
- **M2.** `5697f0` selects smoothstep, a normalized damped approach (`a620f4`) or velocity-aware tracking. `569a78` uses elapsed time and display-relative displacement. `56f97c` installs a display link and `5711fc` invalidates it. `aca70c` and `acacac` establish a deadline and bound the next requested wakeup. `aa64a4` checks cancellation. This does not establish a measured frame rate.
- **Freefall.** [Flight](../../app/Sources/FreefallClient/UI/Flight.swift) applies the recovered distance law, samples ongoing motion before retargeting and preserves rapid-motion velocity. Real targets travel straight. The illustrative cursor tour keeps its arcs. [OverlayController](../../app/Sources/FreefallClient/UI/Overlay.swift) uses a display link when needed, a one-shot timer for pending deadlines and a stall fallback during animation. Reduced motion, Escape and generation checks remain active.

### 5. Validation and remaining gap

On the development Mac, five 600-point Freefall traversals took 119.9–122.5 ms from the request to its landing callback, median 120.0 ms. Each yielded 15 distinct sampled x positions. The test also checked idle wakeup and cancellation. This is a local overlay measurement, not a matched trial, a physical-display latency measurement or an inference benchmark.

Run `make native-test` for Swift and Rust integration. On a Mac with a visible desktop, run `FREEFALL_TEST_OVERLAY_CLOCK=1 app/scripts/test.sh --filter displayLinkedMotionAndIdleWakeup` to exercise the native overlay. It draws the arrow but never posts mouse input. The optional billable `--check-openai-app-lookup` diagnostic uses generated speech and a synthetic image.

[OpenAI describes Skydive](https://openai.com/index/meet-skydive/) as continuously streaming desktop video and audio. Freefall uses OpenAI Realtime audio plus scoped images on demand. [GPT-Realtime-2.1](https://developers.openai.com/api/docs/models/gpt-realtime-2.1/) accepts image input and does not advertise video support. The client evidence does not recover hosted inference, model weights, the complete active prompts, or end-to-end timing. No 1:1 parity claim follows from these results.

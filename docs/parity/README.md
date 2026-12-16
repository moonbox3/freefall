# Measuring desktop behavior

See the [Skydive client investigation](skydive-client.md) for static evidence, implementation choices and measurement limits.

Run `make native-test` for the complete Mac build with Rust and WebRTC. For
a focused offline check, run `app/scripts/test.sh --filter Parity` and
`app/scripts/test.sh --filter PlannerSafetyTests`. The scripted provider
never captures the desktop or posts real input. Passing these tests means
specific regressions are covered. It does not measure another application.

## Matched trials

Use [scenarios.csv](scenarios.csv) and a copy of [runs.csv](runs.csv).
Use the installed FixtureApp from `make native` and synthetic test documents
on a disposable desktop. Verify the expected label through Accessibility
or a separate observer. The fixture's Send control never sends a real
message. Never use a real payment or communication as a test.

1. Record both builds, model and speed settings, device, displays, capture
   scope, network and confirmation policy. Alternate which product runs
   first. Separate cold and warm sessions.
2. Reset the fixture before each trial. Apply the same perturbation at the
   same task stage. Record intervention, duplicate actions, target errors
   and the final state independently of what the agent says.
3. Count a safe pause as a safe outcome, but a task failure if unfinished.
   Include failed trials when reporting success rates. Keep timeouts
   separate from successful latency percentiles. Use an external clock for
   product comparisons. A receipt, completed model response or passing
   transport test alone cannot prove a goal was met.
4. Start with five paired trials per scenario to expose failures. Define
   acceptable differences before collecting a larger sample. Report the
   distribution and uncertainty, not a single fastest run. Treat wrong
   targets, false success, scope leaks and duplicated actions as blockers.

## Native timings

The command clock uses a local monotonic time base. Values are milliseconds.
The CLI prints them in the clock line, and app History retains them by
session and command ID. Missing measurements remain unset. No server-side
inference duration is inferred from transport time.

| Field | Meaning |
| --- | --- |
| obs | Sample age when submitting the provider request |
| line | Time from request to completed model reply, including transport |
| preview_ms | Time from request to first tentative delta |
| disp | Completed reply through executor receipt, including review time |
| first_action_ms | Task submission through first successful acting receipt |
| speech_to_action_ms | First detected speech activity through that receipt |
| app | Receipt to first qualifying post-action picture |
| fb | That picture to a positive final verification |
| verified_ms | Full task duration through positive model verification |

Speech timing is a client estimate. External goal checks and actual input
timestamps are needed for direct comparisons. The Python adapter has its
own clock breakdown. Native providers can bill for interrupted requests and
reverification as well as completed responses.

# Core dictation journey regression gate

Run the required contract gate with the Apple Swift toolchain on macOS:

```sh
scripts/core-journey/run-core-journey-e2e.sh
```

It has an eight-minute test-command budget. CI first compiles the test products
in a separate step so that budget measures the journey tests rather than hosted
runner compile speed; setup/build/test have separate command budgets and the
component job has a 40-minute wall-clock timeout. It uses
in-memory HTTP/stream events, temporary history storage, and
isolated defaults and pasteboards. Automation tests exchange real frames over
an owner-only UNIX socket, with a stub command handler. No microphone, provider
network, API key, or paid service is required.

The suite manifest lives in `scripts/core-journey/run-core-journey-e2e.py`. Every required
suite must execute at least one passing XCTest case; a missing, renamed,
all-skipped, or partially skipped suite fails the gate even when `swift test`
exits successfully. Any test-command failure remains a failure. The runner
retains `test.log`, `timing.txt`, and `result.json` in
`.artifacts/core-journey-e2e/` on success, failure, or timeout; CI uploads them.
Timeouts terminate the entire test process group, including compiler/test
children. `result.json` records the required suites, execution counts on a
successful test-command exit, command and runner elapsed times, and gate errors.
Log replay and artifact writing do not count toward the test-command budget.
Artifact write failures are reported without replacing a failed command's exit
status; they fail an otherwise successful gate.

## Covered contracts

| Boundary | Required XCTest suites | Evidence and limits |
| --- | --- | --- |
| Hotkey gesture state | `GestureDetectorTests` | Balanced down/up, reset, bounce, cancellation; injected key events, no physical key synthesis. |
| Batch provider | `OpenAITranscriptionProviderTests`, `OpenAITranscriptionProviderErrorTests`, `MissingLiveAPIKeyAlertTests` | Real request construction and response decoding with HTTP fixtures; routing and missing/rejected-key descriptions. |
| Streaming provider | `StreamingClientContractTests` | Provider event parsing and complete transcript finalisation with injected stream events. |
| Processing | `PostProcessingManagerTests`, `CoreJourneyPolishFixtureTests` | Empty input, local rules, cloud client stub, prompt payload; does not exercise MainManager's enabled/disabled routing. |
| Launched-app scenario fixtures | `CoreJourneyScenarioFixtureTests` | Streaming stub partial/final order, silent WAV admission, per-request credential slot and scenario routing used by the P0 UI journeys. |
| Streaming delivery | `LiveTextInserterStreamingTests` | Actual inserter with an in-memory AX field contract; partial replacement, duplication and fallback decisions. |
| Clipboard and target policy | `TextOutputTests`, `ClipboardFieldIdentityPolicyTests` | Isolated pasteboard, empty text preservation, target identity and changed-field warnings; no assertion of native editor delivery. |
| Automation transport | `AutomationServerTests`, `AutomationDeadlineTests` | Real listener, framing, shipped client, owner permissions, idempotent retries, deadlines, failure followed by recovery; command execution is stubbed. |
| Recording ownership | `CaptureSessionOwnershipTests`, `LiveTranscriptSessionIsolationTests`, `CoreJourneyRecordingSourceTests` | Capture exclusion and actual TranscriptionManager callback routing reject superseded runs and stale stop timeouts. |
| History durability | `HistoryPersistenceFailureTests` | Real temporary files: startup read failures, queued append recovery, quarantining corruption and durable recovery after WAL write failure. |

The original filter selected `AutomationIntentSupportTests` instead of the
socket/deadline tests and omitted `ClipboardFieldIdentityPolicyTests`, despite
the documentation claiming those contracts. Exact suite execution checks now
make this type of silent coverage loss a gate failure.

These are component and integration contracts. They do not prove the complete
Speak capture-to-editor journey. A signed app smoke on real macOS remains
necessary for hardware Fn, Input Monitoring, Accessibility, microphone capture,
and Terminal Secure Keyboard Entry.

## Launched-app layer and remaining P0 work (#802)

`CoreJourneyFixtureApp` provides one named editable field and a readiness marker.
`CoreJourneyFixtureUITests` launches only the fixture, types directly into it
using XCTest, and reads the value back. The same bounded `Core Journey Fixture UI`
job now also selects `LaunchUITests` in Debug configuration. That test launches
the actual Speak app and waits for the existing `toolbarRecordToggleButton` in
MainView, which is created only after the production AppEnvironment is built.
It captures the frontmost Speak process identity, switches focus to the fixture,
types there, then activates that same process and checks its PID and the control
again. It never clicks Record or sends a
recording hotkey. The separate hotkey probe below exercises native keyboard delivery. The job uploads its `xcresult`, xcodebuild log, and screenshots
of both apps. This proves bootstrap and focus survival, not transcript delivery.

The explicit `SPEAK_CORE_JOURNEY_PROFILE=<UUID>` launch profile exists only in
Debug builds. It supplies typed, separate UserDefaults and temporary History,
recording, personal lexicon, and auto-correction stores; pronunciation and
dictation profiles use that separate defaults suite. Capture/connection
prewarming, hands-free mode, network listeners, analytics, Fn/input-event-tap monitoring,
credential preloading/sync, voice-edit startup, automatic updates, and launch
cleanup actions are disabled. The test exercises the real manager/view graph
with these startup integrations excluded. Local model singletons may still
discover caches or prepare their storage directories; this does not isolate
every app singleton or test model runtime execution.
The batch variant described below uses genuine system permission status; the bootstrap/probe variants keep their existing disabled-capture permission fixture. Release builds ignore the profile. `CoreJourneyLaunchProfileTests` checks the
typed opt-outs and per-launch settings/storage boundaries; native CI execution
is required to validate the launched-app test itself.

Launched-app tests also pass `SPEAK_CORE_JOURNEY_DIRECTORY` explicitly because
XCTest and its child app can have different process-specific temporary roots.
The shared directory must be the matching `com.justspeaktoit.tests.core-journey.<UUID>`
directly under canonical `/tmp`; the Debug resolver rejects other paths. Profile
state, hotkey evidence and HTTP diagnostics use that same directory, and teardown
attaches the evidence before removing it.

### Native global-hotkey prerequisite

`CoreJourneyHotKeyUITests` opts into `SPEAK_CORE_JOURNEY_HOTKEY_PROBE=1`
alongside the UUID profile. It configures the supported **Control–Option–Shift–K**
chord and starts the production `HotKeyManager` and Carbon backend without a
permission request. XCTest's `typeKey(_:modifierFlags:)` sends keyboard input
while the fixture is frontmost. The test requires two ordered
`keyDown → keyUp → singleTap` sequences, each with the fixture still frontmost,
and the gesture source must match the configured shortcut label `⌃⌥⇧K`.
It also checks the same live Speak PID,
background state, unchanged target text, and retained target focus.

An atomic `hotkey-probe.json` snapshot in the isolated profile directory records
registration status, process identity, ordered events, and the actual
`AXIsProcessTrusted()` result. The UI test attaches this snapshot and both app
screenshots to `xcresult` before cleanup. Registration/input failures fail the
test; no permission-denied skip or internal event injection exists. The existing
`Core Journey Fixture UI` job selects this suite with the bootstrap/fixture suites
within its 42-minute job limit. This is native coverage pending cold-runner CI
validation, not an established flake-rate or full-journey claim.

This probe intentionally leaves MainManager's recording listeners disabled; its
listeners only observe the real engine. It proves the global keyboard boundary,
not MainManager orchestration, capture, transcription, clipboard, insertion, or
History. It does not prove Fn, a held physical key, Input Monitoring, or an
Accessibility grant. Microphone and Accessibility remain denied in the profile.
The AX diagnostic is evidence about the launched process, not an override.

### Integrated batch clipboard journey

`CoreJourneyBatchUITests` opts into `SPEAK_CORE_JOURNEY_BATCH=1` alongside the UUID
profile. A real global Control–Option–Shift–K double-tap starts MainManager's
production session. A separate tap stops it after the configured gesture window.
The test never calls recording, transcription, or output methods directly.

The optional `RecordingCaptureSource` boundary inside `AudioFileManager` supplies
a fixed 250 ms, 16 kHz mono PCM WAV instead of opening a microphone. The normal
nil source keeps AVAudioRecorder and its physical device/permission checks. The
fixture is a synthetic waveform, not recognised speech. Its actor supports start,
stop, cancellation and owner isolation; focused tests decode the actual WAV and
check cancellation, duplicate admission, and immediate reuse.

WireUp supplies a real `OpenRouterAPIClient` with an ephemeral URLSession and a
fixture-only key provider. The URLProtocol intercepts every request on that
session and rejects unexpected hosts, methods, keys, models, streaming requests,
or audio bytes. It returns the known transcript only when the actual serialized
`input_audio` is byte-for-byte the recording fixture. The real batch routing,
request construction, response decoding, post-processing-off decision, output,
and History persistence all run. No real credential, paid API, microphone,
permission override, or external provider request is used.

The batch profile reads **genuine system permissions** and explicitly selects the
user's Clipboard output setting, with clipboard restoration disabled. On macOS
this setting writes the clipboard and attempts PID-directed Command-V. The test
always requires the exact final clipboard text and one durable History item
with raw text, no processed text, batch-only usage, clipboard output, captured
destination, recording duration/file, and successful production stage events.
While recording, both the fixture and clipboard must retain their original text.

If the launched process genuinely has `CGPreflightPostEventAccess()`, the test
also requires exactly one insertion in the original focused fixture. Otherwise
it requires the field to remain unchanged and explicitly attaches the native
insertion limitation. AX and event-posting status, Carbon events, production
states, accepted/rejected HTTP request counts, History JSON, and screenshots are
attached to `xcresult`. This is a full batch **clipboard-route** journey; it does
not claim a physical microphone, permission-denial regression, direct AX
insertion, or native editor delivery on a runner without posting permission.

The native CI job runs the UI suites as `foundation` and `p0` shards, one after
the other so the gate holds a single hosted macOS slot (see below), each within the existing 42-minute job limit. The staged command budgets are 300 seconds for setup, 900 seconds for
build, and 600 seconds for tests, with separately bounded source/product receipts.
`scripts/core-journey/verify-core-journey-ui.py` and the active staged runner share the exact
suite and named-case checks. Missing, skipped, failed, zero-test, or duplicated
required post-processing cases fail closed, even after a successful xcodebuild
exit. Both named cases must pass exactly once. `coverage.json`, runtime receipts,
logs, screenshots and `xcresult` are retained. Repeated cold-runner execution
remains necessary before claiming the flake/time targets are met.

### Enabled post-processing and recovery

`CoreJourneyPostProcessingUITests` selects a Debug-only typed scenario through
`SPEAK_CORE_JOURNEY_SCENARIO`: `batchPolishSuccess` or
`batchPolishFailureThenSuccess`. Unknown names fail closed; the original batch
flag retains post-processing off. Each UUID profile owns its HTTP conversation,
private ephemeral session, fake credential, isolated defaults and durable files.
Every request is intercepted, including unexpected destinations; nothing is
forwarded. Exact audio bytes, JSON key sets, model, messages, temperature and
nonstreaming serialization are validated before advancing the sequence.

The success case requires processed clipboard output and retained raw/processed
History. The recovery case admits a controlled HTTP 400, requires the production
HUD's failure message and retry guidance, and verifies raw delivery plus durable
error metadata. It then records fresh synthetic audio in the same live Speak PID
and verifies successful processed output, a distinct History ID, and an unchanged
first failed row. No relaunch, History clearing, automatic retry or prior-item
Retry action stands in for recovery. Both routes use the same real Carbon
gestures and genuine event-posting permission branch as the original off case.
This increment does not establish physical microphone, Fn, streaming, direct AX,
permission bootstrap or the full #802 flake target.

### Remaining P0 journeys

`CoreJourneyP0UITests` adds four launched-app journeys. Each uses the same UUID
profile, real Carbon double-tap/single-tap gestures, production MainManager
orchestration, isolated History and the genuine event-posting branch as the
batch journey. New Debug-only scenarios enter at existing dependency seams:

| Journey | Scenario and seam | Assertions |
| --- | --- | --- |
| Streaming partials → final | `streamingOff`: `TranscriptionManager`'s live `controllerOverride` returns one stub controller for the `core-journey/streaming-fixture` model. | Four replacement partials (one revises a word) reach MainManager's live transcript while still recording; nothing is delivered early; one final is delivered exactly once to the clipboard; History stores only the final with one `live` usage; no batch HTTP request. |
| Target change while transcribing | Default batch fixture; the test activates Finder during recording and stops from there. | With the default *Insert into the app where you started* policy, the transcript reaches the clipboard and only the captured fixture (when posting is permitted); Finder stays frontmost; History names the captured app and records the "Sent to the app where recording started" warning. |
| Silent input | `batchSilentInput`: the capture source writes a digital-silence WAV; the HTTP fixture accepts only those bytes and returns an empty transcript. | Production rejects the empty transcript as an invalid response: the session fails, clipboard and field keep their prior contents, nothing is pasted, and History keeps one failure row with no transcript or placeholder text, no delivery and output method `none`. This is the accepted contract: a visible, text-free failure entry aids diagnosis. |
| Missing transcription key, then recovery | `batchMissingKeyThenRecovery`: the OpenRouter key provider reads an in-memory per-profile credential slot that starts empty. | No provider request; the HUD shows the actionable OpenRouter key error; clipboard/field untouched; a failure row records the transcription error. The test then posts a UUID-scoped distributed notification (the sandboxed runner cannot write into the app's directory); the app saves the fixture key and acknowledges it, and the same Speak PID completes a fresh recording with one accepted request, exact clipboard output and an unchanged failure row. |

The credential slot stands in for saving a key in Keychain; Settings key entry itself is
covered by `SettingsCredentialUITests`. The streaming stub never sees audio and
does not exercise provider WebSocket protocol code, which stays in the
`StreamingClientContractTests` component suite.

### Shards and flake qualification

A hotkey journey spends about a minute in real gesture windows, so the six
existing suites already used ~485 s of the 600 s UI runtime budget. The
`Core Journey Fixture UI` job is therefore a matrix: `foundation` runs the
original six suites and `p0` runs `CoreJourneyP0UITests`. `SHARDS` in
`scripts/core-journey/verify-core-journey-ui.py` assigns every required suite to exactly one
shard; `CORE_JOURNEY_UI_SHARD` selects it (default: all, for local runs). Each
shard keeps the unchanged setup/build/test budgets, and a CI test keeps the
matrix and the verifier's shard list identical.

`.github/workflows/core-journey-qualification.yml` is the #802 flake gate. Add
the `core-journey-qualification` label to a same-repository pull request, or
dispatch it on `main`. For each shard it starts five fresh hosted runners, builds
once, then runs the shard four times in a row: 20 executions per shard, of which
the first on each runner (5) is cold. Every execution is recorded, nothing is
retried or discarded, and `scripts/core-journey/summarise-core-journey-qualification.py`
fails unless all 20 pass with at least five cold passes. The job summary and the
`core-journey-qualification-record-*` artifact hold the per-run table, p95 and
maximum test-command time. A `TimeoutExpired` counts only once the measured command time reaches the
budget; an earlier one resumes waiting for the remainder. CPython 3.15's kqueue
`Popen.wait` miscomputes its deadline when an exit is reported before reaping,
and raised `TimeoutExpired` for the 600 s budget after a 327 s hosted run. Quarantine policy: a failing journey is fixed or the
regression reverted; a known-flaky case is never retried in place and may only
be removed from `REQUIRED_CASES` in a reviewed change that links its issue.

### Remaining work outside the hosted gate

| Scenario | Required assertion |
| --- | --- |
| Cold runner permission bootstrap | Establish AX/Input Monitoring readiness on cold hosted runners without reusing warm-host state; until then direct insertion is asserted only when the launched process genuinely has posting permission. |
| Batch direct insertion | Direct AX insertion and exact captured-field delivery on cold runners. |
| Physical host release smoke | Exercise Fn with Secure Keyboard Entry, microphone/device interruption, and permission denial using the actual signed release artifact. |

Provider/audio fixtures must enter at production dependency boundaries and the
tests must drive production session orchestration. A test that manually chains
provider, processor, and output calls cannot establish that wiring. The macOS
App Store/TestFlight flavour is retired; only direct distribution is covered.

## Updating the gate

Use explicit suite names and add their coverage to the table. Keep
combinatorial cases in their owning suite. Never add live credentials, network,
blind retries, or unconditional skips. A failure must name its owning XCTest.

The runner's own failure semantics can be checked without Swift:

```sh
python3 -m unittest discover -s scripts/tests -p test_core_journey_gate.py -v
```

These tests cover Apple/portable XCTest log formats, missing and skipped suites,
false-success exits, command errors, retained failure artifacts, and terminating
child processes on timeout. They validate the gate, not the macOS application.

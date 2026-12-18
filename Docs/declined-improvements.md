# Improvements we decided against

In December 2026 we reviewed the 194 remaining proposals from the 300-item
review and seven additional requests. The IDs refer to that review, not
GitHub issues. Revisit a decision if the constraint changes.

**Dropped during implementation:** P156, Test the complete offline path.
The installer test uses synthetic model bytes, not transcribable speech.
There is no licensed speech fixture or isolated path that guarantees both
recognition and cleanup cannot contact a service. A readiness check would
give false confidence.

## Proposals without a majority (161)

| ID | Proposal | Why not |
|---|---|---|
| P102 | Budget warm-up by actual benefit | A speculative warm start can cost power even if it misses. |
| P103 | Estimate remaining safe recording time | Writers and filesystem reserves differ; validate safety margins before showing countdowns. |
| P104 | Warn when the microphone is clipping | Device gain makes a universal clipping threshold unreliable. |
| P105 | Calibrate silence for this microphone | Calibration expires when the room or input changes. |
| P106 | Give thinking pauses more room | Adaptive pauses may delay every finish. |
| P107 | Offer “keep listening” during the final countdown | Timer extension competes with explicit Stop and platform deadlines. |
| P108 | Pause into separate recording segments | Segmentation changes billing, recovery and timestamps. |
| P109 | Continue an interrupted draft with a new take | Retained audio and explicit mobile restart must agree after interruption. |
| P110 | Checkpoint long recordings as playable slices | Crash recovery is valuable but changes every writer and needs fault injection. |
| P111 | Warn about sustained live upload lag | Codec-aware queues do not identify remote delays. |
| P112 | Mark gaps on the recording timeline | Timeline gaps require clock provenance missing on older captures. |
| P114 | Break down the wait for the first words | First-send and readiness clocks must agree across clients. |
| P115 | Review before inserting in selected apps | Review can reveal words on screen and changes the insertion flow. |
| P116 | Undo the last verified dictation | Undo needs proof of the original field and of unchanged text. |
| P117 | Offer a patch when streaming and manual edits diverge | Repeated phrases make automatic patch boundaries unsafe. |
| P118 | Combine rapid changes to the same live words | Delayed revisions can overwrite manual edits or a replacement run. |
| P119 | Explain the intended delivery route without typing | A probe describes current focus, not the eventual paste. |
| P120 | Pick a recent transcript to paste | Showing recent text adds exposure and can move focus. |
| P121 | Give sensitive profiles a no-clipboard fallback | Strict no-copy needs a verified recovery destination even with History off. |
| P122 | Preview a voice edit as a diff | Keeping selections longer changes disclosure and revalidation requirements. |
| P123 | Tune clipboard restoration for slow targets | A timer extends exposure without confirming paste. |
| P124 | Offer synced text instead of auto-pasting | Notifications can expose or strand late-arriving text. |
| P126 | Put “History only for this take” on the recorder | A late override cannot retract a streamed insertion. |
| P127 | Check spacing on both sides of an insertion | Restricted editors and punctuation conventions limit spacing heuristics. |
| P128 | Filter models by the job, not the vendor | Maintaining capability data overlaps #1994 and model picker work. |
| P131 | Set a monthly spending reminder | Deleted records and cross-device spending make local budgets incomplete. |
| P132 | Flag low remaining allowances in their own units | Thresholds are unit-specific and shared balances can change off device. |
| P133 | Report real-world speed beside catalogue estimates | Local samples skew with network and hardware. |
| P134 | Offer a metered-network policy for dictation | Cost signals are missing on some routes and confirmation delays capture. |
| P135 | Remember a second choice for a failed provider | A second recipient requires fresh consent and feature matching. |
| P136 | Show what changed in model discovery | Snapshot differences may just reflect discovery outages. |
| P137 | Allow a genuine tie in blind comparisons | Tied scores change stored results and sync interpretation. |
| P138 | Score against a human reference after reveal | Error counts depend on language segmentation and reference quality. |
| P140 | Keep a repeatable personal test set | Private retained samples and repeated charges outweigh a niche benchmark. |
| P141 | Flag meaning-changing edits after cleanup | Numeric and negation warnings need multilingual validation before trust. |
| P142 | Protect literal spans during cleanup | Token boundaries and legitimate rewrites make hard rejection risky. |
| P143 | Run a cleanup prompt on a sample | Metered sample runs add consent work and overlap #1997. |
| P144 | Keep a short prompt revision history | Prompt examples are private data requiring expiry and erasure. |
| P146 | Try a proposed correction against recent matches | Historical matches can expose unrelated dictation. |
| P147 | Warn about chained and conflicting corrections | Overlap checks require bounded context-aware rule analysis. |
| P148 | Offer review-only correction learning | A review queue retains corrections beyond their initial use. |
| P149 | Disable learning for a particular profile | Delayed mobile edits may be attributed to the wrong profile. |
| P150 | Show which profile won and why | Simulating context requires a shared snapshot across all hosts. |
| P152 | Let bilingual speakers supply two hints | Saved profiles and single-language routes need a compatibility policy. |
| P153 | Add a literal escape for spoken formatting | Spoken escapes overlap formatter changes in #1961. |
| P154 | Show a combined offline setup budget | Offline pair estimates depend on the installers changing in #1961. |
| P155 | Give each model a device-fit estimate | Fit predictions are unreliable across hardware and process states. |
| P157 | Release idle model memory on a timer | Idle expiry trades warm-start performance for savings that are not established. |
| P158 | Defer optional polish when the device is hot | Deferred edits require retained text and revalidating the destination. |
| P159 | Queue large model installs under one budget | Mobile schedulers may starve a required download. |
| P162 | Check for upstream model updates on request | An upstream check adds network contact and compatibility review. |
| P163 | Keep a known-good model until its replacement works | Rollback needs double storage plus activation tests on small devices. |
| P164 | Import weights from an offline drive | Offline import adds format, license and large-file validation. |
| P165 | Offer a lower-power local operating mode | Runtime reloads and slower inference can defeat energy savings. |
| P166 | Search a large archive without scanning every row | A sensitive secondary index must be transactionally erased. |
| P167 | Show why each History row matched | Highlighting reveals excerpts and needs Unicode ranges. |
| P168 | Save a reusable History view | Persisting search intent adds sensitive state and calendar edge cases. |
| P170 | Filter by capture source and trigger | Provenance varies across legacy records and filtered hosts. |
| P171 | Keep important transcripts close | Local pins must track remote deletion. |
| P172 | Make an edited copy, not a new “raw” transcript | A third text version complicates every projection. |
| P175 | Keep a previous result after reprocessing | Undo retains deleted content unless concurrent changes are reconciled. |
| P178 | Export selected transcripts as one readable document | Bulk export amplifies disclosure and memory costs. |
| P179 | Preview and undo a bulk removal before it commits | Deferred deletion needs durable undo and an immediate-erasure path. |
| P180 | Keep your place in a changing archive | Each list needs fallback anchors for deleted or filtered records. |
| P182 | Transcribe just the selected excerpt | Trimming changes context and involves multiple decoders. |
| P183 | Split oversized recordings at quiet boundaries | Multi-request stitching risks duplicate words, labels and costs. |
| P184 | Resume an interrupted import batch | Durable queues retain access to private files across restarts. |
| P185 | Recognize an already imported recording | Deduplication requires a deletable recording fingerprint. |
| P186 | Seek and loop a difficult phrase | Seek precision and cancellation differ by player. |
| P187 | Remember listening position for long recordings | Frequent writes retain private listening history. |
| P188 | Follow the raw transcript during playback | Raw timing cannot be assumed valid after polish. |
| P189 | Export timed captions | Caption export needs reliable segment timings (P188) and language-specific line breaks. |
| P190 | Correct just one speaker turn | Conflicts with #1994 speaker identity and ongoing naming work. |
| P191 | Navigate a meeting by speaker | Navigation depends on stable speaker identities, still changing in #1994. |
| P192 | Show separate input meters for mixed capture | Separate input meters touch active mixed capture work (#1994). |
| P193 | Adjust the mix without changing system volume | Gain changes risk clipping and alter recognition. |
| P194 | Replay either side of a meeting separately | Separate tracks increase bystander exposure and recovery complexity. |
| P197 | Let a particular recording stay on this device | Exclusion must survive restore and distinguish already-shared copies. |
| P198 | Report the status of one synced item | Acknowledged upload cannot prove remote receipt. |
| P199 | Keep a conflicting edit available for review | Retaining conflict copies requires expiry and deletion policy. |
| P200 | Give stalled sync a safe full recheck | Full reconciliation risks acknowledging unseen local changes. |
| P201 | Replace repeated full upload scans with a durable change list | Change tracking must be atomic with every local mutation. |
| P204 | Offer a password-protected portable backup | A new encrypted format needs recovery, compatibility and key lifecycle design. |
| P206 | Preview compatibility with the destination platform | Versioned destination capabilities are unknown offline. |
| P207 | Keep a small rotation of import recovery points | Extra recovery sets retain sensitive data and credentials. |
| P209 | Give a new device a post-restore checklist | OS permissions and model availability cannot all be checked at restore. |
| P210 | Allow a provider for this request only | One-time consent must span retries without leaking into another operation. |
| P211 | Withdraw just one kind of sharing | Revocation has to cover host and extension atomically. |
| P212 | Keep an entire dictation on-device | A single unguarded fallback would invalidate the privacy promise. |
| P213 | Give a single take no saved trail | Crash leftovers, learning and sync make a no-trail promise unsafe. |
| P214 | Record a private receipt of what was sent | Service receipts are sensitive and delivery can be indeterminate. |
| P215 | Preview a redacted copy for cloud cleanup | Redaction can miss identifiers and imply false anonymity. |
| P216 | Give audio and text different expiry dates | Expiry can destroy shared recovery audio. |
| P217 | Hide private content during screen sharing | Masking cannot shield destination apps or all desktop surfaces. |
| P219 | Require local authentication for sensitive actions | Authentication needs an accessible recovery and automation policy. |
| P220 | Let people track key renewal locally | Manually maintained dates may not reflect rotated keys. |
| P221 | Retire this device with a guided cleanup | Irreversible multi-store cleanup needs partial-failure recovery. |
| P222 | Choose among several paired computers | Multiple receiver identities raise misdelivery risk. |
| P223 | Retry a phone send when the computer returns | Offline queues retain private text and may duplicate delivery. |
| P224 | Distinguish “received” from “inserted” on the phone | All peers need a compatible receipt and timeout contract. |
| P225 | Make a repeated phone send idempotent | Deduplication requires durable, expiring cross-version receipts. |
| P227 | Send a harmless pairing test | A new handshake cannot verify later target insertion. |
| P228 | Compare app and keyboard dictation side by side | Keyboard capacity changes as sessions expire. |
| P229 | Demonstrate keyboard setup in a safe practice field | Practice still uses real dictation and needs disposable data handling. |
| P230 | Offer a one-take language override from the keyboard | Single-use language must survive retries but not leak into the next run. |
| P234 | Read a queue of selected passages | Multi-item playback retains text or incurs preparation gaps. |
| P235 | Follow the sentence being read | Pronunciation and markup invalidate offsets. |
| P236 | Resume a failed long read from the last complete chunk | Partial speech files require invalidation on every voice or dictionary change. |
| P237 | Add a stop-after-this-paragraph action | Paragraph boundaries do not match synthesis chunks. |
| P238 | Read structured text without speaking the markup | Parsing can silently skip meaningful spoken content. |
| P239 | Define a voice for each language | Language detection and voice availability vary by device. |
| P240 | Save a full reading preset | Presets need retirement and migration handling. |
| P241 | Preview pronunciation changes in context | A faithful preview must share transformations and disclose paid auditions. |
| P242 | Use different reading voices for labelled speakers | Speaker changes overlap #1994 and can send text to multiple providers. |
| P243 | Start studio playback before the whole document is ready | Progressive playback changes cancellation, buffering and format handling. |
| P244 | Show where a voice reference needs rerecording | Approximate quality markers require CPU and careful calibration. |
| P245 | Schedule a private voice consent review | Stale reminders and paused presets create confusing failures. |
| P246 | Let setup start from a job | Job-specific setup multiplies unavailable-route states. |
| P247 | Practice hotkey timing without recording | Practice conflicts with #1967 shortcut handling. |
| P248 | Suggest working alternatives after a shortcut conflict | Alternative bindings conflict with #1967 and unseen OS shortcuts. |
| P249 | Give each person a printable shortcut reference | Current remapping work (#1967) changes the printable inventory. |
| P250 | Scope command-palette searches | Scoping competes with the palette focus and navigation changes already shipped. |
| P251 | Let Mac users opt in to recent History in the palette | Recent text adds an exposure surface. |
| P252 | Show only settings changed from defaults | Dynamic defaults make naive comparison unreliable. |
| P253 | Reset one settings section with a preview | Reset needs section ownership and transactional side effects. |
| P254 | Undo the last committed preference change | Preference inversion cannot undo external effects. |
| P255 | Link support guidance to a specific setting | Stable redirects require ongoing app and web coordination. |
| P257 | Repeat the current status on demand | Spoken prompts can feed back into the microphone. |
| P258 | Explain the consequences of releasing a resource | Resource confirmation can delay Stop. |
| P260 | Split the automation switch into optional scopes | Grants affect every existing script and must be enforced host-side. |
| P262 | Extend exact capture waiting to other desktops | Portable hosts need bounded waiters and native cancellation. |
| P263 | Offer a status stream for scripting | A status stream adds slow-reader and consent revocation state. |
| P264 | Page through History with a stable cursor | Cursors expand disclosure and need a stable deletion policy. |
| P267 | Allow one-call transcription options | Route overrides change recipients and require consent validation. |
| P268 | Guard configuration writes against stale reads | Every manual write must participate in revision serialization. |
| P269 | Report what happened after a timeout | Replay status needs an expiry and access-control contract. |
| P270 | Generate shell completions from command definitions | Shell-specific packaging exceeds the small convenience gain. |
| P271 | Fetch a chosen transcript in Shortcuts by ID | Shortcuts retention and lock-screen access require a separate disclosure decision. |
| P272 | Write the safety recording from the live input | One tap creates a common failure point; measure P114 and prove equivalent recovery first. |
| P278 | Update latency charts by affected provider | Invalidation may cost more than recalculating small archives. |
| P279 | Reconcile speech statistics after a single edit | Derived vocabulary adds sensitive state and deletion paths. |
| P280 | Make small iOS History writes proportional to the change | Journal migration needs interrupted-write and deletion guarantees. |
| P281 | Reduce copying when live audio arrives unevenly | Allocation savings are unproven; the exact-frame path already bypasses copying. |
| P282 | Publish a support matrix from actual model routes | Factory support is not service availability. |
| P285 | Exercise competing iOS entry points at cold launch | A cold-launch harness needs real activation ordering and device validation. |
| P286 | Offer strict MCP argument validation | Compatibility mode must account for clients adding fields. |
| P290 | Extend concurrency checking one target at a time | Toolchain differences can block unrelated targets. |
| P291 | Rehearse store upgrades and interrupted writes | Requires historical readers and fault injection across five stores. |
| P292 | Add an Android timeline to issue reports | Persisting new per-record timing data needs a retention and disclosure decision. |
| P293 | Give issue drafts a useful symptom title | More public detail adds disclosure risk and duplicates the new issue draft flow. |
| P294 | Make iOS startup logs understandable without a Mac | Session timing UI needs accurate missing-stage treatment and comparable entry points. |
| P295 | Show what changed after a troubleshooting fix | Rechecks may contact providers and asynchronous results can mislead. |
| P296 | Benchmark launch through the first usable recording | Requires device baselines and conflicts with ongoing Stable qualification. |
| P297 | Explain which component grew between downloads | Package attribution depends on comparable builds. |
| P298 | Show which Alpha each download will actually install | Stable release and website work in flight. |
| P299 | Fit an Alpha test session to the available device and time | The QA flow changed in #2005; session estimates need calibration before choosing tests. |
| P300 | Explain an unresolved paid allowance hold | Paid access is disabled and the policy for unsettled charges is undecided. |
| X1 | "You" label via stereo capture (reject 2x second-transcription option) | Stereo capture: provider channel variance outweighs replacing manual You; double transcription costs are unjustified. |
| X2 | Live speaker labels for four more providers | Four provider-specific live protocols add maintenance beyond the existing labelled routes. |
| X3 | Provider speaker enrolment | Stores voiceprints with providers; privacy-risky and high maintenance. |
| X7 | Linux Stable release channel | Adds release surface and likely owner store/Flathub action; Alpha suffices. |

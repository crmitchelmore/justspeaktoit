# Alpha and Stable release trains

Alpha and Stable have separate app identities, data, Keychain services, iCloud
containers, URL schemes, transport discovery, update feeds and CLI destinations.
`Sources/SpeakCore/Resources/ReleaseTrains.json` is canonical; regenerate Swift
with `python3 scripts/generate-release-train-config.py` after changing it.

## Commissioning state

The previous automatic Stable publisher is disabled. Automatic Alpha allocation
is enabled in `Config/ReleasePipeline.json`, authorised by Chris on 11 September
2026. Successful main CI runs now enter the Alpha delivery pipeline; hourly
reconciliation retries successful merges accumulated since the Alpha controller
was introduced. Existing Stable downloads remain available.

Activation does not establish successful distribution. Signed archive, device,
public TestFlight and Alpha N-to-N+1 Sparkle verification remain delivery
acceptance checks and must be recorded from actual release evidence.

Apple Alpha records: iOS `6810300888`, macOS `6810302118`. Both have an external
Public Alpha group. TestFlight distribution is Alpha-only; Stable candidates
are processed for App Store submission without beta-group assignment. Existing
tester membership is preserved. Public
Alpha links live in the README only; the website and Homebrew advertise Stable.

Before a new Alpha beta-review submission, the worker enables Apple's per-build
[automatic tester notification](https://developer.apple.com/documentation/appstoreconnectapi/buildbetadetailupdaterequest/data-data.dictionary/attributes-data.dictionary)
and verifies readback. It does not change already-approved historical builds or
send manual notifications. Group assignment and notification configuration alone
do not establish availability; the receipt retains Apple's observed beta state.

### Local Apple release credentials from 1Password

`scripts/release-apple.rb` and `scripts/reconcile-apple-releases.rb` can explicitly
read their App Store Connect credentials from 1Password. Install the 1Password
CLI and authenticate with a service account or desktop-app integration. Supply
the service account's `OP_SERVICE_ACCOUNT_TOKEN` from the host's credential store;
service-account authentication does not require desktop unlock or `op signin`.
For desktop-app integration, unlock the app and authorise CLI access yourself
before running either script. Each read has a 30-second deadline with bounded
cleanup; unavailable vault access fails the command rather than waiting
indefinitely. See the official [service-account setup](https://developer.1password.com/docs/service-accounts/use-with-1password-cli/),
[CLI setup](https://developer.1password.com/docs/cli/get-started/) and
[`op read` reference](https://developer.1password.com/docs/cli/reference/commands/read/).

Configure references to existing fields, rather than credential values. These
example names are placeholders; use **Copy Secret Reference** in your vault:

```bash
export APP_STORE_CONNECT_CREDENTIAL_SOURCE=1password
export APP_STORE_CONNECT_KEY_ID_REF='op://Release/Apple/key-id'
export APP_STORE_CONNECT_ISSUER_ID_REF='op://Release/Apple/issuer-id'
export APP_STORE_CONNECT_PRIVATE_KEY_REF='op://Release/Apple/private-key'
```

The key-ID field must contain its 10-character uppercase ASCII alphanumeric ID;
the issuer field must contain its UUID. The private-key field must contain the
complete unencrypted PEM for a private P-256 key. Password-protected PEM is
rejected with an explicit empty passphrase; vault mode never asks for one
interactively. These correspond to Apple's
[team-key JWT header and claims](https://developer.apple.com/documentation/appstoreconnectapi/generating-tokens-for-api-requests).
The scripts capture at most 64 KiB of `op read --no-newline` output in memory,
discard diagnostics with a separate 64 KiB limit, and validate the key. They
never print credential values, references or CLI error output or write a
temporary key file. Overflow and deadline failures signal only the owned CLI
process, with up to 250 ms each for TERM and KILL cleanup. If kernel I/O still
prevents exit, ownership transfers to an eventual reaper so the caller can fail
without another signal to that PID. Cancellation cannot preempt kernel work.
Redacted error categories distinguish reference configuration,
unavailable access, deadlines, output limits and invalid values/keys.
Any selected-vault failure stops authentication; it never
falls back to environment credential values or a local `.p8` file. Do not add
shell tracing or print the captured values.

When `APP_STORE_CONNECT_CREDENTIAL_SOURCE` is unset (or `environment`), the
existing CI/local contract remains: `APP_STORE_CONNECT_KEY_ID`,
`APP_STORE_CONNECT_ISSUER_ID` and `APP_STORE_CONNECT_KEY_PATH`, including the
existing default key ID/path. Provisioning/bootstrap entrypoints are unchanged.
This option does not change runner authentication, create vault items, submit a
build, or establish live vault/API access; those require separate verification.

## iOS-only Alpha updates

The manual **Alpha Release** workflow has an iOS version check and an iOS-only
update mode. Run the version check first. Then dispatch the update with the
approved full main source SHA and a marketing version above the observed Apple
maximum. The build uses the same Alpha app identity, the existing Public Alpha
group, and the normal signing and verification worker. A checked-out repair
branch requires repository-owner approval of its exact workflow commit.

The check and update modes leave the ordinary multi-platform jobs out of the
run. Use **Reconcile Apple release delivery** for the new immutable Alpha tag
while processing or TestFlight beta review is pending. Confirm the update from
the existing tester's TestFlight app after Apple reports it ready.

### Protected merges for an iOS-only update

When a reviewed change must reach green main CI before an iOS-only Alpha, put this exact Git trailer at the end of the **squash commit body**, separated from any prose by a blank line:

```text
JSTI-Alpha-Scope: ios-only
```

Use the repository's normal review and CI gates. Verify the base is current, the approved head SHA matches the PR, and the changed paths do not trigger another independent publication workflow. Supply the trailer explicitly with `gh pr merge --squash --match-head-commit <reviewed-sha> --body-file <message-file>`. This applies to the merge that introduces the routing policy as well. A label, PR description, or branch commit message alone does not set the scope of the resulting squash commit.

GitHub sometimes appends a separate `Co-authored-by` paragraph during squash.
The allocator, reconciliation and owner CLI ignore trailing co-author credits
when checking the trailer. A repeated or misplaced scope line stops publication.

The fast and green Alpha phases leave the ordinary manifest unallocated for this source. Scheduled reconciliation stops at a scoped newest green source. Landing-page tests and build can run, while the Cloudflare upload requires an ordinary source. Normal main CI, including any path-matched qualification artifacts, still runs. Later ordinary commits retain their existing release behavior.

Check the merged SHA with `node scripts/release-train.mjs alpha-source-scope --source <full-main-sha>`. A source reporting `scope=ios-only` requires private internal delivery. The scope applies to that exact commit. A subsequent ordinary main release includes its ancestors, so keep a private-only feature off main until its future distribution is agreed or separately isolated.

### Private owner iOS Alpha

Manual assignment is the default private mode. For an explicitly authorised automatic delivery, run **Alpha Release → owner-check** on the exact current main SHA. The worker reads the Alpha app, its groups and members, and the Account Holder from Apple. It requires exactly one internal group with automatic delivery, whose sole tester matches Chris’s Account Holder account. The check prints an app-, group- and tester-bound fingerprint and the next marketing version. It allocates no manifest and changes no Apple records.

Select **owner-auto** only for that verified fingerprint, source SHA and an approved version above Apple's floor. The allocator, signing worker and build readback each recheck the live audience. The build must be internal-only and assigned exclusively to the pinned group with zero individual assignments. A different group or tester, an additional internal group, or a changed distribution setting stops delivery. This mode makes no assignment or membership changes.

The CLI reads the current main commit and its CI status from GitHub, so a stale
checkout works. Both commands preview by default. Add `--dispatch` to start
the read-only check, then use its successful run ID, exact source and
fingerprint with the approved version. Preview the delivery before adding
`--dispatch` to that command.

```sh
node scripts/ios/owner-testflight.mjs check --dispatch
node scripts/ios/owner-testflight.mjs deliver --source "$sha" --check-run "$run_id" \
  --version "$version" --fingerprint "$fingerprint"
node scripts/ios/owner-testflight.mjs receipt "$alpha_tag"
```

Find the `alpha-build-N` tag in the delivery run. A workflow dispatch or upload
does not confirm delivery. The receipt command checks the recorded status
against the immutable tag manifest. If the receipt is missing or processing,
use **Reconcile Apple release delivery** with that same tag to refresh Apple's
readback.

For manual assignment, use the following steps.

1. In App Store Connect, verify the intended internal group and the owner tester's identity. The target group must use manual distribution and contain exactly that tester. Read every page of the app’s group list. Verify that the default App Store Connect Users group, if present, is empty and that no internal group has automatic distribution. An upload could otherwise be assigned before the operator selects the target. Stop before uploading. Group creation or membership changes require separate authorization.
2. Compute the manual target fingerprint from the independently verified UUIDs. The worker matches it against current Apple membership and Account Holder identity. The dispatch target is the lowercase SHA-256 of the lowercase group UUID, one newline and the lowercase tester UUID, with no trailing newline. Publish only the fingerprint in the manifest. Keep the UUIDs and membership private.
3. After independent review and passing main CI, choose **Alpha release → internal** on main. Supply the full current main SHA, the approved marketing version above Apple's floor, and the target fingerprint. Before allocation and export the worker reads the audience. Xcode exports with `testFlightInternalTestingOnly`. Use a window with no concurrent group or membership changes. Apple processes uploads asynchronously.
4. After processing, an authorized operator can manually add the exact build to the verified group in App Store Connect. Run **Reconcile Apple release delivery** with that specific immutable tag to read back Apple's internal-only build, assigned groups, individual testers, current membership and internal test state. A verified receipt must match the manifest, build and audience fingerprint. The worker never assigns a tester or group in this mode. An unassigned or unready build remains pending.

## Alpha

Alpha runs in two phases per main commit. Alpha may be broken up to 10% of
the time; TestFlight, Windows installers, the Flatpak repository and Stable may
not.

- **Fast (push to main):** the newest pushed commit allocates an immutable
  annotated `alpha-build-N` tag containing a manifest, then builds and publishes
  the direct Mac Alpha (and its CLI) and qualifies the desktop bundles without
  waiting for the full main suite. One fast run at a time; a newer push replaces
  a waiting one. `publish-alpha` still refuses a source whose main CI has failed.
- **Green (successful main push CI):** the same manifest (allocation is
  idempotent per source) ships iOS to TestFlight, the Windows installer and the
  Flatpak repository; the Mac and desktop jobs are no-ops when the fast phase
  already delivered them. A green source is skipped only when a newer main
  commit is already green. `release-train.mjs configure` refuses iOS and every
  Stable surface unless the source's main CI passed, and `scripts/ci-metrics`
  reports the broken-Alpha rate.

Independent workers build direct Mac and iOS from that exact source. Allocation is idempotent; manual
`rebuild` creates a new build number for an expired or invalid Apple upload.
Hourly reconciliation retries missing deliveries, dispatching at most three
sources per pass and checking every page of active runs to avoid duplicate
in-flight deliveries. Remaining sources stay in the successful-CI ledger. Apple processing and beta
review are recorded as pending, never as successful shipment.

Direct Mac releases are GitHub prereleases. A single `alpha-latest` JSON pointer
routes Alpha feeds/downloads to immutable assets. It cannot change GitHub Latest,
Stable Sparkle feeds or Homebrew. Late older builds cannot roll back the pointer.

Each direct Mac worker re-runs the release-configuration tests on the pristine
tagged source *before* the manifest stamps train identity, version and release
notes into the tree; those stamps are what the plist-identity and release-notes
tests pin, so testing afterwards fails every build. Until the pointer exists,
`https://justspeaktoit.com/alpha/appcast.xml` answers 503 and an installed Alpha
reports "An error occurred in retrieving update information". Hourly
reconciliation dispatches with the workflow token (`actions: write`), not a
personal token.

### Please test (human checks)

Human validation never blocks a pull request or merge; it happens on Alpha.
Alpha notes (the GitHub release, Sparkle, the in-app catalogue and TestFlight
"What to Test") end with a **Please test** section listing the
[`Docs/manual-checks.yml`](manual-checks.yml) checks whose ids are new since the
previous Alpha delivered on that surface (a `<surface>-receipt.json` asset), so
checks from superseded or undelivered builds carry forward. Mac notes list Mac
checks; iOS notes list iPhone and Watch checks. `owner-` items and decisions are
never listed. `scripts/alpha-testing-notes-lib.mjs` builds the section; a
catalogue that fails to parse omits it rather than failing the release.

The local Codex Run action launches Alpha with `script/build_and_run.sh`.
Alpha starts without a global recording hotkey; configure one in Settings.

### Direct Mac launch failures

Archive/export success is not launch acceptance. Both pre-notarisation and
post-notarisation launch gates must keep their candidate child alive. An early
exit (including the initial two-second check) records the exact PID and exit
status, content-free output/log accounting and structured crash evidence.
Crash-report delivery is polled for up to ten seconds;
system-log collection has its own five-second timeout. Missing diagnostics do
not turn a failed launch into a pass.

The direct Mac workflow preserves this evidence even when packaging fails, as
`mac-launch-diagnostics-<manifest>-<attempt>` (seven-day retention), separated by
architecture and launch phase. It uploads only collected launch evidence, not
signing environment, profiles, keychains or export logs. Locally, run
`VERIFY_LAUNCH_DIAGNOSTICS_DIR="$PWD/.artifacts/launch" scripts/verify-launch.sh /path/to/candidate.app`
to retain the same evidence without replacing an installed app. Each crash
report read is limited to 1 MiB. Discovery examines at most 256 directory entries
per polling pass, selects at most eight recent candidates before reading, and
reads at most eight report revisions in total. At most three structured reports
are retained; scan truncation, invalid/oversized reports and attribution rejection
are recorded as counters, without echoing untrusted filenames or parse errors.

Candidate stdout/stderr flows through an owned FIFO into a streaming discard
reader; unified logs flow through a subprocess pipe with a five-second timeout.
Each read is at most 32 KiB. No raw stream is spooled to disk, retained or echoed:
only generated numeric byte counts, timeout/availability and exit status are
saved. Slow or sustained producers cannot grow diagnostic temporary files.
The FIFO reader has a separate bounded termination path and never replaces the
candidate PID used by the launch gate.

Crash projections retain only known exception types, numeric exception codes,
frame offsets and image UUIDs/allowlisted image names for offline symbolication.
Free-form symbols, messages, environment, paths and arbitrary report text are
not uploaded. Modern reports must match the executable path, PID and launch
timestamp, and have a capture timestamp within the observed launch interval;
legacy reports must match path/PID and a crash timestamp within that interval.
For Apple's `/Users/USER/*/` path redaction, the complete app/executable suffix,
process name and the bundle identifier recorded before launch must also match.
The log query uses the recorded launch interval and executable path as well as
PID, rather than a sliding post-exit window. Reports with missing identity
fields are rejected explicitly. These checks reduce PID-reuse misattribution;
they do not assert that a numeric PID is an enduring process identity.

This is defense in depth against accidentally emitted signing/key data, not a
sandbox or protection from malicious repository code: the trusted release
candidate already runs with the workflow's authority. Raw stdout, unified logs
and crash-report text are intentionally unavailable in artifacts. A segfault
alone does not establish its root cause; retained UUIDs/offsets can be matched
to the exact build's binaries/dSYMs without persisting arbitrary candidate text.

Keep the `AnyView` boundary around normal launch content inside `SpeakApp`'s
scene. Without it, an isolated Release Alpha candidate from the `alpha-build-23`
app source crashed while SwiftUI's `AppGraph` resolved scene-associated-type
metadata: its expanded view tree reached `PaidAccessManager` and
`Published<String?>` metadata, then dereferenced a null pointer in the Swift
runtime. The boundary leaves the content, service bootstrap, onboarding and
paid-access feature gate unchanged while preventing that eager scene metadata
expansion. `SpeakAppSceneMetadataTests` exercises the associated-type witness
without starting app services. Local ad-hoc launch acceptance does not replace
the signed archive/export and notarisation gates on the release runner.

## Retired Mac App Store surface

The Mac App Store surface (`mac-store`) is retired from both trains. Its App
Sandbox breaks core dictation features (global hotkeys, accessibility text
insertion), and its Public Alpha TestFlight group never reached
`IN_BETA_TESTING`, so no Alpha could satisfy the Stable gate. Release manifests
now freeze only `mac-direct` and `ios`. Historical manifests and their
`mac-store-receipt.json` assets are kept as evidence but ignored by allocation,
reconciliation, Prepare Stable and Publish Stable. Stable workers run the selected
Alpha's exact source, so when that Alpha still froze `mac-store`, Prepare Stable
copies a deterministic `mac-store` entry marked `retired` (sharing the direct
Mac baseline) so the older validator can parse the candidate. That entry is
never dispatched, receipted or published. The existing App Store
listing and its users are not changed by this pipeline; delisting is a separate
owner action in App Store Connect.

## Stable

1. Select a delivered and tested `alpha-build-N` and explicit versions for the
   surfaces being published.
2. Run **Prepare Stable** with scope `all` (the existing combined release) or
   `ios-only`. The latter requires an iOS version and ignores the Mac version.
   It freezes the publication scope, source, dependency lock, per-surface
   publication baseline, versions, builds and exact release-note hashes in a
   `stable-candidate-N` manifest. It rebuilds using Stable identities.
3. Validate candidate downloads, Stable archive identity and runtime. Apple
   candidates must finish processing, but are not distributed through TestFlight.
   Review cumulative notes in the draft release. Alpha continues independently.
4. The repository owner runs **Publish Stable**, supplying the candidate and
   exact reviewed manifest SHA-256. This is the publication approval.
5. Direct Mac publishes verified candidate assets and updates Homebrew. It
   requires its own verified receipt and desktop qualification, not the Apple
   candidates. Each Apple surface is submitted with `AFTER_APPROVAL` only when its
   own candidate receipt verified; an unverified Apple candidate is skipped and
   keeps its previous Stable. Publication receipts advance Apple note baselines
   only after the exact build is publicly available.
6. After publication, `submit-microsoft-store` builds the unsigned Microsoft
   Store bundle from the candidate's qualified Windows runtime bundles and
   submits it with the `microsoft-store` environment's Partner Center
   credentials (`windows-store.yml`). It skips with a notice when the candidate
   has no desktop qualification or the environment has no credentials. See
   [Microsoft Store package](windows-installer.md#microsoft-store-package).

For `ios-only`, only the selected Alpha's iOS delivery receipt is required.
Prepare Stable builds only iOS; Mac builds and desktop qualification are skipped.
Publish Stable requires a matching verified iOS candidate receipt and the same
exact-hash owner approval, then submits only iOS. It creates no Mac release,
submits nothing to the Microsoft Store and does not update Homebrew, Sparkle or
website downloads. The manifest retains
unselected surface metadata for compatibility, but its frozen `publicationScope`
limits workers and publication. Historical manifests without this field keep
the combined-release behavior. Changing scope requires a new candidate and
approval; it cannot be supplied as a publication-time override.

Each surface has its own published baseline. TestFlight delivery, an upload, a
review submission and a rejected version do not advance it. Initial Apple Store
releases therefore include the full initial history. Paired reverts cancel only
within the unpublished range. Candidate receipt hashes guard source, build and
notes; direct assets are checked against recorded SHA-256 before promotion.

For hand-written store text, commit `Config/StoreNotes/<surface>.md` (for example
`Config/StoreNotes/ios.md`) before selecting the Alpha source. Prepare Stable
reads the file from that exact source commit, not the current checkout. Non-empty,
trimmed content replaces only that surface's `storeNotes` and is hashed into the
candidate as usual; cumulative in-app notes stay unchanged. The text must be at
most 4,000 characters after trimming: longer overrides fail rather than being
truncated. Missing or whitespace-only files keep the existing generated store
text. Alpha ignores these files. Update or remove each file for every Stable
release so an old release's text is not reused. Changing it after a candidate is
frozen requires selecting a new source and preparing a new candidate.

## Required rollout evidence

To complete distribution verification, verify Alpha profiles contain only Alpha groups and
cloud containers; deploy the matching CloudKit schemas; build signed archives on
the selected surfaces; install Alpha alongside Stable on target devices; verify data
and permission isolation; exercise direct Mac Alpha N to N+1 updates; and confirm
public TestFlight availability. Store beta links without an available approved
build are setup evidence only.

Record observations in the existing [JSTI release tracker](https://app.notion.com/p/3d6ef116369981b98927fd8cddb95fa1).
Each observation must identify the immutable Alpha tag, source SHA, surface,
version/build, device where relevant, timestamp and release/workflow evidence.
For Sparkle, record both the starting and installed Alpha builds. Keep upload,
processing, beta review, public availability and device validation distinct.

Once enabled, repository users authorised to dispatch Actions can retry a
successful main Alpha source or request a rebuild. Owner-only dispatch while
disabled is the commissioning exception; Stable publication remains owner-only.

Required Alpha signing secrets are selected in the reusable Apple workflows.
No signing material belongs in source control. Use the existing secure API key
and local Apple Developer authentication for provisioning.

## Android Alpha APK

The green phase's `android` job (after `mac-direct` has made the Alpha public)
builds the manifest source's release APK in the main-only `android-release`
environment, signs it with the Play upload key, refuses a debug certificate, and
attaches it to the Alpha as `JustSpeakToIt-android.apk`. It then advances
`android-pointer.json` on `alpha-latest` (`{schemaVersion: 1, tag, asset,
versionCode, sha256}`), never to an older Alpha. The website's
`/alpha/download/android` follows that pointer, so it lags the Alpha pointer
until the job finishes and answers 503 until the first APK exists. Without the
upload keystore the job builds nothing. The version code uses the same
build-time scheme as `android.yml`, so each APK installs over the last one.

## Windows and Linux release qualification

New Alpha and Stable candidate manifests carry `desktopQualification: 1`.
Both controllers run `qualify-desktop-release.yml`, which dispatches the existing
Windows x64, Windows ARM64, Mac-to-Windows bundle/MSIX, Linux GTK and Linux
Flatpak workflows at the immutable manifest tag. This preserves their native
execution, packaging and installed-runtime checks. Each run checks out the same
source as the Apple builds, including its pinned runtime dependencies.

The controller records exact workflow run IDs, source, tag and build in
`desktop-qualification.json` only after every workflow succeeds. Publish Stable
requires that matching receipt for new manifests. Existing frozen manifests are
unchanged. Before writing the receipt, the controller copies the qualifying
runs' Windows x64 and ARM64 runtime bundles and the Linux x86_64 Flatpak onto
the manifest release as `JustSpeakToIt-windows-x64-developer.zip`,
`JustSpeakToIt-windows-arm64-developer.zip` and
`JustSpeakToIt-linux-x86_64.flatpak`, after checking each file's SHA-256 and
source commit against that run's own bundle evidence or Flatpak provenance.
The receipt records each download's run, architecture, size and digest. Workflow
artifacts expire after 14 days, so a reusable main run whose bundle has expired
is dispatched again rather than reused. `node scripts/publish-desktop-downloads.mjs <tag>`
backfills an already verified release from its receipt's runs. The website's
`/alpha/download/windows-x64`, `/alpha/download/windows-arm64` and
`/alpha/download/linux-x86_64` follow the Alpha pointer and answer 503 when that
Alpha has no published desktop download. These remain unsigned developer
builds; qualification does not publish installers or establish signing,
physical-device acceptance, update channels, feature parity or separate
Alpha/Stable Windows and Linux identities.
No separate public Windows/Linux version inputs are introduced yet: the
immutable manifest tag and build identify the developer qualification source.
Public platform versions and download links belong with those distribution
contracts, rather than being inferred from Apple's marketing versions.

If Prepare Stable reports an unverified Apple Alpha receipt, run **Reconcile
Apple release delivery** and inspect the updated receipt. `BETA_APPROVED` alone
is not the `IN_BETA_TESTING` or `READY_FOR_BETA_TESTING` state required by the
existing public-beta gate. Retry Prepare Stable after verification; do not edit
the receipt or bypass the gate. A new Alpha/Stable workflow definition takes
effect after merge; it does not modify a candidate already being prepared.

Desktop qualification reuses completed successful same-repository main-push
runs only when the source SHA and workflow path match exactly. A newer failed
run prevents reuse. Other sources, PR merge refs and fork runs never qualify a
release. Missing evidence dispatches the immutable release tag. Hourly Alpha
reconciliation includes the desktop receipt in its completion check, so missing
or invalid qualification stays eligible for recovery.

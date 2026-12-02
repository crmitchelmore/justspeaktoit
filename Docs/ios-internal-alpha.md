# Internal TestFlight Alpha for iPhone Duo

This is a separate, manual path for candidate
`27ebd4e2e1bdb99541660ef6db4cd9c56e03bb22`, which combines the two reviewed
Duo changes with the Soniox authentication fix `5079ee5a`. Keep the candidate checkout at
that commit and the guard in its separate worktree. The existing Public Alpha
controller and the App Store pipeline continue to use their own manifests.

The hosted `xcode-27` image used by [this iOS signing job][run] has
[Xcode 27.2 (27B52), iOS SDK 27.2 and the iPhone Duo simulator][image].
For the dedicated build select
`DEVELOPER_DIR=/Applications/Xcode_27.2.app/Contents/Developer` in the job
environment and record `xcodebuild -version` and
`xcrun --sdk iphoneos --show-sdk-version`. Bravo's installed SDK is 26.2.
The guard checks the selected device SDK and the signed app's `DTSDKName`
independently.

## Candidate and signing

- Use a successful dispatch of the existing `ci.yml` workflow on the exact
  same-repository candidate branch, outside `main`. CI runs all jobs on a
  dispatch. The guard requires the exact SHA, `CI Gate`, and all three iOS
  jobs to be green in that attempt. The source must be visible to GitHub for
  the dispatch. A pull request or merge to `main` is unnecessary.
- In an approved signing context, use the normal iOS Release archive procedure
  with the existing Alpha distribution certificate and profiles. Select the
  Alpha identity and stamp `TUIST_RELEASE_SOURCE` with the full candidate SHA
  before Tuist generation. Use an owner-approved, unused marketing
  version/build for the iOS Alpha record. Keep the signed archive and an
  offline candidate JSON with `train: "alpha"`, the full `source`, and
  `surfaces.ios.version`, `build` and `notesHash` fields matching the signed
  app's bundled notes. This JSON is input to the normal archive verifier.
  Do not create a release tag or a public release record for this build.
- Use an existing internal group on the Alpha app and the intended tester's
  existing membership. Supply both Apple resource IDs. The guard stops if
  any other internal group can receive all builds automatically. The selected
  group may receive builds automatically when the intended tester is its sole member. Keep IDs and
  credentials in the approved operator context.

For the offline notes stamp, run this in the isolated candidate checkout before
generating the project. Use an absolute output path outside that checkout. The
entry's label is local metadata.

```bash
node --input-type=module - "$source" "$version" "$build" "$notes_file" "$candidate_json" <<'JS'
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { buildCatalogue, catalogueEntry, mergeEntries } from './scripts/release-notes-catalogue-lib.mjs';
const [source, version, build, notesFile, record] = process.argv.slice(2);
const entry = catalogueEntry({ platform: 'ios', train: 'alpha', version, build,
  tag: `internal-qa-${build}`, markdown: readFileSync(notesFile, 'utf8') });
const path = 'Sources/SpeakCore/Resources/ReleaseNotes.json';
const existing = JSON.parse(readFileSync(path, 'utf8')).entries;
const notesHash = createHash('sha256').update(entry.markdown).digest('hex');
writeFileSync(record, JSON.stringify({ train: 'alpha', source,
  surfaces: { ios: { version, build, notesHash } } }, null, 2) + '\n', { flag: 'wx' });
writeFileSync(path, JSON.stringify(buildCatalogue({ entries: mergeEntries(existing, [entry]) }), null, 2) + '\n');
JS
```

## Preflight and readback

Run the guard with the existing Apple read credentials described in the
[release runbook](alpha-stable-release-trains.md#local-apple-release-credentials-from-1password).

```bash
ruby scripts/ios-internal-alpha.rb prepare "$source" "$ci_run" \
  "$archive" "$candidate_json" "$signing_plist" "$internal_group" "$tester" "$internal_plist"
```

The guard runs the ordinary archive checks, reads the Alpha app and internal
tester state, checks for existing builds and uploads with the same version and
build, and writes a new export plist. It preserves manual signing and sets
`testFlightInternalTestingOnly=true` and
`manageAppVersionAndBuildNumber=false`. It never opens an upload or mutates
App Store Connect.

Once authorized, the signing operator can upload the checked archive with
`xcodebuild -exportArchive` using that exact plist and the normal authentication.
On App Store Connect, confirm the **Internal** badge after processing and add
the build only to the existing chosen group. Record Apple's upload/build
receipt and match its version and build to the archive. Apple restricts these
builds to internal testers. [Apple's internal-only distribution instructions][apple].

Run the same guard with `verify` in place of `prepare` and omit the final
output-plist argument. It checks whether Apple reports the exact version/build
as valid, internal-only and active, assigned solely to the chosen group. The
readback reports the local archive source separately because Apple does not
expose the app's Git SHA. Tie the Apple receipt to the archive before claiming
delivery. Use the [Duo device checks](manual-checks.yml) for physical acceptance.

[run]: https://github.com/crmitchelmore/justspeaktoit/actions/runs/46560113324/job/142345317074
[image]: https://github.com/actions/runner-images/blob/xcode-27-arm64/20261123.0387/images/macos/xcode-27-arm64-Readme.md#xcode
[apple]: https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/

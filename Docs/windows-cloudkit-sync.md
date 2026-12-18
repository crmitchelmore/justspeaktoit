# Windows CloudKit sync

Windows syncs History with the Mac by reading and writing the **existing**
CloudKit records through CloudKit Web Services. The Apple apps keep their
native CloudKit framework path. Setup and the user-facing behaviour are in
[Windows development: iCloud sync](windows-development.md#icloud-sync).
Linux runs the same shared flow with its own adapters and the same API token
and callback; see [Linux development: iCloud sync](linux-development.md#icloud-sync).
Everything below applies to both unless it names one.

Status: source, portable tests and Windows loopback tests only. No request in
this repository's tests reaches iCloud. A live Mac to Windows receipt needs the
CloudKit Console setup listed in that section.

## Findings

**No Mac credential can be the web API token.** The Mac and iPhone apps use
the operating system's CloudKit session through their entitlements. They hold
no web token, and the repository and CI workflows contain none (no workflow
references a CloudKit secret). CloudKit Web Services needs a developer **API
token** that the container owner creates in CloudKit Console, plus a per-user
`ckWebAuthToken` from an Apple ID web sign-in. Windows takes the API token as a
build setting (`CLOUDKIT_WEB_API_TOKEN`) and reports "iCloud sync is not
available in this build" without it.

**The Mac's synced API keys can be read, with the passphrase.**
`CloudKitKeySync` stores each key as an `EncryptedSecret` record with plain
`Bytes` fields: an AES-256-GCM ciphertext, nonce and tag. It does not use
`CKRecord.encryptedValues`. The key is PBKDF2-HMAC-SHA256 (210,000 iterations)
over the user's key-sync passphrase and a random salt, which is stored with a
verifier in the `EncryptedSecretMetadata` record `api-key-sync-metadata`. iCloud
access alone cannot read the keys, and neither can Windows: the user enters the
same passphrase they set on the Mac, just as a new Apple device joining key sync
does. Nothing on the Apple side was changed or weakened. Windows imports keys
only after the user opts in, stores them in Credential Manager, keeps only the
derived key, and never writes keys to iCloud.

**Schema deployment is not recorded here.** Web Services only see record types
deployed to Production. The repository has no receipt of a Production
deployment. [Alpha and Stable release trains](alpha-stable-release-trains.md)
lists "deploy the matching CloudKit schemas" as outstanding rollout evidence. A
working Mac App Store sync in Production would imply the Stable types exist,
but that has not been verified from here. The owner must confirm it in CloudKit
Console.

**Settings do not sync to Windows.** The Mac's six synced settings use
`NSUbiquitousKeyValueStore`, which has no web API. Only History (and, opt-in,
API keys) come across.

## Which container

| Container | Written by | Windows |
|---|---|---|
| `iCloud.com.justspeaktoit` | iPhone and direct-download Mac builds (Stable) | Joined: History, API keys |
| `iCloud.com.justspeaktoit.alpha` | iPhone and direct-download Mac Alpha | Not used: Windows builds have no Alpha identity yet and resolve the Stable train |
| `iCloud.com.justspeaktoit.ios` (`.alpha`) | iPhone builds before #1119 | Not joined. iPhones now copy it once into the shared container ([cloudkit-shared-container.md](cloudkit-shared-container.md)) |

The direct (Developer ID) Mac build reaches the same container through an
embedded Developer ID profile ([cloudkit-shared-container.md](cloudkit-shared-container.md#direct-download-mac)). Windows chooses the container from
`ReleaseTrains.json` through `SyncContainerFamily.macOS`.

## Record format

The shipped Apple data defines the format. `Sources/SpeakSync/SyncSchema.swift`
holds it once; the native `CKRecord` mappers and the web transport both use it.

| Item | Existing format |
|---|---|
| Zone | `TranscriptionHistoryZone` in the private database |
| History | `TranscriptionHistory`, record name = entry UUID, nine fields: `entryID` String, `createdAt` Date, `rawTranscription` String?, `postProcessedText` String?, `model` String, `duration` Double, `wordCount` Int64, `originPlatform` String, `updatedAt` Date. Deletions are CloudKit tombstones. No assets: audio never leaves the device. Windows writes `originPlatform` `windows`, Linux `linux`. |
| Compare Models | `ModelComparisonRound`, name `comparison-<UUID>`, flat fields and a JSON `payload`. A transport exists; Windows does not sync rounds yet. |
| API keys | `EncryptedSecret`, name `secret-<unpadded base64url identifier>`, `ciphertext`/`nonce`/`tag` Bytes, `updatedAt` Date, `isDeleted` Int64; one `EncryptedSecretMetadata` record with the salt and verifier. The identifier list is `SyncSchema.EncryptedSecret.syncableIdentifiers`. |
| Conflicts | History: a CloudKit copy at least as new as the local entry wins. Saves are conditional on the fetched record (`CONFLICT` and `EXISTS` stay pending and retry). |
| Cursors | Each client keeps its own cursor and advances it one page at a time, each only after its store commits that page, so a pass holds one page and keeps what it committed. A native `CKServerChangeToken` is not a web `syncToken`, so Windows replays the zone once on first sync. |

## Protocol

From Apple's
[CloudKit Web Services Reference](https://developer.apple.com/library/archive/documentation/DataManagement/Conceptual/CloudKitWebServicesReference/index.html):

- Requests go to
  `https://api.apple-cloudkit.com/database/1/<container>/<environment>/<database>/…`
  with `ckAPIToken` and, for private data, `ckWebAuthToken` in the query.
  Because every request carries both tokens, `CloudKitWebServicesConfiguration`
  accepts no other base URL: only `https://api.apple-cloudkit.com` (port 443,
  no path), or `127.0.0.1`, `localhost` or `::1` over HTTP or HTTPS for the
  local fake servers in tests. Credentials, a query or a fragment in the base
  are refused too. Desktop builds never set a base; neither the build nor an
  environment variable can move it. `CloudKitWebServicesClientTests` holds the
  configuration to that, including look-alike hosts, other ports and paths.
- Without a session the service answers `421 AUTHENTICATION_REQUIRED` with a
  `redirectURL`. After an Apple ID sign-in the browser is redirected to the API
  token's sign-in callback with `?ckWebAuthToken=…`. Each token is good for one
  round trip; every response carries its replacement. Apple's CloudKit JS reads
  it from `X-Apple-CloudKit-Web-Auth-Token`, falling back to
  `X-Apple-CloudKit-Session`, and so does this client.
- The client uses `changes/zone`, `records/lookup`, `records/modify` (`create`,
  `update` with `recordChangeTag`, `forceDelete`, `atomic: false`),
  `zones/modify` and `users/caller`. None of them needs a queryable index. The
  key reader looks records up by name instead of querying.

## Sign-in callback

The API token's registered sign-in callback is
`https://justspeaktoit.com/cloudkit-sign-in`
(`DesktopCloudSyncSignIn.registeredCallbackURL`; Android
`CloudKitSignIn.REGISTERED_CALLBACK_URL`). CloudKit Console refuses `http://`
URL Redirects, accepting only `https://…` or `cloudkit-icloud.<bundle id>://…`,
so the loopback address cannot be registered directly. Instead the site's
Worker (`landing-page/_worker.js`) answers `GET` or `HEAD` on exactly that path
with a `302` to `http://127.0.0.1:47823/cloudkit-sign-in?ckWebAuthToken=…`,
carrying only the single `ckWebAuthToken`, re-encoded, and dropping every
other query parameter. It sends `Cache-Control: no-store`,
`Referrer-Policy: no-referrer` and `X-Robots-Tag: noindex`, runs no analytics,
and answers a missing, empty, repeated or malformed token with a `400` page
asking the user to start sign-in again from the app. Other methods get a
`405`. The site has no request logging configured; if Cloudflare ever records
the URL, the logged token is useless, because each token is single-use (every
CloudKit response rotates it) and the app redeems it within seconds.

The browser follows that `302` as the same top-level navigation, so the
listener sees `Sec-Fetch-Site: cross-site` and, because of the forwarding
page's referrer policy, no `Referer`. justspeaktoit.com is deliberately not a
trusted initiator.

Apple appends only `ckWebAuthToken` to the API token's registered callback.
The reference documents no state or nonce parameter that the redirect would
echo, and the callback URL is fixed in CloudKit Console, so the request that
arrives cannot be tied to the sign-in that opened the listener. Instead
`DesktopCloudSyncSignIn.evaluateCallback`, a pure function of the request
head and the connecting socket's owner, takes a request as the callback only
when all of these hold:

- **A process of this user connected.** Linux reads the owner of the peer's
  socket from `/proc/net/tcp` and `/proc/net/tcp6`: the row whose local end is
  the peer's address and port and whose remote end is the listener's, with
  IPv6 sockets matched as `::ffff:127.0.0.1`. It must equal the app's
  effective UID. Windows finds the same row in `GetExtendedTcpTable`
  (`TCP_TABLE_OWNER_PID_ALL`, IPv4 and IPv6), opens the owning process's token
  and compares its user SID with the app's. Another account's process is
  refused, and so is a peer whose owner cannot be read: no row, rows with
  different owners, or a process this user may not open.
- **It is a GET addressed to `127.0.0.1`.** Exactly one `Host` header, naming
  `127.0.0.1` with any port, so a DNS-rebinding page is refused.
- **It is a top-level navigation.** When the browser sends fetch metadata,
  which pages cannot set, `Sec-Fetch-Mode` must be `navigate`,
  `Sec-Fetch-Dest` `document` and `Sec-Fetch-Site` `cross-site` (Apple's
  redirect, forwarded by justspeaktoit.com) or `none` (the address opened
  directly). `fetch` and XHR, images and
  scripts, frames, and navigations from another page on `127.0.0.1` are
  refused.
- **Its `Origin` and `Referer`, when present, are HTTPS pages on `apple.com`
  or `icloud.com`.** Absent headers are allowed: the forwarding page sends
  `Referrer-Policy: no-referrer`, and an HTTPS page's default policy sends no
  `Referer` to an `http` address anyway.

A refused request gets a 403 page and waiting goes on, so it can neither
complete nor cut short the sign-in; other paths still get a 404. On both
platforms a connection that closes, declares a body over 1 MiB, or sends no
complete request within five seconds is dropped and listening goes on, so an
idle or abandoned browser preconnection can neither hold nor end the
callback. The listener still runs only during sign-in, for at most ten
minutes, and closes at the first accepted callback.

What remains:

- **A process running as the same user** can still send a callback that
  passes. That is out of scope: such a process can already read the web auth
  token and key-sync key from Credential Manager or the keyring, and History
  itself.
- **A web page open in the user's browser** can still navigate a top-level tab
  to the callback with its referrer suppressed, which is indistinguishable
  from Apple's redirect without a value Apple echoes. It has to know a sign-in
  is in progress, hold a token for its own Apple ID issued through this app's
  API token, and arrive before Apple's redirect. If it wins, this PC is signed
  in to that account. As [Changing Apple ID](#changing-apple-id) describes,
  an enabled History sync can then upload new recordings there, and on a
  first sign-in can also upload existing History. Closing that race needs
  a per-attempt value from Apple.
- **Not yet verified on real desktops.** On Windows the owner check is
  compiled and tested only in CI, against WinHTTP in the test process. A
  browser whose networking process
  this user cannot open (a sandboxed network service, for example) would be
  refused: sign-in then fails closed, the browser shows the 403 page and the
  app reports a timeout. Edge, Chrome and Firefox need a live receipt. On
  Linux, Flatpak needs the host network namespace (`--share=network`, which
  sync needs anyway) for `/proc/net/tcp` to list the browser's socket.

## Source layout

- `Sources/SpeakSync` (portable except `appleSyncSources` in `Package.swift`):
  `SyncSchema` and codecs, `HistorySyncCoordinator` and
  `ComparisonSyncCoordinator` (which the Apple engines now run on the main
  actor), `CloudKitWebServicesClient` with a FIFO session gate and bounded
  retries, the History and Compare Models web transports,
  `CloudKitWebSyncAccount` (caller identity, account binding and zone
  creation), `EncryptedSecretEnvelope` and the read-only `CloudKitWebKeySync`.
  A web History pass is bound to the session its account was validated in:
  its requests run in that session, and `CloudKitWebSessionFence` (a
  `HistorySyncPassFence`) admits its cursor, change and acknowledgement writes
  only while that session is current, under the same gate as sign-in and
  sign-out. Rebinding the account holds that gate too. The store's commit
  (`persistRemoteChanges`) is not admitted; it may only commit or report what
  the admitted steps applied.
- `Sources/SpeakDesktopSync` (portable): `DesktopHistorySyncStore` maps desktop
  records onto the shared entry and keeps synced copies audio-less, and its
  commit reports records already saved and fails if a change could not be
  saved, so the cursor stays before it; `DesktopCloudSyncStateStore`
  holds cursors, the bound account, acknowledgements and imported-key
  bookkeeping; `DesktopCloudSyncService` runs sign-in, one pass at a time and
  key import, with every History write, key change, key-sync key and success
  time admitted in the validated session (`DesktopCloudSyncSteps`). It writes
  nothing more once the session ends, a feature is turned off or the pass is
  cancelled; earlier writes stay. Turning key import on or off takes a
  revision, so an earlier turn-on still in progress stores nothing once a later
  change begins, and a key saved by hand is written once its mark is saved;
  `DesktopCloudSyncWork` owns a host's sync tasks so shutdown stops new work
  and drains what runs within a bound; `DesktopCloudSyncConfiguration`
  resolves the build-time token; `DesktopLoopbackListener` and
  `DesktopCloudSyncSignIn.awaitCallback` wait for the sign-in callback on a
  host's listener, and `evaluateCallback` decides which request it is.
- `Sources/SpeakDesktopHost/History/DesktopHostCloudSync.swift` (portable): the flow
  both hosts run, generic over the host platform: the settings' actions
  (Apply, Sign in, Sign out, Sync now), the loopback sign-in, the periodic
  pass, `DesktopCloudSyncWork` ownership for shutdown, status lines and the
  controller's synced-History presentation. A host supplies only
  `DesktopHostCloudSyncNative`: how the settings show state, the listener,
  the browser launch, its origin platform and where its choices live.
- `Sources/SpeakDesktopSync/DesktopNativeEnvelopeCryptography.swift`: the
  envelope adapter both desktop hosts share over their identical crypto C ABI.
- `Sources/SpeakDesktopSync/DesktopNativeLoopbackListener.swift`: the
  sign-in listener both desktop hosts share over their identical
  `jsti_loopback_*` C ABI (`WindowsLoopbackListener` and
  `LinuxLoopbackListener` are this type with the host's function table).
- `Sources/SpeakWindowsPlatform/WindowsCloudKitNative.swift` with
  `Sources/CWindowsSupport/WindowsHTTP.cpp`, `WindowsLoopback.cpp` and
  `WindowsCrypto.cpp`: the WinHTTP transport, the 127.0.0.1 listener's
  Winsock side and the CNG envelope primitives.
- `Sources/SpeakWindows/WindowsCloudSync.swift` and
  `Sources/CWindowsSupport/WindowsCloudSyncSettings.cpp`: the Windows
  specialisation and its dialog.
- `Sources/SpeakLinuxPlatform/LinuxCloudKitNative.swift` and
  `LinuxEnvelopeCryptography.swift` with `Sources/CLinuxSupport/LinuxLoopback.c`
  and `LinuxCrypto.c`: the FoundationNetworking URLSession transport, the
  Secret Service vault, the POSIX 127.0.0.1 listener and the OpenSSL envelope
  primitives. `Sources/SpeakLinux/LinuxCloudSync.swift` and
  `Sources/CLinuxSupport/LinuxCloudSync.c`: the Linux specialisation, its
  window group and the sign-in page launch.

## Tests

- `Tests/SpeakTestSupport/FakeCloudKitWebServer.swift` is a stateful fake of
  the endpoints above: per-user private databases, change tags, tombstones, an
  ordered feed with paging, rotating single-use web auth tokens and the
  documented error codes.
- `Tests/SpeakSyncTests` and `Tests/SpeakDesktopSyncTests` run against it on
  every platform: Mac-format records in and out, edits and tombstones through
  the cursor, both conflict directions, paging, expiry, account switches,
  consent, key unlock, wrong or reset passphrases and misfiled key records.
  Held fixtures interrupt a pass between pages, batches and steps with a
  sign-in, sign-out, History or key import turned off or cancellation
  (including a transport that returns regardless), interrupt turning key import
  on, and interleave account validations. A sync state file that cannot be
  written shows that a typed key is not saved without its mark. Host shutdown
  ownership is tested through `DesktopCloudSyncWork`.
  `DesktopCloudSyncCallbackTests` holds `evaluateCallback` to browser-shaped
  requests: Apple's redirect with and without fetch metadata or an Apple
  referrer is taken; another account, an unknown owner, a POST, another or a
  duplicate `Host`, fetch, image and frame requests, same-site navigations and
  non-Apple, `null` or `http` initiators are refused with a 403 while the
  sign-in keeps waiting.
- `Tests/SpeakDesktopHostTests/DesktopHostCloudSyncTests.swift` runs the shared
  host flow on every platform with a fake platform and a scripted listener:
  sign-in through the callback, History both ways with the host's origin, a
  remote deletion of the selected transcript, sign-out, a replaced and a
  timed-out sign-in, a build without a token and shutdown.
- `Tests/SpeakLinuxPlatformTests/LinuxCloudKitNativeTests.swift` serves the fake
  over a real loopback socket and runs the desktop sync service through
  URLSession and OpenSSL (History both ways, key import, token rotation),
  checks the callback, idle connections and cancellation;
  `LinuxLoopbackPeerTests` reads peer owners from synthetic `/proc/net` tables
  (this user, another, `TIME_WAIT`, conflicting rows, IPv6-mapped peers) and
  from real IPv4 and dual-stack connections, refuses a page-shaped request over
  the real listener, and, when the tests run as root, has `curl` run as
  `nobody` refused while this user's callback signs in;
  `LinuxEnvelopeCryptographyTests` holds OpenSSL to the same vectors as CNG.
- `Tests/SpeakWindowsPlatformTests/WindowsCloudKitNativeTests.swift` serves the
  fake over a real loopback socket through WinHTTP, checks the sign-in callback
  (including that its TCP-table owner is this user) and cancellation, and
  holds CNG to the independent PBKDF2 and AES-GCM vectors that the Apple
  implementation also meets. `WindowsLoopbackListenerTests` has idle,
  abandoned and oversized connections dropped while the callback still
  arrives.
- The Windows executable's `--self-test` runs `WindowsPostProcessingSelfTest`:
  the post-processing dialog's Apply through the real controller and settings
  queue with a synthetic sync key hook, covering a typed and a blank key, a
  setting saved while the key is saved, queued Applies, refused saves and
  closing midway.

## Changing Apple ID

**Windows, Linux and Android.** Signing out keeps History
and sync state. A first sign-in can still sync existing History. After an
Apple ID change, only recordings made after signing in to the new account
upload there. Earlier recordings and downloaded transcripts remain visible
and usable locally. Editing one does not transfer it. Signing back in to its
original account resumes sync for that account's records, including local
edits. There is no transfer prompt or button.

The app records the sign-in boundary before the first sync pass. Each pass
(and enabling desktop key import) validates the account. A switch resets
cursors, imported-key bookkeeping and the last sync time, **not** the owner,
acknowledgement or deleted-elsewhere mark stored against each History UUID.
The app also remembers recordings not yet offered for upload. Older sync
files associate observed UUIDs with the previously bound account. Missing
ownership evidence after a switch leaves backdated rows local-only.
`originPlatform` describes a transcript, never an account.

An incoming edit or tombstone for another account's UUID cannot replace or
remove its local copy. A recording kept after a remote deletion stays off
iCloud even after switching back. Existing cloud-delete tickets still run
only for their original account. Deleting another account's local copy
does not create a cloud-delete ticket in the active account.

On Windows and Linux, credential handling is unchanged (Credential Manager
on Windows, the Secret Service keyring on Linux):

- **API keys**: saved values stay in Credential Manager. The new account's
  keys import as new, a deletion there removes no key saved before the switch,
  and keys saved by hand are no longer told apart from imported ones. The
  stored key-sync key belongs to the previous account: against the new one it
  fails the passphrase check, so import turns off and asks for that account's
  passphrase, or sync reports that the account has no synced keys.

## Android

Android syncs History with the same container, schema and protocol, ported to
Kotlin in `android/app/src/main/java/com/justspeaktoit/android/sync/`:

- **Configuration.** The API token comes from the `CLOUDKIT_WEB_API_TOKEN`
  secret at build time; `android/app/build.gradle.kts` puts it in
  `BuildConfig.CLOUDKIT_WEB_API_TOKEN`, and `JSTI_CLOUDKIT_WEB_ENVIRONMENT`
  (`development` or `production`, the default) picks the environment. The
  container is always `iCloud.com.justspeaktoit`. A build without a token
  shows History sync as not set up, and everything else keeps working. The
  Android build steps in `android.yml` and `alpha-release.yml` pass the
  `CLOUDKIT_WEB_API_TOKEN` secret from the main-only `android-release`
  environment (#1741, #1827).
- **Sign-in.** Opt-in from Settings › History sync. The app opens Apple's
  sign-in page in the browser and listens on the same loopback callback,
  `http://127.0.0.1:47823/cloudkit-sign-in`, for ten minutes. Apple redirects
  to the token's registered `https://justspeaktoit.com/cloudkit-sign-in`,
  which forwards to that address (see [Sign-in callback](#sign-in-callback)),
  so the API token needs no extra redirect. The request checks match the desktop's
  (`GET`, `Host`, top-level navigation, Apple `Origin` and `Referer`), but
  Android cannot tell which app opened the connection, so there is no peer
  check. The web auth token, rotated from every response, is kept in the
  Keystore-encrypted secret store with the API keys. It is also mirrored to one
  backup-only file that Auto Backup carries to a new phone (end-to-end encrypted
  or device to device only); the next launch validates it and resumes sync, or
  falls back to sign-in if expired (#1837, [Play submission](android-play-store-submission.md)).
- **Sync.** `HistorySyncCoordinator`, the record codec, the comparison pass,
  fingerprints, [account ownership](#changing-apple-id), deletion tickets and tombstones follow
  `SpeakSync` and `DesktopHistorySyncStore`; state is in `history-sync.json`
  in the app's files. A pass runs at launch, on return to the app, two
  seconds after a local change and from Sync now. Records carry no audio, as
  on every platform.
- **Tests.** `android/app/src/test/java/com/justspeaktoit/android/sync/`.

## Limits

| Capability | Status |
|---|---|
| Change notifications | Web clients poll every five minutes. After three unchanged passes Windows and Linux poll every 15 minutes (six polls rather than twelve in the first idle hour). Activating the window while backed off, saving locally or choosing Sync now starts a pass immediately and restores the usual cadence. |
| Expired cursor | No documented error code identifies an expired `syncToken`; it surfaces as a sync error. |
| Loopback callback | Resolved (#1815): CloudKit Console refuses `http://` callbacks, so the token's callback is `https://justspeaktoit.com/cloudkit-sign-in`, which forwards the token to `http://127.0.0.1:47823/cloudkit-sign-in`. Sign-in therefore needs justspeaktoit.com to be up. See [Sign-in callback](#sign-in-callback). |
| Callback binding | Apple echoes no per-attempt value, so the callback is taken only from this user's processes as a top-level navigation; a web page that races Apple's redirect with a suppressed referrer is not refused. See [Sign-in callback](#sign-in-callback). |
| Token size | Credential Manager holds up to 2,560 bytes per credential, and Linux reads up to 8 KiB from the keyring. A longer web auth token would fail to save or read and ask for sign-in again. |
| Keys typed by hand | The "saved by hand" mark is saved before the key. If the sync state cannot be saved, the key is not saved and the error is shown. If Credential Manager then refuses the key, or the app stops between the two, the key saved before stays and counts as typed: a deletion on the Mac no longer removes it, though a newer key from the Mac still replaces it. |
| Compare Models, iPhone History, settings, Handoff | Not wired on Windows or Linux. |

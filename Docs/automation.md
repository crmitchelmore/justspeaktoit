# Automation

Just Speak to It exposes three automation surfaces. All of them talk to the
**running app**, so provider credentials, dictation profiles and model choices
stay in one place — no automation surface ever sees an API key.

| Surface | Use it for |
| --- | --- |
| Shortcuts / App Intents | Mac and iOS Shortcuts, Siri, the Action Button |
| `speak` CLI | Terminal, scripts, CI-style batch work |
| MCP server | Claude Code and other MCP agents (`speak mcp`) |

Every surface speaks the same verb vocabulary, so a workflow translates
directly between them:

| Verb | Shortcuts action | CLI | MCP tool |
| --- | --- | --- | --- |
| capabilities | — | `speak capabilities` | `capabilities` |
| listen | Start Dictation | `speak listen [--source mic\|system\|both]` | `start_dictation` |
| await (local Mac) | — | `speak await --capture-id <uuid>` | `await_transcript` |
| status | — | `speak status` | `status` |
| stop | Stop Dictation | `speak stop [--capture-id <uuid>]` | `stop_dictation`, `stop_capture` |
| transcribe | Transcribe Audio File | `speak transcribe <file> [--dry-run]` | `transcribe_file`, `preview_transcription` |
| history | Get Last Transcription | `speak history [--metadata-only]` | `get_history`, `get_history_metadata` |
| say | — | `speak say <text>` | `speak_text` |
| voices | — | `speak voices` | `list_voices` |
| config get | — | `speak config get [<key>...] [--prefix <p>]` | `get_configuration` |
| config set | — | `speak config set <key=value>... [--dry-run]` | `set_configuration` |
| polish | Polish Text | — | — |

## Named local capture await (qualification pending)

The new `await_transcript` path waits for one **already active local Mac capture**.
Use the `captureID` returned by `speak listen --json` or active `speak status --json`,
then register before stopping that capture through the UI/hotkey or a separate command:

```sh
speak listen --source system --json
speak status --json
speak await --capture-id <capture-uuid> --timeout 60 --json
```

`speak listen --source mic|system|both` (and MCP `start_dictation` with `source`)
captures microphone audio (default), system audio (`system`), or a mix of both (`both`).
System and mixed capture use CoreAudio Process Tap on macOS 14.2+, WASAPI loopback
on Windows and the default output monitor on Linux. Active `status --json` replies
include additive `source` and `liveText` fields while streaming; `stop`, `await`,
and `history` entries include `source` without breaking `schemaVersion: 1`.

MCP arguments are `capture_id`, optional `since_id`, and `timeout_seconds`.
Default timeout is 60 seconds; the finite allowed range is greater than zero through
600. `since_id` must name an existing History row and is a baseline, never replay.
Missing, unrelated, deleted-baseline and already-completed captures fail. Await
never starts recording or accepts a later capture, phone/Watch sync, import or edit.
Only the exact nonempty successful local result qualifies; JSON/structured output
includes `captureID` and a frozen `entry` (History identity plus text/metadata).

At most 16 underlying waits run; same-capture fan-out is intentional. Same request
ID and normalized arguments join/replay the original deadline and terminal result.
Changed arguments fail. Timeout, final connection EOF, Automation off and shutdown
remove subscriptions; one disconnected retry does not cancel another subscriber.
Off/on or restart resets the epoch. No cross-restart resumption is promised.
CLI Ctrl-C terminates its process and closes its owned connection. The one-shot CLI
does not consume stdin, so `/dev/null` is supported; EOF here means process/socket
closure. MCP handles
`notifications/cancelled` by JSON-RPC `requestId` and EOF; only awaits run concurrently,
while existing mutators remain ordered. Output frames are serialized; Mac stdout
writes are close-aware and bounded to two seconds, with partial/broken output ending
dispatch rather than emitting another corrupt frame. No writes occur after close returns.

Existing Automation opt-in, socket ownership/permissions and provider ownership stay
unchanged. This is a captured-result receipt under existing History WAL/recovery
semantics, not proof of forced disk flush, cloud arrival or delivered text insertion.
Older apps report unsupported; update both app and bundled CLI. Installed standalone
CLI + actual MCP/local-speech proof, native/API suites and physical relay acceptance
are not established by this source implementation. Phone/Watch remain outside scope.

## Shortcuts / App Intents

Open the Shortcuts app and search for "Just Speak to It". Actions run inside
the app process, so they use the same providers, API keys, and settings you
configured in the app — nothing is duplicated.

| Action | macOS | iOS | Returns |
| --- | --- | --- | --- |
| Start Dictation | Yes | Yes (as "Start Recording" / "Toggle Recording", iOS 18+) | — |
| Stop Dictation ("Stop Dictation and Get Text" on iOS, iOS 18+) | Yes | Yes | Final transcript text |
| Dictate (iOS 18+) | — | Yes | Final transcript text |
| Transcribe Audio File | Yes | Yes | Transcript text |
| Get Last Transcription | Yes | Yes | Most recent history entry (polished text preferred) |
| Polish Text | Yes | Yes | Cleaned-up (or custom-prompt-processed) text |

Which iOS recording action to use (also shown in **Settings → Recording &
Shortcuts → Action Button & Shortcuts**):

| Action | Use it for |
| --- | --- |
| **Toggle Recording** | One button that starts, then stops. Recommended for Back Tap, widgets and Siri. |
| **Start Recording** + **Stop Recording** | Separate start and stop buttons. Neither returns text. |
| **Dictate** | Records until you pause and returns the text to the next action. |
| **Stop Dictation and Get Text** | Stops a recording and returns the text to the next action. |

The **Transcribe Voice** control (Control Center, Lock Screen, Action Button) is
the Control version of Toggle Recording. Its action appears in Shortcuts as
"Transcribe Voice Control" (formerly "Toggle Transcription"); use Toggle
Recording in your own shortcuts. "Copy Last Transcript" is the Live Activity's
copy button; use Copy Full Transcript or Get Last Transcription instead.

Notes:

- **Start / Stop Dictation (macOS)** drive the exact same session pipeline as
  the hotkey: live transcription, personal lexicon, post-processing, and text
  delivery all behave as configured. Stop additionally returns the final text
  to the shortcut. The app must be running (it launches on demand, but needs a
  moment to finish starting up on a cold launch).
- **Start / Stop on iOS** requires iOS 18 (system policy for background audio
  recording). The existing "Start Recording" / "Toggle Recording" /
  "Stop Recording" actions remain; "Stop Dictation and Get Text" is the
  variant that hands the transcript to the next action in your shortcut.
- **Dictate (iOS)** is the one-shot version: it records, finishes on its own
  once you stop speaking, and returns the transcript — one trigger instead of
  the Start / "Stop Dictation and Get Text" pair. *Pause Length* is how long
  silence must hold before it finishes (2–8 seconds, 3 by default; shorter
  finishes sooner but is likelier to cut you off mid-thought). *Maximum Length*
  is the hard stop whatever happens (5–60 seconds, 25 by default). Values above
  25 may not return before the system ends the action, because below iOS 27
  there is no long-running-intent API to host the recording in. Destination,
  language, model and source work as they do on the other recording actions.
  A Dictate that arrives while something is already recording is refused rather
  than opening a second microphone.
- **Wait For Polish (iOS 18+)**, on both *Dictate* and *Stop Dictation and Get
  Text*, decides which version of the transcript your shortcut receives. It is
  **off by default**, which is what these actions always did: they return the
  raw transcript the moment recording stops. Turn it on when your destination
  is *Clipboard and Polish* and you want the chain and the clipboard to agree —
  otherwise the shortcut gets the raw text while the clipboard is quietly
  replaced with the polished one a few seconds later. The wait is bounded; if
  the polish fails, returns nothing, or has not landed in time, the raw
  transcript is returned rather than nothing at all.
- **Transcribe Audio File** accepts common audio containers (m4a, mp3, wav,
  aac, flac, ogg, opus, aiff, caf, mp4, webm). On macOS it uses your configured
  file-transcription provider; on iOS it uses your batch model. On both
  platforms the result is saved to history, so **Get Last Transcription** and
  the app's History screen show it. The audio itself is not kept: Shortcuts
  hands over a temporary copy that is deleted once the action returns, and
  **the file you shared is only ever read — never moved, renamed, changed or
  deleted.** On iOS the action also takes optional *Language* and *Model*
  overrides for that recipe only; leave them unset to use Settings. A file it
  cannot use is refused with the reason — an unsupported format, a file over
  the size cap, an iCloud file that is not downloaded to this device yet, an
  empty file, or one it could not open — rather than failing silently.
- **Polish Text** sends the text through the same post-processing path a
  dictation session uses, so your configured model applies — including the
  on-device Apple Foundation model and downloaded local models, which need no
  API key — along with your post-processing temperature. Without a custom
  prompt it applies your effective cleanup prompt (custom base prompt, output
  language, and active dictation profile included); with a custom prompt, your
  prompt replaces the cleanup instructions and the text is passed to the model
  verbatim.

### Recipes

**Dictate straight into any app's clipboard workflow (macOS)**

1. **Start Dictation**
2. **Wait** (or trigger the second shortcut manually / with a hotkey)
3. **Stop Dictation** → **Copy to Clipboard**

Bind the two shortcuts to keyboard shortcuts in Shortcuts settings for a
system-wide push-to-talk that ends with the transcript on your clipboard.

**Voice memo file → polished note**

1. **Select File** (or receive audio from the share sheet)
2. **Transcribe Audio File**
3. **Polish Text** (leave the custom prompt empty)
4. **Create Note** / **Append to Note**

To reach it from anywhere on iOS, open the shortcut's settings and turn on
**Show in Share Sheet** with the accepted input set to Files (or Media). It
then appears when you share a Voice Memo, an Apple Watch memo synced to the
phone, or any audio file in Files.

**Summarise a recording with your own prompt**

1. **Transcribe Audio File**
2. **Polish Text** with Custom Prompt:
   `Summarise this transcript as five terse bullet points for a standup update.`
3. **Send Message** / **Copy to Clipboard**

**Action Button dictation that lands in a draft (iOS)**

1. Assign the Action Button to a shortcut containing **Dictate**
2. Follow it with **New Draft** (Drafts, Notes, Mail — anything that accepts
   text input)

One press, and the shortcut finishes on its own once you stop talking. The
older two-shortcut form still works: **Start Recording**, then a second
shortcut running **Stop Dictation and Get Text**.

**Finish headless recordings without a second press**

Settings → Action Button & Shortcuts → **Stop On Silence**. Recordings started
from a Control, the Action Button, Siri or a Shortcut then finish on their own
after the pause length you choose. It is off by default: it saves a press for
people who dictate in bursts and gets in the way of people who think in long
pauses. Recordings you start in the app or from the keyboard are unaffected,
and a recording that never goes quiet still stops after 15 minutes.

**"What did I just say?"**

1. **Get Last Transcription**
2. **Show Result** (or **Speak Text**, or pipe it into any other action)

Works even when the recording happened via the Action Button, Live Activity,
or the app itself — it reads the same history the app shows.

### Structured transcript properties (iOS)

The new **Get Last Transcript** action returns one authenticated local History
record with its stable UUID, Raw Text, optional Polished Text, Created At and
optional Duration in Seconds. It selects the same newest useful row as **Get
Last Transcription**. Existing String actions keep their names and result types.
No recording, polishing, clipboard write or remote lookup is requested.

Only the authenticated action populates transcript properties. Passive entity
identifier resolution returns metadata with both text fields unavailable, and
there are no suggestions, search indexing or donations. Deleted identifiers are
omitted rather than replaced with the latest transcript. Rehydrating an entity
saved by a Shortcut therefore does not repopulate its text automatically. A
Shortcut can retain text deliberately returned to it; later app locking or
History deletion cannot retract that copy.

Unavailable protected storage produces a safe error. A 64 KiB local UTF-8
payload budget includes a 1 KiB metadata reserve; oversized results are refused
without truncation, with guidance to use the existing text action. The framework
handles authentication, which can include an already-unlocked companion device.

Physical locked-device authentication, discovery, cancelled authentication and
existing saved String Shortcuts remain #1016 acceptance gates; metadata and unit
tests alone do not establish those behaviors. No Siri snippet or cross-device
entity lookup is implemented.

### The gallery in the app (iOS)

**Settings → Action Button & Shortcuts → Shortcuts Gallery** lists the same
recipes with the exact action names to search for, marks which steps are Just
Speak to It's and which are Apple's, and opens the Shortcuts app. Deliberately
recipes rather than one-tap `.shortcut` downloads: a hosted shortcut has to be
re-signed for every iOS release and fails to install silently when it is not,
which is worse than no gallery entry at all. Every Just Speak to It action a
recipe names is checked against the shipped App Intent by a test, so a renamed
action breaks the build rather than the recipe.

### Share Sheet (iOS)

There is also an optional Share extension that skips Shortcuts entirely: share
an audio file to **Just Speak to It** and it copies the recording into the
app's own storage, then the app transcribes it the next time you open it and
saves the result to History.

It is built only when the project is generated with
`TUIST_IOS_SHARE_EXTENSION=1` — like the custom keyboard and the watch app, it
needs its own App ID, App Group registration and provisioning profile before it
can ship, so it is off by default and release signing is unaffected until those
exist.

What it does and does not do:

- **Your recording is only ever read.** The extension opens it for reading,
  copies it in fixed 64 KiB chunks (so a long recording is never held in
  memory, which is what gets a Share extension killed), and never moves,
  renames, changes or deletes the original.
- Every refusal says which one it was and that nothing was changed: an
  unsupported format, a file over the size cap, an iCloud file that is not
  downloaded yet (open it once in Files first), an empty file, one it could not
  open, or an import you cancelled — in which case the partial copy is deleted.
- The sheet does not close itself on a failure. A share sheet that dismisses
  itself is indistinguishable from one that worked.
- If the transcription itself fails later, the app says so, names the file, and
  says your recording was not changed.

### Siri

All actions with App Shortcut phrases can be invoked by voice, e.g. "Start
dictation with Just Speak to It", "Dictate with Just Speak to It" or "Get my
last transcription from Just Speak to It".

## Turn automation on first (CLI and MCP)

Shortcuts actions run inside the app and work out of the box. The CLI and MCP
surfaces instead talk to the app over a local socket, and that socket is **off
by default**. While it is on, anything running under your macOS account can
start the microphone and read your transcription history, so the socket only
opens once you ask for it: **Settings → General → Automation → Enable
automation (speak CLI and MCP)**. Until then every client gets
`app_unavailable`, exactly as it would if the app were closed.

## The `speak` CLI

`speak` is a thin client. It opens a UNIX domain socket owned by the app
(`~/Library/Application Support/SpeakApp/Automation/automation.sock`, mode
`0600`), sends one length-prefixed JSON request and prints the reply.

### Install

**From the app (recommended):** Settings → General → **Automation CLI** → *Install CLI*.
The app downloads the release's standalone `speak` build for your Mac's
architecture, verifies the signed release manifest, the archive's size and
SHA-256, the executable's architecture and its Developer ID signature, then
installs it atomically at:

```text
~/Library/Application Support/SpeakApp/bin/speak
```

No administrator rights are needed and your shell profile is never edited.
The card offers *Copy PATH command* — paste that line into `~/.zshrc` (or
symlink the binary, e.g. `ln -s "$HOME/Library/Application Support/SpeakApp/bin/speak" ~/.local/bin/speak`).
*Check for update* fetches the latest manifest; *Uninstall* removes only the
files the installer wrote. A failed download or verification never replaces a
working CLI.

**Homebrew:** the cask installs the app and depends on the `speak` formula, so
`speak` lands on your PATH; the formula alone installs just the CLI:

```bash
brew install --cask crmitchelmore/justspeaktoit/justspeaktoit   # app + CLI
brew install crmitchelmore/justspeaktoit/speak                  # CLI only
speak --version
```

Older casks linked the copy inside the app bundle; upgrading removes that
link and the formula provides the standalone binary instead. Both install
paths deliver the same signed, notarised build for your Mac's architecture,
published as `speak-<version>-<arch>.zip` alongside each release together with
`speak-cli-manifest.json` and its signature.

Running from a source checkout:

```bash
swift build --product speak
.build/debug/speak status
```

The Apple Silicon download no longer carries a `speak` binary inside the app
bundle; the universal (Intel-compatible) legacy download still does, at
`/Applications/JustSpeakToIt.app/Contents/MacOS/speak`.

### Commands

```text
speak capabilities [--json]
speak transcribe <file> [--dry-run] [--json] [--timeout <seconds>]
speak await --capture-id <uuid> [--since-id <uuid>] [--timeout <seconds>] [--json]
speak listen [--source mic|system|both] [--json]
speak stop [--capture-id <uuid>] [--json]
speak history [--last <n>] [--metadata-only] [--json]
speak say [<text>... | -f <file> | -] [-o <file>] [--play] [--json] [--timeout <seconds>]
          [--provider <id>] [--model <id>] [--voice <id|name>]
          [--speed <n>] [--pitch <semitones>] [--quality <q>] [--language <id>]
speak voices [--provider <id>] [--json]
speak config get [<key>...] [--prefix <prefix>] [--json]
speak config set <key=value>... [--dry-run] [--json]
speak status [--json]
speak mcp
speak --help | --version
```

### Check the running app before acting

`speak capabilities --json` (MCP `capabilities` with `{}`) returns
`data.capabilities`: `commands`, `captureSources`, `grants` and `limits`.
Use this snapshot rather than the CLI version or MCP `tools/list`, which
describe the client. For example, `await_transcript` requires the Mac host.
The `automation` grant lets the client reach the app; `write_settings` is
separate from support for `set_configuration` validation. Source support
does not imply microphone permission or that a device is connected. No
settings values, credential inventory, provider consents or live text are included.

```bash
speak capabilities --json | jq '.data.capabilities'
speak history --metadata-only --last 5 --json | jq '.data.historyMetadata.entries'
speak transcribe memo.m4a --dry-run --json | jq '.data.filePreview'
```

`historyMetadata.version` is `1`. Each entry is built in the app before
encoding and contains only `id`, `createdAt`, `status` (`pending`, `completed`
or `failed`), and, when known, `durationSeconds` and `model`. Even these
timestamps and model choices can be private. The ordinary `history` command
still includes text.

`filePreview.fileAccepted` reports local file checks, independently of
`missingSetup`. A successful command means the inspection ran, not that the
file passed. Check `fileProblem`, `model`, `route` (`local` or `remote`) and
`maxAudioFileBytes`. Preview checks local setup such as consent and the
presence of a key or downloaded model. It does not contact providers, decode
the audio, validate a key online, or write History. It cannot guarantee that
the service will accept the file, or reserve a route or transcription slot.
Actual transcription rechecks the current file and settings.

These operations and capture-qualified Stop use distinct wire commands:
`capabilities`, `get_history_metadata`, `preview_transcription` and `stop_capture`.
An older host that cannot decode one reports `unsupported_command` through
the new CLI/MCP. Update both ends; do not retry with a less restrictive verb.
Older scripts and ordinary v1 commands keep their existing response shapes.

### Text to speech (`speak say`)

`speak say` speaks text with the running app's own voices, keys,
pronunciation dictionary and speed/pitch settings. The CLI still holds no
credentials and no provider code; it sends the text and the app synthesizes it.
`say` and `voices` first shipped in Alpha 3.2.0 (alpha-build-77); a Stable app
or Homebrew CLI without them answers `Unknown command "say"`.

- **Text** comes from the arguments, from `-f <file>` (UTF-8), or from standard
  input when neither is given (or with `-`). Use `--` before text that starts
  with a dash. Up to 100,000 characters.
- **Settings**: by default `say` uses the app's Voice settings — the selected
  provider, voice and model, and its speed, pitch, quality and language. Each
  flag overrides one of those settings for this call only (nothing is saved);
  anything not passed keeps the app's value:
  - `--provider <id>` — a provider ID or name (`openai`, `ElevenLabs`); alone it
    uses that provider's selected or first voice.
  - `--model <id>` — a model (`openai/tts-1-hd` or `tts-1-hd`); alone it uses
    the selected voice if it offers that model, else the first voice that does.
  - `--voice <id|name>` — a voice ID or display name (`openai/alloy`, `Daniel`).
    `--voice system` selects the on-device voice where available. Run `speak voices`
    to see the choices on this host.
  - `--speed <n>` (1 is normal; on the system voice the scale is not linear,
    so 1.25 is roughly 1.7× and 2 roughly 3.5× normal), `--pitch <semitones>` (whole numbers, −12 to
    12), `--quality standard|high|highest` and `--language <id>` (`automatic`
    or an ID such as `en_US`; `en-US` also works).

  Values are checked against what the chosen voice supports: an unknown voice
  or model, a speed outside the voice's range, or pitch or quality on a voice
  without that control fails with `invalid_argument` and says why, rather than
  being ignored. Where quality picks the model (OpenAI, ElevenLabs), an
  explicit `--model` wins. Voice matching ignores case, an ID wins over a name,
  and a name shared by several voices is refused. Only voices the app can use
  now are eligible: cloud voices need their key saved in the app, which reads
  its own settings and credential store, so the CLI never sees a key.

  When the app's own voice has no saved key (or nothing is selected) and no
  flag chooses another, the Mac falls back to its on-device system voice — no
  key, no network — and prints a `note:` on stderr.
- **Listing**: `speak voices [--provider <id>]` prints the providers, voices and
  models `say` can use, marking the app's voice `*` and each voice's default
  model. `--json` returns `data.voices` with `id`, `name`, `provider`,
  `providerName`, `models`, `model`, `selected` and `onDevice`.
- **Deadline**: `--timeout` covers synthesis and playback. The default is 600
  seconds. Values must be positive; the app caps longer requests at 3600 seconds.
- **Output**: with no `-o`, the speech plays aloud and the command returns when
  it finishes. `-o <file>` writes `.wav`, `.mp3` or `.m4a` (chosen by the
  extension) without playing; add `--play` to do both. An existing file is
  replaced only once the new audio is complete. The file holds the whole text:
  if the system voice stops early, `say` fails with `speech_failed` rather
  than returning a partial file.
- **Platforms**: the Windows and Linux apps have no on-device voice yet, so
  with no configured voice `speak say` fails with `unsupported_command` there
  rather than guessing a paid voice; `--voice system` fails the same way. They encode MP3
  and M4A with the same native encoders as Voice export; a format the host
  cannot encode fails before anything is synthesized. The Mac
  cannot encode MP3 from its system voice, so ask for `.wav` or `.m4a` with it.
- Speaking aloud is refused while dictation is recording (`already_recording`),
  so the microphone never hears it. On Windows and Linux, Stop in the app or a
  new recording ends the speech with `speech_failed`.

### Recipes

Print a voice memo's transcript to standard output:

```bash
speak transcribe memo.m4a
```

Or copy it to the clipboard (macOS only):

```bash
speak transcribe ~/Downloads/memo.m4a | pbcopy
```

Dictate a commit message and review the transcript before using it:

```bash
capture=$(speak listen --json | jq -er '.data.captureID') || exit 1
# ... talk ...
speak stop --capture-id "$capture"
```

On Windows PowerShell:

```powershell
$capture = (speak listen --json | ConvertFrom-Json).data.captureID
# ... talk ...
if ($capture) { speak stop --capture-id $capture }
```

The app checks the UUID when admitting Stop. If that recording has ended or
another has replaced it, the command fails with `not_recording` and leaves
the replacement alone. For interactive use, `speak stop` still stops whichever
recording is active.

Pull the last five transcriptions as JSON:

```bash
speak history --last 5 --json | jq -r '.data.entries[].text'
```

Read a file aloud, or save a greeting with the app's selected voice:

```bash
speak say -f notes.txt
echo "Build finished" | speak say
speak say "Hello and welcome." --provider openai --model tts-1-hd --speed 1.2 -o greeting.m4a
speak voices --provider elevenlabs
```

Fail a script cleanly when the app is closed:

```bash
if ! speak status >/dev/null; then
  echo "Start Just Speak to It first" >&2
  exit 1
fi
```

### JSON output

`--json` prints one versioned envelope on stdout, for success **and** failure, so
a consumer only ever parses one stream:

```json
{
  "schemaVersion": 1,
  "ok": true,
  "command": "transcribe_file",
  "data": { "text": "hello world", "model": "nova-3", "durationSeconds": 4.2 }
}
```

```json
{
  "schemaVersion": 1,
  "ok": false,
  "command": "status",
  "error": { "code": "app_unavailable", "message": "Just Speak to It isn't running …" }
}
```

`schemaVersion` only changes when an existing field changes meaning; new fields
are added without a bump, so pin on the version and ignore unknown keys.

### Exit codes

| Code | Meaning |
| --- | --- |
| `0` | Success |
| `1` | The command ran but failed (e.g. `not_recording`, `transcription_failed`) |
| `2` | Usage error — bad flags or arguments; nothing was sent to the app |
| `3` | The app is not running / the automation socket is unreachable |

### Error codes

`app_unavailable`, `schema_mismatch`, `invalid_argument`, `unsupported_command`,
`file_not_found`, `file_too_large`, `not_recording`, `already_recording`,
`transcription_failed`, `speech_failed`, `timed_out`, `internal_error`.

Branch on `error.code`, not on the message text.

## MCP server

`speak mcp` runs a stdio MCP server that exposes the same operations as tools.
Messages are newline-delimited JSON-RPC 2.0, per the MCP stdio transport.

### Claude Code

With `speak` on your PATH (Homebrew, or the PATH command from the Automation
CLI card):

```bash
claude mcp add justspeaktoit -- speak mcp
```

Or in an MCP client config file, using the full path so it works regardless
of the client's PATH (replace `<you>` with your user name, or use
`$(brew --prefix)/bin/speak` for a Homebrew install):

```json
{
  "mcpServers": {
    "justspeaktoit": {
      "command": "/Users/<you>/Library/Application Support/SpeakApp/bin/speak",
      "args": ["mcp"]
    }
  }
}
```

### Tools

| Tool | Arguments | Returns |
| --- | --- | --- |
| `capabilities` | — | Running host commands, capture sources, grants and limits |
| `preview_transcription` | `path` (required), `timeout_seconds` | `filePreview` without sending audio |
| `transcribe_file` | `path` (required, 1–4096 characters), `timeout_seconds` | Transcript text |
| `get_history_metadata` | `limit` (1–200, default 10) | Versioned `historyMetadata`, no transcript |
| `get_history` | `limit` (1–200, default 10) | Recent transcriptions, newest first |
| `start_dictation` | Optional `source`: `mic` (default), `system` or `both` (system and mixed capture on macOS 14.2+, Windows and Linux) | Confirmation once the session is live |
| `stop_dictation` | Optional `capture_id` (UUID) | Transcript of the finished session |
| `stop_capture` | Required `capture_id` (UUID) | Transcript only for the named recording |
| `status` | — | App state and active local capture identity, when present |
| `await_transcript` | `capture_id` (required), `since_id`, `timeout_seconds` (>0–600; default 60) | Exact successful local capture and frozen History entry |
| `speak_text` | `text` (required), `provider`, `model`, `voice`, `speed`, `pitch`, `quality`, `language`, `path`, `play`, `timeout_seconds` | Voice and model used and the file written, once playback has finished |
| `list_voices` | `provider` | Providers, voices and models `speak_text` can use, marking the app's voice |
| `get_configuration` | `keys`, `prefix` | Current settings, their schema (type, default, allowed values or range, platforms) and which API keys are stored |
| `set_configuration` | `changes` (required object), `dry_run` | What changed or would change, ignored keys and warnings |

Example `tools/call` params (replace the UUID with `start_dictation`'s
`structuredContent.captureID`):

```json
{"name":"stop_capture","arguments":{"capture_id":"c62042b9-e153-4e58-9d76-9a53099e4605"}}
```

For metadata only, use `{"name":"get_history_metadata","arguments":{"limit":5}}`.
For a dry run, use `{"name":"preview_transcription","arguments":{"path":"/home/me/memo.wav"}}`.
Do not send safety flags to older tools that might ignore them.

For `transcribe_file` and `preview_transcription`, provide the absolute path
to a local audio file. The protocol ceiling is 512 MiB (536870912 bytes);
Windows and Linux also require a nonempty regular audio file no larger than
25,000,000 bytes. A provider may impose a lower limit. For these tools and `speak_text`,
`timeout_seconds` must be positive. The app caps values above 3600 rather than
rejecting them.

Every tool also returns `structuredContent` with the same fields as the CLI's
`--json` `data` object.

### Settings (`speak config`, `get_configuration`, `set_configuration`)

The app's settings are described by one shared schema in SpeakCore
(`Sources/SpeakCore/SettingsConfiguration/`): each key's type, default, allowed
values or range, platforms, and whether it is read-only or sensitive. The same
document backs Settings › General › Advanced › **Edit raw configuration** on
the Mac. Windows and Linux (#1608) have their own field list, derived from the portable desktop preferences
(`SettingsSchema+Desktop.swift`), so the keys there are the desktop preference
names (`showHUD`, `preferredLocale`, `holdThreshold`). `get_configuration`
reports which schema the host uses in `platform`. Their Preferences › General ›
**Edit raw configuration** window (#1670) edits the same document through
`DesktopHostRawConfiguration.swift`, needs no automation grant, and keeps
read-only keys with a warning. Linux serves the settings tools; the Windows
named-pipe adapter currently does not expose them, so check `capabilities` first.
The iPhone has no automation server, but Settings › General › **Edit raw
configuration** edits, validates, imports and exports the same document format
over its own field list (`SettingsSchema+iOS.swift`, keyed by the iOS settings
names such as `selectedModel` and `hardwareTriggerDestination`). It includes
the Read aloud settings (`ttsProvider`, `ttsModel`, `ttsVoice`, `ttsSpeed`,
`ttsLanguageIdentifier`, `sonioxTTSRegion`), which the iPhone has no Settings
page for yet; the provider, model, voice and speed must form one selection the
shared voice catalogues accept. Android has
no automation server either; Settings › **Edit raw configuration** does the same
over `SettingsSchema+Android.swift` (keyed by its preference names such as
`cloud_model` and `history_retention`, plus the shared `appearance`,
`recordingSound*`, `silence*` and `autoCorrections*` keys) and refuses to apply
while dictating.

- **Reading** works whenever automation is on. `get_configuration` returns
  `settings`, `apiKeys` and `schema`; narrow it with `keys` or `prefix`.
  API keys are never returned, only whether each is stored (`apiKeys.openai:
  true`).
- **Writing** needs a second opt-in: Settings › General › Automation › **Allow
  automation to change settings** on the Mac, or Preferences › General ›
  **Allow automation to change settings** on Windows and Linux. Without it
  `set_configuration` fails with `unsupported_command`, but `dry_run: true`
  still validates. A preferences import never turns it on; the computer's own
  choice is kept. Windows and Linux refuse a write while dictation is running.
- Changes are validated together (type, range, allowed values, model IDs in
  the shared catalogue, and cross-field rules such as Auto-Clean needing a
  live model that supports it) and applied **all or none**. Every invalid key
  is reported with its `settings.<key>` path, and nothing changes.
- Read-only keys (`analyticsEnabled`, `selectedHotKey`, `enableAutomationServer`,
  `allowAutomationConfigurationChanges`) change only in the app. Keys another
  platform owns are accepted, reported in `ignoredKeys` and not applied. On
  Windows and Linux a Modulate feature key that is absent uses the provider
  default.
- `speak config set` parses each value as JSON when it can and falls back to a
  string, so `ttsSpeed=1.2`, `showCompactHUD=false` and
  `postProcessingModel=openai/gpt-4o-mini` all work; quote JSON arrays and
  objects for the shell.

```sh
speak config get --prefix tts
speak config set ttsSpeed=1.2 showCompactHUD=true --dry-run
speak config set ttsSpeed=1.2 showCompactHUD=true
```

### Behaviour worth knowing

- **Legacy process-scoped idempotent calls.** Existing tools retain an automation
  request id shaped like `mcp-<process-scope>-<call-id>`, where the process scope
  is an eight-character UUID prefix. The final identifier is truncated to
  `AutomationLimits.maxIdentifierLength`. Reusing a call id within the same MCP
  server process lets the app replay its cached reply, so an agent retrying a
  timed-out `start_dictation` does not open a second session. A new server process
  receives a new scope: this does not promise exactly-once execution across
  processes or unlimited cache retention.
- **Await identity.** `await_transcript` instead hashes the complete typed JSON-RPC
  ID with SHA-256 under a full per-process UUID scope. Numeric `1` and string `"1"`,
  and long IDs with a shared prefix, remain distinct. Retries with identical
  normalized capture/cursor/timeout arguments share the original bounded wait.
  Await numeric IDs support signed/unsigned 64-bit integer literals only: an
  optional minus and decimal digits. Decimal points (including `1.0`), exponents,
  fractional values and oversized integers fail closed before any wait or
  cancellation lookup; inspected duplicate keys also fail closed. Use string IDs
  for other identifiers. String ownership compares the decoded UTF-8 bytes without
  Unicode normalization; escaped and literal representations of the same code units
  match. This follows the
  [JSON-RPC recommendation against fractional IDs](https://www.jsonrpc.org/specification#request_object),
  whose binary conversion can otherwise merge distinct decimal identifiers.
- **Tool failures are results, not protocol errors.** "App not running" comes back
  as `isError: true` content the agent can act on, leaving the session usable.
- **Bounded inputs.** Paths, identifiers, history limits and message sizes are
  validated on both sides; oversized or wrongly typed arguments are rejected
  before anything reaches the app.
- **No credentials.** The protocol has no field for a key or token, and the app
  never puts provider configuration into a reply.

### Claude Code qualification record

The released-app protocol check from 26 August 2026 used app/CLI version 2.62.0
and a hand-driven stdio client. It successfully called `get_history` with
`limit: 1`, observed both `content` and `structuredContent`, confirmed owner-only
socket permissions, and restored Automation to off. Preserve that as protocol
evidence; it is not the outstanding real-Claude-Code client result.

Use this compact record for the named-client gate. Do not include transcript
text, request headers, tokens, account identifiers, or full client logs. Mark
each result PASS, FAIL, or NOT RUN.

| Evidence | Result |
| --- | --- |
| Date; macOS/architecture | NOT RUN — `<date>; <macOS>; <architecture>` |
| App version/build; standalone `speak` path and version; `claude --version` | NOT RUN — `<versions and resolved absolute path>` |
| Original Automation state; local registration name/scope; restoration | NOT RUN — `<state; name; local scope; restored yes/no>` |
| Real client connection and discovered tools | NOT RUN — expect `transcribe_file`, `get_history`, `start_dictation`, `stop_dictation`, `status`, `await_transcript` |
| Invoked argument and response shape/count | NOT RUN — `get_history({"limit":1})`; record `content`, `structuredContent`, and item count without text |
| Failure classification | NOT RUN — `<none, PATH, opt-in/socket, account/client permission, or protocol mismatch; redacted code>` |
| Disabled-access check and final state | NOT RUN — `<fresh call blocked; socket absent where applicable; original state restored>` |

Run this gate only on an authorised Mac with an existing usable Claude Code
client/account, running app, installed standalone CLI, and explicitly
non-sensitive History entry. Use a local registration and preserve any existing
target-server configuration. Do not install software, change account/provider
state, or enable Automation without authorisation. Configuration output alone is
not a pass: the real client must discover the six tools listed above and complete
`get_history({"limit":1})`. Disabling Automation prevents new access but does not
erase content already returned to a client.

The documentation change may merge while every row remains NOT RUN. Keep issue
#656 open until the real-client registration and call pass; file transcription,
microphone, and paid-provider qualification belong to their separate gates.

## Troubleshooting (CLI and MCP)

**`app_unavailable` while the app is open.** Check that automation is enabled in
Settings → General → Automation; the socket only exists while that toggle is on.
It is created when the app launches with the setting already on, so if you have
just enabled it and still see this, check the path:

```bash
ls -l ~/Library/Application\ Support/SpeakApp/Automation/automation.sock
```

**Running a second app instance.** Point both the app and the CLI at a socket in
an owner-only directory. The app rejects a shared parent rather than changing
its permissions:

```bash
install -d -m 700 "$HOME/.speak-automation"
export SPEAK_AUTOMATION_SOCKET="$HOME/.speak-automation/automation.sock"
```

**`timed_out` on `transcribe`.** Long recordings on a cloud provider can exceed
the default; raise it with `--timeout 900`.

**`schema_mismatch`.** The CLI and the app were built from different releases.
Update whichever is older.

### Private saved-result alerts

iOS Settings → Saved Results offers **Transcript Ready Alerts**, off by default on each device.
Enabling it intentionally requests alert permission only; denial keeps it off. Allow notifications
in iOS Settings before trying again. Launch, capture and Watch import never prompt for permission.
The option is not synced or exported with configuration.

Eligible background phone completions and Watch imports can schedule a generic **Transcript ready**
alert after History is durably saved. Watch imports also require their durable success acknowledgment.
Alerts contain no transcript, model, filename or source: only a schema version and the exact History UUID.
Open History opens that saved record after foreground activation/unlock; a deleted record shows an
unavailable message. There is no notification Copy action or latest-record fallback.

Foreground, empty, cancelled, failed, unsaved and confirmed keyboard-inserted results are suppressed,
as are results already owned by a matching active Live Activity. A late keyboard pickup offer is not
confirmed insertion. Optional polishing updates the saved row without a second alert.

A protected device-local ledger records each eligible attempt before enqueue, surviving restart and
enqueue failure. This is best-effort at-most-once scheduling: a crash between the claim and enqueue can
lose an alert. Turning the option off invalidates scheduling and removes this feature's pending alerts,
without clearing unrelated or delivered notifications. Explicit durable local History deletion retires
that row's claim and removes only its pending/delivered notice; overlapping candidates are invalidated.
Launch reconciles persisted opt-out without prompting. A late accepted request crossing opt-out is also
removed by its exact identifier. This is best-effort cleanup: the OS cannot prove recall of an already
shown banner. Opt-out preserves alerts delivered before it as well as unrelated notifications.
Remote-sync tombstones do not retire notification state in this local-deletion increment; stale taps
still resolve the exact ID to the neutral unavailable state. Optional scheduling admits at most
64 coalesced queued/processing results, including held old generations; excess notices are dropped.
If 64 OS operations never return, admission remains closed until they return or the app restarts.
Notification failures do not change capture receipts, History or Watch retry/ack state.

Apple documents intentional [notification permission requests](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications)
and [foreground actions requiring unlock as needed](https://developer.apple.com/documentation/usernotifications/unnotificationactionoptions/foreground).
Enqueue success is not physical delivery proof. Locked-device visibility, background delivery,
permission denial, notification taps, concurrent captures and Watch retries still need device acceptance.
No iOS 27 automation trigger, available Shortcuts variables, sub-second latency, unattended fan-out or
new background execution is established by this feature.

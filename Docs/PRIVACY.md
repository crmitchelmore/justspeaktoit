# Speak Privacy & Data Handling

## Overview

Speak is designed with privacy in mind. This document explains what data is collected, where it goes, and how you can control it.

## Audio Data

### What is captured?
- **Microphone audio** is captured while recording or live transcription is active, including recordings started by shortcuts
- Recordings may be retained locally for History, retry and export; cancellation retention depends on your settings
- On Mac, live Apple Speech can use Apple's servers if the legacy recogniser cannot run on-device, including
  when SpeechAnalyzer falls back to it. On iPhone and iPad, live Apple Speech requires on-device recognition
  even for the fallback. If you separately enable cloud post-processing or voice output, transcript or
  assistant-response text is also sent to that feature's selected provider — see
  [Voice Output](#voice-output-text-to-speech) for every provider that can receive spoken text.

### Where does audio go?

| Provider | Data Location | Processing |
|----------|---------------|------------|
| Apple Speech | Device; possible Apple cloud fallback on Mac | Live recognition on iPhone and iPad is on-device only |
| Deepgram | Cloud | Audio streamed to Deepgram for transcription |
| Cartesia | Cloud | Audio streamed to Cartesia for transcription |
| Gladia | Cloud | Audio streamed to Gladia for transcription |
| Google Gemini | Cloud | Audio streamed to Google for Gemini 3.5 Transcribe (live and recorded) |
| Modulate | Cloud | Audio streamed to Modulate for transcription |
| AssemblyAI | Cloud | Audio streamed to AssemblyAI for transcription |
| Soniox | Cloud | Audio streamed to Soniox for transcription |
| ElevenLabs | Cloud | Audio streamed to ElevenLabs for transcription |
| OpenAI | Cloud | Audio streamed to OpenAI for transcription |
| xAI | Cloud | Audio streamed to xAI for transcription |
| Meta Model API | Cloud | Audio streamed or uploaded to Meta for Muse Voice Transcribe |
| Alibaba Model Studio | Selected workspace region; inference deployment range is set in Alibaba's console | Fun-ASR microphone audio or inline recorded audio sent directly to the saved workspace endpoint |

This table covers live providers available in the iOS app. macOS also supports Speechmatics streaming. Selectable iOS
batch models upload recorded audio to OpenAI for supported OpenAI models or through OpenRouter for other remote models.
The in-app iOS live-provider disclosure derives its list from the same model catalogue and platform-support metadata
used by the transcription picker, so newly supported live providers appear automatically. When enabled,
post-processing sends transcript text to OpenRouter.

## Voice Output (text-to-speech)

Voice output sends the text it speaks — an assistant response, or the text you ask the app to read — to whichever
provider you select. It is off until you turn it on, and no other provider in this table receives that text.

| Platform | Selectable voice-output provider | Data sent |
|----------|----------------------------------|-----------|
| iOS | Deepgram Aura | The text to speak, plus the selected model, voice, speed and language |
| iOS | Soniox | The text to speak, plus the selected voice, speed, language and region |
| macOS | ElevenLabs | The text to speak, plus the selected model and voice |
| macOS | OpenAI | The text to speak, plus the selected model and voice |
| macOS | Azure Cognitive Services | The text to speak, plus the selected voice and region |
| macOS | Deepgram Aura | The text to speak, plus the selected model and voice |
| macOS | Soniox | The text to speak, plus the selected voice, speed, language and region |
| macOS | Cartesia Sonic | The text to speak, plus the selected model and voice |
| macOS | macOS System voices | Nothing leaves the device — synthesis is performed by macOS |
| Windows / Linux (source candidate; qualification pending) | Soniox completed-audio TTS | Only explicitly submitted Voice source text, selected voice/model, speed, language and sample rate go to the selected US/EU/JP processing host; the project key stays in its authorization header |

The desktop Soniox candidate does not transmit Clipboard or History content merely by
opening Voice, preferences or account discovery. Refresh sends the matching regional
project key to that region's voice-list endpoint, without source text. Read, Generate
or source Export explicitly submit their immutable source snapshot; replay and export
of retained audio make no synthesis request. A failed regional request is not retried
against another region. This source wiring is not a native, installed or live-service
acceptance receipt.

The in-app iOS disclosure derives this list from the same `VoiceOutputProvider` catalogue the provider picker uses, so
a newly supported voice-output provider is disclosed automatically. The macOS list is `TTSProvider` minus the built-in
system voices, which need no network access.

## Your Effective Workflow

The iOS Privacy screen opens with **What happens with your recordings right now**: the microphone/recording, transcript
clean-up and spoken-reply steps as your current settings actually route them, each naming the provider that receives
that content (or saying the step is on-device or switched off). It is derived from the live settings, so changing a
model, toggling post-processing or switching voice provider updates it immediately. The provider catalogues further
down the screen are reference material describing what the app *can* use, not what your settings *do* use.

## API Keys

### Storage
- On iOS and macOS, API keys are stored in **Apple Keychain**. Windows uses **Credential Manager**,
  Linux uses the **Secret Service** desktop keyring and Android encrypts keys with an Android Keystore key.
- When you use a cloud provider, its key is sent to that provider with each request to authenticate it
- Optional **Encrypted API-Key Sync** (iOS and Mac App Store builds) encrypts supported keys on the device with your
  sync passphrase before saving them to your private CloudKit database. The passphrase is never uploaded. Keys do not
  sync through iCloud Keychain, and direct-download Mac builds keep keys in the local Keychain only.
- On Windows and Linux, optional key import uses that passphrase to unlock a copy from iCloud. It is read-only:
  editing or deleting a key locally does not change the Apple devices' keys. To revoke a key, use the provider's account page.

### What we never do
- We never transmit your API keys to our servers
- We never log API keys. If you choose to include keys in a [migration ZIP](data-migration.md), they are
  readable by anyone with that file.
- We never share your credentials with anyone other than the provider each key belongs to

## Network Activity

### When does Speak connect to the internet?
- **Apple Speech**: For language-model downloads and, on Mac, for live recognition if the legacy recogniser needs Apple's servers
- **Cloud transcription providers**: When actively transcribing with a cloud model
- **[Provider balances](provider-balances.md)**: Opening API Keys on macOS, iOS, Windows or Linux, or Settings on
  Android, can automatically check supported accounts with their saved keys. No recordings or transcripts are sent.
- **Phone-to-desktop sends**: iPhone, iPad and Android use your local network to discover and pair with a receiver
  on Mac, Windows or Linux. Sending one selected transcript does not enable continuous History sync.
- **iCloud History on Apple devices**: History, including raw and cleaned-up transcript text, syncs to your private CloudKit database
  automatically when the device is signed in to iCloud (macOS builds without iCloud support do not sync). It is on by
  default and can be turned off per device: on iOS in Settings → Sync → iCloud History Sync, and on Mac in Settings →
  General → iCloud Sync, which also covers Compare Models results. Off means nothing is uploaded, downloaded or deleted
  in iCloud; History already there stays, and turning sync back on uploads what was saved while it was off. Compare
  Models adds its results to History (and so to iCloud History) only when its Save results to History switch is on;
  it is off by default.
- **iCloud History on Android, Windows and Linux**: In configured builds you can sign in through Apple's browser
  sign-in page to sync original and cleaned transcripts, model, duration and other details. Recordings do not sync.
  Without configuration, sync shows as unavailable. Android backup and device transfer exclude History and provider
  keys. Only the iCloud sign-in token can be restored, through end-to-end encrypted cloud backup or direct transfer.
  Signing out removes the token and its local backup copy, leaving History on the device.
- **Encrypted API-Key Sync**: Only after you turn it on with a sync passphrase (iOS and Mac App Store builds)

### What is sent to cloud providers?

When using a cloud transcription provider:
- Audio stream (in real-time)
- Language/model selection
- App-supplied language/model metadata, but no separate account identifier supplied by Speak. Spoken audio itself may
  contain names or other personal information.

When using Meta Muse Voice Transcribe:
- Live microphone audio, or the selected recording converted to mono PCM16 WAV
- The selected model, optional language hint, and user-configured recognition keywords
- A generated session identifier used to correlate API logs
- Meta's API limits file requests to 10 minutes and 32 MB; its handling and
  retention are governed by the Meta Model API account policy

When using Alibaba Model Studio:
- Fun-ASR-Realtime sends mono 16 kHz PCM16 microphone audio to the workspace's WebSocket endpoint.
- Fun-ASR-Flash and Qwen Omni send the selected recording as inline Base64 audio to the workspace's HTTPS endpoint.
  Speak does not upload these recordings to public object storage or make them available at public URLs.
- The API key, region and workspace ID are stored together in the encrypted Keychain credential. Explicit QR transfer
  and optional passphrase-encrypted key sync carry the same bound configuration.
- Region selection determines the access endpoint and Alibaba's data-storage region, **not necessarily the inference
  location**. The workspace's deployment range in Alibaba's console determines the inference boundary.
- Speak never retries in another region. Provider errors and unavailable model access are shown rather than
  silently sending audio to another provider.
- Qwen Omni is an audio-understanding model prompted for transcription, not dedicated ASR, and can make generative
  mistakes. Review important transcripts. See [Alibaba speech integrations](alibaba-speech.md) for limits and sources.

## Local Network (Send to Mac)

On iPhone, iPad or Android, pair with the six-digit code shown by the desktop receiver.
Each send delivers the selected transcript and details such as the model and duration,
not audio, to that paired Mac, Windows or Linux computer. The connection is encrypted
end to end over your local network, without a relay server. The receiver pastes the
text at its cursor. Pairing does not automatically send future transcripts.

The iOS app asks for Local Network access when you open Settings → Sync & Transfer →
Send to Mac to discover receivers. It keeps the pairing credential in a Keychain item
that neither iCloud key sync nor the configuration QR code carries. QR configuration
transfer does not require Bonjour discovery.

## Data You Can Delete

### Clear all API keys
Settings → API Keys → Clear each key individually

### Clear pairing data
- iOS: Settings → Sync & Transfer → Send to Mac → Forget This Mac (deletes the stored credential)
- macOS: Settings → Send to Mac → regenerate the pairing code (revokes every device credential)

### Clear all app data
Remove provider keys in Settings. Uninstalling alone may leave credentials, iCloud History and exported files behind.

| Copy | What clearing History does |
|---|---|
| Device History | Removes entries. On iPhone and iPad, Clear All removes all transcriptions. On Android, Keep recordings retains entries that hold audio. |
| Kept recordings | Mac, Windows and Linux let you clear the list without deleting audio. Select the option to delete recordings too to remove the app's saved files. |
| Cloud copies | With sync on, deletions can propagate to iCloud and other devices. Switching sync off or signing out does not erase iCloud copies. |
| Exported archives | Unaffected. Delete exported ZIPs separately, including copies you shared or backed up. |

## Analytics & Telemetry

### macOS and iOS diagnostics

Crash reporting is **off until you agree**. On first launch (and in onboarding)
the macOS and iOS apps ask whether to **Send crash reports and diagnostics**;
the same switch is in Settings › About › Privacy on Mac and Settings › Privacy &
Diagnostics › Privacy Information on iPhone. Until you turn it on, the Sentry SDK is not
started and nothing is collected, queued or sent. Declining does not affect any
feature, and the question is asked once per device; the answer is not synced.

With your consent, production macOS and iOS builds use separate projects in
Sentry's EU service for reliability monitoring. The Sentry SDK sends:

- Crash and error reports
- Performance traces (sampled at 20%)
- Automatic app sessions, associated with a persistent random installation ID
- Automatic diagnostic breadcrumbs, and failed HTTP-request metadata for the
  app's own update domain only

Turning the switch off withdraws consent immediately: the app stops the SDK,
drops anything captured from then on, and deletes crash reports, queued events,
session state and the installation ID still on the device. Reports already
delivered are kept by Sentry for at most 90 days and are then deleted.

Sentry is disabled in debug builds and test runs. `sendDefaultPii` is disabled,
and the data is not used to track users across other companies' apps or websites.
Just Speak to It does not send transcript text, microphone audio, clipboard
contents, API keys, email addresses, or names to Sentry. Every event passes
through a redaction step that removes credentials from request headers, URL query
items and breadcrumb data before transmission.

The macOS dashboard's transcription history and usage charts are stored locally;
they are not product-analytics events sent to the developer.

### Optional product analytics (direct-download macOS only)

The direct-download/Sparkle build offers an explicit opt-in to pseudonymous product
analytics hosted in PostHog EU Cloud (Frankfurt). Declining does not affect any
feature. Until you opt in, the app creates no analytics installation identifier,
queues no events and makes no PostHog request. You can withdraw consent at any
time in Settings; doing so immediately stops collection and deletes the local
analytics identifier and queued events.

The initial rollout sends only daily app activity, onboarding progress and the
first successful transcription. Properties are selected from a fixed catalogue
and use coarse buckets. Just Speak to It never sends transcripts, audio, prompts,
clipboard text, keystrokes, API keys, screen content, names or email addresses.
Each Mac uses a separate random identifier that is not synced through iCloud and
is not linked to Sentry. Raw product events are retained for no more than 12
months and are not used for advertising or cross-company tracking.

PostHog receives your IP address with each event and discards it rather than
storing it. Before discarding it, PostHog's location lookup (GeoIP) can add an
approximate location, such as country, region and city, to the event. The Mac
app asks PostHog to skip this lookup for its events (`$geoip_disable`).

The Mac App Store build and all iOS/keyboard targets compile this transport out.

Apple may separately provide aggregated App Store and crash diagnostics under
Apple's own privacy terms. That is distinct from the app's Sentry collection.

### Windows and Linux

The Windows and Linux apps have two switches in Settings › General, both off
until you turn them on: **Share anonymous usage analytics** and **Send crash
reports and diagnostics**. The choices are kept on that computer in the app's
`telemetry.json`; they are never part of exported or imported settings, so a
Mac or phone preference never opts a desktop in, and automation (`speak config`,
MCP) cannot change them. No SDK is used: the apps send small HTTPS requests over
the same native networking they use for cloud sync.

- **Crash reports** go to Sentry's EU service from release builds only, when the
  app stops on an error it cannot recover from or finds on launch that the
  previous session did not shut down cleanly. A report holds the error type and
  a message with quoted text, web addresses, credentials, long tokens, email
  addresses, identifiers and home-folder names removed (capped at 300
  characters), plus the app version, OS version and processor type. It has no
  installation ID, user, device name, transcript, audio, prompt, API key or file
  path. A report that cannot be sent is dropped, never stored or retried.
- **Product analytics** use the same PostHog EU project, envelope, catalogue and
  `$geoip_disable` request as the Mac, with `platform` set to `windows` or
  `linux`. Opting in creates one random ID in `telemetry.json`; opting out
  deletes it and drops queued events. Events wait in memory only (at most 50),
  and a failed request drops its event. Release packages do not include the
  PostHog project key yet, so they send no analytics even after opting in.

### Identifiability

When you have agreed to send diagnostics, the Sentry installation ID is random
and is not an account identifier. The SDK
adds it to events and release-health sessions even with `sendDefaultPii` disabled;
the app's credential scrubber does not remove it. Diagnostics are therefore
linked to an installation, which must be disclosed as linked data under Apple's
privacy-label rules. Just Speak to It does not set a Sentry user name or email
address. Diagnostic data is not used for advertising or cross-app tracking.

## Configuration transfer captures

On both macOS and iOS, the source first displays only the encrypted QR. After
scanning on the receiver, choose **I’ve scanned the QR** on the source. The QR is
removed before the unlock code appears, with transition animations disabled.
There is no back step for the same transfer; regenerating creates fresh encrypted
material and a fresh code. Neither source UI offers a combined share sheet.

This prevents a single screenshot or photograph of one step from collecting both
factors. It does **not** protect a recording, screen share, or separate photographs
of both steps. Keep screen sharing and recording off during transfer.

New encrypted transfers authenticate the creation timestamp. The receiver
requires that timestamp to differ from its own clock by less than ten minutes
in either direction. Clock skew can reject a fresh transfer or extend its apparent
real-time lifetime. Legacy imports instead check an unauthenticated payload
timestamp and do not provide the encrypted format’s security guarantees. These
client-side time checks do not prevent offline decryption after both factors
have been captured.

## Questions?

For privacy questions, contact: [hello@justspeaktoit.com](mailto:hello@justspeaktoit.com)

---

*Last updated: November 2026*

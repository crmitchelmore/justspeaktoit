# Azure Speech in Just Speak to It

Azure uses the existing `azure.speech.apiKey` Keychain entry (`key:region`).
No additional paid subscription, credit purchase or automatic top-up is enabled
by this integration. Access to a model depends on the resource's tier and region.

## Quick setup

The user-facing guide is published at
[justspeaktoit `/mai`](https://just-speak-to-it.thinkplay.chatgpt.site/mai)
(`landing-page/mai.html`). Select an Azure model to find **How to set up Azure
and MAI** in the picker on macOS, iOS and Android, or below the resource
endpoint on Linux. On Windows, open **Transcription → Azure Speech resource…**.
Both desktop buttons open the fixed guide address from `AzureSpeechSetupGuide`
in SpeakCore without applying or sharing the endpoint. Keep the page and this
section consistent.

- **API key (every platform):** save `KEY:region` in **API Keys → Azure Speech
  API Key**, add the resource endpoint for live input, then choose an Azure model
  under Remote → Batch or Remote → Streaming. See [Settings](#settings).
- **No resource keys (Mac only in the app):** run the
  [local Entra proxy](#local-entra-proxy-batchlive-transcription-and-tts) with
  `az login` and **Cognitive Services Speech User** (or **Cognitive Services
  User**) on the resource, set the endpoint to `http://127.0.0.1:8765`, and save
  `local-proxy/` plus the token file's contents as the key.

The proxy is not bundled with the app. The guide downloads it from a pinned
commit and checks its hash. `landing-page/build.test.js` fails when the script
changes without a new hash, and, where the pinned commit is available (full
clones such as `scripts/pre-pr`), when that commit's script differs from the
hash. Bump both values here and in `landing-page/mai.html`:

```bash
curl -fsSL -o ~/.justspeaktoit/azure-speech-proxy.py \
  https://raw.githubusercontent.com/crmitchelmore/justspeaktoit/e07701b1e1a229c65acd0bf158e1cc542caef191/scripts/azure-speech-proxy.py \
  && echo "2cc07b9164e540c62f738679c93cf00cd22e709089b25f08b14c36d373b03136  $HOME/.justspeaktoit/azure-speech-proxy.py" | shasum -a 256 -c
```

Only start the downloaded proxy after this command succeeds.

The page also has a copyable prompt that lets a coding agent (Copilot, Claude
Code or Codex) do the sign-in, role check, download, hash check, start and
credential copy, with `YOUR_SUBSCRIPTION_ID`, `YOUR_RESOURCE_GROUP` and
`YOUR_RESOURCE` placeholders.

## Available paths

| Path | API | Platform |
| --- | --- | --- |
| Fast recorded-audio transcription | Speech `transcriptions:transcribe`, version `2025-10-15` | macOS, iOS, Windows, Linux and Android |
| MAI-Transcribe-2.5 (Preview) / 2 / 1.5 recorded audio | Same API, with the explicit enhanced-mode model | macOS, iOS, Windows, Linux and Android; resource access required |
| Azure Speech / MAI live input | Voice Live, version `2026-04-10`, pre-deployed `gpt-4.1` session | macOS, iOS and Windows; resource endpoint required |
| MAI-Transcribe-2-Streaming incremental input | Dedicated `/mai/v1/realtime?intent=transcription` API | macOS, iOS and Windows; deployment named `mai-transcribe-2-streaming` required |
| Azure neural voices, MAI-Voice-2.1 and MAI-Voice-2.1-Flash | Regional synthesis and voices-list APIs | macOS TTS only (not iOS); shared transport and MAI catalogue in SpeakCore |

The legacy MAI live selection uses Azure's `mai-transcribe` alias, currently
documented as MAI-Transcribe-2, and is labelled **Turn-based**. Its stable catalogue
identifier remains `azure/mai-transcribe-streaming` so existing saved selections
do not silently change models. **Azure MAI-Transcribe-2-Streaming (Preview)** is
the distinct incremental model, `mai-transcribe-2-streaming`; its API suffix is
preserved rather than stripped as a catalogue convention. Both use the existing
shared lifecycle and Azure credential/resource settings. The incremental route
uses the dedicated MAI Realtime API, not Voice Live: live testing showed that
Voice Live still withholds its deltas until a turn ends, even with the streaming
model selected and the newer `2026-07-15` API.
The dedicated route requires a deployment named `mai-transcribe-2-streaming`.
It configures a transcription-only session with turn detection and noise reduction
set to null before audio starts. Its finish drains audio, sends one commit and
requires both acknowledgement and a real `completed` transcript within five
seconds. A commit acknowledgement alone, including silence, cannot report success.
No post-audio configuration barrier is sent: MAI freezes its settings after audio starts.
Voice Live assistant responses are disabled; the client never sends
`response.create`. Live shutdown drains queued audio, commits remaining audio without changing VAD,
then awaits a server acknowledgement and transcription finals within a five-second
overall budget. Azure rejects disabling turn detection after a session has started.
Timeouts return the best available transcript with an error, not a fabricated final.
Leading audio is held in the shared `StreamingAudioPreroll` until Azure's first
`session.updated`, outbound audio waits in a queue bounded by frames and by five
seconds of PCM and is sent one message at a time (a stalled socket is reported as a
transport failure), and a stop that lands during the handshake waits the shared
`StreamingSessionReadiness` budget before committing.
A per-turn `input_audio_transcription.failed` event does not end the session; only a
recording in which every turn failed is reported as a transcription failure. Only an
empty-buffer answer to the client's own final commit is benign: any other server
error, including one that names the commit or the finalisation barrier, ends the
session as a failure.

### MAI model comparison

| Model | Configured in the app | Behaviour and trade-offs |
| --- | --- | --- |
| `mai-transcribe-2-streaming` | Remote → Streaming → Azure MAI-Transcribe-2-Streaming (Preview) | Dedicated Realtime API: incremental text while speaking; provisional text can revise. Requires a matching deployment. Published introductory audio rate is $0.54/hour through 2026. |
| `mai-transcribe` | Remote → Streaming → Azure MAI Transcribe (Turn-based, Preview) | Azure-selected alias, currently MAI-Transcribe-2. Phrase/turn-sized updates; alias can change with Azure updates. Existing selections keep this route. |
| `mai-transcribe-2` | Not separately pinned in Voice Live; MAI-Transcribe-2 is also available under Remote → Batch | Explicit Voice Live version has the same turn-based model as the current alias, not the dedicated streaming model. Recorded-audio mode waits for a whole-file result. |
| `MAI-Transcribe-2.5` | Batch only; choose **Azure MAI-Transcribe-2.5 (Preview)** | Opt-in public preview. Sends the explicit `enhancedMode.model` on the existing Fast Transcription endpoint. Saved batch selections and the dedicated streaming model are unchanged. |
| MAI-Transcribe-1.5 | Remote → Batch only | Previous-generation recorded-audio model, not an incremental live route. |
| MAI-Transcribe-1 | Not configured | Deprecated; no new integration. |

The Realtime API (`/mai/v1/realtime`), Speech SDK and Voice Live are integration
methods, not additional MAI model variants. The app uses the dedicated Realtime
API for genuine incremental MAI and Voice Live for the legacy alias and Azure
Speech. Both retain native transports, bounded lifecycle and local-proxy support.
No Speech SDK or new audio capture path is added.

Azure controls the delivery cadence. The app forwards deltas immediately and
also accepts MAI `intermediate` events as replacement provisional suffixes after
the accumulated deltas, without inserting spaces inside a provider's item.
A completion replaces that item's draft; late suffixes cannot revive completed
or failed items. Dedicated MAI does not wait for VAD or commit to display text.
The legacy Voice Live turn detector remains semantic VAD with 500 ms silence,
not a user-configurable delay or a first-text latency guarantee.

Availability is resource-specific. On 12 October 2026 the configured East US
resource rejected the dedicated model with `transcription_upstream_not_configured`
even though Microsoft's current region table lists East US. The app reports this
explicitly and never silently switches to the turn-based alias. A successful
local `/health` response does not prove streaming-model access.

This does not add a bring-your-own Azure OpenAI deployment. That requires its own
deployment endpoint and authentication contract; an ordinary OpenAI key is never
silently reused for Azure.

## Settings

1. Save the Azure Speech key and region in **API Keys → Azure Speech API Key**.
   This single card shares its credential between transcription and voice output. Existing key-only values
   retain their previous `eastus` fallback; explicit regions are recommended.
2. For Voice Live, paste the HTTPS resource origin from **Keys and Endpoint**
   into **Azure resource endpoint** (on Windows, **Transcription → Azure Speech resource…**).
   Only the documented Azure custom-resource hostnames are accepted. The endpoint is device-local configuration, not a secret.
3. Recorded audio uses the regional Speech endpoint if the resource field is empty.
4. Choose the Azure model under Remote → Batch or Remote → Streaming.
5. On macOS, voice output loads the resource's regional voice list. Conventional
   saved voice IDs are preserved; the original neural voice list remains an
   offline fallback.

Azure voice output (neural and MAI voices) is macOS only for now. iOS voice
output offers Deepgram, Soniox and OpenRouter: `VoiceOutputProvider` has no
Azure case and `VoiceOutputRouter` has no Azure route, so an Azure credential
on iOS serves transcription only. `VoiceOutputSettingsTests` pins this; adding
Azure to iOS needs a new provider, router path, settings and a device check.

### MAI voices

MAI-Voice-2.1 (highest fidelity) and MAI-Voice-2.1-Flash (low latency) were
released on 1 October 2026 and are in public preview on Azure Speech. They use
the same key, regional `cognitiveservices/v1` synthesis endpoint and SSML as
neural voices; the model is the voice-name suffix, for example
`en-US-Harper:MAI-Voice-2.1-Flash`. No new credential or endpoint is needed.

`AzureMAIVoiceCatalog` in SpeakCore is the one definition of the MAI models,
their published prices and eight curated English speakers (Harper, Olivia,
Grant and Ethan in en-US; Emily and Harry in en-GB; Isla in en-AU; Priya in
en-IN), each offered with both models. The macOS picker projects that catalogue.
Microsoft documents both models as globally accessible, with requests routed to
the regions that serve them, so the curated voices are offered even when a
regional voice list omits them. The resource's own list still supplies every
other MAI speaker and locale, and older MAI models it still serves
(MAI-Voice-2, MAI-Voice-1). Speakers such as Harper exist in many locales, so MAI
voices are named with their locale and model, for example
"Harper (en-US, MAI-Voice-2.1)". A saved MAI voice keeps that name offline,
including locales with a script or variant such as `zh-Hans-CN`. A curated
voice that the resource also lists keeps the catalogue's traits (accent,
multilingual, low latency).

Failed synthesis keeps Azure's own response text (whitespace collapsed, at most
300 characters plus an ellipsis, with an exact key echo removed). This diagnostic
can still contain user content and must not be logged. Only when that
text says the voice or model is unavailable does an MAI request report that the
resource cannot use MAI voices; a malformed request is reported as such. Region
coverage is still settling: Microsoft's MAI voice page lists 14 serving regions,
while the region table marks 9.

MAI voice output currently requires normal speed and pitch. Unsupported changes
produce an explicit message. MAI-Voice-2.1 is estimated at $22 and Flash at $15
per million characters; older MAI models have no published rate here and are
shown as unknown rather than using the conventional neural-voice price.
MAI-Transcribe-2.5 recorded audio is estimated at its $0.10 per hour public preview
rate. MAI-Transcribe-2 recorded audio is estimated at its $0.10 per hour launch price,
which Microsoft offers only until 31 December 2026. The pricing table is
maintained by hand: replace that rate when Microsoft publishes the standard
price. MP3 output requested through the M4A preference
is saved with an MP3 extension, matching Azure's actual response container.
Conventional voice prosody uses signed relative values (`+0%`, `+0st`);
Azure rejects the unsigned zero values previously sent by the app.

## Verification

### Local Entra proxy (batch/live transcription and TTS)

`scripts/azure-speech-proxy.py` is a dependency-free Python 3 bridge for
subscriptions that disable Azure resource keys. Sign in with `az login` and
grant the signed-in account **Cognitive Services Speech User** on the resource.
Dedicated MAI also accepts **Cognitive Services User** on its Foundry resource.
The proxy uses Azure CLI's Speech-scoped Entra token, caches it in memory and
refreshes it before expiry. It does not create an app registration, save an
Entra token or change subscription authentication policies.

Start it with an explicit subscription and custom resource endpoint:

```bash
python3 scripts/azure-speech-proxy.py \
  --subscription YOUR_SUBSCRIPTION_ID \
  --resource https://YOUR_RESOURCE.cognitiveservices.azure.com \
  --token-file /path/to/private-directory/azure-proxy-token \
  --port 8765
```

The parent directory must already exist. The token file is created with mode
`600` and reused on restart. It is a local client credential, **not an Azure API
key**. Keep it out of source control. Native clients send its value in
`Ocp-Apim-Subscription-Key` for HTTP or `api-key` for WebSocket upgrades; both
headers are consumed locally and never forwarded. Azure receives an Entra bearer
token and the fixed inference request, never the local token.
To keep working batch, TTS and Voice Live routes on one resource while MAI
incremental transcription uses another, add
`--mai-streaming-resource https://YOUR_STREAMING_RESOURCE.cognitiveservices.azure.com`.
This fixed, validated origin applies only to `/mai/v1/realtime`; it does not
replace the primary resource. Without it, the primary resource serves both APIs.
Deploy MAI-Transcribe-2-Streaming on the chosen resource with the exact deployment
name `mai-transcribe-2-streaming`. The endpoint and local credential stay unchanged.
Do not omit the local token: loopback alone does not prevent another
local process or a browser from attempting to spend your Azure quota.

This is a **trusted-machine development tool**, not a security boundary against
malicious local software. Plaintext loopback does not authenticate the server:
another process occupying the configured port could receive the local token and
recording. A health response checks compatibility, not server identity. Start the
intended proxy before configuring the app, keep the token private, and do not use
this transport on an untrusted/shared host. It never exposes an Entra token to the
app. Capture, resampling and local-model inference remain native and in-process;
only explicitly selected Azure cloud requests use this user-operated relay.

Only these native-client routes are accepted:

| Local route | Upstream route |
| --- | --- |
| `POST /cognitiveservices/v1` | `/tts/cognitiveservices/v1` |
| `GET /cognitiveservices/voices/list` | `/tts/cognitiveservices/voices/list` |
| `POST /speechtotext/transcriptions:transcribe?api-version=2025-10-15` | Same path and pinned API version |
| WebSocket `/voice-live/realtime?api-version=2026-04-10&model=gpt-4.1` | Same route on the resource's `.services.ai.azure.com` host |
| WebSocket `/mai/v1/realtime?intent=transcription` | Same route on the fixed MAI streaming resource's `.services.ai.azure.com` host |
| `GET /health` | Local readiness only; does not verify Azure model access |

Synthesis uses the existing Azure SSML body and `X-Microsoft-OutputFormat`
header. It supports the app's current MP3 and WAV formats. The server binds only
to `127.0.0.1`, requires the exact Host header and local token, rejects browser
requests, redirects, external SSML audio/lexicon references and arbitrary
forwarding targets, and bounds request size, response size and concurrency.
It never logs tokens, SSML or Azure response bodies. Errors are explicit;
expired sign-in requires `az login` again. All inference still uses the selected
corporate identity, subscription, permissions and applicable policies.

Recorded-audio transcription forwards the app's multipart WAV and definition
unchanged. The proxy accepts Fast Transcription, MAI-Transcribe-2.5, 2 and 1.5, optional
locales and phrase lists; uploaded WAV files only, never audio URLs. Multipart
uploads are limited to 32 MiB. Unsupported models, options and oversized uploads
are rejected explicitly. Azure error status codes are preserved for bad inputs,
authentication and rate limits without returning provider bodies that might
contain recordings or credentials.
Uploads have a 30-second total receive deadline; upstream response bodies have
a 180-second total deadline. Saturated admission returns HTTP 503. The app checks
the complete multipart size before constructing or sending an oversized upload.

Both streaming routes tunnel native WebSocket frames over certificate-validated
TLS to their fixed Foundry hosts. They preserve the shared client's readiness,
audio ordering and finalisation protocol, with text-only transcription and no
assistant responses. The tunnel has a 60-second idle limit, one-hour session
limit, 256 MiB upload limit and 64 MiB download limit; four concurrent HTTP/live
connections share the proxy's admission limit. A failed upgraded tunnel closes
with WebSocket error 1011 rather than returning an HTTP-shaped success.

**The following in-app setup is macOS-only and requires a build containing both
loopback endpoint support and proxy-aware credential validation.** iOS still
validates its Azure credential through the regional TTS API and does not support
this proxy-saving flow. An iOS loopback address also refers to the iOS device,
not a proxy running on a Mac.

1. Set **Azure resource endpoint** to `http://127.0.0.1:8765`.
2. In **API Keys → Azure Speech API Key**, save `local-proxy/` followed by the value
   of the private token file. This is the local proxy credential, not an Entra
   token or Azure key; the existing Azure credential slot is used. It replaces
   that build's Azure credential, so retain your direct Azure key separately if
   you plan to switch back. Save the endpoint before validating the token.
   Both saving and **Check Validity** use the local `/health` route for proxy
   credentials, never the regional TTS route. A successful save confirms local
   proxy compatibility for transcription only, not Azure model access or TTS support.
3. Select **Remote → Batch → Azure MAI-Transcribe-2**, or Azure Fast
   Transcription, for recorded audio. For live transcription select
   **Remote → Streaming → Azure MAI-Transcribe-2-Streaming (Preview)** when the
   resource supports it, **Azure MAI Transcribe (Turn-based, Preview)** for the
   legacy route, or Azure Speech.

Only the literal IPv4 loopback origin with an explicit port is allowed; enter
`127.0.0.1`, not `localhost`, a LAN address, a path or a query. The shared transcription
clients require the `local-proxy/` credential prefix before sending anything to
loopback and strip it from the local request header. An ordinary Azure key is
never sent to the proxy, and a proxy credential is never sent to Azure.
Direct Azure HTTPS endpoint validation is unchanged. Direct TTS still rejects
proxy credentials; the app's TTS settings do not route through this endpoint.

The local credential health check accepts at most 4,096 response bytes and has
a ten-second total deadline, including an incomplete response body. It cancels
oversized or overdue exchanges and refuses redirects. A successful health check
verifies the local proxy's compatibility, not Azure sign-in or model access.

**Alpha builds predating loopback support reject these endpoints; use a compatible
build. The dedicated incremental model also requires its new catalogue/API
implementation.** No installed app or saved
credentials are modified by running the script. Voice output in the app still
uses its regional endpoint; the proxy's TTS routes remain usable by standalone
native clients. This proxy tunnels both Voice Live and the dedicated
`/mai/v1/realtime` API with their distinct session and completion contracts.
No TLS interception, Entra app registration or API-key policy exemption is needed.

Run the offline proxy checks with:

```bash
python3 -m unittest discover -s scripts/tests -p 'test_azure_speech_proxy.py' -v
```

`AzureLocalProxyTests` runs the actual shared batch client against a stub to
check credential isolation and multipart model selection. Its opt-in live test
uses `JSTI_AZURE_PROXY_TOKEN_FILE`, `JSTI_AZURE_TEST_ENDPOINT` and
`JSTI_AZURE_TEST_WAV` (a synthetic canonical 16 kHz PCM16 mono WAV containing
"the quick brown fox jumps over the lazy dog"). With those explicitly configured,
run `SPEAK_PORTABLE_CORE=1 swift test --filter AzureLocalProxyTests`; otherwise
the batch check is skipped and CI never reads credentials or spends Azure quota.
Set `JSTI_AZURE_PROXY_STREAMING=1` as well to opt into the real shared Voice Live
client check. It sends the synthetic fixture in paced 100 ms PCM chunks, requires
live Azure Speech text before stopping and the full expected final phrase without
errors for both `mai-transcribe` and `azure-speech`. The legacy MAI alias is
turn-based: its first-text timing is deliberately not an incremental guarantee.
For genuine incremental MAI acceptance, instead set
`JSTI_AZURE_PROXY_MAI_STREAMING=1`, use a canonical **24 kHz** PCM16 mono synthetic
WAV containing at least six seconds of continuous speech, and run
`swift test --filter testConfiguredProxy_dedicatedMAIEmitsTextDuringContinuousSpeech`.
This check requires text before all speech is sent, at least 500 ms before the
fixture ends, multiple display updates and the expected complete final phrase.
It adds no trailing silence and never treats text arriving only after Stop as
incremental success.
On 12 October 2026, the dedicated Realtime deployment in Sweden Central passed
that check through the compiled shared client and split-resource loopback proxy:
first text arrived 0.31 seconds into 9.29 seconds of continuous synthetic speech,
with 55 display updates and the complete expected final phrase. Direct wire
inspection observed replacement `intermediate` events before speech ended.
The same model through Voice Live `2026-07-15` emitted its deltas only after
`speech_stopped` and the turn commit. The installed Alpha app was not replaced;
these receipts establish the new source and proxy route, not installed-app
microphone acceptance.
The current East US legacy MAI smoke check remains intermittent: a later run
exceeded the unchanged five-second finish budget, while Azure Speech live and
recorded-audio checks passed. A direct legacy Voice Live control also received
the turn commit but no transcription within its observation deadline.
This separate limitation is tracked in [#1201](https://github.com/crmitchelmore/justspeaktoit/issues/1201);
it is not hidden by a timeout increase or a silent move to the dedicated model.
Preserve `Package.resolved` when switching to the dependency-free portable graph.

On 7 October 2026, the loopback proxy returned HTTP 200 and valid WAV and MP3
audio for both `en-US-Harper:MAI-Voice-2.1` and
`en-US-Harper:MAI-Voice-2.1-Flash`, using a fixed synthetic phrase. Voice listing
returned 958 entries. Incorrect local tokens returned 401 and browser-origin
requests returned 403. These receipts verify native HTTP requests through the
proxy, not integration with the installed app.

The upgraded proxy also transcribed a synthetic "the quick brown fox jumps over
the lazy dog" recording through Fast Transcription, MAI-Transcribe-2 and
MAI-Transcribe-1.5, each returning HTTP 200 and the complete expected phrase.
The compiled shared `AzureBatchTranscriptionClient` separately passed the
opt-in loopback test with Fast Transcription and MAI-Transcribe-2. The macOS app
compiled with the endpoint/credential changes; the installed Alpha application
was not replaced or configured by these checks.

The streaming proxy then passed the compiled shared `AzureVoiceLiveClient` check
for both `mai-transcribe` and `azure-speech` on the same Entra-authenticated
resource. Both produced live text before finalisation and retained the complete
synthetic phrase through stop, without client errors. Fast and MAI-Transcribe-2
batch requests passed again on the upgraded server. These are real client/proxy
receipts, not installed-Alpha microphone acceptance or proof of the dedicated
MAI-Transcribe-2-Streaming API.

Contract tests cover endpoint validation, secret-free URLs, multipart model
selection, timing conversion, empty input, SSML escaping, MAI voice identity,
streaming transcript ordering/deduplication and shared routing/credentials.

`AzureSpeechIntegrationTests` is opt-in and compiled only with the
`JSTI_AZURE_INTEGRATION` condition, so ordinary runs don't list or skip it.
Supply `JSTI_AZURE_TEST_CREDENTIAL` and `JSTI_AZURE_TEST_WAV` only in the test
process environment, then run
`swift test -Xswiftc -DJSTI_AZURE_INTEGRATION --filter AzureSpeechIntegrationTests`.
CI does not read Keychain or spend provider credits. Use synthetic audio, never
personal recordings.

The September 2026 UK South account probe returned a successful Fast Transcription
result. The compiled shared client also transcribed the fixture, and existing
Sonia neural synthesis returned valid WAV audio after the prosody correction.
The resource voice list contained 556 voices and no MAI voices. An explicit MAI-2
file request returned HTTP 400 (`Enhanced mode with model is currently not supported yet`).
This is an access/region limitation, not evidence of successful MAI inference.
The original UK South resource remains unchanged. No region/tier upgrade was performed.

On 10 September, the existing East US Foundry resource on the trial subscription
passed compiled Fast Transcription, MAI-Transcribe-2 and 1.5, neural WAV synthesis
and MAI-Voice-2 WAV synthesis checks. Azure Speech and MAI live input both returned
the expected synthetic phrase, including its trailing words after finalisation.
The portal reported GBP 143.42 trial credit remaining before these tests.
The trial exposed `turn_detection_type_change_not_allowed` during shutdown;
finalisation now retains VAD and waits for the commit/configuration acknowledgement
and pending transcription finals. All five opt-in tests pass on the corrected client.
These are compiled-client checks; installed-app microphone routing and iOS device
acceptance remain separate release gates. The live-input receipts predate the
shared portable Voice Live client that macOS, iOS and Windows now use; its newer
Entra/loopback receipt is recorded above.

For extended tests, set `JSTI_AZURE_TEST_EXTENDED=1`, the custom resource origin
in `JSTI_AZURE_TEST_ENDPOINT`, and a mono signed 16-bit little-endian 24kHz PCM
fixture in `JSTI_AZURE_TEST_PCM`, in addition to the credential and WAV above.
The synthetic WAV and PCM must say "the quick brown fox". Extended tests are
skipped without explicit configuration and never obtain credentials themselves.

## Official contracts

- [Fast transcription SDK and regional endpoint](https://learn.microsoft.com/en-us/dotnet/api/overview/azure/ai.speech.transcription-readme?view=azure-dotnet)
- [MAI transcription](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/mai-transcribe)
- [Voice Live authentication, events and input transcription](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/voice-live-how-to)
- [MAI voice names and synthesis](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/mai-voices)
- [MAI-Voice-2.1 and Flash launch and pricing](https://microsoft.ai/news/our-first-streaming-transcription-model)
- [MAI-Transcribe-2 launch pricing](https://microsoft.ai/news/mai-transcribe-2)
- [Speech regions, including MAI voices and MAI-Transcribe](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/regions)

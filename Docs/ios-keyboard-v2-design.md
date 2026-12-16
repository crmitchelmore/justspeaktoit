# iOS Keyboard v2: In-Keyboard Dictation Design

## Private owner Alpha on iOS 26 or later

The [automatic owner-only release](ios-testflight-release.md) can include
`IOS_KEYBOARD_WEB_CAPTURE`. This is a separate build from the native
`AVAudioEngine` experiment. The release worker verifies the owner manifest,
the matching source and the signed extension. Other builds use the handoff
described below. Apple does not document an extension microphone entitlement
for third-party keyboards. [Hex's implementation](https://github.com/anomalyco/hex/blob/dev/ios/docs/dictation.md)
informed this experiment. Success on a particular iPhone and future OS
compatibility require [device checks](ios-keyboard-mvp-verification.md).

| Situation | What happens |
| --- | --- |
| Secure field, missing Full Access or missing App Group | No local recording starts. |
| Active session or pending app request | Keep the app recording and its original model and destination. |
| Apple Speech only or a compatible Apple streaming selection | Check the installed language, display live text for up to two minutes and insert only the final text. |
| Downloaded Parakeet TDT v2 or v3 | Apple Speech supplies the live preview while the keyboard prepares TDT. On Stop, TDT provides the final when ready. The label identifies the engine that produced the text. |
| Parakeet Realtime | The app retains Realtime. Without a session the keyboard uses the English TDT v2 download for final text, or Apple Speech alone if TDT v2 is missing. |
| Polish enabled | Keep the session unless the user explicitly allows skipping polish for session-free dictation. |
| Cohere, WhisperKit or cloud | Start a session to run the chosen model and preserve its mode. Apple Speech only is a separate user choice. |

The keyboard records the same samples into a temporary file for TDT and sends them to Apple's installed speech recognizer. It never inserts the live hypothesis. If the file, Neural Engine, load budget or final inference fails, use the completed Apple transcript. Parakeet records until Stop, including when no Apple preview is available. Takes longer than the 15-second decoder window use FluidAudio’s disk-backed processing. The post-stop timeout grows with the amount of audio. Apple-only takes retain a two-minute limit. When neither can run, offer the app session.

The local WebKit page opens only on a mic gesture. It has no network
connections and receives no keyboard document text. Only the page’s own
main frame may request audio during the active take. Dismissal, permission
loss, a target change and cancellation tear down capture. The keyboard
removes its temporary Parakeet audio after use. Local takes do not go to app
History. Use a session for History, longer recordings or app-side processing.

## Standard handoff builds

`KeyboardCapturePlanner` requires Full Access and a shared container. With the
shipping direct-capture policy disabled it selects handoff before inspecting
microphone permission, Speech permission, or recognizer availability.

| Condition | Shipping result |
| --- | --- |
| No Full Access or no App Group container | **Blocked** — show setup guidance and do not create a handoff request |
| Full Access and container available | **Handoff** — use the containing app's Instant Dictation session |

The reusable iOS release worker receives one immutable `manifest` input. That
manifest selects the train identity; the worker fixes keyboard inclusion on and
direct capture off. Development generation has independent flags, but generating
another shape does not authorise a release-policy change.

The train-specific identities come from
`Sources/SpeakCore/Resources/ReleaseTrains.json`:

| Train | App | Keyboard | App Group |
| --- | --- | --- | --- |
| Alpha | `com.justspeaktoit.ios.alpha` | `com.justspeaktoit.ios.alpha.keyboard` | `group.com.justspeaktoit.ios.alpha` |
| Stable | `com.justspeaktoit.ios` | `com.justspeaktoit.ios.keyboard` | `group.com.justspeaktoit.ios` |

TestFlight distribution is Alpha-only under the current release-train policy.
Stable candidates use the separate approval and App Store release gates in
[Alpha and Stable release trains](alpha-stable-release-trains.md).

## Why the keyboard hands off

Keyboard v1 (PRs #567–#569) built around an app-owned recorder:

1. The containing app keeps an `AVAudioEngine` Instant Dictation session ready.
2. The keyboard writes a nonce-scoped command into the train's App Group.
3. The app records and transcribes with the selected app profile.
4. The app writes the matching result back, and the keyboard inserts it once.

This architecture has known costs: Full Access and initial setup are required;
the ready session shows the microphone indicator; force quit, restart, or audio
interruption can require reconnecting the app; and the heartbeat, request expiry,
and notification transport introduce states that the UI must explain truthfully.
Those costs are accepted for the supported keyboard because microphone capture
belongs to the containing app.

Issue #991 records that the attempted replacement premise did not hold: its
physical investigation found the custom keyboard could not activate the
microphone and received runtime error 561145187. Repository inspection here does
not independently reproduce that device result. The shipping decision treats the
recorded finding as the current platform evidence and does not present direct
capture as a pending rollout step.

## Shipping handoff

`KeyboardHandoffController` in the extension and
`KeyboardInstantDictationCoordinator` in the app implement the supported path.
Every request snapshots its chosen app profile, language, transcription model,
and post-processing selection. The app either executes that snapshot or returns
`profileUnavailable`; it does not silently substitute another model.

The app also publishes whether the Model profile can run (its route exists on
iOS and its provider key is stored and readable) with the profile catalogue,
using the shared `TranscriptionModelAvailability` rule in SpeakCore. The
profile menu keeps an unavailable profile selectable but marks it with a
warning and a note such as "Unavailable: Azure Speech API key not set", which
the chip and VoiceOver also read. The app republishes when keys change, and
still re-checks at start, so the published flag is advice and never a gate.
In-app, Shortcut and Action Button recordings follow the same rule: an
unavailable selected model refuses to start with a message naming the model
and the reason, rather than recording with Apple speech. Only the documented
offline fallback (#999) changes the model, and it says so and tags History.

The transport uses nonce-scoped App Group records. Requests live for 180 seconds, ordinary transcription for 90 seconds and results for 60 seconds. Downloaded batch transcription gets the 300-second batch budget, 15 seconds for saving and 120 seconds for optional polish. A stale, expired, or
cancelled result cannot land in a later request or a different target. Interim
text may appear in the keyboard strip, while the completed transcript is inserted
once through the document proxy.

When the keyboard is used in another app, the containing app is in the
background. iOS lets a background app keep recording but not start recording
(`cannotStartRecording`, `'!rec'`), so a background hand-off keeps the readiness
engine running and the audio session active through the dictation, and uses the
same mixable category readiness holds. Only a foreground hand-off hands the
engine over. Start failures are classified by
`KeyboardHandoffStartDiagnosis` and logged with the stage and decoded audio
code; none of them blames the microphone permission (issue #1469).

The App Group also carries language selection and a schema-versioned, non-secret
profile projection. It never carries audio, credentials, custom prompts, or
surrounding host text. Credentials remain in the containing app's Keychain.

### Profile and language controls

`KeyboardDictationPreferencesStore` mirrors the spoken-language preference and a
ring of recent languages. `KeyboardDictationProfileCatalog` defines the profile
choices the app publishes to the keyboard. With direct capture disabled, planner
selection remains handoff: labels and available choices must reflect the
published capability snapshot and the app model that will execute the request.
`Model` uses the app selection, and `Apple` chooses Apple Speech without polish. On-device labels describe where audio is transcribed. The microphone still belongs to the containing app. A session that is restoring audio shows Reconnecting without requesting setup again.

### Surface

The compact keyboard is about 170 points high in portrait on iPhone:

- **Strip:** interim transcript while dictating; state or setup copy otherwise;
  inline Cancel during a request.
- **Control row:** globe (when required) · language chip · profile chip · mic/stop
  · delete · return. Each control keeps a 44-point touch target. There is no
  QWERTY layer; the globe key returns to a system keyboard for typing.

Full Access is a hard requirement because it gates the shared App Group
container. Without it, the keyboard shows the blocked state and may write only
the observation record used by the setup screen; it creates no request,
transcript, or audio.

## Retained native direct-capture experiment

The direct implementation remains behind `IOS_KEYBOARD_DIRECT_CAPTURE`, and CI
compiles that flagged shape to prevent source rot. In the shipping shape,
`KeyboardDictationEngine` compiles as a stub that reports permissions denied and
refuses to start. Compilation proves only that the guarded code builds; it does
not prove microphone access in a keyboard extension.

Historically, the experiment combined `AVAudioEngine`, Apple Speech, the
`KeyboardDictationMachine` state machine, and stable-prefix/tail replacement in
the host document. Its permission, on-device recognition, interruption, memory,
and host-edit behavior is retained as design evidence, not as supported product
behavior or a release roadmap.

Any reconsideration requires all of the following before a rollout proposal:

1. new, supported platform evidence that keyboard-extension microphone capture
   is available;
2. a separately scoped implementation review if platform behavior requires code
   changes;
3. dedicated physical-device qualification of permissions, transcription,
   editing safety, interruptions, accessibility, and memory; and
4. explicit release approval for a policy change.

Until then, permission denial or direct-engine branches describe a compatibility
experiment. They are not a fallback tier exercised by shipping builds.

## Privacy and review posture

- The containing app owns recording and indicates when its Instant Dictation
  microphone session is ready. The keyboard extension does not request microphone
  or Speech permission in the shipping build.
- The keyboard reads bounded context around the cursor only to protect insertion
  and replacement anchors. It does not persist or transmit that host context.
- The App Group contains short-lived handoff records, language selection, and the
  non-secret profile projection. It contains no audio, credentials, custom
  prompts, or surrounding text.
- Direct-capture builds add microphone and speech-recognition usage strings to
  the extension Info.plist. Handoff builds omit them.

## Open shipping risks and physical gates

1. **Readiness and recovery:** after force quit, restart, or audio interruption,
   the keyboard must leave the host unchanged and show actionable reconnect copy.
2. **Result targeting:** nonce, expiry, target changes, cursor movement, and host
   edits must never cause duplicate insertion or mutation in the wrong field.
3. **Host restrictions:** secure fields, phone pads, and apps that prohibit custom
   keyboards must continue to use the system keyboard.
4. **Accessibility and layout:** VoiceOver labels, 44-point touch targets,
   Accessibility text sizes, and iPhone/iPad layouts need physical verification.
5. **Memory:** record a two-minute handoff observation with measured resident and
   peak memory and no jetsam. The project's below-60-MB target is a qualification
   target, not a claimed Apple limit.

Static source review cannot satisfy these gates. Record the exact manifest,
source, train, signed build, device/OS, host/version, tester, and PASS/FAIL/PENDING
evidence described in the verification runbook.

## Backup typing on iPhone and iPhone Duo

Alpha 205 placed the spacebar's expanding frame outside its SwiftUI button. In an independent UIKit text field, tapping the left end of the visible bar inserted nothing, while tapping the caption inserted a space. Typing now uses native UIKit buttons whose bounds cover the visible key. A press changes the cap color immediately and the color fades on release. Shift applies to the next letter. Numbers and punctuation have separate pages. Delete repeats while held. Wide layouts separate the two letter groups according to the actual keyboard width, so folding or resizing can reuse the same extension. The text path calls the current host document proxy directly and runs with Full Access off.

We compared four source trees on December 6, 2026. None provided evidence that its exact pinned revision had been tested on an iPhone Duo. Verify compact and expanded widths on each candidate and test a fold on hardware.

| Source | Release and dependencies | Decision for JSTI |
|---|---|---|
| [Ortholinear, 4751425](https://github.com/IgorVaryvoda/Ortholinear/tree/47514252fc6ed44cdc9b30a9bea86f1b0f501106) | MIT, November 2026. Apple lists [0.7.1](https://apps.apple.com/us/app/ortholinear-keyboard/id6808996711). Its iOS 17 UIKit extension works offline without Full Access. The code has no third-party runtime dependencies. Its dictionaries have separate licenses. | Adapt the pressed-cap feedback and reuse the small delete-repeat timing component. JSTI retains staggered English QWERTY and its own dictation controls. The MIT notice ships in the extension. No dictionaries, suggestion engine or purchase code are included. |
| [OpenKeyboardKit, fa4ea4a](https://github.com/valomedia/OpenKeyboardKit/tree/fa4ea4a3c83c824462f4723025da255355b3f037) | MIT fork, November 2026, iOS 15+. Its plain keyboard style specifically addresses touch-through backgrounds. The Swift package references GestureButton, EmojiKit and a lint plugin. The fork documents limited maintenance. We found no tagged fork release or pinned App Store binary. | Relevant hit-target precedent. The native key needs none of the package dependencies or proprietary upstream functionality. |
| [NiftyKey, 5a50d6e](https://github.com/mjlabe/niftykey/tree/5a50d6ee4ea8f28596fa7e5bc361d83439022a81) | MIT, May 2026. Its SwiftUI iOS extension has distinct handling for spacebar cursor gestures, popup keys and haptics. Its keyboard core uses a local SharedModels package and its extension requests no Full Access. We found no tagged release or independently verified App Store build. | A useful English interaction reference. Swipe input, predictions and local learning add work outside backup typing. |
| [azooKey, 8632026](https://github.com/azooKey/azooKey/tree/86320268f3da4740978920d1b19f3a46cab89cce) | MIT app code, November 2026. The [Japanese App Store](https://apps.apple.com/jp/app/id1542709230) lists 3.1.2. Its qwerty space model emits one literal space, and its gesture recognizer distinguishes touch end from cancellation. Its iOS 17 keyboard package integrates a kana/kanji converter with model support. | A shipped reference for touch handling. No conversion code, models or language assets are imported. |

Two additional references informed the device checks. [JBoard](https://github.com/nkrsn/jboard/tree/70b9d5af92ca4a6846db8bae18834c4cb1e2c510) is an MIT UIKit prototype with key previews and ordinary input without Full Access. [iikb’s Duo capture script](https://github.com/AVGVSTVS96/iikb/blob/7510ab5f5df8e921f802aa0fb9c4f4de12d9b940/scripts/duoshots) reads the active display because the cover can remain the primary display when the device is open. Record both displays separately in the same external host. JSTI imports no code or assets from either project.

The installed extension was tested in a separate UIKit app with Full Access off on an iPhone 17 Pro simulator. Both ends of the spacebar inserted once. In the same draft, holding Q darkened the cap immediately, and releasing it inserted one letter. The physical iPhone and foldable checks belong to the private Alpha.

| Finger down | Finger released |
|---|---|
| ![Q darkens while the insertion point stays on an empty line](ios-keyboard-typing/press.png) | ![One q appears on the line and the cap returns to its resting color](ios-keyboard-typing/release.png) |

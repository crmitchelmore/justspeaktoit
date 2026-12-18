# iOS keyboard dictation

On the private owner Alpha, compatible iOS 26+ keyboards can use Apple Speech or Parakeet TDT without a session. Choose Settings › Recording & Shortcuts › Set Up Keyboard to change that preference. Tap Speak and wait for Listening. With Parakeet selected, Apple shows live words and Parakeet TDT supplies the final text when available. The keyboard names the actual final model, including when Apple finishes instead. For Realtime, download TDT v2 in Set Up Keyboard to enable the keyboard’s Parakeet pass. Session-free dictation inserts directly into the field and does not save to History.

Parakeet keeps recording until you stop or finish a part. It uses a temporary file to transcribe long takes in sections. Time alone never switches a Parakeet take to Apple Speech. Apple-only takes retain a two-minute limit.

## Editing and continuing

On the private owner Alpha, tap a live word to see replacements. Tap a replacement to use it, or tap the word again to position the cursor. Space and Delete edit the preview. With a word highlighted, Delete removes that word. Close the suggestions to go back to the end. Corrections are matched to the confirmed transcript before insertion. If recognition fails, the keyboard never submits the unconfirmed preview. You can also select a word in the host app after insertion to see local alternatives.

![A highlighted word and three replacement suggestions above the Space, Delete and Send controls](ios-keyboard-typing/live-edit.png)

The keyboard can offer the original recognition, similar words in the sentence, common English sound-alikes and spelling suggestions. Only the selected word goes to the device spell checker. These suggestions use no network service.

- **Stop** finishes the current take and inserts the result once.
- **Insert** finishes one part in an ordinary field and keeps listening. Use the app’s own control to send the message.
- **Send** appears in fields whose Return key is configured for sending. While recording, tapping it finishes the current part, inserts the result, and requests Return once for the entire message, including any text already in the field. The app decides whether that sends. If the field clears, listening continues. If it stays filled, check the message in the app before resuming. No further message is submitted automatically.

The microphone stays open at the boundary. While waiting for the previous result and the next recognizer, the keyboard holds up to eight seconds of new audio in memory. An interruption or full buffer stops continuation and discards that audio. Cancel, moving to another field or dismissing the keyboard ends the take. App sessions still use their own Stop and insert flow.

## Using an app session

Start a keyboard session in Just Speak. The app requests microphone permission and keeps its foreground-started input available for five minutes, with the system mic indicator visible. Only a tap on Speak in the keyboard starts a dictation. The app discards idle buffers. Opening the app after expiry or process death requires a fresh Start.

In a third-party field, the keyboard uses the App Group to reach the running app. Without a live session, Setup records a two-minute navigation request. Manually open Just Speak, confirm Start Keyboard Session, return to the field and tap Speak. Settings › Recording & Shortcuts › Set Up Keyboard also works after the navigation request expires. The extension can type, delete, return and switch input modes without Full Access.

## Audio and delivery

With recording sounds enabled, the app plays the start cue before admitting
input to the recorder. Wait for the sound to finish before speaking. Idle
readiness audio is still discarded. A cancelled or failed run has no stop cue.

The app starts the selected provider and lends it the running input engine behind the host app. The borrower leaves the owner's audio session active. A stale heartbeat expires after four seconds. The app checks the request on each heartbeat as well as after Darwin notifications. The Listening acknowledgement requires the backend to start and its input tap to observe a nonempty buffer.

If you switch fields while a dictation finishes, the keyboard shows the remaining
pickup time without the words. Return to the original field before expiry, or
choose **Keep in History** to release the pending result. An expired result is
no longer insertable, even if the countdown was still on screen.

The App Group carries the request ID, target document ID, profile, phase and final result. The keyboard claims a matching final before calling the text document proxy. A crash between claim and insertion leaves the transcript in app History for manual recovery. The OS provides no atomic transaction across these two operations. Permission prompts, provider credentials and audio belong to the app. There is no automatic keyboard launch of the app.

## What shipped in Alpha 204

The successful [archive and upload job](https://github.com/crmitchelmore/justspeaktoit/actions/runs/47519783175/job/145673432865) built 3.4.901 (1000.2.4) from `b65c5cee` with the Alpha WebKit experiment enabled. Its [handoff implementation](https://github.com/crmitchelmore/justspeaktoit/blob/b65c5ceeb6781077d9d752d8af0a35c436aec86f/Sources/SpeakiOS/Services/KeyboardHandoffRecording.swift#L148-L176) already lent the existing readiness engine when the app was backgrounded and readiness was running. Other states, including the transition through inactive, could pause readiness and start a separate engine. The borrower also configured the audio session before checking for a loan. Neither the installed build nor the path taken on the reporting phone has been verified.

[Dictus's audio design](https://github.com/getdictus/dictus-ios/blob/256a030d02d81a5fd34c3d489465b1f132dc3218/DEVELOPMENT_AUDIO.md) uses one app-owned engine across idle and recording. JSTI now requires an existing input lease for the keyboard request, confirms actual buffers before acknowledgement and retains its own provider selection. If the lease is lost in the background, the user can start a new bounded session in the app.

## Release-source comparison

| Reference | Shipped evidence | Design reviewed |
| --- | --- | --- |
| [Hex iOS, 7a3c4f9](https://github.com/anomalyco/hex/tree/7a3c4f99fc681e6113b767cc05d40f3008f231f3/ios) | [Internal Xcode Cloud beta](https://github.com/anomalyco/hex/releases/tag/ios-beta-7a3c4f99fc68) | Setup distinguishes keyboard presence, Full Access and model readiness. The current owner Alpha experiments with local WebKit capture and keeps explicit session setup for other routes. |
| [Dictus, 256a030](https://github.com/getdictus/dictus-ios/blob/256a030d02d81a5fd34c3d489465b1f132dc3218/DictusKeyboard/KeyboardState.swift) | [2.0.3 release](https://github.com/getdictus/dictus-ios/releases/tag/v2.0.3) | The app owns a unified audio engine. Session IDs, App Group state, Darwin wake-ups and input liveness reconcile lost notifications. A watchdog surfaces interruption. Delivery tracks previously handled results. Typing keys remain available. |
| [Muesli, d190d4a](https://github.com/Muesli-HQ/muesli-ios/blob/d190d4a33e85103814e0162342ba95127049cf01/Shared/SharedStore.swift) | [0.1.12 build 1 IPA and checksum](https://github.com/Muesli-HQ/muesli-ios/releases/tag/v0.1.12-build.1) | App-side keyboard sessions track microphone buffers and segment identity. Shared SQLite state pins commands and delivery acknowledgements to a request. The release also includes WebKit capture inside the extension. |

All three repositories declare MIT for their code. JSTI implements these ideas independently. No external code, artwork, models or training data are bundled. Distribution evidence does not establish hardware behavior on the owner's device. Apple's keyboard extension rules require a next-keyboard control, local functionality without Full Access and limits on app launching. Background audio must serve its declared purpose. [App Review Guidelines, 2.5.4 and 4.4.1](https://developer.apple.com/app-store/review/guidelines/)

## Delivery from outside the keyboard (issues #1002, #1003, #1005)

A dictation that did not start in the keyboard can still finish in the field.
Three App Group keys carry it, each with exactly one writing process, as with
the hand-off itself:

| Key | Writer | Contents |
|---|---|---|
| `keyboardDelivery.target.v1` | keyboard extension | which document is open, and for how long |
| `keyboardDelivery.offer.v1` | containing app | one completed transcript awaiting delivery |
| `keyboardDelivery.claim.v1` | keyboard extension | the offer it inserted or dismissed |

1. While it is on screen the keyboard advertises its current
   `documentIdentifier`. The advertisement lapses after 8 seconds unless it is
   refreshed, because `viewDidDisappear` is not guaranteed to run before the
   extension is suspended or killed. A secure field is never advertised.
2. A hardware trigger (Action Button, Siri, Shortcuts) checks the hand-off
   first. A keyboard-owned dictation that is recording, finishing or
   transcribing is **finished** by the press, so the transcript lands in the
   field the keyboard opened it for — instead of the old collision, where the
   press either refused with "already recording" or stopped into the hardware
   destination. A request that has not begun recording is left alone.
3. Every completed capture then leaves an offer. With a fresh target it is a
   `targetedInsert`, valid for 60 seconds and bound to that exact document; it
   auto-inserts there and **nowhere else** — a different field gets nothing,
   not even a chip. Otherwise it is a `latePickup`, valid for 10 minutes,
   offered as a one-tap chip in the keyboard strip. Watch imports publish one
   too.
4. `latePickup` auto-insertion is off by default and, when enabled, still
   requires the current document to be the exact one the capture started in.
   Nothing else ever inserts without a tap.
5. External offers insert before recording the claim. If the extension exits
   between those operations, the offer is retryable and can insert twice.
   Keyboard handoffs claim first to prevent duplicate insertion. If the extension
   exits before inserting, the saved transcript can be recovered from History.
6. After any insertion the keyboard calls `advanceToNextInputMode()` **only**
   when exactly two keyboards are enabled. iOS offers "next", never "previous",
   and with three or more that would land the user somewhere they did not
   choose. The setup screen shows the count and says why hand-back is off.

None of this changes where a transcript otherwise goes: the clipboard, the
History entry, and the Live Activity are untouched, so an expired or missed
offer costs the user nothing they had before. Everything here lives behind Full
Access — without it the App Group is unavailable, no target is advertised, no
offer is readable, and hardware triggers behave exactly as they do today.

## Both directions are pushed, not polled (issue #990)

There are two payload-free Darwin notifications, one per direction. Neither
carries data — Darwin notifications cannot — so both are only "look again,
now"; the command, the nonce, the phase and the text still cross in the App
Group and are still validated there.

| Notification | Posted by | On | Read by |
|---|---|---|---|
| `…keyboardHandoff.requestChanged` | keyboard extension | create, finish, cancel | the app's `KeyboardInstantDictationCoordinator` |
| `…keyboardHandoff.statusChanged` | containing app | every app-owned write: phase transition, interim update, new pickup offer | the keyboard's hand-off controller and delivery loop |

The keyboard used to learn about a phase change or a new interim only on its
next poll tick: 120 ms while a request was in flight, 500 ms otherwise. It now
reads the record the moment the app says it changed, and **polling stays purely
as a safety net at 500 ms** — one cadence, no in-flight tier. The tighter tier
existed only to shorten that wait, and cost the extension a wake-up eight times
a second inside a hard memory and CPU budget; a dropped notification now costs
at most one 500 ms tick instead of losing the update.

The app-side interim throttle is deliberately **unchanged at 120 ms**. It is
already faster than transcription providers emit partials, so tightening it
would double the extension wake-ups and the host-app text mutations without
producing an update there was anything new to show. Separately, an interim no
longer rewrites the status expiry on every tick: the rewrite is skipped while
more than two minutes of the three-minute lifetime remain, so a long dictation
still cannot time out mid-sentence but a burst of partials writes one key
instead of two.

## Words in the field while you speak (issue #1004)

With **Show words while you speak** on (the default), the keyboard streams each
interim into the host field as *marked* text — the provisional, underlined text
Apple dictation and CJK input methods use — via
`UITextDocumentProxy.setMarkedText(_:selectedRange:)`, and commits it with
`unmarkText()` when the transcript is final. The user sees words from the first
partial instead of a strip that fills while the field stays empty.

Marked text sits in the user's document, so the governing rule is that it is
never left behind. Every decision lives in `KeyboardMarkedTextSession`, a pure
value type in SpeakCore, and the extension is a thin `switch` over the actions
it returns — which is why the abandonment paths are proved by `swift test`
rather than argued about:

| Ending | Action |
|---|---|
| transcript is ready | `setMarkedText(final)` + `unmarkText()` — committed in place |
| cancelled, failed, timed out | `setMarkedText("")` + `unmarkText()` — removed |
| keyboard dismissed | same, on `deactivate()`, before the proxy callbacks are released |
| document changed | same, and streaming stops for the rest of the run |
| caret moved by the user | same, and streaming stops for the rest of the run |

Every one of those is idempotent, so a double dismissal, or a completed record
read again on the next tick, does nothing the second time. Once a session has
abandoned streaming it never resumes it: the run finishes with the ordinary
single insertion, which is exactly what #1030 guarantees still arrives after a
dismissal or a caret move. Exactly one of "finalise" and "plain insert" ever
happens for a given transcript, so the words can be neither doubled nor lost.

A **secure field is never marked into**, whatever the preference says — the
session is created disabled — matching the rule that a secure field is never a
delivery target either. A `setMarkedText` of the keyboard's own makes the host
report a selection change; at most one such echo is swallowed per write, so a
genuine caret move still abandons the stream, and a host that reports more than
one only makes the keyboard fall back to plain insertion. It cannot make it
insert in the wrong place.

What no host test can settle is how individual apps treat marked text. The
preference exists for that: with it off, behaviour is exactly what it was
before the feature — one insertion at the end.

## Why App Intents are not the primary cold-start route

`LiveActivityIntent` can force an interactive intent to execute in the app
process, and `AudioRecordingIntent` supplies the system recording policy. They
are valuable for Action Button, Control Center, and Live Activity controls.
However, ActivityKit can reject creation of a brand-new Live Activity when the
app is fully backgrounded, and a custom keyboard still cannot itself start an
`AVAudioSession`. A cold intent therefore cannot promise a no-switch start on
every OS state. Instant Dictation keeps the consented app-owned audio session
alive instead of pretending that limitation does not exist.

## Physical acceptance

Use the owner keyboard-session entry in [manual checks](manual-checks.yml). Verify an unsent draft in another app, a second warm run, interruption, a missing permission and recovery after process death. Check that Stop inserts once and retries never insert an old result. Include the exact installed build and host app with the outcome.


The owner device check uses the exact iOS version and build that Apple shows as available to the verified owner cohort. Record the installed TestFlight version and build with each fresh host observation and compare it with that receipt. The four keyboard checks in the QA catalogue use `testflight_build: "pending"` until an exact build is verified. A private Relay response can record this check without publishing the QA page. If the catalogue is used, set its four pins to the verified version and build before accepting those results. Saved answers and reports for a different build do not qualify.

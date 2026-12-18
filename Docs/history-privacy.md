# History disclosure review

Storing a field does not grant permission to share it. When adding or renaming
a stored property, update the matching rule **and** populate it in the synthetic
record. Review the four destinations independently. An empty key list means
that the source field contributes no value to that destination; a listed key
can be derived, conditional or redacted, not necessarily copied.

| Local shape | Executable rules and examples |
| --- | --- |
| `HistoryRecord` and Mac `ApplicationHistoryItem` | [Stored and encoded fields, sync, transfer and diagnostics](../Tests/SpeakAppTests/HistoryDisclosureTests.swift), [automation](../Tests/SpeakAppTests/AutomationTranscriptWaiterTests.swift) |
| `iOSHistoryItem` | [Native aliases, retained display record, local recording reference, sync and diagnostics](../Tests/SpeakiOSTests/IOSHistoryDisclosureTests.swift) |
| Windows and Linux `DesktopRecordingStore.Record` | [Nested archive, sync, diagnostics and automation](../Tests/SpeakDesktopHostTests/DesktopHistoryDisclosureTests.swift) |
| Android `HistoryEntry` | [History codec, sync, transfer and diagnostics](../android/app/src/test/java/com/justspeaktoit/android/history/HistoryDisclosureTest.kt) |

The tests compare stored properties with the rules independently of the JSON
encoder, so even a new optional property that is always `nil` needs review.
They cover the top-level native records, not every possible subfield of opaque
imported metadata. Add nested examples when a payload changes.

## What each destination receives

- **Sync** has [nine fields](../Tests/SpeakSyncTests/SyncRecordCodecTests.swift):
  identity, creation and update times, raw and processed text, one model,
  duration, word count and origin. Mac takes the first usage or falls back to
  the first model. The phone uses its own saved model and word count. Desktop
  prefers the transcription result's model. Android syncs completed, nonempty
  entries with UUIDs and splits original and edited text only after cleanup.
  Audio, paths, costs, failure details and request receipts are not sync fields.
- **Configuration transfer** separates History from recordings. `both` means
  metadata can accompany either selection, `historyOnly` excludes it from a
  recording-only value, `emptyArray` keeps the wire key but no elements, and
  `clearForAudio` keeps elements only with History. `never` excludes the local
  value, not necessarily a separately selected file: a recording can travel
  under an archive path without its original local URL. `redacted` requires
  an explicit expectation for the transformed value. History can include
  prompts, corrections and error messages that issue reports cannot. Android
  transfers the selected text, not the retained original after cleanup. The
  iOS settings transfer does not export native History rows.
- **Issue diagnostics** project catalogue-safe models, typed failures and
  relative timings where available. A failure can contribute a stage or a
  generic failure, never its message. A local diagnostic snapshot is not
  permission to copy host details. A user omission removes the section and
  zeroes its overflow count.
- **Desktop automation** can return selected text, model, duration, identity,
  creation time, word count and capture source. Metadata-only requests return
  identity, creation time, status, duration and model, not text or a word
  count. Mobile apps do not offer this desktop server. These contracts do not
  describe explicit share sheets, clipboard actions or audio sent to providers.

**Recording-only exports** must also strip `correctedText`, `livePolishResult`,
`lexiconSummary`, `lexiconDirectives` and `lexiconContextTags` from the embedded
`desktopHistory` object. These fields can contain words from the recording,
even after the main transcript has been removed. Full History exports keep
those fields. The same rule applies when a Mac re-exports desktop metadata
that arrived in an earlier transfer.

## Shared issue report examples

[The shared fixture](../Tests/Fixtures/privacy/issue-reports.json) contains
synthetic inputs and exact allowed JSON trees. [Swift](../Tests/SpeakCoreTests/IssueReportParityTests.swift)
and [Kotlin](../android/app/src/test/java/com/justspeaktoit/android/diagnostics/IssueReportParityTest.kt)
compare parsed values, including nested keys, array contents and truncation
counts, not serializer whitespace or object order. Android uses `android`
instead of `macOS` and has no timeline; the affected examples specify the
empty timeline and any different count. An Android legacy example uses
context-free facts because native Android rows always supply admission.
Overflow examples repeat observations to exercise the report limits, not to
suggest that one Android row normally records multiple requests.

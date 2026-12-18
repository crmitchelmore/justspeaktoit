import XCTest
@testable import SpeakCore

/// Announced shutdowns stay selectable and labelled until their day, then the
/// catalogue hides them. Saved selections move only to a verified equivalent;
/// otherwise requests fail with an actionable error until the user chooses.
final class ModelRetirementTests: XCTestCase {
    private let transcription = ModelRetirements.all.filter { $0.mode == .batch || $0.mode == .live }
    private let cleanup = ModelRetirements.all.filter { $0.mode == .postProcessing }
    private let beforeAll = ModelRetirement.utcDate("2026-11-01")!

    private func catalogue(for mode: ModelRetirement.Mode, at date: Date) -> [ModelCatalog.Option] {
        ModelCatalog.$evaluationDate.withValue(date) {
            mode == .live ? ModelCatalog.liveTranscription : ModelCatalog.batchTranscription
        }
    }

    private func normalized(_ id: String, mode: ModelRetirement.Mode, at date: Date) -> String {
        mode == .live
            ? ModelCatalog.normalizedLiveTranscriptionModel(id, at: date)
            : ModelCatalog.normalizedBatchTranscriptionModel(id, at: date)
    }

    func testSavedChoices_groupByDeadlineAndSuppressOnlyAutomaticMigrations() throws {
        let automatic = "openai/gpt-4o-transcribe"
        let deadline = try XCTUnwrap(ModelRetirements.retirement(for: automatic)?.shutdownDate)
        let manual = DictationProfile(name: "Notes", transcriptionModelID: " openai/whisper-1 ")
        let mismatched = DictationProfile(
            name: "Local", transcriptionModelID: automatic, transcriptionRouting: .localBatch
        )
        let groups = SavedModelShutdown.groups(
            transcription: automatic, profiles: [manual, mismatched],
            defaultVoice: "openai/alloy", favoriteVoices: ["openai/alloy", "openai/alloy"], at: beforeAll
        )
        XCTAssertEqual(groups.map { $0.first?.retirement.shutdownDay }, ["2027-01-06", "2027-02-26"])
        XCTAssertEqual(groups.map(\.count), [2, 2])
        XCTAssertEqual(groups.last?.last?.profileID, manual.id)
        let remaining = SavedModelShutdown.groups(transcription: automatic, profiles: [manual], at: deadline)
        XCTAssertEqual(remaining.flatMap { $0 }.map(\.profileID), [manual.id])
        XCTAssertTrue(SavedModelShutdown.groups(transcription: "custom/openai/whisper-1", at: deadline).isEmpty)
    }

    func testScheduledModels_stayKeptAndLabelledBeforeShutdown() {
        for retirement in transcription {
            let option = catalogue(for: retirement.mode, at: beforeAll).first { $0.id == retirement.id }
            XCTAssertNotNil(option, retirement.id)
            XCTAssertTrue(option?.description?.contains(retirement.notice) == true, retirement.id)
            XCTAssertEqual(normalized(retirement.id, mode: retirement.mode, at: beforeAll), retirement.id)
            XCTAssertEqual(
                normalized(retirement.id, mode: retirement.mode, at: retirement.shutdownDate.addingTimeInterval(-1)),
                retirement.id
            )
        }
    }

    func testShutDownModels_areHiddenAndMoveOnlyToAVerifiedEquivalent() {
        for retirement in transcription {
            let day = retirement.shutdownDate
            let current = Set(catalogue(for: retirement.mode, at: day).map(\.id))
            XCTAssertFalse(current.contains(retirement.id), retirement.id)
            guard let successor = retirement.successorID else { continue }
            XCTAssertTrue(current.contains(successor), retirement.id)
            XCTAssertNil(ModelRetirements.retirement(for: successor), "successor must not chain: \(successor)")
            XCTAssertEqual(normalized(retirement.id, mode: retirement.mode, at: day), successor)
            XCTAssertEqual(normalized(" \(retirement.id) ", mode: retirement.mode, at: day), successor)
            XCTAssertNoThrow(try ModelRetirements.ensureAvailable(successor, at: day))
        }
    }

    func testAutomaticMigrations_areExactlyTheVerifiedEquivalents() {
        let automatic = Dictionary(uniqueKeysWithValues: transcription.compactMap { retirement in
            retirement.successorID.map { (retirement.id, $0) }
        })
        XCTAssertEqual(automatic, [
            "openai/gpt-4o-transcribe": "openai/gpt-transcribe",
            "openai/gpt-4o-mini-transcribe": "openai/gpt-transcribe",
            "openai/gpt-4o-transcribe-streaming": "openai/gpt-live-transcribe-streaming",
            "openai/gpt-4o-mini-transcribe-streaming": "openai/gpt-live-transcribe-streaming"
        ])
    }

    /// Speaker labels, segment timestamps and Stable guarantees are kept as
    /// the user's saved intent: the selection survives, requests fail with an
    /// actionable error, and nothing silently switches model.
    func testLossyRetirements_keepSelectionAndFailWithActionableError() throws {
        for id in [
            "openai/whisper-1", "openai/gpt-4o-transcribe-diarize", "openai/gpt-audio",
            "mistral/voxtral-mini-latest", MistralVoxtralRealtime.liveCatalogID
        ] {
            let retirement = try XCTUnwrap(ModelRetirements.retirement(for: id))
            let day = retirement.shutdownDate
            XCTAssertNil(retirement.successorID, id)
            if let recommended = retirement.recommendedID {
                XCTAssertTrue(catalogue(for: retirement.mode, at: day).contains { $0.id == recommended },
                              "recommendation must be a real catalogue entry: \(id)")
            }
            XCTAssertEqual(normalized(id, mode: retirement.mode, at: day), id)
            XCTAssertNoThrow(try ModelRetirements.ensureAvailable(id, at: day.addingTimeInterval(-1)))
            XCTAssertThrowsError(try ModelRetirements.ensureAvailable(id, at: day)) { error in
                XCTAssertEqual(error as? ModelRetiredError, ModelRetiredError(retirement: retirement))
                XCTAssertTrue(error.localizedDescription.contains("Choose another model in Settings"), id)
            }
        }
    }

    func testAllOptions_followRetirementDateWithinOneProcess() {
        for retirement in transcription {
            let day = retirement.shutdownDate
            let before = ModelCatalog.allOptions(at: day.addingTimeInterval(-1)).first { $0.id == retirement.id }
            XCTAssertTrue(before?.description?.contains(retirement.notice) == true, retirement.id)
            XCTAssertFalse(ModelCatalog.allOptions(at: day).contains { $0.id == retirement.id }, retirement.id)
            XCTAssertTrue(
                ModelCatalog.allOptions(at: day.addingTimeInterval(-1)).contains { $0.id == retirement.id },
                "an earlier read must not freeze the filter: \(retirement.id)"
            )
        }
    }

    /// History and diagnostics name a persisted identifier, so a built-in model
    /// keeps its friendly name and built-in classification after its shutdown.
    func testPersistedRetiredIdentifiers_stillResolveAfterShutdown() throws {
        for retirement in transcription {
            let after = retirement.shutdownDate.addingTimeInterval(86_400)
            try ModelCatalog.$evaluationDate.withValue(after) {
                XCTAssertFalse(ModelCatalog.allOptions.contains { $0.id == retirement.id }, retirement.id)
                let scheduled = try XCTUnwrap(ModelCatalog.scheduledOptions.first { $0.id == retirement.id })
                // Exercise first access after shutdown even if another test already warmed the shared cache.
                let coldIndex = ModelCatalog.makeScheduledOptionsByID()
                XCTAssertEqual(coldIndex[retirement.id.lowercased()]?.displayName, scheduled.displayName)
                XCTAssertEqual(ModelCatalog.friendlyName(for: retirement.id), scheduled.displayName)
                let selection = RequestDiagnosticContext.ModelSelection.project(retirement.id)
                XCTAssertEqual(selection.classification, .builtIn, retirement.id)
                XCTAssertEqual(selection.identifier, retirement.id)
            }
        }
    }

    func testRetiringCleanupModels_areRemovedAndMoveImmediately() {
        // Superseded cleanup models leave the catalogue at once (CleanupModelRemovals),
        // so none waits for its shutdown day.
        XCTAssertTrue(cleanup.isEmpty)
        let today = Date()
        for (id, successor) in [
            "openai/gpt-5-mini": "openai/gpt-6-luna",
            "openai/gpt-5.4-nano": "openai/gpt-6-luna",
            "native/openai/gpt-5-mini": "native/openai/gpt-6-luna",
            "native/groq/llama-3.1-8b-instant": "native/groq/openai/gpt-oss-20b"
        ] {
            XCTAssertFalse(ModelCatalog.postProcessing.contains { $0.id == id }, id)
            XCTAssertEqual(ModelCatalog.normalizedPostProcessingModel(id, at: today), successor)
            XCTAssertNil(ModelRetirements.retirement(for: successor), "successor must not chain: \(successor)")
        }
        XCTAssertNil(ModelRetirements.retirement(for: ModelCatalog.defaultPostProcessingModel))
    }

    func testDiarizeRetirement_pointsAtSpeakerLabellingModels() throws {
        let diarize = try XCTUnwrap(ModelRetirements.retirement(for: "openai/gpt-4o-transcribe-diarize"))
        XCTAssertTrue(diarize.notice.contains("Choose Scribe v2, Soniox or Gemini 3.5 Transcribe"))
        XCTAssertNil(diarize.recommendedID, "No single replacement keeps OpenAI speaker labels")
    }

    func testBatchClients_refuseRetiredModelWithoutCallingTheProvider() async throws {
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("retired-\(UUID()).wav")
        try Data([0]).write(to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }
        let after = ModelRetirement.utcDate("2027-05-01")!
        let openAI = OpenAIBatchClient(session: .shared, keywords: [], now: { after })
        do {
            _ = try await openAI.transcribeFile(at: audio, apiKey: "k", model: "openai/whisper-1", language: nil)
            XCTFail("Expected ModelRetiredError")
        } catch { XCTAssertTrue(error is ModelRetiredError, "\(error)") }
        let neverStaged = SharedMultipartUploadStaging(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            securityPolicy: .init(
                prepareDirectory: { _, _ in XCTFail("Retired model reached upload staging") },
                createFile: { _, _ in XCTFail("Retired model reached upload staging"); return false }
            ))
        let mistral = MistralBatchClient(multipartStaging: neverStaged, keywords: [], now: { after })
        do {
            _ = try await mistral.transcribeFile(
                at: audio, apiKey: "k", model: "mistral/voxtral-mini-latest", language: nil)
            XCTFail("Expected ModelRetiredError")
        } catch { XCTAssertTrue(error is ModelRetiredError, "\(error)") }
    }

    func testSchedule_doesNotOverlapPermanentMigrations() {
        let ids = ModelRetirements.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertTrue(Set(ids).isDisjoint(with: ModelCatalog.batchTranscriptionSuccessors.keys))
        XCTAssertTrue(Set(ids).isDisjoint(with: ModelCatalog.liveTranscriptionSuccessors.keys))
        for retirement in ModelRetirements.all {
            XCTAssertEqual(ModelRetirements.retirement(for: retirement.id), retirement)
            XCTAssertNotEqual(retirement.shutdownDate, .distantFuture, "\(retirement.id): \(retirement.shutdownDay)")
            let justBefore = retirement.shutdownDate.addingTimeInterval(-1)
            XCTAssertFalse(ModelRetirements.isRetired(retirement.id, at: justBefore))
            XCTAssertTrue(ModelRetirements.isRetired(retirement.id, at: retirement.shutdownDate))
        }
    }

    func testShutdownDays_requireCanonicalGregorianDates() {
        XCTAssertNotNil(ModelRetirement.utcDate("2028-02-29"))
        for invalid in ["2027-02-29", "2027-04-31", "2027-13-01", "2027-1-01", "2027-01-1", "2027--01-01"] {
            XCTAssertNil(ModelRetirement.utcDate(invalid), invalid)
        }
    }

    func testCustomIdentifiers_areNeverMigratedBySchedule() {
        let far = ModelRetirement.utcDate("2030-01-01")!
        XCTAssertEqual(ModelCatalog.normalizedBatchTranscriptionModel("openai/custom-transcribe", at: far),
                       "openai/custom-transcribe")
        XCTAssertEqual(ModelCatalog.normalizedLiveTranscriptionModel("mistral/custom-streaming", at: far),
                       "mistral/custom-streaming")
    }

    func testOpenAISpeechModels_shareShutdownWithoutSameAPISuccessor() {
        for model in OpenAITTSModel.allCases {
            XCTAssertEqual(model.retirement?.shutdownDay, "2027-01-06", model.rawValue)
            XCTAssertNil(model.retirement?.successorID, model.rawValue)
            XCTAssertEqual(model.retirement?.recommendedID, OpenAIRealtimeSpeech.catalogID, model.rawValue)
        }
    }

    func testSpeechRequests_refuseShutDownModelBeforeBuildingARequest() throws {
        let before = ModelRetirement.utcDate("2027-01-05")!, after = ModelRetirement.utcDate("2027-01-06")!
        for model in OpenAITTSModel.allCases {
            let request = OpenAITTSRequest(model: model, voiceID: "openai/alloy", speed: 1, format: .wav)
            XCTAssertNoThrow(try OpenAITTSAPI.validate(text: "Hi", request: request, at: before))
            XCTAssertThrowsError(try OpenAITTSAPI.validate(text: "Hi", request: request, at: after)) {
                XCTAssertTrue($0 is ModelRetiredError, "\($0)")
            }
        }
    }

    func testNotice_usesLocaleIndependentDate() throws {
        let retirement = try XCTUnwrap(ModelRetirements.retirement(for: "openai/whisper-1"))
        XCTAssertTrue(retirement.notice.hasPrefix("Retiring 26 Feb 2027:"))
    }
}

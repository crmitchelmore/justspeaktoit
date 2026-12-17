import Foundation
import XCTest

@testable import SpeakCore

final class SpeakerDiarizationTests: XCTestCase {
    func testLabelledTranscript_numbersSpeakersByFirstAppearanceAndMergesTurns() {
        let text = SpeakerDiarization.labelledTranscript([
            .init(speaker: "B", text: "Hi"), .init(speaker: nil, text: "."), .init(speaker: "B", text: " All good?"),
            .init(speaker: "A", text: " Yes"), .init(speaker: "B", text: " Great")
        ])
        XCTAssertEqual(text, "Speaker 1: Hi. All good?\nSpeaker 2: Yes\nSpeaker 1: Great")
    }

    func testLabelledTranscript_keepsTextBeforeTheFirstSpeaker() {
        XCTAssertEqual(
            SpeakerDiarization.labelledTranscript([
                .init(speaker: nil, text: "Hi"), .init(speaker: "A", text: " there"), .init(speaker: "B", text: " yes")
            ]),
            "Speaker 1: Hi there\nSpeaker 2: yes")
    }

    func testLabelledTranscript_singleSpeakerStaysUnlabelled() {
        XCTAssertNil(SpeakerDiarization.labelledTranscript([
            .init(speaker: "0", text: "Just"), .init(speaker: "0", text: " me")
        ]))
    }

    func testShouldRequest_onlyForSystemAudioWhenEnabled() {
        XCTAssertTrue(SpeakerDiarization.shouldRequest(for: .system, enabled: true))
        XCTAssertTrue(SpeakerDiarization.shouldRequest(for: .both, enabled: true))
        XCTAssertFalse(SpeakerDiarization.shouldRequest(for: .mic, enabled: true))
        XCTAssertFalse(SpeakerDiarization.shouldRequest(for: nil, enabled: true))
        XCTAssertFalse(SpeakerDiarization.shouldRequest(for: .system, enabled: false))
    }

    func testEverySupportedBatchModelIsInTheCatalogue() {
        let batchIDs = Set(ModelCatalog.scheduledBatchTranscription.map(\.id))
        XCTAssertEqual(SpeakerDiarization.batchModelIDs.subtracting(batchIDs), [])
    }

    func testSpeechmatics_requestsAndLabelsSpeakersOnlyWhenAsked() throws {
        let model = "speechmatics/enhanced"
        let config = try SpeechmaticsBatchClient.configJSON(model: model, language: nil, diarize: true)
        XCTAssertTrue(config.contains(#""diarization":"speaker""#))
        let plain = try SpeechmaticsBatchClient.configJSON(model: model, language: nil, diarize: false)
        XCTAssertFalse(plain.contains("diarization"))

        let json = """
        {"job":{"duration":2},"results":[
          {"type":"word","start_time":0,"end_time":0.4,"alternatives":[{"content":"Hello","speaker":"S1"}]},
          {"type":"punctuation","attaches_to":"previous","alternatives":[{"content":".","speaker":"S1"}]},
          {"type":"word","start_time":0.5,"end_time":0.9,"alternatives":[{"content":"Hi","speaker":"S2"}]}]}
        """
        let labelled = try SpeechmaticsBatchClient.decodeTranscript(Data(json.utf8), model: "m", diarize: true)
        XCTAssertEqual(labelled.text, "Speaker 1: Hello.\nSpeaker 2: Hi")
        let unlabelled = try SpeechmaticsBatchClient.decodeTranscript(Data(json.utf8), model: "m", diarize: false)
        XCTAssertEqual(unlabelled.text, "Hello. Hi")
    }

    func testSpeechmatics_openingPunctuationStaysWithTheNextSpeaker() throws {
        let json = """
        {"results":[
          {"type":"word","alternatives":[{"content":"Hello","speaker":"S1"}]},
          {"type":"punctuation","attaches_to":"next","alternatives":[{"content":"(","speaker":"S2"}]},
          {"type":"word","alternatives":[{"content":"aside","speaker":"S2"}]},
          {"type":"punctuation","attaches_to":"previous","alternatives":[{"content":")","speaker":"S2"}]}]}
        """
        let result = try SpeechmaticsBatchClient.decodeTranscript(Data(json.utf8), model: "m", diarize: true)
        XCTAssertEqual(result.text, "Speaker 1: Hello\nSpeaker 2: (aside)")
    }

    func testGladia_requestsAndLabelsSpeakers() throws {
        XCTAssertEqual(GladiaBatchClient.requestBody(audioURL: "u", language: nil, diarize: true)["diarization"]
            as? Bool, true)
        XCTAssertNil(GladiaBatchClient.requestBody(audioURL: "u", language: nil, diarize: false)["diarization"])
        let json = """
        {"result":{"transcription":{"full_transcript":"Hello there. Hi.","utterances":[
          {"start":0,"end":1,"text":"Hello there.","speaker":0},{"start":1,"end":2,"text":"Hi.","speaker":1}]}}}
        """
        let result = try GladiaBatchClient.decodeTranscript(Data(json.utf8), diarize: true)
        XCTAssertEqual(result.text, "Speaker 1: Hello there.\nSpeaker 2: Hi.")
    }

    func testXAI_labelsDiarizedWords() throws {
        let json = """
        {"text":"Hello. Hi there.","words":[
          {"text":"Hello.","start":0,"end":0.4,"speaker":0},
          {"text":"Hi","start":0.8,"end":1,"speaker":1},{"text":"there.","start":1,"end":1.3,"speaker":1}]}
        """
        XCTAssertEqual(
            try XAIBatchTranscriptionClient.decode(Data(json.utf8), diarize: true).text,
            "Speaker 1: Hello.\nSpeaker 2: Hi there.")
        XCTAssertEqual(try XAIBatchTranscriptionClient.decode(Data(json.utf8), diarize: false).text, "Hello. Hi there.")
    }

    func testSpeakerTranscript_findsAndRenamesSpeakers() {
        let text = "Speaker 1: Hello.\nSpeaker 2: Hi.\nSpeaker 1: Bye."
        XCTAssertEqual(SpeakerTranscript.speakers(in: text), ["Speaker 1", "Speaker 2"])
        let renamed = SpeakerTranscript.renaming("Speaker 1", to: " Alice ", in: text)
        XCTAssertEqual(renamed, "Alice: Hello.\nSpeaker 2: Hi.\nAlice: Bye.")
        XCTAssertEqual(SpeakerTranscript.speakers(in: renamed), ["Alice", "Speaker 2"])
        XCTAssertEqual(SpeakerTranscript.renaming("Speaker 2", to: "Bad: name", in: text), text)
    }

    func testSpeakerTranscript_ignoresOrdinaryDictation() {
        XCTAssertEqual(SpeakerTranscript.speakers(in: "Note: buy milk"), [])
        XCTAssertEqual(Self.item(raw: "Note: buy milk\nReminder: buy eggs", polished: nil).transcriptSpeakers, [])
        XCTAssertEqual(SpeakerTranscript.speakers(in: "Note: buy milk\nand eggs"), [])
        XCTAssertEqual(SpeakerTranscript.speakers(in: "Speaker 1: only one\nSpeaker 1: voice"), [])
    }

    func testHistoryItem_speakersFallBackToTheRawTranscriptWhenCleanupDroppedThem() {
        let item = Self.item(raw: "Speaker 1: a\nSpeaker 2: b", polished: "A and b.")
        XCTAssertEqual(item.transcriptSpeakers, ["Speaker 1", "Speaker 2"])
    }

    func testHistoryItem_renamingSpeakerUpdatesBothTranscriptsAndKeepsSource() throws {
        var item = Self.item(raw: "Speaker 1: a\nSpeaker 2: b", polished: "Speaker 1: A.\nSpeaker 2: B.")
        item.captureSource = .both
        let renamed = try XCTUnwrap(item.renamingSpeaker("Speaker 2", to: SpeakerTranscript.youName))
        XCTAssertEqual(renamed.rawTranscription, "Speaker 1: a\nYou: b")
        XCTAssertEqual(renamed.postProcessedTranscription, "Speaker 1: A.\nYou: B.")
        XCTAssertEqual(renamed.captureSource, .both)
        XCTAssertEqual(renamed.id, item.id)
        XCTAssertEqual(renamed.transcriptSpeakers, ["Speaker 1", "You"])
        XCTAssertNil(renamed.renamingSpeaker("Speaker 9", to: "X"))
    }

    func testShouldRequest_forImportedFilesWhenEnabled() {
        XCTAssertTrue(SpeakerDiarization.shouldRequest(for: nil, importedFile: true, enabled: true))
        XCTAssertFalse(SpeakerDiarization.shouldRequest(for: nil, importedFile: true, enabled: false))
        XCTAssertFalse(SpeakerDiarization.shouldRequest(for: .mic, importedFile: false, enabled: true))
    }

    func testNamingCandidates_keepFullyNamedImportsAndYouButNotNotes() {
        let named = "Alice: hi\nBob: hello"
        XCTAssertEqual(SpeakerTranscript.namingCandidates(raw: named, polished: nil, knownMultiSpeaker: true),
                       ["Alice", "Bob"])
        XCTAssertEqual(SpeakerTranscript.namingCandidates(raw: named, polished: nil, knownMultiSpeaker: false), [])
        XCTAssertEqual(
            SpeakerTranscript.namingCandidates(raw: "You: hi\nBob: hello", polished: nil, knownMultiSpeaker: false),
            ["You", "Bob"]
        )
        let imported = ApplicationHistoryItem(
            modelsUsed: [], rawTranscription: named, postProcessedTranscription: nil, recordingDuration: 1,
            cost: nil, audioFileURL: nil, networkExchanges: [], events: [], phaseTimestamps: .init(),
            trigger: .init(gesture: .uiButton, hotKeyDescription: "", outputMethod: .none),
            personalCorrections: nil, errors: [], source: .importedFile
        )
        XCTAssertEqual(imported.transcriptSpeakers, ["Alice", "Bob"])
    }

    func testKeepingTurns_restoresDroppedLabelsAndRejectsMergedTurns() {
        let raw = "Speaker 1: hello there\nSpeaker 2: hi"
        XCTAssertEqual(SpeakerTranscript.keepingTurns(of: raw, in: "Speaker 1: Hello there.\nSpeaker 2: Hi."),
                       "Speaker 1: Hello there.\nSpeaker 2: Hi.")
        XCTAssertEqual(SpeakerTranscript.keepingTurns(of: raw, in: "Hello there.\nHi."),
                       "Speaker 1: Hello there.\nSpeaker 2: Hi.")
        XCTAssertEqual(SpeakerTranscript.keepingTurns(of: raw, in: "Hello there. Hi."), raw)
        XCTAssertEqual(SpeakerTranscript.keepingTurns(of: raw, in: "Speaker 2: Hi.\nSpeaker 1: Hello there."), raw)
        XCTAssertEqual(SpeakerTranscript.keepingTurns(of: raw, in: "Alice: Hello there.\nBob: Hi."), raw)
        XCTAssertEqual(SpeakerTranscript.keepingTurns(of: "just dictation", in: "Just dictation."), "Just dictation.")
    }

    func testCleanupUserMessage_asksToKeepTurnsOnlyForLabelledTranscripts() {
        XCTAssertTrue(TranscriptCleanupPolicy.userMessage(transcript: "Speaker 1: a\nSpeaker 2: b")
            .contains(TranscriptCleanupPolicy.speakerTurnsRule))
        XCTAssertFalse(TranscriptCleanupPolicy.userMessage(transcript: "plain words")
            .contains(TranscriptCleanupPolicy.speakerTurnsRule))
    }

    func testHistoryRecord_renamingSpeakerUpdatesBothTranscripts() throws {
        let record = HistoryRecord(
            rawTranscription: "Speaker 1: a\nSpeaker 2: b", postProcessedTranscription: "Speaker 1: A.\nSpeaker 2: B.",
            recordingDuration: 1, originPlatform: "ios"
        )
        XCTAssertEqual(record.transcriptSpeakers, ["Speaker 1", "Speaker 2"])
        let renamed = try XCTUnwrap(record.renamingSpeaker("Speaker 1", to: "Ana"))
        XCTAssertEqual(renamed.rawTranscription, "Ana: a\nSpeaker 2: b")
        XCTAssertEqual(renamed.postProcessedTranscription, "Ana: A.\nSpeaker 2: B.")
        XCTAssertEqual(renamed.id, record.id)
    }

    func testAzure_requestsAndLabelsSpeakersWithinItsLengthLimit() throws {
        let request = try AzureBatchTranscriptionClient.request(
            origin: URL(string: "https://demo.cognitiveservices.azure.com")!, key: "k", audio: Data([1]),
            model: AzureTranscriptionModels.fast, language: nil, keywords: [], diarize: true
        )
        let body = try XCTUnwrap(request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) })
        XCTAssertTrue(body.contains(#""diarization""#))
        SpeakerDiarization.$isRequested.withValue(true) {
            typealias Client = AzureBatchTranscriptionClient
            XCTAssertTrue(Client.diarizes(model: AzureTranscriptionModels.mai2, duration: 600))
            XCTAssertFalse(Client.diarizes(model: AzureTranscriptionModels.mai2, duration: 15_000))
            XCTAssertFalse(Client.diarizes(model: AzureTranscriptionModels.mai15, duration: 60))
        }
        XCTAssertFalse(AzureBatchTranscriptionClient.diarizes(model: AzureTranscriptionModels.fast, duration: 60))
        let result = try AzureBatchTranscriptionClient.result(data: Data(#"""
        {"combinedPhrases":[{"text":"Hi. Hello."}],
         "phrases":[{"text":"Hi.","speaker":0},{"text":"Hello.","speaker":1}]}
        """#.utf8), model: AzureTranscriptionModels.fast, diarize: true)
        XCTAssertEqual(result.text, "Speaker 1: Hi.\nSpeaker 2: Hello.")
    }

    func testLiveTurns_labelDeepgramSonioxAndSpeechmaticsWords() throws {
        let deepgram = #"{"is_final":true,"channel":{"alternatives":[{"transcript":"hi hello","words":["#
            + #"{"word":"hi","punctuated_word":"Hi.","speaker":0},{"word":"hello","speaker":1}]}]}}"#
        let turns = LiveSpeakerTurns()
        turns.append(final: DeepgramLiveClient.speakerPieces(from: deepgram))
        XCTAssertEqual(turns.labelledText, "Speaker 1: Hi.\nSpeaker 2: hello")
        turns.append(final: DeepgramLiveClient.speakerPieces(
            from: #"{"channel":{"alternatives":[{"transcript":"again","words":[{"word":"again","speaker":1}]}]}}"#
        ))
        XCTAssertEqual(turns.labelledText, "Speaker 1: Hi.\nSpeaker 2: hello again")
        XCTAssertTrue(try XCTUnwrap(DeepgramLiveClient.webSocketURL(
            model: "nova-3", language: nil, sampleRate: 16_000, diarize: true
        )).absoluteString.contains("diarize=true"))

        let soniox = try XCTUnwrap(SonioxLiveClient.parse(
            #"{"tokens":[{"text":"Hi","is_final":true,"speaker":"1"},{"text":" yo","is_final":false,"speaker":"2"}]}"#
        ))
        let sonioxTurns = LiveSpeakerTurns()
        sonioxTurns.append(final: soniox.finalPieces)
        sonioxTurns.replaceProvisional(with: soniox.nonFinalPieces)
        XCTAssertEqual(sonioxTurns.labelledText, "Speaker 1: Hi\nSpeaker 2: yo")
        XCTAssertTrue(try XCTUnwrap(SonioxLiveClient.configJSON(
            model: "stt-rt-v6", language: nil, sampleRate: 16_000, diarize: true
        )).contains("enable_speaker_diarization"))

        let speechmatics: [String: Any] = ["results": [
            ["type": "word", "alternatives": [["content": "Hi", "speaker": "S1"]]],
            ["type": "punctuation", "alternatives": [["content": ".", "speaker": "S1"]]],
            ["type": "word", "alternatives": [["content": "Yo", "speaker": "S2"]]]
        ]]
        let smTurns = LiveSpeakerTurns()
        smTurns.append(final: SpeechmaticsLiveClient.speakerPieces(from: speechmatics))
        XCTAssertEqual(smTurns.labelledText, "Speaker 1: Hi.\nSpeaker 2: Yo")
        XCTAssertTrue(try XCTUnwrap(SpeechmaticsLiveClient.startRecognitionPayload(
            language: "en", accuracyModel: "enhanced", sampleRate: 16_000, diarize: true
        )).contains(#""diarization":"speaker""#))
        XCTAssertFalse(LiveClientOptions().labelsSpeakers)
        XCTAssertTrue(LiveClientOptions().labellingSpeakers(true).labelsSpeakers)
    }

    func testLiveTurns_keepOpeningPunctuationAndStayAuthoritative() {
        let opening: [String: Any] = ["results": [
            ["type": "punctuation", "attaches_to": "next", "alternatives": [["content": "¿"]]],
            ["type": "word", "alternatives": [["content": "Hola", "speaker": "S1"]]],
            ["type": "punctuation", "alternatives": [["content": "?"]]],
            ["type": "word", "alternatives": [["content": "Sí", "speaker": "S2"]]]
        ]]
        let openingTurns = LiveSpeakerTurns()
        openingTurns.append(final: SpeechmaticsLiveClient.speakerPieces(from: opening))
        XCTAssertEqual(openingTurns.labelledText, "Speaker 1: ¿Hola?\nSpeaker 2: Sí")

        // A withdrawn provisional speaker keeps the text authoritative and unlabelled.
        let sticky = LiveSpeakerTurns()
        sticky.append(final: [.init(speaker: "0", text: "Hello")])
        sticky.replaceProvisional(with: [.init(speaker: "1", text: " there")])
        XCTAssertEqual(sticky.snapshot().displayText, "Speaker 1: Hello\nSpeaker 2: there")
        sticky.replaceProvisional(with: [.init(speaker: "0", text: " there")])
        XCTAssertEqual(sticky.snapshot().displayText, "Hello there")
        XCTAssertNil(LiveSpeakerTurns().snapshot().displayText)
    }

    func testSpeakerNameMemory_offersRecentNamesWithoutLabelsOrYou() {
        let names = SpeakerNameMemory.recentNames(
            from: [["Ana", "You"], ["Speaker 1", "Bo"], ["Ana", "Cy"]], limit: 3
        )
        XCTAssertEqual(names, ["Ana", "Bo", "Cy"])
    }

    private static func item(raw: String?, polished: String?) -> ApplicationHistoryItem {
        ApplicationHistoryItem(
            modelsUsed: ["deepgram/nova-3"], rawTranscription: raw, postProcessedTranscription: polished,
            recordingDuration: 1, cost: nil, audioFileURL: nil, networkExchanges: [], events: [],
            phaseTimestamps: .init(), trigger: .init(gesture: .uiButton, hotKeyDescription: "", outputMethod: .none),
            personalCorrections: nil, errors: []
        )
    }
}

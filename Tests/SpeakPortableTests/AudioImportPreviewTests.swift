import Foundation
import XCTest
@testable import SpeakCore

final class AudioImportPreviewTests: XCTestCase {
    func testPriceScalesWithDurationAndLeavesTokenRegionalAndMissingRatesUnknown() {
        let preview = AudioImportPreview(duration: 120)
        XCTAssertTrue(preview.estimate(model: "openai/gpt-transcribe").contains("$0.009"))
        XCTAssertTrue(preview.estimate(model: XAISpeechToText.batchCatalogID).contains("$0.0033"))
        for model in ["google/gemini-2.5-flash", "azure/fast-transcription", "openrouter/transcription/x/y", "x/y"] {
            XCTAssertEqual(preview.estimate(model: model), "Unknown")
        }
        XCTAssertEqual(AudioImportPreview(duration: .nan).estimate(model: "openai/gpt-transcribe"), "Unknown")
        XCTAssertFalse(AudioImportPreview(duration: 0.1).estimate(model: "openai/gpt-transcribe").hasSuffix("$0 USD"))
    }

    func testLocalDecoderDoesNotImplyProviderSupportOrPricedCleanup() {
        let file = URL(fileURLWithPath: "/meeting.webm")
        let preview = AudioImportPreview(duration: 120, channels: 2, decodable: true)
        let message = preview.message(
            filename: "meeting.webm", file: file, model: XAISpeechToText.batchCatalogID,
            cleanup: ModelCatalog.defaultPostProcessingModel
        )
        XCTAssertTrue(message.contains("Local decoding: available"))
        XCTAssertTrue(message.contains("Incompatible upload format"))
        XCTAssertTrue(message.contains(TranscriptionPricing.lastReviewed))
        XCTAssertTrue(message.contains("cost unknown"))
    }
}

import SpeakCore
import XCTest

final class AzureSpeechSetupGuideTests: XCTestCase {
    func testEveryAzureTranscriptionModel_getsTheSetupGuide() {
        let azure = AzureTranscriptionModels.batchOptions + AzureTranscriptionModels.liveOptions
        XCTAssertFalse(azure.isEmpty)
        for option in azure {
            XCTAssertTrue(AzureSpeechSetupGuide.applies(to: option.id), option.id)
        }
    }

    func testOtherModelsAndVoices_doNotGetTheSetupGuide() {
        for id in ["deepgram/nova-3", "openai/gpt-transcribe", "azure/neural", "", "azure/"] {
            XCTAssertFalse(AzureSpeechSetupGuide.applies(to: id), id)
        }
    }
}

import SpeakCore
import XCTest

final class SpokenTextFormatterTests: XCTestCase {
    func testFormat_EmptyOrWhitespace_ReturnsEmpty() {
        XCTAssertEqual(SpokenTextFormatter.format(""), "")
        XCTAssertEqual(SpokenTextFormatter.format("   \n\t  "), "")
    }

    func testFormat_SpokenPunctuationAndParagraphs() {
        let input = "hello comma world question mark new paragraph how are you exclamation point"
        let formatted = SpokenTextFormatter.format(input)
        XCTAssertEqual(formatted, "Hello, world?\n\nHow are you!")
    }

    func testFormat_DoesNotMangleNounPhrasesForPeriodAndComma() {
        let input = "we had a period of rain and forgot the comma"
        let formatted = SpokenTextFormatter.format(input)
        XCTAssertEqual(formatted, "We had a period of rain and forgot the comma")
    }

    func testFormat_SpokenEmailAndHandle() {
        let input = "send it to chris dot smith at example dot com or at sign crmitchelmore"
        let formatted = SpokenTextFormatter.format(input)
        XCTAssertEqual(formatted, "Send it to chris.smith@example.com or @crmitchelmore")
    }

    func testFormat_SpokenBulletAndNumberedLists() {
        let bullets = SpokenTextFormatter.format("bullet point buy milk next bullet call Alex")
        XCTAssertEqual(bullets, "• Buy milk\n• Call Alex")

        let numbered = SpokenTextFormatter.format("number one check tests number two ship alpha")
        XCTAssertEqual(numbered, "1. Check tests\n2. Ship alpha")
    }

    func testFormat_CasualPresetStripsSingleSentenceTrailingPeriod() {
        let casual = SpokenTextFormatterOptions(stylePreset: .casual)
        XCTAssertEqual(SpokenTextFormatter.format("on my way.", options: casual), "On my way")
        XCTAssertEqual(
            SpokenTextFormatter.format("First sentence. Second sentence.", options: casual),
            "First sentence. Second sentence."
        )
        XCTAssertEqual(SpokenTextFormatter.format("Wait...", options: casual), "Wait...")
    }

    func testFormat_DisabledOptionPassesThroughTrimmedText() {
        let disabled = SpokenTextFormatterOptions(enabled: false)
        XCTAssertEqual(
            SpokenTextFormatter.format("  hello comma world  ", options: disabled),
            "hello comma world"
        )
    }
}

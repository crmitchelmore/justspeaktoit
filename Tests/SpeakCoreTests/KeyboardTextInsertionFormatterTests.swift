import SpeakCore
import XCTest

final class KeyboardTextInsertionFormatterTests: XCTestCase {
    func testFormatForInsertion_emptyContext_preservesCapitalizationAndNoLeadingSpace() {
        let result = KeyboardTextInsertionFormatter.formatForInsertion(
            "Hello world",
            contextBeforeInput: ""
        )
        XCTAssertEqual(result, "Hello world")
    }

    func testFormatForInsertion_afterSentenceEnd_preservesCapitalizationAndAddsSpace() {
        let result = KeyboardTextInsertionFormatter.formatForInsertion(
            "Next sentence.",
            contextBeforeInput: "First sentence."
        )
        XCTAssertEqual(result, " Next sentence.")
    }

    func testFormatForInsertion_afterSentenceEndWithSpace_preservesCapitalization() {
        let result = KeyboardTextInsertionFormatter.formatForInsertion(
            "Next sentence.",
            contextBeforeInput: "First sentence. "
        )
        XCTAssertEqual(result, "Next sentence.")
    }

    func testFormatForInsertion_afterNewline_preservesCapitalization() {
        let result = KeyboardTextInsertionFormatter.formatForInsertion(
            "New paragraph",
            contextBeforeInput: "Line one\n"
        )
        XCTAssertEqual(result, "New paragraph")
    }

    func testFormatForInsertion_midSentence_lowercasesFirstWordAndAddsSpace() {
        let result = KeyboardTextInsertionFormatter.formatForInsertion(
            "Very quickly",
            contextBeforeInput: "We need to move"
        )
        XCTAssertEqual(result, " very quickly")
    }

    func testFormatForInsertion_midSentenceWithTrailingSpace_lowercasesWithoutExtraSpace() {
        let result = KeyboardTextInsertionFormatter.formatForInsertion(
            "About the release",
            contextBeforeInput: "Let us talk "
        )
        XCTAssertEqual(result, "about the release")
    }

    func testFormatForInsertion_midSentence_preservesFirstPersonPronounAndContractions() {
        for phrase in ["I think so", "I'm ready", "I’ll check", "I've seen it", "I'd agree"] {
            let result = KeyboardTextInsertionFormatter.formatForInsertion(
                phrase,
                contextBeforeInput: "Honestly, "
            )
            XCTAssertEqual(result, phrase, "Expected \(phrase) to stay capitalised")
        }
    }

    func testFormatForInsertion_midSentence_preservesAcronymsAndMixedCase() {
        XCTAssertEqual(
            KeyboardTextInsertionFormatter.formatForInsertion("API key", contextBeforeInput: "Paste your "),
            "API key"
        )
        XCTAssertEqual(
            KeyboardTextInsertionFormatter.formatForInsertion("GitHub repo", contextBeforeInput: "Open the "),
            "GitHub repo"
        )
    }

    func testFormatForInsertion_midSentence_preservesProperNounsFromChecker() {
        let result = KeyboardTextInsertionFormatter.formatForInsertion(
            "London tomorrow",
            contextBeforeInput: "Flying to ",
            isProperNoun: { $0 == "London" }
        )
        XCTAssertEqual(result, "London tomorrow")
    }

    func testFormatForInsertion_attachingPunctuation_doesNotInsertLeadingSpace() {
        let result = KeyboardTextInsertionFormatter.formatForInsertion(
            ", right?",
            contextBeforeInput: "Sounds good"
        )
        XCTAssertEqual(result, ", right?")
    }

    func testFormatForInsertion_afterQuotedSentenceEnd_preservesCapitalization() {
        let result = KeyboardTextInsertionFormatter.formatForInsertion(
            "Then we left.",
            contextBeforeInput: "He said \"Done.\" "
        )
        XCTAssertEqual(result, "Then we left.")
    }
}

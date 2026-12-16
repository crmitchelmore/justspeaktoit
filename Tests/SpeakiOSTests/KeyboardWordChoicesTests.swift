#if IOS_KEYBOARD_FEATURE
import Foundation
import XCTest

@MainActor
final class KeyboardWordChoicesTests: XCTestCase {
    private func choices(
        _ word: String, before: String = "", after: String = "", original: String? = nil, language: String = "en-GB"
    ) -> [String] {
        KeyboardWordChoices.suggestions(
            word: word, before: before, after: after, original: original, language: language
        )
    }

    func testOriginalTakesPrecedenceAndDeduplicatesAlternatives() {
        XCTAssertEqual(choices("right", original: "Wright"), ["Wright", "write", "rite"])
        XCTAssertEqual(choices("THERE", after: " coming", original: "their").prefix(2), ["THEIR", "THEY'RE"])
        XCTAssertEqual(choices("iphone", original: "iPhone").first, "iPhone")
    }

    func testFollowingWordRanksPlausibleSpeechSubstitutions() {
        XCTAssertEqual(choices("Their", after: " is one").first, "There")
        XCTAssertEqual(choices("There", after: " car").first, "Their")
        XCTAssertEqual(choices("There", after: " coming").first, "They're")
        XCTAssertEqual(choices("to", after: " late").first, "too")
        XCTAssertEqual(choices("two", after: " write").first, "to")
        XCTAssertEqual(choices("they’re", after: " is").prefix(2), ["there", "their"])
    }

    func testLocaleAndAccentsStayIntact() {
        XCTAssertEqual(choices("Seid", language: "de_DE").first, "Seit")
        XCTAssertEqual(choices("hola", language: "es-MX").first, "ola")
        XCTAssertEqual(choices("ou", language: "fr").first, "où")
        XCTAssertEqual(choices("ça", original: "sa", language: "fr_FR").first, "sa")
        XCTAssertEqual(choices("حسنا", original: "حسنًا", language: "ar").first, "حسنًا")
    }

    func testSpellingLanguageMatchesRegionAndNeverSwitchesLanguageOrScript() {
        let installed = ["de_DE", "en_US", "en_GB", "zh_CN"]
        func language(_ identifier: String) -> String? {
            KeyboardWordChoices.spellingLanguage(for: Locale(identifier: identifier), available: installed)
        }
        XCTAssertEqual(language("en-GB"), "en_GB")
        XCTAssertEqual(language("en_AU"), "en_US")
        XCTAssertEqual(language("de"), "de_DE")
        XCTAssertNil(language("fr"))
        XCTAssertNil(language("zh-Hant"))
    }

    // zxx has no language-specific hints or system spelling dictionary.
    func testNearbyWordSuggestsSmallCorrectionWithinTheSameSentence() {
        XCTAssertEqual(choices("Marian", before: "Call Miriam and Mariam, then ", language: "zxx"), ["Mariam"])
        XCTAssertEqual(choices("Marain", after: " and Marian.", language: "zxx"), ["Marian"])
        XCTAssertEqual(choices("Cafes", before: "Cafés ", language: "zxx"), ["Cafés"])
        XCTAssertEqual(choices("there", language: "zxx"), [])
    }

    func testOnlySingleWordsAndNoAddressParts() {
        for word in ["", " ", "I am", "right!", "a@b", "abc123", "👍", "-abc", String(repeating: "a", count: 33)] {
            XCTAssertEqual(choices(word, original: "read"), [], word)
        }
        XCTAssertEqual(choices("right", before: "user@"), [])
        XCTAssertEqual(choices("right", before: "https://example.test/"), [])
        XCTAssertEqual(choices("right", after: ".example.com"), [])
        XCTAssertEqual(choices("right", after: "@example.test"), [])
        XCTAssertEqual(choices("ready", original: "send\nnow", language: "zxx"), [])
    }

    func testAvoidsLeakingTokensFromOtherSentencesAddressesOrTruncatedContext() {
        let prefix = "Mariam. New text, email Mariam@example.test or visit https://example.test/Mariam then "
        XCTAssertEqual(choices("Marian", before: prefix, after: " here. Mariam", language: "zxx"), [])
        XCTAssertEqual(choices("Marian", before: "Mariam\n", language: "zxx"), [])
        let longField = String(repeating: "x", count: 200) + "Mariam" + String(repeating: " ", count: 154)
        XCTAssertEqual(choices("Marian", before: longField, language: "zxx"), [])
        XCTAssertEqual(choices("Marian", before: longField + "Mariam ", language: "zxx"), ["Mariam"])
    }
}
#endif

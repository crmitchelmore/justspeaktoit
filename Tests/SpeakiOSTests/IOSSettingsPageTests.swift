#if os(iOS)
import SpeakCore
import XCTest

@testable import SpeakiOSLib

/// Settings is split into sub-pages (#1470); search must still reach everything.
final class IOSSettingsPageTests: XCTestCase {
    func testProviderQueries_onlyOfferAccountActionsOnThePrimaryCard() {
        let index = SettingsSearchIndex(entries: IOSSettingsSearch.apiKeyEntries([
            .init(id: "deepgram", title: "Deepgram", category: "Transcription", isStored: true),
            .init(id: "openai.tts", title: "OpenAI", category: "Voice Output", isStored: true),
            .init(id: "openai", title: "OpenAI", category: "Transcription", isStored: true)
        ]))
        XCTAssertEqual(index.search("Deepgram balance").first?.entry.id, "apiKey.deepgram")
        XCTAssertEqual(index.search("OpenAI billing").map(\.entry.id), ["apiKey.openai"])
        XCTAssertTrue(index.search("OpenAI credit").isEmpty)
    }

    func testEverySearchEntryOpensAPageOrTheAPIKeysScreen() {
        let entries = IOSSettingsSearch.catalogEntries(keyboardEnabled: true)
        let unreachable = entries.filter {
            IOSSettingsPage.page(for: $0) == nil && !IOSSettingsSearch.opensAPIKeys($0)
                && !IOSSettingsPage.rootSectionTitles.contains($0.title)
        }
        XCTAssertEqual(unreachable.map(\.id), [], "Add these section titles to an IOSSettingsPage")
    }

    func testLocalKeyboardSearch_indexesBothControlsOnlyWhenTheBuildCanShowThem() {
        let titles = [
            "Dictate without a session when possible": "keyboard.sessionOnly.v1",
            "Skip polish for session-free dictation": "keyboard.localSkipPolish.v1"
        ]
        let enabled = IOSSettingsSearch.catalogEntries(keyboardEnabled: true, localKeyboard: true)
        let index = SettingsSearchIndex(entries: enabled)
        for (title, key) in titles {
            let result = index.search(title, limit: 1).first?.entry
            XCTAssertEqual(result?.title, title)
            XCTAssertTrue(result?.settingKeys.contains(key) == true)
            XCTAssertTrue(result.map(IOSSettingsSearch.opensKeyboardGuide) == true)
        }
        for (keyboard, local) in [(false, true), (true, false), (false, false)] {
            let entries = IOSSettingsSearch.catalogEntries(keyboardEnabled: keyboard, localKeyboard: local)
            XCTAssertFalse(entries.contains(where: IOSSettingsSearch.opensKeyboardGuide))
        }
    }

    func testEveryPageSectionHasASearchEntryOnOnePage() {
        var owners: [String: IOSSettingsPage] = [:]
        for page in IOSSettingsPage.allCases {
            for title in page.sectionTitles {
                XCTAssertNotNil(SettingsSearchCatalog.entry(title: title, platform: .iOS), title)
                XCTAssertNil(owners[title], "\(title) is listed on two pages")
                owners[title] = page
            }
        }
    }

    func testEveryPageNameIsSearchable() {
        let index = SettingsSearchIndex(
            entries: IOSSettingsSearch.catalogEntries(keyboardEnabled: true) + IOSSettingsSearch.pageEntries()
        )
        for page in IOSSettingsPage.allCases {
            let top = index.search(page.title, limit: 1).first?.entry
            XCTAssertEqual(top.flatMap(IOSSettingsPage.page(for:)), page, page.title)
        }
    }

    func testRootGroupsListEveryPageOnce() {
        let grouped = IOSSettingsPage.groups.flatMap { $0 }
        XCTAssertEqual(grouped.count, Set(grouped).count)
        XCTAssertEqual(Set(grouped), Set(IOSSettingsPage.allCases))
    }
}
#endif

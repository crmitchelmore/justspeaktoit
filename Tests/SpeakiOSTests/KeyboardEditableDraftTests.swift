#if IOS_KEYBOARD_FEATURE
import Foundation
import XCTest

final class KeyboardEditableDraftTests: XCTestCase {
    func testUneditedDraft_alwaysUsesLatestTextAndExactFinal() {
        var draft = KeyboardEditableDraft()
        draft.update("I said")
        draft.update("I think")
        XCTAssertFalse(draft.hasEdits)
        XCTAssertEqual(draft.text, "I think")
        XCTAssertEqual(draft.applyingEdits(to: "  I think!  "), "  I think!  ")
    }

    func testCorrection_preservesLaterSpeechAndFinalModelPunctuation() {
        var draft = KeyboardEditableDraft()
        draft.update("meet jon in town")
        draft.edit(NSRange(location: 5, length: 3), replacement: "John")
        XCTAssertEqual(draft.text, "meet John in town")
        XCTAssertTrue(draft.hasEdits)
        draft.update("meet Joan in town tomorrow")
        XCTAssertEqual(draft.text, "meet John in town tomorrow")
        XCTAssertEqual(draft.originalWord(at: NSRange(location: 5, length: 4)), "jon")
        XCTAssertEqual(
            draft.applyingEdits(to: "Please meet Jon in town, tomorrow at noon."),
            "Please meet John in town, tomorrow at noon."
        )
    }

    func testTwoCorrections_preserveOriginalWordAcrossMoreEdits() {
        var draft = KeyboardEditableDraft()
        draft.update("we sea see")
        draft.edit(NSRange(location: 3, length: 3), replacement: "see")
        draft.update("We sea see at noon")
        draft.edit(NSRange(location: 7, length: 3), replacement: "C")
        draft.edit(NSRange(location: 7, length: 1), replacement: "the sea")
        XCTAssertEqual(draft.originalWord(at: NSRange(location: 3, length: 3)), "sea")
        XCTAssertEqual(draft.text, "We see the sea at noon")
        XCTAssertEqual(draft.applyingEdits(to: "We sea C at noon!"), "We see the sea at noon!")
    }

    func testRepeatedWords_correctsOnlySelectedInstance() {
        var draft = KeyboardEditableDraft()
        draft.update("go go go")
        draft.edit(NSRange(location: 3, length: 2), replacement: "slow")
        XCTAssertEqual(draft.applyingEdits(to: "Go dough go."), "Go slow go.")
        draft.update("go go go go")
        XCTAssertEqual(draft.text, "go slow go go")
        XCTAssertNil(draft.originalWord(at: NSRange(location: 8, length: 2)))
    }

    func testRetraction_doesNotEraseEditOrTurnPreviewIntoEmptyFinal() {
        var draft = KeyboardEditableDraft()
        draft.update("we saw their")
        draft.edit(NSRange(location: 7, length: 5), replacement: "there")
        draft.update("we saw")
        draft.update("we saw their dog")
        XCTAssertEqual(draft.text, "we saw there dog")
        XCTAssertEqual(draft.applyingEdits(to: ""), "")
        XCTAssertTrue(draft.applyingEdits(to: "  ").trimmingCharacters(in: .whitespaces).isEmpty)
    }

    func testSpace_doesNotFreezePrecedingWordOrDuplicateNextSeparator() {
        var draft = KeyboardEditableDraft()
        draft.update("reed")
        draft.edit(NSRange(location: 4, length: 0), replacement: " ")
        XCTAssertEqual(draft.text, "reed ")
        draft.update("read the book")
        XCTAssertEqual(draft.text, "read the book")
        XCTAssertEqual(draft.applyingEdits(to: "Read the book."), "Read the book.")
        XCTAssertEqual(draft.applyingEdits(to: "Read, then write."), "Read, then write.")
    }

    func testRemovedPunctuation_newSpeechStillGetsASeparator() {
        var draft = KeyboardEditableDraft()
        draft.update("one.")
        draft.edit(NSRange(location: 3, length: 1), replacement: "")
        draft.update("one two")
        XCTAssertEqual(draft.text, "one two")
        XCTAssertEqual(draft.applyingEdits(to: "One. Two!"), "One Two!")
    }

    func testRemovedOnlyWord_doesNotSendPunctuationAndKeepsLaterWords() {
        var draft = KeyboardEditableDraft()
        draft.update("no")
        draft.edit(NSRange(location: 0, length: 2), replacement: "")
        XCTAssertEqual(draft.applyingEdits(to: "No!"), "")
        draft.update("no more words")
        XCTAssertEqual(draft.text, "more words")
        XCTAssertEqual(draft.applyingEdits(to: "No, more words."), "more words.")
    }

    func testDeletionSurvivesASecondEditDuringRetraction() {
        var draft = KeyboardEditableDraft()
        draft.update("call Alice")
        draft.edit(NSRange(location: 4, length: 6), replacement: "")
        draft.update("call")
        draft.edit(NSRange(location: 4, length: 0), replacement: " ")
        XCTAssertEqual(draft.applyingEdits(to: "call Alice tomorrow"), "call tomorrow")
    }

    func testDeletedCompoundCannotResurfaceFromTheFinal() {
        var draft = KeyboardEditableDraft()
        draft.update("icecream")
        draft.edit(NSRange(location: 0, length: 8), replacement: "")
        XCTAssertTrue(draft.erased)
        XCTAssertEqual(draft.applyingEdits(to: "Ice cream."), "")
        draft.update("ice cream tomorrow")
        XCTAssertEqual(draft.text, "tomorrow")
        XCTAssertEqual(draft.applyingEdits(to: "Ice cream tomorrow."), "tomorrow.")
    }

    func testSeparatorInWord_doesNotRepeatWhenFinalContainsSplit() {
        var draft = KeyboardEditableDraft()
        draft.update("icecream")
        draft.edit(NSRange(location: 3, length: 0), replacement: " ")
        XCTAssertEqual(draft.text, "ice cream")
        draft.update("icecream for me")
        XCTAssertEqual(draft.text, "ice cream for me")
        XCTAssertEqual(draft.applyingEdits(to: "Ice cream for me."), "Ice cream for me.")
    }

    func testBackspaceAndWordDeletion_leaveOtherFinalWordsIntact() {
        var draft = KeyboardEditableDraft()
        draft.update("we need morre coffee now")
        draft.edit(NSRange(location: 11, length: 1), replacement: "")
        draft.edit(NSRange(location: 3, length: 5), replacement: "")
        XCTAssertEqual(draft.text, "we more coffee now")
        draft.update("we need more coffee now please")
        XCTAssertEqual(draft.text, "we more coffee now please")
        XCTAssertEqual(draft.applyingEdits(to: "We need more tea now, please."), "We more tea now, please.")
    }

    func testInvalidRanges_neverSplitEmojiOrCombiningSequences() {
        var draft = KeyboardEditableDraft()
        let initial = "e\u{301}🧑🏽‍💻 see"
        draft.update(initial)
        let badRanges = [
            NSRange(location: NSNotFound, length: 1), NSRange(location: 1, length: Int.max),
            NSRange(location: -1, length: 4), NSRange(location: 0, length: -1),
            NSRange(location: 0, length: 1), NSRange(location: 2, length: 2)
        ]
        for range in badRanges {
            draft.edit(range, replacement: "!")
            XCTAssertNil(draft.originalWord(at: range))
        }
        XCTAssertFalse(draft.hasEdits)
        XCTAssertEqual(draft.text, initial)
        draft.edit((initial as NSString).range(of: "see"), replacement: "sea")
        XCTAssertEqual(draft.text, "e\u{301}🧑🏽‍💻 sea")
        XCTAssertEqual(draft.applyingEdits(to: "É🧑🏽‍💻 see."), "É🧑🏽‍💻 sea.")
    }

    func testLongTake_limitsAlignmentAndKeepsTail() {
        var draft = KeyboardEditableDraft()
        let prefix = String(repeating: "word ", count: 2_000)
        draft.update(prefix + "four")
        draft.edit(NSRange(location: prefix.utf16.count, length: 4), replacement: "for")
        XCTAssertEqual(draft.applyingEdits(to: prefix + "four now"), prefix + "for now")
    }
}
#endif

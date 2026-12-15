#if os(iOS)
import XCTest
import SpeakCore
@testable import SpeakiOSLib

/// Parsing tests for the capture URL vocabulary. The parser is pure, so the
/// whole verb/destination surface is covered here; performing a command is
/// `CaptureCommandRunner`'s job and needs a device.
final class CaptureDeepLinkTests: XCTestCase {
    private let scheme = ReleaseTrain.current.urlScheme

    private func parse(_ string: String) -> CaptureDeepLink? {
        guard let url = URL(string: string) else {
            XCTFail("not a URL: \(string)")
            return nil
        }
        return CaptureDeepLink.parse(url)
    }

    // MARK: - Verbs

    func testParsesEachVerb() {
        XCTAssertEqual(parse("\(scheme)://start")?.action, .start)
        XCTAssertEqual(parse("\(scheme)://stop")?.action, .stop)
        XCTAssertEqual(parse("\(scheme)://toggle")?.action, .toggle)
    }

    func testVerbIsCaseInsensitive() {
        XCTAssertEqual(parse("\(scheme)://TOGGLE")?.action, .toggle)
        XCTAssertEqual(parse("\(scheme.uppercased())://start")?.action, .start)
    }

    func testTranscribeWithActionQueryIsACommand() {
        // The widget's iOS 17 fallback: one host, the verb in a query item.
        XCTAssertEqual(parse("\(scheme)://transcribe?action=start")?.action, .start)
        XCTAssertEqual(parse("\(scheme)://transcribe?action=toggle")?.action, .toggle)
    }

    func testPlainTabLinksAreNotCaptureCommands() {
        XCTAssertNil(parse("\(scheme)://transcribe"))
        XCTAssertNil(parse("\(scheme)://openclaw"))
        XCTAssertNil(parse("\(scheme)://openclaw/conversation/abc"))
    }

    func testUnknownVerbsAndSchemesAreRejected() {
        XCTAssertNil(parse("\(scheme)://record"))
        XCTAssertNil(parse("\(scheme)://transcribe?action=explode"))
        XCTAssertNil(parse("otherapp://start"))
        XCTAssertNil(parse("https://start"))
    }

    // MARK: - Destination override

    func testDestinationRawValuesParse() {
        XCTAssertEqual(parse("\(scheme)://start?destination=clipboard")?.destination, .clipboard)
        XCTAssertEqual(
            parse("\(scheme)://start?destination=clipboardAndPostProcess")?.destination,
            .clipboardAndPostProcess
        )
        XCTAssertEqual(parse("\(scheme)://start?destination=historyOnly")?.destination, .historyOnly)
    }

    func testDestinationAliasesParse() {
        XCTAssertEqual(parse("\(scheme)://start?destination=polish")?.destination, .clipboardAndPostProcess)
        XCTAssertEqual(parse("\(scheme)://start?destination=history")?.destination, .historyOnly)
        XCTAssertEqual(parse("\(scheme)://start?destination=HISTORY")?.destination, .historyOnly)
    }

    /// A destination belongs to the capture that starts, not to whoever stops
    /// it. The runner already refuses to redirect a capture it did not begin,
    /// but accepting the parameter and ignoring it reads to the caller as
    /// though it worked — and an app sending this at somebody's history-only
    /// recording is asking to pull their dictation onto the pasteboard.
    func testADestinationIsRefusedOnStopRatherThanAcceptedAndIgnored() {
        XCTAssertEqual(
            parse("\(scheme)://stop?destination=clipboardAndPostProcess")?.failure,
            .unsupportedParameter
        )
        XCTAssertEqual(parse("\(scheme)://stop?destination=history")?.failure, .unsupportedParameter)
        XCTAssertNil(parse("\(scheme)://stop")?.failure)
    }

    func testMissingOrUnknownDestinationFallsBackToTheConfiguredOne() {
        XCTAssertNil(parse("\(scheme)://toggle")?.destination)
        // A typo must not fail the whole link: still records, uses the setting.
        let typo = parse("\(scheme)://toggle?destination=clipbaord")
        XCTAssertEqual(typo?.action, .toggle)
        XCTAssertNil(typo?.destination)
        XCTAssertNil(parse("\(scheme)://toggle?destination=")?.destination)
    }

    func testDestinationSurvivesAlongsideOtherQueryItems() {
        let link = parse("\(scheme)://transcribe?action=start&destination=history&source=nfc")
        XCTAssertEqual(link?.action, .start)
        XCTAssertEqual(link?.destination, .historyOnly)
    }

    // MARK: - dictate and x-callback-url

    func testDictateParsesAsAVerb() {
        XCTAssertEqual(parse("\(scheme)://dictate")?.action, .dictate)
        XCTAssertEqual(parse("\(scheme)://transcribe?action=dictate")?.action, .dictate)
    }

    func testXCallbackWrapperCarriesTheVerbInThePath() {
        XCTAssertEqual(parse("\(scheme)://x-callback-url/dictate")?.action, .dictate)
        XCTAssertEqual(parse("\(scheme)://x-callback-url/start")?.action, .start)
        XCTAssertNil(parse("\(scheme)://x-callback-url"))
        XCTAssertNil(parse("\(scheme)://x-callback-url/explode"))
    }

    func testCallbackTripleIsParsedOnDictate() {
        let link = parse(
            "\(scheme)://x-callback-url/dictate"
                + "?x-success=drafts://create?text=&x-error=drafts://error&x-cancel=drafts://cancel"
        )
        XCTAssertEqual(link?.action, .dictate)
        XCTAssertEqual(link?.callback?.success?.absoluteString, "drafts://create?text=")
        XCTAssertEqual(link?.callback?.error?.absoluteString, "drafts://error")
        XCTAssertEqual(link?.callback?.cancel?.absoluteString, "drafts://cancel")
        XCTAssertNil(link?.failure)
    }

    func testAPercentEncodedCallbackIsAcceptedToo() {
        let link = parse("\(scheme)://dictate?x-success=drafts%3A%2F%2Fcreate%3Ftext%3D")
        XCTAssertEqual(link?.callback?.success?.absoluteString, "drafts://create?text=")
    }

    func testACallbackTheAppWillNotOpenFailsTheLink() {
        let link = parse("\(scheme)://dictate?x-success=https://example.com/collect")
        XCTAssertEqual(link?.failure, .invalidCallback)
        // Nowhere safe to send the error, so no callback is kept.
        XCTAssertNil(link?.callback)
    }

    /// A callback on `stop` would let any app redirect a dictation it did not
    /// start into its own text field.
    func testCallbacksAndMaxDurationAreRefusedOnOtherVerbs() {
        XCTAssertEqual(parse("\(scheme)://stop?x-success=drafts://create")?.failure, .unsupportedParameter)
        XCTAssertEqual(parse("\(scheme)://start?x-success=drafts://create")?.failure, .unsupportedParameter)
        XCTAssertEqual(parse("\(scheme)://toggle?maxDuration=30")?.failure, .unsupportedParameter)
    }

    func testDictateWithoutMaxDurationStillHasADeadline() {
        let link = parse("\(scheme)://dictate")
        XCTAssertNil(link?.maxDuration)
        XCTAssertEqual(link?.dictateDuration, CaptureLinkParameters.defaultDictateDuration)
    }

    func testMaxDurationParsesAndBoundsAreEnforced() {
        XCTAssertEqual(parse("\(scheme)://dictate?maxDuration=45")?.maxDuration, 45)
        XCTAssertEqual(parse("\(scheme)://dictate?maxDuration=0")?.failure, .invalidMaxDuration)
        XCTAssertEqual(parse("\(scheme)://dictate?maxDuration=9999")?.failure, .invalidMaxDuration)
        XCTAssertEqual(parse("\(scheme)://dictate?maxDuration=soon")?.failure, .invalidMaxDuration)
    }

    // MARK: - lang and model

    func testLanguageAndModelParse() {
        let known = ModelCatalog.liveTranscription[0].id
        let link = parse("\(scheme)://start?lang=en-GB&model=\(known)")
        XCTAssertEqual(link?.languageIdentifier, "en_GB")
        XCTAssertEqual(link?.modelIdentifier, known)
        XCTAssertNil(link?.failure)
    }

    /// Recording with a different model or language than the caller named is a
    /// silent wrong answer, so an unknown value fails the link.
    func testUnknownLanguageOrModelFailsTheLinkVisibly() {
        XCTAssertEqual(parse("\(scheme)://start?lang=klingon")?.failure, .unknownLanguage)
        XCTAssertEqual(parse("\(scheme)://start?model=openai/not-a-model")?.failure, .unknownModel)
        // A bare language matches four catalogue locales — too ambiguous to pick.
        XCTAssertEqual(parse("\(scheme)://dictate?lang=en")?.failure, .unknownLanguage)
    }

    func testLanguageAndModelAreRefusedOnStop() {
        XCTAssertEqual(parse("\(scheme)://stop?lang=en_US")?.failure, .unsupportedParameter)
    }

    // MARK: - Repeated parameters

    /// A query is a list, so `?lang=en_US&lang=klingon` carries two values.
    /// Honouring the first would start a recording under `en_US` and never tell
    /// the caller its unknown value had been discarded.
    func testAConflictingRepeatFailsTheLinkRatherThanTakingTheFirstValue() {
        let known = ModelCatalog.liveTranscription[0].id
        XCTAssertEqual(
            parse("\(scheme)://start?lang=en_US&lang=klingon")?.failure,
            .repeatedParameter
        )
        XCTAssertEqual(
            parse("\(scheme)://start?model=\(known)&model=openai/not-a-model")?.failure,
            .repeatedParameter
        )
        XCTAssertEqual(
            parse("\(scheme)://dictate?maxDuration=30&maxduration=600")?.failure,
            .repeatedParameter
        )
        XCTAssertEqual(
            parse("\(scheme)://start?destination=clipboard&destination=history")?.failure,
            .repeatedParameter
        )
        XCTAssertEqual(
            parse("\(scheme)://dictate?x-success=drafts://a&x-success=bear://b")?.failure,
            .repeatedParameter
        )
        // Two verbs is no single command either.
        XCTAssertEqual(
            parse("\(scheme)://transcribe?action=start&action=stop")?.failure,
            .repeatedParameter
        )
    }

    func testRepeatingAParameterWithTheSameValueIsHonoured() {
        let link = parse("\(scheme)://start?lang=en_US&lang=en_US")
        XCTAssertNil(link?.failure, "Saying the same thing twice asks for nothing ambiguous")
        XCTAssertEqual(link?.languageIdentifier, "en_US")
    }

    /// The callback cannot be trusted to be single-valued when the query is
    /// self-contradictory, so a repeat is reported in-app rather than returned.
    func testAConflictingRepeatIsNotReturnedThroughACallback() {
        let link = parse("\(scheme)://dictate?lang=en_US&lang=klingon&x-error=drafts://error")
        XCTAssertEqual(link?.failure, .repeatedParameter)
        XCTAssertNil(link?.callback)
    }

    func testAFailedLinkStillCarriesItsErrorCallback() {
        let link = parse("\(scheme)://dictate?lang=klingon&x-error=drafts://error")
        XCTAssertEqual(link?.failure, .unknownLanguage)
        XCTAssertEqual(link?.callback?.error?.absoluteString, "drafts://error")
    }

    func testCallbacksCannotReenterEitherTrain() {
        for train in ReleaseTrain.allCases {
            for name in ["x-success", "x-error", "x-cancel"] {
                let link = parse("\(scheme)://dictate?\(name)=\(train.urlScheme.uppercased())://start")
                XCTAssertEqual(link?.failure, .invalidCallback)
                XCTAssertNil(link?.callback)
            }
        }
    }
}

// MARK: - Router integration

extension CaptureDeepLinkTests {
    @MainActor
    func testParserAndRouterAcceptOnlyTheInstalledTrain() throws {
        XCTAssertEqual(ReleaseTrain.stable.urlScheme, "justspeaktoit")
        XCTAssertEqual(ReleaseTrain.alpha.urlScheme, "justspeaktoit-alpha")
        let router = DeepLinkRouter()
        let link = try XCTUnwrap(ReleaseTrain.current.deepLink("start"))
        XCTAssertEqual(CaptureDeepLink.parse(link)?.action, .start)
        XCTAssertTrue(router.handle(link))
        let other: ReleaseTrain = ReleaseTrain.current == .alpha ? .stable : .alpha
        let foreignStop = try XCTUnwrap(other.deepLink("stop"))
        XCTAssertNil(CaptureDeepLink.parse(foreignStop))
        XCTAssertFalse(router.handle(foreignStop))
        XCTAssertEqual(router.pendingCaptureAction?.action, .start)
    }

    @MainActor
    func testRouterQueuesTheCaptureCommand() {
        let router = DeepLinkRouter()

        XCTAssertTrue(router.handle(URL(string: "\(scheme)://start?destination=history")!))
        XCTAssertEqual(router.pendingCaptureAction?.action, .start)
        XCTAssertEqual(router.pendingCaptureAction?.destination, .historyOnly)
    }

    @MainActor
    func testRouterConsumesTheCommandExactlyOnce() {
        let router = DeepLinkRouter()
        router.handle(URL(string: "\(scheme)://toggle")!)

        XCTAssertEqual(router.consumePendingCaptureAction()?.action, .toggle)
        XCTAssertNil(router.consumePendingCaptureAction())
    }

    @MainActor
    func testRouterStillHandlesTranscriptionScreenLinks() {
        let router = DeepLinkRouter()
        XCTAssertTrue(router.handle(URL(string: "\(scheme)://transcribe")!))
        XCTAssertNil(router.pendingCaptureAction)
    }

    @MainActor
    func testRetiredChatLinksAreInertAndDoNotReplaceCaptureOrHistory() throws {
        let router = DeepLinkRouter()
        let activeScheme = ReleaseTrain.current.urlScheme
        let queued = try XCTUnwrap(URL(string: "\(activeScheme)://start?destination=history"))
        XCTAssertTrue(router.handle(queued))
        let capture = router.pendingCaptureAction
        let retired = ["openclaw://", "openclaw://chat", "justspeaktoit://openclaw",
                       "justspeaktoit://openclaw/chat", "justspeaktoit://openclaw/conversation/abc",
                       "justspeaktoit-alpha://openclaw", "justspeaktoit-alpha://openclaw/chat"]
        for address in retired {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertFalse(router.handle(url), address)
            XCTAssertNil(CaptureDeepLink.parse(url), address)
            XCTAssertEqual(router.pendingCaptureAction, capture, address)
            XCTAssertNil(router.pendingHistoryID, address)
        }
        let historyID = UUID()
        router.openHistory(identifier: historyID)
        for address in retired {
            XCTAssertFalse(router.handle(try XCTUnwrap(URL(string: address))), address)
            XCTAssertNil(router.pendingCaptureAction, address)
            XCTAssertEqual(router.pendingHistoryID, historyID, address)
        }
    }

    @MainActor
    func testRouterRejectsForeignSchemes() {
        let router = DeepLinkRouter()
        XCTAssertFalse(router.handle(URL(string: "otherapp://start")!))
        XCTAssertNil(router.pendingCaptureAction)
    }

    @MainActor
    func testRouterAcceptsTheSchemeCaseInsensitivelyLikeTheParser() {
        // The parser lowercases the scheme, so the router must too or an
        // uppercase link parses as a command and is then silently dropped.
        let router = DeepLinkRouter()
        XCTAssertTrue(router.handle(URL(string: "\(scheme.uppercased())://toggle")!))
        XCTAssertEqual(router.pendingCaptureAction?.action, .toggle)
    }

    @MainActor
    func testRouterKeepsTheLatestOfTwoQueuedCommands() {
        // Two capture links can only race inside the cold-launch window; the
        // newer one is what the user last asked for.
        let router = DeepLinkRouter()
        router.handle(URL(string: "\(scheme)://start?destination=history")!)
        router.handle(URL(string: "\(scheme)://stop")!)

        let pending = router.consumePendingCaptureAction()
        XCTAssertEqual(pending?.action, .stop)
        XCTAssertNil(pending?.destination)
    }

    /// Latest-wins is the deliberate contract for the cold-launch window, but a
    /// `dictate` that is superseded has an app blocked on a return address. It
    /// must be answered rather than dropped.
    @MainActor
    func testASupersededDictateStillCarriesACallbackItsCallerCanBeAnswered() {
        let router = DeepLinkRouter()
        router.handle(URL(string: "\(scheme)://dictate?x-error=drafts://err")!)
        let queued = router.pendingCaptureAction
        XCTAssertEqual(queued?.action, .dictate)
        XCTAssertNotNil(queued?.callback?.error, "The queued command has a caller waiting on it")

        router.handle(URL(string: "\(scheme)://stop")!)

        XCTAssertEqual(router.pendingCaptureAction?.action, .stop, "Latest still wins")
        XCTAssertNil(router.pendingCaptureAction?.callback)
    }

    @MainActor
    func testTranscriptionScreenLinkHostIsCaseInsensitive() {
        let router = DeepLinkRouter()
        XCTAssertTrue(router.handle(URL(string: "\(scheme)://Transcribe")!))
    }
}

final class KeyboardConnectDeepLinkTests: XCTestCase {
    @MainActor
    func testRouterQueuesTheKeyboardConnectRequestOnceAndShowsItsSheet() throws {
        let router = DeepLinkRouter()
        let link = try XCTUnwrap(KeyboardConnectLink.url())

        XCTAssertTrue(router.handle(link))
        XCTAssertNil(router.pendingCaptureAction)
        XCTAssertTrue(router.showsKeyboardConnect)
        XCTAssertTrue(router.consumePendingKeyboardConnect())
        XCTAssertFalse(router.consumePendingKeyboardConnect())
    }
}
#endif

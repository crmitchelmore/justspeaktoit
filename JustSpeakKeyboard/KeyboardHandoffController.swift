import Foundation
import SpeakCore

/// App-owned capture path: the containing app's Instant Dictation session
/// records while the keyboard drives it through nonce-scoped App Group
/// records. Used for the selected Model profile and as the fallback
/// when the extension cannot run Apple Speech.
///
/// A tap starts a request while a foreground-started session is ready. Interim text is
/// mirrored from the App Group record, and the final transcript is inserted
/// exactly once after Stop.
@MainActor
final class KeyboardHandoffController: ObservableObject {
    enum Presentation: Equatable {
        case idle
        case starting
        case waitingForApp
        case reconnecting
        /// The keyboard could not open Just Speak itself, so the user has to.
        case openAppManually
        case recording
        case transcribing
        case inserted
        case unavailable
        case cancelled
        case targetChanged
        case historyUnavailable
        case error(KeyboardHandoffRecord.FailureCode)
    }

    @Published private(set) var presentation: Presentation = .idle
    @Published private(set) var liveTranscript = ""
    @Published private(set) var isInstantReady = false
    /// Why the most recent readiness session ended, when there is no live one.
    ///
    /// The keyboard is a separate process and never sees the containing app's
    /// in-memory error message, so this persisted terminal reason is the only
    /// way it can say *why* Instant Dictation is gone instead of offering the
    /// same reconnect prompt for every cause (issue #995). `nil` whenever a
    /// session is live, or when the last one was ended by the user.
    @Published private(set) var instantEndReason: InstantDictationReadinessEndReason?

    /// Called with the transcript immediately after it reaches the document,
    /// so the keyboard can watch it for corrections (#1651) and hand itself
    /// back (issue #1005).
    var onDidInsert: ((String) -> Void)?
    var onIdleStatusChange: (() -> Void)?
    @Published private(set) var savedElsewhere: UUID?
    @Published private(set) var pickupReceipt: String?
    var wallTime: () -> Date = Date.init

    /// Only an explicit button tap may release a saved result for another
    /// field. The app commits History before publishing .completed.
    func keepInHistory(_ id: UUID) {
        guard presentation == .targetChanged, !isSecureField,
              requestID == id, savedElsewhere == id,
              let record = store.record(matching: id), record.phase == .completed,
              let target = record.targetDocumentIdentifier, target != currentDocumentIdentifier else { return }
        store.clear(requestID: id)
        pickupReceipt = "Saved in History."
        savedElsewhere = nil
        requestID = nil
        presentation = .idle
        refresh()
    }

    var hasAppSession: Bool {
        if instantSessionStore.activeSession() != nil || requestID != nil { return true }
        guard let record = store.activeRecord() else { return false }
        return record.phase != .failed && record.phase != .cancelled
    }

    func updateIdleProfile(_ profile: KeyboardDictationProfileOption) {
        self.profile = profile
    }

    /// Whether a keyboard-owned dictation currently owns the caret. A pending
    /// pickup chip must not compete with words the user is saying right now.
    var isInFlight: Bool {
        requestID != nil && presentation != .targetChanged
    }

    private let store: KeyboardHandoffStore
    private let instantSessionStore: KeyboardInstantDictationStore
    private let consumer: KeyboardHandoffConsumer
    private var requestID: UUID?
    private var currentDocumentIdentifier: UUID?
    private var pollTask: Task<Void, Never>?
    private var statusObservation: KeyboardHandoffSignalObservation?
    private var insertText: ((String) -> Void)?
    private var contextBeforeInput: () -> String? = { nil }
    private var leadingSeparator: String?
    private var profile: KeyboardDictationProfileOption?
    // Preferences can change while this keyboard is hidden. The status of
    // an existing take belongs to the snapshot stored with its request.
    private(set) var requestProfile: KeyboardDictationProfileOption?

    /// Live streaming of the app's interims into the field (issue #1004). All
    /// of the "when to mark, when to finalise, when to clear" reasoning lives
    /// in the pure `KeyboardMarkedTextSession`; this class only performs the
    /// proxy calls it asks for.
    private var markedText: KeyboardMarkedTextSession = .init(
        streamsMarkedText: false,
        isSecureField: true
    )
    private var setMarkedText: ((String) -> Void)?
    private var unmarkText: (() -> Void)?
    private var streamsMarkedText = false
    private var isSecureField = true
    /// When this keyboard last wrote marked text, or `nil` when no echo is
    /// outstanding.
    ///
    /// A `setMarkedText` of our own usually makes the host report a selection
    /// change, and that echo must not be mistaken for the user moving the
    /// caret. But a bare "expecting an echo" flag is not attribution: a host
    /// that reports no selection callback for `setMarkedText` leaves it set
    /// indefinitely, so the user's next genuine caret move — minutes later —
    /// is the one that gets swallowed, and streaming carries on writing at a
    /// caret that has moved. An echo is therefore only credited when it
    /// arrives within `selectionEchoWindow` of the write that could have
    /// caused it; anything later is treated as a real caret move and abandons
    /// the stream, which costs only the live preview.
    private var markedTextWrittenAt: ContinuousClock.Instant?
    /// Injected so tests can move time without sleeping.
    private let now: @MainActor () -> ContinuousClock.Instant
    /// How soon after a marked-text write a selection callback can still be
    /// attributed to it. A host echo is same-runloop; this is generous.
    static let selectionEchoWindow = Duration.milliseconds(250)

    /// Safety-net poll cadence. Since #990 the containing app posts a Darwin
    /// `statusChanged` after every write the keyboard is waiting on, so the
    /// poll no longer sets the latency of a partial or of the final insertion
    /// — it only covers a dropped notification. That is why the old 120 ms
    /// in-flight tier is gone: it cost a wake-up eight times a second in an
    /// extension with a hard memory and CPU budget, to save latency that the
    /// notification now removes outright.
    private static let safetyNetPollInterval = Duration.milliseconds(500)

    init(
        store: KeyboardHandoffStore = .shared,
        instantSessionStore: KeyboardInstantDictationStore = .shared,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock().now }
    ) {
        self.store = store
        self.instantSessionStore = instantSessionStore
        self.now = now
        self.consumer = KeyboardHandoffConsumer(store: store)
    }

    func activate(
        documentIdentifier: UUID,
        profile: KeyboardDictationProfileOption,
        streamsMarkedText: Bool = false,
        isSecureField: Bool = true,
        insertText: @escaping (String) -> Void,
        contextBeforeInput: @escaping () -> String? = { nil },
        setMarkedText: ((String) -> Void)? = nil,
        unmarkText: (() -> Void)? = nil
    ) {
        self.currentDocumentIdentifier = documentIdentifier
        self.profile = profile
        self.contextBeforeInput = contextBeforeInput
        self.leadingSeparator = KeyboardTranscriptStreamer.leadingSeparator(contextBeforeInput: contextBeforeInput())
        self.insertText = insertText
        self.setMarkedText = setMarkedText
        self.unmarkText = unmarkText
        self.streamsMarkedText = streamsMarkedText && setMarkedText != nil && unmarkText != nil
        self.isSecureField = isSecureField
        self.markedText = newMarkedTextSession()
        self.markedTextWrittenAt = nil

        pickupReceipt = nil
        if requestID == nil {
            requestID = store.activeRecord(now: wallTime())?.requestID
            if requestID == nil, !isSecureField, store.recentlyExpiredResultID(now: wallTime()) != nil {
                pickupReceipt = "Pickup expired. Saved in History."
            }
        }
        if requestID == nil {
            presentation = .idle
        }
        refresh()
        startPolling()
        observeStatusChanges()
    }

    func deactivate() {
        // Provisional text must never outlive the keyboard that owns it. This
        // runs before anything else, and before the proxy callbacks are let
        // go, so a dismissal mid-stream takes the words back out of the field
        // rather than stranding them there underlined forever. The transcript
        // itself is not lost: #1030 keeps the request alive through dismissal
        // and the completed result is inserted on the next appearance.
        applyMarkedText(markedText.abandon())
        if let requestID, let record = store.record(matching: requestID),
           record.targetDocumentIdentifier == currentDocumentIdentifier {
            endCaptureIfNeeded(record)
        }
        savedElsewhere = nil
        pickupReceipt = nil
        // Stop has committed the app-owned finalisation. Keep its nonce for
        // recovery on return, but never retain an inactive document callback.
        contextBeforeInput = { nil }
        insertText = nil
        setMarkedText = nil
        unmarkText = nil
        markedTextWrittenAt = nil
        // Dropping the observation does not unschedule a wake-up that is
        // already in flight; invalidating it does.
        statusObservation?.invalidate()
        statusObservation = nil
        pollTask?.cancel()
        pollTask = nil
        liveTranscript = ""
        presentation = .idle
    }

    func updateDocumentContext(documentIdentifier: UUID, selectionChanged: Bool, isSecureField: Bool? = nil) {
        if let isSecureField { self.isSecureField = isSecureField }
        if self.isSecureField {
            savedElsewhere = nil
            pickupReceipt = nil
        }
        let previousDocument = currentDocumentIdentifier
        if previousDocument != documentIdentifier {
            // A different field. `textDocumentProxy` already points at it, so
            // the session forgets its ledger without issuing any proxy call —
            // see `KeyboardMarkedTextSession.documentChanged()`.
            markedTextWrittenAt = nil
            applyMarkedText(markedText.documentChanged())
        } else if selectionChanged {
            if consumeAttributableSelectionEcho() == false {
                applyMarkedText(markedText.caretMoved())
            }
        }
        currentDocumentIdentifier = documentIdentifier

        guard let requestID,
              let record = store.record(matching: requestID),
              record.phase != .cancelled, record.phase != .failed,
              let target = record.targetDocumentIdentifier, target != documentIdentifier else {
            return
        }
        if previousDocument == target { endCaptureIfNeeded(record) }
        liveTranscript = ""
        presentation = self.requestID == nil ? .cancelled : .targetChanged
    }

    private func endCaptureIfNeeded(_ record: KeyboardHandoffRecord) {
        switch record.phase {
        case .requested:
            if (try? store.cancel(requestID: record.requestID)) != nil {
                requestID = nil
            }
        case .recording:
            _ = try? store.requestFinish(requestID: record.requestID)
        default:
            return
        }
        KeyboardHandoffSignal.postRequestChanged()
    }

    func start() {
        pickupReceipt = nil
        if let active = store.activeRecord(), active.phase != .cancelled, active.phase != .failed {
            if requestID == nil { requestID = active.requestID }
            refresh()
            return
        }
        if refreshInstantSession()?.isRecovering == true {
            presentation = .reconnecting
            return
        }
        do {
            guard isInstantReady, let currentDocumentIdentifier else {
                presentation = .waitingForApp
                return
            }
            let request = try store.createRequest(
                targetDocumentIdentifier: currentDocumentIdentifier,
                profile: profile
            )
            leadingSeparator = KeyboardTranscriptStreamer.leadingSeparator(contextBeforeInput: contextBeforeInput())
            requestID = request.requestID
            requestProfile = request.profile
            // A new run gets a new ledger. An earlier run in this appearance
            // may have abandoned streaming; that verdict belonged to it.
            markedText = newMarkedTextSession()
            markedTextWrittenAt = nil
            liveTranscript = ""
            presentation = .starting
            KeyboardHandoffSignal.postRequestChanged()
        } catch {
            presentation = .unavailable
        }
    }

    /// Cold start requires a foreground action in the containing app.
    func showConnectionInstructions() {
        refresh()
        guard requestID == nil, presentation == .waitingForApp else { return }
        instantSessionStore.requestSetup()
        KeyboardHandoffSignal.postRequestChanged()
        presentation = .openAppManually
    }

    func cancel() {
        guard presentation != .targetChanged else { return }
        applyMarkedText(markedText.abandon())
        guard let requestID else {
            presentation = .idle
            return
        }
        _ = try? store.cancel(requestID: requestID)
        KeyboardHandoffSignal.postRequestChanged()
        self.requestID = nil
        liveTranscript = ""
        presentation = .cancelled
    }

    func finish() {
        guard let requestID else { return }
        do {
            try store.requestFinish(requestID: requestID)
            presentation = .transcribing
            KeyboardHandoffSignal.postRequestChanged()
        } catch {
            presentation = .error(.invalidRequest)
        }
    }

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.refresh()
                try? await Task.sleep(for: Self.safetyNetPollInterval)
            }
        }
    }

    /// Reads the record the moment the app says it changed, instead of on the
    /// next poll tick (issue #990). Darwin notifications carry no payload, so
    /// this is only a wake-up: the record, its nonce and its phase are still
    /// read and validated from the App Group exactly as the poll does.
    private func observeStatusChanges() {
        guard statusObservation == nil else { return }
        // The observation delivers on the main queue and coalesces to one
        // outstanding wake-up, so this runs straight through instead of
        // spawning a fresh main-actor task per notification: a payload-free
        // Darwin name is globally postable, and a task per post is an
        // unbounded backlog anyone can create on this extension's main actor.
        statusObservation = KeyboardHandoffSignal.observeStatusChanges { [weak self] in
            MainActor.assumeIsolated {
                self?.refresh()
                if self?.requestID == nil { self?.onIdleStatusChange?() }
            }
        }
    }

    private func newMarkedTextSession() -> KeyboardMarkedTextSession {
        KeyboardMarkedTextSession(
            streamsMarkedText: streamsMarkedText,
            isSecureField: isSecureField
        )
    }

    /// Whether this selection callback can be attributed to a marked-text
    /// write of our own. Consumes the expectation either way: at most one echo
    /// is ever credited per write.
    private func consumeAttributableSelectionEcho() -> Bool {
        guard let writtenAt = markedTextWrittenAt else { return false }
        markedTextWrittenAt = nil
        return now() - writtenAt <= Self.selectionEchoWindow
    }

    /// The only place that touches the host's marked text.
    private func applyMarkedText(_ action: KeyboardMarkedTextSession.Action) {
        switch action {
        case .none:
            return
        case let .mark(text):
            markedTextWrittenAt = now()
            setMarkedText?(spaced(text, separator: leadingSeparator))
        case let .finalise(text):
            markedTextWrittenAt = nil
            setMarkedText?(text)
            unmarkText?()
        case .clear:
            markedTextWrittenAt = nil
            setMarkedText?("")
            unmarkText?()
        }
    }

    /// The single place the shared record is re-read: the safety-net poll
    /// tick, the Darwin wake from #990, and the tests that drive both.
    // swiftlint:disable:next function_body_length cyclomatic_complexity
    func refresh() {
        let instantSession = refreshInstantSession()
        guard let requestID else {
            if case .error = presentation { return }
            if presentation == .historyUnavailable { return }
            if instantSession?.isRecovering == true {
                presentation = .reconnecting
                return
            }
            if presentation == .openAppManually, !isInstantReady { return }
            if presentation != .inserted
                && presentation != .cancelled
                && presentation != .targetChanged {
                presentation = isInstantReady ? .idle : .waitingForApp
            }
            return
        }
        let date = wallTime()
        guard let record = store.record(matching: requestID, now: date) else {
            applyMarkedText(markedText.abandon())
            let expired = store.recentlyExpiredResultID(now: date) == requestID
            if !isSecureField, expired || savedElsewhere == requestID {
                pickupReceipt = expired ? "Pickup expired. Saved in History." : "Saved in History."
            }
            savedElsewhere = nil
            presentation = presentation == .targetChanged || expired ? .idle : .error(.timedOut)
            self.requestID = nil
            return
        }
        if record.phase != .failed, record.phase != .cancelled,
           let target = record.targetDocumentIdentifier,
           target != currentDocumentIdentifier {
            markedTextWrittenAt = nil
            applyMarkedText(markedText.documentChanged())
            // Merely observing a different window's record must never stop
            // its recorder. The originating keyboard handles focus changes.
            savedElsewhere = record.phase == .completed && !isSecureField ? requestID : nil
            if savedElsewhere != nil {
                let seconds = Int(ceil(record.expiresAt.timeIntervalSince(date)))
                pickupReceipt = "Return to the original field within \(seconds)s. Saved in History."
            } else {
                pickupReceipt = nil
            }
            liveTranscript = ""
            presentation = .targetChanged
            return
        }
        if savedElsewhere != nil { savedElsewhere = nil }
        if pickupReceipt != nil { pickupReceipt = nil }
        requestProfile = record.profile
        liveTranscript = record.interimTranscript ?? ""

        if instantSession?.isRecovering == true, record.phase == .requested {
            // A rapid retry waits while the app settles the previous capture.
            presentation = .starting
            return
        }
        if !isInstantReady, record.phase == .requested || record.phase == .recording {
            endCaptureIfNeeded(record)
            applyMarkedText(markedText.abandon())
            liveTranscript = ""
            presentation = record.phase == .recording ? .transcribing : .waitingForApp
            return
        }
        switch record.phase {
        case .requested:
            presentation = .starting
        case .recording:
            applyMarkedText(markedText.interim(liveTranscript))
            presentation = .recording
        case .finishRequested, .transcribing:
            presentation = .transcribing
        case .completed:
            guard !isSecureField else { return }
            guard let insertText else {
                presentation = .error(.unknown)
                return
            }
            var insertedText = ""
            if consumer.insertReadyResult(
                requestID: requestID,
                documentIdentifier: currentDocumentIdentifier,
                // Streaming already put provisional words in the field, so the
                // final transcript replaces them in place; with nothing marked
                // — streaming off, a secure field, or an abandoned stream — it
                // is the plain insertion it has always been. Exactly one of the
                // two happens, so the words can be neither doubled nor lost.
                insert: { [weak self] text in
                    guard let self else { return }
                    switch self.markedText.finish(text) {
                    case let .finalise(final):
                        insertedText = self.spaced(final, separator: self.leadingSeparator)
                        self.applyMarkedText(.finalise(insertedText))
                    default:
                        let separator = KeyboardTranscriptStreamer.leadingSeparator(
                            contextBeforeInput: self.contextBeforeInput()
                        )
                        insertedText = self.spaced(text, separator: separator)
                        insertText(insertedText)
                    }
                }
            ) {
                self.requestID = nil
                liveTranscript = ""
                presentation = .inserted
                onDidInsert?(insertedText)
            }
        case .cancelled:
            applyMarkedText(markedText.abandon())
            self.requestID = nil
            presentation = .cancelled
        case .failed:
            applyMarkedText(markedText.abandon())
            self.requestID = nil
            presentation = record.historyWriteFailed == true ? .historyUnavailable : .error(record.failureCode ?? .unknown)
        }
    }

    private func spaced(_ text: String, separator: String?) -> String {
        let context = contextBeforeInput()
        let adjusted = KeyboardTextInsertionFormatter.lowercasingLeadingWordIfMidSentence(
            text,
            contextBeforeInput: context,
            isProperNoun: { KeyboardProperNounChecker.isProperNoun($0) }
        )
        guard let first = adjusted.first, !first.isWhitespace, !".,;:!?)]}".contains(first) else {
            return adjusted
        }
        return (separator ?? "") + adjusted
    }

    @discardableResult
    private func refreshInstantSession() -> KeyboardInstantDictationSession? {
        let session = instantSessionStore.activeSession()
        isInstantReady = session?.isRecovering == false
        instantEndReason = session == nil ? instantSessionStore.lastEndReason : nil
        return session
    }
}

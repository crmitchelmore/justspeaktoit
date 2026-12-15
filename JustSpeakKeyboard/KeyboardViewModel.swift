import Combine
import Foundation
import SpeakCore

/// Top-level keyboard model. Plans the capture path for each appearance and
/// drives either the policy-gated in-extension engine
/// (`KeyboardDirectCaptureSession`) or the Instant Dictation handoff, exposing
/// one surface to the SwiftUI view. Pickup of app-owned transcripts belongs to
/// `KeyboardDeliveryCoordinator`.
@MainActor
final class KeyboardViewModel: ObservableObject {
    struct DirectCaptureCapabilities {
        let microphonePermission: KeyboardCapturePlanner.Permission
        let speechRecognitionPermission: KeyboardCapturePlanner.Permission
        let speechRecognizerAvailable: (String) -> Bool
    }

    enum Mode: Equatable {
        case direct
        case handoff
        case blocked(KeyboardLaunchPolicy.BlockReason)
    }

    @Published private(set) var mode: Mode = .blocked(.fullAccessRequired)
    @Published private(set) var directState: KeyboardDictationMachine.State = .idle
    @Published private(set) var liveText = ""
    @Published private(set) var recognition: KeyboardRecognition?
    @Published private(set) var languageChipLabel: String?
    @Published private(set) var profileChipLabel: String?
    /// What the keyboard may do with a transcript the app has left pending
    /// (issues #1002, #1003). Recomputed on appearance, on every document
    /// change, and on each poll tick.
    @Published private(set) var pickupOffering: KeyboardPickupPolicy.Offering = .none
    @Published private(set) var canUndoLastDictation = false

    let handoff: KeyboardHandoffController

    private let direct: KeyboardDirectCaptureSession
    private let delivery: KeyboardDeliveryCoordinator
    private let handoffStore: KeyboardHandoffStore
    private let preferences: KeyboardDictationPreferencesStore
    private let directCapturePolicy: KeyboardCapturePlanner.DirectCapturePolicy
    private let directCaptureCapabilities: @MainActor () -> DirectCaptureCapabilities
    private var languageSelection = KeyboardLanguageSelection.automaticOnly
    private var profileSelection = KeyboardProfileSelection.directOnly
    private var gesturePreferences: KeyboardGesturePreferences = .default
    private var micGesture = KeyboardMicGestureMachine()
    private var setupTouch = false
    private var handoffForwarder: AnyCancellable?
    private var hasFullAccess = false

    private var currentDocumentIdentifier: UUID?
    private var proxyInsert: ((String) -> Void)?
    private var proxyDeleteBackward: (() -> Void)?
    private var proxySetMarkedText: ((String) -> Void)?
    private var proxyUnmarkText: (() -> Void)?
    private var isSecureField = false
    private var activeInputModeCount = 0
    private var handBack: (() -> Void)?
    private var readContext: KeyboardProxyReader?
    private let corrections: KeyboardCorrectionObserver
    private var undoTracker = KeyboardUndoTracker()
    private var spokenFormattingOptions = SpokenTextFormatterOptions()
    let localEngine: (any KeyboardLocalRoute)?
    @Published private(set) var localDecision: KeyboardLocalDictation.Decision?
    private var failedProfile: KeyboardDictationProfileOption?
    private var localObservation: KeyboardHandoffSignalObservation?
    var localFailureNotice: String? {
        if mode == .direct, localEngine?.canRetryInKeyboard == true { return localEngine?.failureNotice }
        return failedProfile == captureProfile ? localEngine?.failureNotice : nil
    }
    var activeDocumentIdentifier: UUID? { currentDocumentIdentifier }
    private let recovery = KeyboardInterruptedRecoveryCoordinator()
    private let deliveryStore: KeyboardDeliveryStore

    convenience init(
        engine: (any KeyboardDictationEngineProtocol)? = nil,
        capabilities: (@MainActor () -> DirectCaptureCapabilities)? = nil
    ) {
        self.init(
            engine: engine ?? Self.makeDefaultEngine(),
            handoff: KeyboardHandoffController(),
            handoffStore: .shared,
            preferences: .shared,
            deliveryStore: .shared,
            directCapturePolicy: Self.buildDirectCapturePolicy,
            directCaptureCapabilities: capabilities ?? Self.makeDefaultCapabilities
        )
    }

    private static func makeDefaultEngine() -> any KeyboardDictationEngineProtocol {
        #if IOS_KEYBOARD_WEB_CAPTURE
        if #available(macOS 26.0, iOS 26.0, *) {
            return KeyboardWebSpeechEngine()
        }
        #endif
        return KeyboardDictationEngine()
    }

    private static func makeDefaultCapabilities() -> DirectCaptureCapabilities {
        DirectCaptureCapabilities(
            microphonePermission: KeyboardDictationEngine.microphonePermission(),
            speechRecognitionPermission: KeyboardDictationEngine.speechRecognitionPermission(),
            speechRecognizerAvailable: {
                KeyboardDictationEngine.recognizerAvailable(localeIdentifier: $0)
            }
        )
    }

    init(
        engine: any KeyboardDictationEngineProtocol,
        handoff: KeyboardHandoffController,
        handoffStore: KeyboardHandoffStore,
        preferences: KeyboardDictationPreferencesStore,
        deliveryStore: KeyboardDeliveryStore = .shared,
        directCapturePolicy: KeyboardCapturePlanner.DirectCapturePolicy,
        directCaptureCapabilities: @escaping @MainActor () -> DirectCaptureCapabilities,
        corrections: KeyboardCorrectionObserver? = nil
    ) {
        self.corrections = corrections ?? .shared
        localEngine = engine as? KeyboardLocalRoute
        self.direct = KeyboardDirectCaptureSession(engine: engine)
        self.handoff = handoff
        self.handoffStore = handoffStore
        self.preferences = preferences
        self.directCapturePolicy = directCapturePolicy
        self.directCaptureCapabilities = directCaptureCapabilities
        self.deliveryStore = deliveryStore
        self.delivery = KeyboardDeliveryCoordinator(store: deliveryStore, handoff: handoffStore)
        localEngine?.onRecognitionChange = { [weak self] status in
            guard let self, self.mode == .direct, self.direct.isCapturing else { return }
            self.recognition = status
        }
        localEngine?.onPreview = { [weak self] text in
            guard let self, self.mode == .direct, self.direct.isCapturing else { return }
            self.liveText = text
        }
        delivery.context = { [weak self] in
            self?.deliveryContext
        }
        delivery.onOfferingChange = { [weak self] offering in
            self?.pickupOffering = offering
        }
        direct.localeIdentifier = { [weak self] in
            self?.activeLocaleIdentifier ?? ""
        }
        direct.transformFinalTranscript = { [weak self] text in
            guard let self else { return text }
            return SpokenTextFormatter.format(text, options: self.spokenFormattingOptions)
        }
        direct.onStateChange = { [weak self] state, liveText in
            guard let self else { return }
            self.directState = state
            // Keep showing the last preview while the final pass runs.
            if state != .stopping || self.localEngine == nil { self.liveText = liveText }
            if state == .idle || state == .starting { self.recognition = nil }
            if case .failed = state { self.recognition = nil }
            if state == .finished, !liveText.isEmpty {
                self.recovery.discardActive()
            } else if state == .starting || state == .recording {
                self.clearUndo()
            } else if state == .idle {
                self.recovery.discardActive()
            }
        }
        direct.onDidInsert = { [weak self] text in
            guard let self else { return }
            self.recordUndoableInsertion(text)
            self.watchForCorrections(of: text)
            self.delivery.handBackAfterInsertIfPermitted()
        }
        direct.onCaptureCancelled = { [weak self] in
            self?.fallBackToHandoffIfDirectCaptureIsImpossible()
        }
        // Republish nested handoff changes so the shared root view refreshes.
        handoffForwarder = handoff.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        handoff.onIdleStatusChange = { [weak self] in self?.refreshIdleProfile() }
        handoff.onDidInsert = { [weak self] text in
            self?.recordUndoableInsertion(text)
            self?.watchForCorrections(of: text)
            self?.delivery.handBackAfterInsertIfPermitted()
        }
        delivery.onDidDeliver = { [weak self] text in
            self?.recordUndoableInsertion(text)
            self?.watchForCorrections(of: text)
        }
    }

    private static var buildDirectCapturePolicy: KeyboardCapturePlanner.DirectCapturePolicy {
        #if IOS_KEYBOARD_WEB_CAPTURE || IOS_KEYBOARD_DIRECT_CAPTURE
        if #available(macOS 26.0, iOS 26.0, *) { return .enabled }
        #endif
        return .disabled
    }

    var isCapturing: Bool {
        direct.isCapturing
    }

    /// Capture or app handoff is in flight; the quick-switch chips and editing
    /// keys stay disabled until it settles.
    var isBusy: Bool {
        switch mode {
        case .direct:
            return direct.isCapturing
        case .handoff:
            return handoff.presentation == .starting || handoff.presentation == .recording
                || handoff.presentation == .transcribing
        case .blocked:
            return false
        }
    }

    var selectedProfile: KeyboardDictationProfileOption {
        profileSelection.selectedProfile
    }

    /// A resumed request can still be finishing with the previous model.
    /// Keep the picker and the next take on the user's current preference.
    var statusProfile: KeyboardDictationProfileOption? {
        guard mode == .handoff else { return selectedProfile }
        switch handoff.presentation {
        case .starting, .recording, .transcribing, .error:
            return handoff.requestProfile
        default:
            return selectedProfile
        }
    }

    /// Why the selected profile cannot run, as reported by the app; `nil` when it can.
    var profileUnavailableNote: String? {
        if mode == .direct, localDecision?.recordsHere == true { return nil }
        return profileSelection.selectedProfile.unavailableNote
    }

    var profileOptions: [KeyboardDictationProfileOption] {
        profileSelection.availableProfiles
    }

    var selectedProfileIdentifier: String {
        profileSelection.selectedIdentifier
    }

    /// Language belongs to the selected Apple profile, even when rollout
    /// policy routes that profile through the app-owned handoff.
    var showsLanguageChip: Bool {
        profileSelection.route == .directAppleSpeech
    }

    // MARK: - Lifecycle from the input view controller

    // swiftlint:disable:next function_parameter_count
    func activate(
        hasFullAccess: Bool,
        documentIdentifier: UUID,
        // No default: "is this a password field?" is never a question the
        // caller may leave unanswered, and the safe answer to "unknown" is
        // `true` (see `KeyboardViewController.documentIsSecure`).
        isSecureField: Bool,
        activeInputModeCount: Int = 0,
        handBack: (() -> Void)? = nil,
        insertText: @escaping (String) -> Void,
        deleteBackward: @escaping () -> Void,
        contextBeforeInput: @escaping () -> String?,
        contextAfterInput: @escaping () -> String?,
        selectedText: @escaping () -> String? = { nil },
        setMarkedText: ((String) -> Void)? = nil,
        unmarkText: (() -> Void)? = nil
    ) {
        self.hasFullAccess = hasFullAccess
        self.currentDocumentIdentifier = documentIdentifier
        self.isSecureField = isSecureField
        self.activeInputModeCount = activeInputModeCount
        self.handBack = handBack
        self.proxyInsert = insertText
        self.proxyDeleteBackward = deleteBackward
        self.proxySetMarkedText = setMarkedText
        self.proxyUnmarkText = unmarkText
        self.readContext = KeyboardProxyReader(
            before: contextBeforeInput, selected: selectedText, after: contextAfterInput
        )
        // Before any capture starts: an edit made since the last insertion is
        // still in the field exactly as the user left it.
        if corrections.isWatching, let reads = documentReads() { corrections.keyboardDidAppear(reads) }
        direct.attach(KeyboardDocumentSession(
            insertText: insertText,
            deleteBackward: deleteBackward,
            contextBeforeInput: contextBeforeInput,
            contextAfterInput: contextAfterInput
        ))
        handoffStore.recordExtensionObservation(hasFullAccess: hasFullAccess)

        languageSelection = preferences.selection()
        profileSelection = preferences.profileSelection()
        gesturePreferences = preferences.gesturePreferences()
        spokenFormattingOptions = preferences.spokenFormattingOptions()
        failedProfile = nil
        micGesture.reset()
        delivery.reloadPreferences()
        refreshChips()

        delivery.beginAppearance()
        if localEngine != nil {
            localObservation = KeyboardHandoffSignal.observeStatusChanges { [weak self] in
                MainActor.assumeIsolated {
                    guard self?.mode == .direct else { return }
                    self?.refreshIdleProfile()
                }
            }
        }
        configureCaptureMode()
        delivery.refresh()
        delivery.startObserving()
        recoverInterruptedDictationIfNeeded(documentIdentifier: documentIdentifier)
        autoStartIfPreferred()
    }

    private func recoverInterruptedDictationIfNeeded(documentIdentifier: UUID) {
        recovery.recoverPendingIfNeeded(
            currentDocumentIdentifier: documentIdentifier
        ) { [weak self] text, shouldAutoInsert in
            guard let self else { return }
            if shouldAutoInsert,
               !self.isSecureField,
               self.currentDocumentIdentifier == documentIdentifier,
               let insertText = self.proxyInsert {
                let formatted = KeyboardTextInsertionFormatter.formatForInsertion(
                    text,
                    contextBeforeInput: self.readContext?.before(),
                    isProperNoun: { KeyboardProperNounChecker.isProperNoun($0) }
                )
                insertText(formatted)
                self.recordUndoableInsertion(formatted)
                self.watchForCorrections(of: formatted)
                return
            }
            let now = Date()
            let offer = KeyboardPickupOffer(
                text: text,
                source: .app,
                mode: .latePickup,
                createdAt: now,
                expiresAt: now.addingTimeInterval(KeyboardPickupOffer.latePickupLifetime),
                originDocumentIdentifier: documentIdentifier
            )
            _ = self.deliveryStore.publishOffer(offer)
            self.delivery.refresh()
        }
    }

    private var deliveryContext: KeyboardDeliveryContext {
        let isBlocked: Bool
        if case .blocked = mode {
            isBlocked = true
        } else {
            isBlocked = false
        }
        return KeyboardDeliveryContext(
            isBlocked: isBlocked,
            documentIdentifier: currentDocumentIdentifier,
            isSecureField: isSecureField,
            captureInFlight: handoff.isInFlight || direct.isCapturing,
            activeInputModeCount: activeInputModeCount,
            insertText: proxyInsert,
            contextBeforeInput: readContext?.before ?? { nil },
            handBack: handBack
        )
    }

    private func configureCaptureMode() {
        guard let currentDocumentIdentifier, let proxyInsert else { return }
        if let reason = KeyboardLaunchPolicy.blockReason(
            hasFullAccess: hasFullAccess,
            sharedContainerAvailable: handoffStore.isAvailable
        ) {
            handoff.deactivate()
            mode = .blocked(reason)
            return
        }

        let path: KeyboardCapturePlanner.Path
        if let localEngine, directCapturePolicy == .enabled, !isSecureField {
            if failedProfile == captureProfile {
                path = .handoff
            } else {
                let decision = localEngine.choose(captureProfile, hasSession: handoff.hasAppSession)
                localDecision = decision
                path = decision.recordsHere ? .direct : .handoff
            }
        } else if profileSelection.route == .appHandoff || localEngine != nil {
            path = .handoff
        } else {
            path = plannedCapturePath(hasFullAccess: hasFullAccess)
        }
        switch path {
        case .direct:
            handoff.deactivate()
            mode = .direct
            direct.reset()
        case .handoff:
            activateHandoff(
                documentIdentifier: currentDocumentIdentifier,
                proxyInsert: proxyInsert
            )
            mode = .handoff
        case let .blocked(reason):
            mode = .blocked(reason)
        }
    }

    /// One place decides what the hand-off may do to the field, so the secure
    /// rule and the user's streaming preference cannot diverge between the two
    /// ways of entering hand-off mode.
    private func activateHandoff(
        documentIdentifier: UUID,
        proxyInsert: @escaping (String) -> Void
    ) {
        handoff.activate(
            documentIdentifier: documentIdentifier,
            profile: captureProfile,
            streamsMarkedText: delivery.preferences.streamsMarkedText,
            isSecureField: isSecureField,
            insertText: proxyInsert,
            contextBeforeInput: readContext?.before ?? { nil },
            setMarkedText: proxySetMarkedText,
            unmarkText: proxyUnmarkText
        )
    }

    func deactivate() {
        // First, so nothing the teardown below triggers can advertise a target
        // or evaluate an offer for this appearance.
        micGesture.reset()
        delivery.deactivate()
        direct.dispatch(.dismissed)
        localObservation?.invalidate()
        localObservation = nil
        localEngine?.releaseResources()
        localEngine?.skipPolishHere = false
        localDecision = nil
        recognition = nil
        handoff.deactivate()
        proxyInsert = nil
        proxyDeleteBackward = nil
        proxySetMarkedText = nil
        proxyUnmarkText = nil
        handBack = nil
        readContext = nil
        clearUndo()
        corrections.keyboardDidDisappear()
        // No document is open to this keyboard any more, so nothing can be
        // advertised or aimed at even if a late callback does arrive.
        currentDocumentIdentifier = nil
        direct.detachDocument()
    }

    /// Every host callback carries the *current* secure-entry answer, not the
    /// one that was true when the keyboard appeared. A field can turn into a
    /// password field — or focus can move to one — without the keyboard being
    /// dismissed, and the whole delivery surface has to follow that.
    func updateDocumentContext(
        documentIdentifier: UUID,
        selectionChanged: Bool,
        isSecureField: Bool
    ) {
        let changedDocument = currentDocumentIdentifier != documentIdentifier
        let becameSecure = isSecureField && !self.isSecureField
        currentDocumentIdentifier = documentIdentifier
        self.isSecureField = isSecureField
        refreshUndoAvailability()
        noteDocumentChangeForCorrections()
        if becameSecure {
            // Nothing may keep aiming at a field that is now collecting a
            // secret: withdraw the advertisement, drop the chip, and abandon
            // any capture that was going to write into it.
            delivery.withdrawForSecureField()
            switch mode {
            case .direct:
                if direct.isCapturing { direct.dispatch(.targetChanged) }
            case .handoff:
                if handoff.isInFlight { handoff.cancel() }
            case .blocked:
                break
            }
        }
        defer { delivery.refresh() }
        switch mode {
        case .direct:
            // Extension-authored edits update the session anchor before UIKit
            // callbacks arrive. Any other caret or host-text mutation makes
            // the bounded replacement region unprovable and pauses the run.
            if direct.isCapturing,
               changedDocument || !direct.documentAnchorIsCurrent {
                // A new field means the proxy now reads a document this session
                // never wrote to. Drop the anchor first, so the `.targetChanged`
                // failure path cannot delete separator whitespace from the new
                // field on an exact scalar collision between the two contexts.
                if changedDocument {
                    direct.invalidateDocument()
                }
                direct.dispatch(.targetChanged)
            }
        case .handoff:
            handoff.updateDocumentContext(
                documentIdentifier: documentIdentifier,
                selectionChanged: selectionChanged,
                isSecureField: isSecureField
            )
        case .blocked:
            break
        }
    }

    // MARK: - User intents

    func micTouchDown(at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !isSecureField else { return }
        setupTouch = mode == .handoff && handoff.presentation == .waitingForApp
        let supportsPreRoll: Bool
        let isIdle: Bool
        switch mode {
        case .direct:
            supportsPreRoll = true
            isIdle = !direct.isCapturing
        case .handoff:
            supportsPreRoll = handoff.isInstantReady
            isIdle = !handoff.isInFlight && handoff.presentation != .starting && handoff.presentation != .transcribing
        case .blocked:
            return
        }
        applyMicGestureAction(
            micGesture.touchDown(at: timestamp, isIdle: isIdle, supportsPreRoll: supportsPreRoll)
        )
    }

    func micDragMoved(distance: Double) {
        applyMicGestureAction(micGesture.dragMoved(distance: distance))
    }

    func micTouchUp(at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let action = micGesture.touchUp(at: timestamp, preferences: gesturePreferences)
        defer { setupTouch = false }
        // A session may become ready in the other pane while the finger
        // is down. Lifting off Setup must never become a recording command.
        if setupTouch {
            refreshIdleProfile()
            if action == .toggleCapture, mode == .handoff, !isSecureField {
                handoff.showConnectionInstructions()
            }
            return
        }
        applyMicGestureAction(action)
    }

    private func applyMicGestureAction(_ action: KeyboardMicGestureMachine.Action) {
        switch action {
        case .none:
            break
        case .startCapture:
            if !isBusy {
                micTapped()
            }
        case .stopCapture:
            if isBusy {
                micTapped()
            }
        case .cancelPreArmedCapture:
            cancelTapped()
        case .toggleCapture:
            micTapped()
        }
    }

    private func autoStartIfPreferred() {
        guard gesturePreferences.autoStartOnSwitch, !isSecureField, !isBusy else { return }
        if mode == .direct, localEngine != nil { return }
        switch mode {
        case .direct:
            micTapped()
        case .handoff where handoff.isInstantReady:
            micTapped()
        default:
            break
        }
    }

    // In multi-app layouts the keyboard can stay mounted while Settings
    // changes. Refresh before a new take, never while finishing the old one.
    private func refreshIdleProfile() {
        guard !isBusy, !isSecureField, currentDocumentIdentifier != nil,
              mode == .handoff || mode == .direct else { return }
        let latest = preferences.profileSelection()
        let changed = latest != profileSelection
        if !changed {
            if localEngine != nil, mode == .direct || handoff.presentation == .waitingForApp
                || handoff.presentation == .openAppManually || (localDecision == .session && !handoff.hasAppSession) {
                refreshLocalRoute()
            }
            return
        }
        failedProfile = nil
        if latest.selectedProfile != profileSelection.selectedProfile { localEngine?.skipPolishHere = false }
        let routeChanged = latest.route != profileSelection.route || localEngine != nil
        profileSelection = latest
        refreshChips()
        if routeChanged {
            configureCaptureMode()
        } else if mode == .handoff {
            handoff.updateIdleProfile(captureProfile)
        }
    }

    private func refreshLocalRoute() {
        guard let localEngine, failedProfile != captureProfile else { return }
        let next = localEngine.choose(captureProfile, hasSession: handoff.hasAppSession)
        if next != localDecision { configureCaptureMode() }
    }

    func micTapped() {
        guard !isSecureField else { return }
        let wasSetup = mode == .handoff &&
            (handoff.presentation == .waitingForApp || handoff.presentation == .openAppManually)
        refreshIdleProfile()
        if wasSetup && mode == .direct { return }
        switch mode {
        case .direct:
            direct.dispatch(.micTapped)
        case .handoff:
            switch handoff.presentation {
            case .recording:
                handoff.finish()
            case .idle, .inserted, .cancelled, .unavailable, .targetChanged, .historyUnavailable, .error:
                handoff.start()
                // Surface the manual setup steps on this tap if readiness expired.
                if handoff.presentation == .waitingForApp {
                    handoff.showConnectionInstructions()
                }
            case .waitingForApp:
                handoff.showConnectionInstructions()
            case .starting, .transcribing, .openAppManually, .reconnecting:
                break
            }
        case .blocked:
            break
        }
    }

    /// Explicit one-tap pickup of the chip (#1003).
    func insertPendingPickup() {
        delivery.insertPendingPickup()
    }

    /// The user declining the chip. The claim is recorded so it does not come
    /// back on the next appearance; the transcript stays in History.
    func dismissPendingPickup() {
        delivery.dismissPendingPickup()
    }

    func cancelTapped() {
        switch mode {
        case .direct:
            direct.dispatch(.dismissed)
        case .handoff:
            handoff.cancel()
        case .blocked:
            break
        }
    }

    /// Deletes the most recently inserted dictation in one tap after verifying
    /// that the text immediately before the caret still matches.
    func undoLastDictation() {
        guard !isBusy, let proxyDeleteBackward else { return }
        let contextBefore = readContext?.before()
        guard let deleteCount = undoTracker.consumeUndoDeleteCount(
            in: currentDocumentIdentifier,
            contextBeforeInput: contextBefore
        ) else {
            canUndoLastDictation = false
            return
        }
        for _ in 0..<deleteCount {
            proxyDeleteBackward()
        }
        canUndoLastDictation = false
    }

    private func recordUndoableInsertion(_ text: String) {
        undoTracker.recordInsertion(text, in: currentDocumentIdentifier)
        refreshUndoAvailability()
    }

    private func clearUndo() {
        undoTracker.clear()
        canUndoLastDictation = false
    }

    private func refreshUndoAvailability() {
        canUndoLastDictation = !isSecureField && undoTracker.canUndo(
            in: currentDocumentIdentifier,
            contextBeforeInput: readContext?.before()
        )
    }

    func cycleLanguage() {
        guard profileSelection.route == .directAppleSpeech, !isBusy,
              let next = languageSelection.nextQuickIdentifier else {
            return
        }
        languageSelection = preferences.select(next)
        refreshChips()
        configureCaptureMode()
    }

    func skipPolishForThisKeyboard() {
        guard !isBusy, !isSecureField, mode == .handoff, localDecision == .polish,
              handoff.presentation == .waitingForApp, let localEngine else { return }
        localEngine.skipPolishHere = true
        configureCaptureMode()
    }

    func cycleProfile() {
        selectProfile(profileSelection.nextQuickIdentifier)
    }

    func selectProfile(_ identifier: String?) {
        guard !isBusy, identifier != nil else { return }
        let next = preferences.selectProfile(identifier)
        if next.selectedProfile != profileSelection.selectedProfile { localEngine?.skipPolishHere = false }
        failedProfile = nil
        profileSelection = next
        refreshChips()
        configureCaptureMode()
    }

    // MARK: - Direct capture wiring

    private var activeLocaleIdentifier: String {
        TranscriptionLanguageCatalog.localeIdentifier(
            for: captureProfile.languageIdentifier
        )
    }

    private var captureProfile: KeyboardDictationProfileOption {
        let selected = profileSelection.selectedProfile
        guard selected.route == .directAppleSpeech else { return selected }
        return KeyboardDictationProfileOption(
            id: selected.id,
            displayName: selected.displayName,
            chipLabel: selected.chipLabel,
            route: selected.route,
            transcriptionMode: selected.transcriptionMode,
            transcriptionModelIdentifier: selected.transcriptionModelIdentifier,
            languageIdentifier: languageSelection.selectedIdentifier,
            postProcessingEnabled: selected.postProcessingEnabled,
            postProcessingModelIdentifier: selected.postProcessingModelIdentifier
        )
    }

    private func plannedCapturePath(hasFullAccess: Bool) -> KeyboardCapturePlanner.Path {
        guard directCapturePolicy == .enabled else {
            return KeyboardCapturePlanner.path(
                hasFullAccess: hasFullAccess,
                sharedContainerAvailable: handoffStore.isAvailable,
                directCapturePolicy: .disabled,
                microphonePermission: .denied,
                speechRecognitionPermission: .denied,
                speechRecognizerAvailable: false
            )
        }
        let capabilities = directCaptureCapabilities()
        return KeyboardCapturePlanner.path(
            hasFullAccess: hasFullAccess,
            sharedContainerAvailable: handoffStore.isAvailable,
            directCapturePolicy: .enabled,
            microphonePermission: capabilities.microphonePermission,
            speechRecognitionPermission: capabilities.speechRecognitionPermission,
            speechRecognizerAvailable: capabilities.speechRecognizerAvailable(activeLocaleIdentifier)
        )
    }

    /// After a permission-style failure the direct path cannot recover inside
    /// this appearance, so the keyboard degrades to the app-owned handoff.
    private func fallBackToHandoffIfDirectCaptureIsImpossible() {
        guard mode == .direct,
              case let .failed(failure) = direct.state,
              failure == .microphoneUnavailable || failure == .speechRecognitionUnavailable else {
            return
        }
        if localEngine?.canRetryInKeyboard == true { return }
        if localEngine != nil {
            failedProfile = captureProfile
            localDecision = failure == .microphoneUnavailable ? .captureFailed : .recognitionFailed
        }
        enterHandoffMode()
    }

    private func enterHandoffMode() {
        mode = .handoff
        guard let currentDocumentIdentifier, let proxyInsert else { return }
        activateHandoff(
            documentIdentifier: currentDocumentIdentifier,
            proxyInsert: proxyInsert
        )
    }

    private func refreshChips() {
        languageChipLabel = languageSelection.quickIdentifiers.count > 1
            ? KeyboardLanguageSelection.chipLabel(for: languageSelection.selectedIdentifier)
            : nil
        profileChipLabel = profileSelection.availableProfiles.count > 1 ? profileSelection.chipLabel : nil
    }
}

// MARK: - Learned corrections (#1651)

extension KeyboardViewModel {
    /// What the proxy can read of the open field right now; `nil` when no
    /// field is open to this appearance. A password field is never read.
    private func documentReads() -> KeyboardDocumentReads? {
        guard let currentDocumentIdentifier, let readContext else { return nil }
        guard !isSecureField else {
            return KeyboardDocumentReads(
                documentIdentifier: currentDocumentIdentifier, isSecureField: true, before: nil, after: nil
            )
        }
        return KeyboardDocumentReads(
            documentIdentifier: currentDocumentIdentifier,
            isSecureField: false,
            before: readContext.before(),
            selected: readContext.selected(),
            after: readContext.after()
        )
    }

    private func noteDocumentChangeForCorrections() {
        guard corrections.isWatching, let reads = documentReads() else { return }
        corrections.documentChanged(reads)
    }

    private func watchForCorrections(of text: String) {
        guard let reads = documentReads() else { return }
        corrections.didInsert(text, into: reads)
    }
}

/// The proxy reads a learned-correction watch needs (#1651).
private struct KeyboardProxyReader {
    let before: () -> String?
    let selected: () -> String?
    let after: () -> String?
}

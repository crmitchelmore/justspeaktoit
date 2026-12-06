#if os(iOS)
import AVFoundation
import Foundation
import SpeakCore
import UIKit
import os.log

private let logger = SpeakLogger.logger(category: "AudioSessionManager")

/// Manages iOS audio session configuration for recording and transcription.
@MainActor
public final class AudioSessionManager: ObservableObject {
    @Published private(set) public var isConfigured = false
    @Published private(set) public var currentRoute: String = "Unknown"
    @Published private(set) public var lastError: Error?

    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?

    // Injectable system boundaries for lifecycle tests; production uses AVAudioSession.
    var permissionStatus: (() -> Bool)?
    var permissionRequest: ((@escaping @Sendable (Bool) -> Void) -> Void)?
    var configureRecording: (() async throws -> Void)?
    var deactivateRecording: (() -> Void)?
    var applicationIsInForeground: () -> Bool = { UIApplication.shared.applicationState != .background }

    /// A registered audio-session callback. The owner is held weakly so
    /// entries registered by a transcriber are pruned automatically once that
    /// transcriber is deallocated.
    private struct Observer<Handler> {
        weak var owner: AnyObject?
        let handler: Handler
    }

    private var interruptionObservers: [UUID: Observer<(Bool) -> Void>] = [:]
    private var routeChangeObservers: [UUID: Observer<(AVAudioSession.RouteChangeReason) -> Void>] = [:]

    public init() {
        setupNotificationObservers()
    }

    /// Registers an interruption handler. Unlike a single-slot closure,
    /// multiple observers (one per transcriber) can coexist; each is invoked
    /// on every interruption. The returned token can be passed to
    /// `removeInterruptionObserver(_:)`; otherwise the entry is pruned once
    /// `owner` deallocates.
    @discardableResult
    public func addInterruptionObserver(
        owner: AnyObject,
        _ handler: @escaping (Bool) -> Void
    ) -> UUID {
        let token = UUID()
        interruptionObservers[token] = Observer(owner: owner, handler: handler)
        return token
    }

    public func removeInterruptionObserver(_ token: UUID) {
        interruptionObservers.removeValue(forKey: token)
    }

    /// Registers a route-change handler. Same multicast semantics as
    /// `addInterruptionObserver(owner:_:)`.
    @discardableResult
    public func addRouteChangeObserver(owner: AnyObject, _ handler: @escaping () -> Void) -> UUID {
        addRouteChangeObserver(owner: owner) { _ in handler() }
    }

    @discardableResult
    func addRouteChangeObserver(
        owner: AnyObject,
        _ handler: @escaping (AVAudioSession.RouteChangeReason) -> Void
    ) -> UUID {
        let token = UUID()
        routeChangeObservers[token] = Observer(owner: owner, handler: handler)
        return token
    }

    public func removeRouteChangeObserver(_ token: UUID) {
        routeChangeObservers.removeValue(forKey: token)
    }

    deinit {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = routeChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Configure audio session for recording with speech recognition.
    ///
    /// The two configuration calls are attempted separately so a failure can be
    /// attributed to the exact step, and both throw an
    /// ``AudioSessionConfigurationError`` carrying the decoded `OSStatus` code
    /// plus a snapshot of the live session state.
    public func configureForRecording() async throws {
        try Task.checkCancellation()
        if let configureRecording {
            try await configureRecording()
            try Task.checkCancellation()
            isConfigured = true
            return
        }
        let session = AVAudioSession.sharedInstance()

        let categories = KeyboardHandoffStartDiagnosis.sessionCategories(
            applicationIsInForeground: applicationIsInForeground()
        )
        if categories.first == .mixable {
            // From the background (for example a keyboard hand-off while
            // another app is in front, issue #1469) never switch the active
            // session to non-mixable: iOS refuses it and can interrupt the
            // readiness session, after which recording cannot restart until
            // the app is opened.
            try configureCategory(on: session, mixWithOthers: true)
            try await activate(session)
        } else {
            try await configureForegroundRecording(on: session)
        }
        await applyPreferredInput(on: session)

        try Task.checkCancellation()
        lastError = nil
        isConfigured = true
        updateCurrentRoute()

        let inputRoute = Self.routeDescription(ports: session.currentRoute.inputs)
        logger.info("Configured for recording: \(inputRoute, privacy: .public)")
    }

    /// Recording options common to both the isolated and mixable configurations.
    /// `allowBluetooth` enables headsets, `defaultToSpeaker` improves UX, and the
    /// A2DP variant keeps high-quality Bluetooth output available.
    private static let baseRecordingOptions: AVAudioSession.CategoryOptions =
        [.allowBluetooth, .defaultToSpeaker, .allowBluetoothA2DP]

    /// Applies the `playAndRecord`/`measurement` category, optionally adding
    /// `mixWithOthers` so the session can activate from the background without
    /// interrupting other audio.
    private func configureCategory(on session: AVAudioSession, mixWithOthers: Bool) throws {
        var options = Self.baseRecordingOptions
        if mixWithOthers { options.insert(.mixWithOthers) }
        do {
            try session.setCategory(.playAndRecord, mode: .measurement, options: options)
        } catch {
            throw configurationFailure(.setCategory, error, session)
        }
    }

    /// Activates the session, retrying transient `cannotInterruptOthers` failures
    /// with a short back-off before surfacing a diagnostic error. `maxAttempts`
    /// caps the retries: pass `1` to fail fast when a fallback path will handle
    /// the failure.
    private func activate(
        _ session: AVAudioSession,
        maxAttempts: Int = AudioSessionActivation.defaultMaxAttempts
    ) async throws {
        do {
            try await AudioSessionActivation.activate(maxAttempts: maxAttempts) {
                try session.setActive(true, options: .notifyOthersOnDeactivation)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw configurationFailure(.setActive, error, session)
        }
    }

    /// Builds a diagnostic error for a failed configuration step, snapshotting
    /// the live session state so production failures are traceable from logs.
    private func configurationFailure(
        _ operation: AudioSessionConfigurationError.Operation,
        _ error: Error,
        _ session: AVAudioSession
    ) -> AudioSessionConfigurationError {
        let failure = AudioSessionConfigurationError(
            operation: operation,
            underlying: error as NSError,
            diagnostics: Self.diagnostics(for: session)
        )
        lastError = failure
        isConfigured = false
        return failure
    }

    /// Snapshots the current audio session state into a transferable value.
    static func diagnostics(for session: AVAudioSession) -> AudioSessionDiagnostics {
        AudioSessionDiagnostics(
            category: session.category.rawValue,
            mode: session.mode.rawValue,
            options: describe(options: session.categoryOptions),
            isOtherAudioPlaying: session.isOtherAudioPlaying,
            inputRoute: routeDescription(ports: session.currentRoute.inputs),
            outputRoute: routeDescription(ports: session.currentRoute.outputs)
        )
    }

    /// Describes the audio route using stable, non-localised `portType`
    /// identifiers (e.g. `MicrophoneBuiltIn`, `BluetoothHFP`, `Speaker`) rather
    /// than `portName`, which can leak personal device names (e.g. a user's
    /// AirPods) into logs and is localised.
    private static func routeDescription(ports: [AVAudioSessionPortDescription]) -> String {
        ports.isEmpty ? "none" : ports.map(\.portType.rawValue).joined(separator: "+")
    }

    /// Deactivate audio session when done recording.
    ///
    /// Skipped while ``activeSessionHold`` reports that keyboard readiness is
    /// still recording on the same mixable session (issue #1469): deactivating
    /// would stop it, and a background app cannot start recording again. The
    /// hold is not cleared per request, because a cancelled transcriber can
    /// release the session after the request has already ended.
    public func deactivate() {
        if let deactivateRecording {
            deactivateRecording()
            RecordingAudioSessionEvents.shared.didDeactivate()
            isConfigured = false
            return
        }
        // Honoured only while the session is still the mixable one readiness
        // records on; a foreground capture's isolated session deactivates.
        let session = AVAudioSession.sharedInstance()
        if Self.activeSessionHold?() == true, session.categoryOptions.contains(.mixWithOthers) {
            isConfigured = false
            logger.info("Kept session active for keyboard readiness")
            return
        }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            RecordingAudioSessionEvents.shared.didDeactivate()
            isConfigured = false
            logger.info("Deactivated")
        } catch {
            logger.error("Failed to deactivate: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Check if microphone permission is granted.
    public func hasMicrophonePermission() -> Bool {
        permissionStatus?() ?? (AVAudioSession.sharedInstance().recordPermission == .granted)
    }

    /// Request microphone permission.
    public func requestMicrophonePermission() async -> Bool {
        let request = permissionRequest ?? { completion in
            AVAudioSession.sharedInstance().requestRecordPermission(completion)
        }
        return await CancellablePermissionRequest.request(request)
    }

    // MARK: - Private

    private func setupNotificationObservers() {
        // Interruption observer (phone calls, Siri, etc.)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.handleInterruption(notification)
        }

        // Route change observer (headphones plugged/unplugged, Bluetooth changes)
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.handleRouteChange(notification)
        }
    }

    private func handleInterruption(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue)
        else { return }

        switch type {
        case .began:
            logger.info("Interruption began")
            notifyInterruptionObservers(began: true)

        case .ended:
            logger.info("Interruption ended")
            // Check if we should resume
            if let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt {
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                if options.contains(.shouldResume) {
                    logger.info("Should resume after interruption")
                }
            }
            notifyInterruptionObservers(began: false)

        @unknown default:
            break
        }
    }

    private func notifyInterruptionObservers(began: Bool) {
        for (token, observer) in interruptionObservers {
            guard observer.owner != nil else {
                interruptionObservers.removeValue(forKey: token)
                continue
            }
            observer.handler(began)
        }
    }

    private func notifyRouteChangeObservers(reason: AVAudioSession.RouteChangeReason) {
        for (token, observer) in routeChangeObservers {
            guard observer.owner != nil else {
                routeChangeObservers.removeValue(forKey: token)
                continue
            }
            observer.handler(reason)
        }
    }

    private func handleRouteChange(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue)
        else { return }

        logger.info("Route changed: \(String(describing: reason), privacy: .public)")
        updateCurrentRoute()
        refreshPreferredInputStatus()
        notifyRouteChangeObservers(reason: reason)
    }

    private func updateCurrentRoute() {
        let route = AVAudioSession.sharedInstance().currentRoute
        if let input = route.inputs.first {
            currentRoute = input.portName
        } else {
            currentRoute = "No input"
        }
    }
}

extension AudioSessionManager {
    /// Set by keyboard readiness while it keeps recording through a background
    /// dictation, so a finishing transcriber leaves the shared session active.
    static var activeSessionHold: (() -> Bool)?
    /// The exact options of the mixable recording session. Keyboard readiness
    /// holds its session open with these, so a background hand-off finds the
    /// category already in place and does not reconfigure an active session.
    static let mixableRecordingOptions: AVAudioSession.CategoryOptions =
        baseRecordingOptions.union(.mixWithOthers)

    private static func describe(options: AVAudioSession.CategoryOptions) -> String {
        var names: [String] = []
        if options.contains(.mixWithOthers) { names.append("mixWithOthers") }
        if options.contains(.duckOthers) { names.append("duckOthers") }
        if options.contains(.allowBluetooth) { names.append("allowBluetooth") }
        if options.contains(.defaultToSpeaker) { names.append("defaultToSpeaker") }
        if options.contains(.interruptSpokenAudioAndMixWithOthers) {
            names.append("interruptSpokenAudioAndMixWithOthers")
        }
        if options.contains(.allowBluetoothA2DP) { names.append("allowBluetoothA2DP") }
        if options.contains(.allowAirPlay) { names.append("allowAirPlay") }
        if #available(iOS 14.5, *), options.contains(.overrideMutedMicrophoneInterruption) {
            names.append("overrideMutedMicrophoneInterruption")
        }
        return names.isEmpty ? "none" : names.joined(separator: ",")
    }

    private func configureForegroundRecording(on session: AVAudioSession) async throws {
        do {
            // Preferred: an isolated (non-mixable) measurement session for the
            // cleanest capture. Fail fast (no retry back-off): in the foreground
            // this succeeds on the first attempt, and when it can't (a background
            // trigger is *guaranteed* to be refused with cannotInterruptOthers)
            // there is no point burning the retry budget before falling back to a
            // mixable session below.
            try configureCategory(on: session, mixWithOthers: false)
            try await activate(session, maxAttempts: 1)
        } catch let error as AudioSessionConfigurationError
            where error.operation == .setActive
            && AudioSessionActivation.isCannotInterruptOthers(error.underlying) {
            // A `cannotInterruptOthers` rejection is how the system refuses a
            // *non-mixable* session that tries to go active from the background
            // (Action Button / Shortcuts / Siri). Re-configure as a *mixable*
            // session and try again — mixable sessions are allowed to activate
            // from the background because they don't interrupt other audio. Keep
            // the retry back-off here to ride out a transient owner still tearing
            // its own session down.
            try configureCategory(on: session, mixWithOthers: true)
            try await activate(session)
        }
    }
}

#endif

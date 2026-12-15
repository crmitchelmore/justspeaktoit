import SwiftUI
import SpeakCore
import SpeakiOSLib
import SpeakiOSLlama
import SpeakSync
import UIKit
import UserNotifications

/// Calls a background-fetch completion handler exactly once, whichever of the
/// reconciliation and its time bound gets there first. Calling it twice is a
/// UIKit contract violation; never calling it costs the app future background
/// delivery opportunities.
@MainActor
private final class OneShotBackgroundFetchCompletion {
    private var handler: ((UIBackgroundFetchResult) -> Void)?

    init(_ handler: @escaping (UIBackgroundFetchResult) -> Void) {
        self.handler = handler
    }

    func complete(_ result: UIBackgroundFetchResult) {
        guard let handler else { return }
        self.handler = nil
        handler(result)
    }
}

/// SpeakiOSTests run inside this app. A real launch starts CloudKit key sync,
/// push registration, the Watch session and the full SwiftUI tree (first-run
/// onboarding, hands-free, shared-import drain), whose main-actor work races
/// the tests' own timing on slow hosted simulators. XCTest sets this variable
/// only in a hosting process; UI tests launch the app without it.
enum HostedUnitTestLaunch {
    static let isActive = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
}

final class SpeakiOSAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Well inside iOS's background-notification allowance, and far longer
    /// than a routine incremental sync needs.
    static let historyPushCompletionBudget: TimeInterval = 20

    private var memoryWarningObserver: NSObjectProtocol?

    deinit {
        if let memoryWarningObserver { NotificationCenter.default.removeObserver(memoryWarningObserver) }
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // A new app process cannot own the previous process's recording. Reset
        // before launch actions can start a session, never on foreground entry.
        SharedTranscriptionState.shared.clearRecordingState()
        // Next, so a crash anywhere else in launch is reported, but only after
        // the user agreed to send diagnostics. Test runs and DEBUG builds start
        // the SDK disabled.
        SentryManager.start()
        SentryManager.observeConsent()
        if HostedUnitTestLaunch.isActive { return true }
        // Downloaded transcription models run in process; registering does no
        // file or model work until a model is downloaded or used.
        IOSLocalTranscriptionEngines.register(CompositeIOSLocalTranscriptionEngine())
        #if IOS_KEYBOARD_WEB_CAPTURE
        KeyboardModelPublisher.foreground()
        #endif
        // Downloaded cleanup models run on llama.cpp compiled into the app. The
        // model is loaded per cleanup and freed after it; a memory warning
        // stops a running cleanup, which keeps the original transcript.
        let cleanupEngine = LlamaRuntimeCleanupEngine()
        IOSLocalCleanupEngines.register(cleanupEngine)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { _ in
            cleanupEngine.releaseMemory()
        }
        iOSHistoryManager.resetSyncStateIfContainerChanged()
        UNUserNotificationCenter.current().delegate = self
        TranscriptReadyNotificationRoute.reconcileDisabledPreference()
        Task { await TranscriptReadyNotificationRoute.registerCategory() }
        application.registerForRemoteNotifications()
        // Watch file transfers launch the app in the background; the session
        // must be activated during launch so queued captures are delivered.
        if FeatureFlags.watchCaptureEnabled {
            WatchCaptureReceiver.shared.activate()
        }
        Task { @MainActor in
            _ = await AppSettings.shared.syncCloudKitKeys()
        }
        if let shortcutItem = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem {
            return !handleQuickAction(shortcutItem, application: application)
        }
        return true
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        // The history subscription's push was created but never handled, so a
        // transcript made on the Mac or the watch only reached this phone at
        // the next launch (issue #1007). Route it to the history engine and
        // leave every other push to the API-key sync as before.
        if HistorySyncPushRouting.isHistoryChange(userInfo) {
            // A full CloudKit reconciliation is unbounded: it fetches every
            // page and uploads every pending entry. iOS gives a background
            // notification a limited allowance and reduces future delivery
            // when a handler overruns it, so report a result on a bound of our
            // own and let the reconciliation finish under a background task —
            // an unfinished pass stays recoverable through the engine's queued
            // follow-up and the next trigger.
            let backgroundTask = application.beginBackgroundTask(withName: "HistoryPushReconciliation")
            let completion = OneShotBackgroundFetchCompletion(completionHandler)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.historyPushCompletionBudget))
                completion.complete(.newData)
            }
            Task { @MainActor in
                await iOSHistoryManager.shared.triggerSync()
                completion.complete(.newData)
                if backgroundTask != .invalid {
                    application.endBackgroundTask(backgroundTask)
                }
            }
            return
        }
        Task { @MainActor in
            let synced = await AppSettings.shared.syncCloudKitKeys()
            completionHandler(synced ? .newData : .noData)
        }
    }

    func application(
        _ application: UIApplication,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(handleQuickAction(shortcutItem, application: application))
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Generic completion notices are background-only. Unrelated notifications
        // retain the preexisting default (no foreground presentation).
        completionHandler([])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let content = response.notification.request.content
        TranscriptReadyNotificationRoute.receive(
            category: content.categoryIdentifier,
            action: response.actionIdentifier,
            userInfo: content.userInfo,
            completion: completionHandler
        )
    }

    private func handleQuickAction(_ shortcutItem: UIApplicationShortcutItem, application: UIApplication) -> Bool {
        guard shortcutItem.type == HomeScreenQuickAction.transcribe else { return false }

        let backgroundTask = application.beginBackgroundTask(withName: "HomeScreenQuickActionTranscribe")
        Task { @MainActor in
            defer {
                if backgroundTask != .invalid {
                    application.endBackgroundTask(backgroundTask)
                }
            }
            // Shared with capture deep links so the two cannot drift. This used
            // to branch on `isRunning` (so a press during start-up silently did
            // nothing instead of cancelling) and stop with no destination, which
            // copied to the clipboard even for "Save to History Only" users.
            await CaptureCommandRunner.perform(.toggle)
        }
        return true
    }
}

@main
struct SpeakiOSApp: App {
    @UIApplicationDelegateAdaptor(SpeakiOSAppDelegate.self) private var appDelegate
    @ObservedObject private var deepLinkRouter = DeepLinkRouter.shared
    @ObservedObject private var keyboardInstantDictation = KeyboardInstantDictationCoordinator.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            if HostedUnitTestLaunch.isActive {
                Color.clear
            } else {
                self.appContent
            }
        }
    }

    private var appContent: some View {
        ContentView()
            .tint(.brandAccent)
            .environmentObject(deepLinkRouter)
            .sheet(isPresented: Binding(
                get: { FeatureFlags.iOSKeyboardEnabled && deepLinkRouter.showsKeyboardConnect },
                set: { deepLinkRouter.showsKeyboardConnect = $0 }
            )) {
                KeyboardConnectSheet()
            }
            .environment(\.iOSKeyboardEnabled, FeatureFlags.iOSKeyboardEnabled)
            .environment(
                \.iOSKeyboardDirectCaptureEnabled,
                FeatureFlags.iOSKeyboardDirectCaptureEnabled
            )
            .onOpenURL { url in
                deepLinkRouter.handle(url)
                runPendingCaptureAction()
                runPendingKeyboardConnect()
            }
            .task {
                // A link that cold-launched the app is queued before the
                // scene is active; drain it once the view is up.
                runPendingCaptureAction()
                IOSSystemResourceMonitor.shared.start()
                guard FeatureFlags.iOSKeyboardEnabled else {
                    KeyboardInstantDictationStore.shared.setEnabled(false)
                    return
                }
                keyboardInstantDictation.activate()
                runPendingKeyboardConnect()
            }
            .onChange(of: scenePhase) { _, newPhase in
                #if IOS_KEYBOARD_WEB_CAPTURE
                if newPhase == .inactive { KeyboardModelPublisher.foreground() }
                #endif
                guard newPhase == .active else { return }
                runPendingCaptureAction()
                if FeatureFlags.iOSKeyboardEnabled {
                    #if IOS_KEYBOARD_WEB_CAPTURE
                    KeyboardModelPublisher.foreground()
                    #endif
                    keyboardInstantDictation.activate()
                    runPendingKeyboardConnect()
                }
                // Foreground entry reconciles Watch imports interrupted by
                // suspension and replays unconfirmed acks (issue #674).
                if FeatureFlags.watchCaptureEnabled {
                    WatchCaptureReceiver.shared.reconcilePendingWork()
                }
            }
    }

    /// Legacy links and a fresh setup tap can present instructions. Starting
    /// the microphone always needs a separate tap inside the foreground app.
    private func runPendingKeyboardConnect() {
        guard FeatureFlags.iOSKeyboardEnabled, scenePhase == .active else { return }
        let requested = KeyboardInstantDictationStore.shared.consumeSetupRequest()
        if deepLinkRouter.consumePendingKeyboardConnect() || requested {
            deepLinkRouter.showsKeyboardConnect = true
        }
    }

    /// Performs a capture deep link once the scene is actually active.
    ///
    /// A `justspeaktoit://start` link can cold-launch the app, and the URL
    /// arrives before the scene is foreground enough to open a microphone, so
    /// the router queues the command and this drains it from `onOpenURL`, the
    /// first `task`, and every return to `.active`.
    private func runPendingCaptureAction() {
        guard scenePhase == .active else { return }
        guard let link = deepLinkRouter.consumePendingCaptureAction() else { return }
        Task { @MainActor in
            // The whole link, not just its verb: `dictate` also has to wait for
            // the capture to end and hand the transcript back to the caller.
            await CaptureCommandRunner.perform(link)
        }
    }
}

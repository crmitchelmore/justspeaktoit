import ProjectDescription
import Foundation

// Alpha/Stable is independent of the direct/App Store capability mode.
let releaseTrain = ProcessInfo.processInfo.environment["TUIST_RELEASE_TRAIN"] ?? "stable"
precondition(["stable", "alpha"].contains(releaseTrain), "Unknown release train")
let manifestRoot = URL(fileURLWithPath: #file).deletingLastPathComponent()
let trainCatalogue = try! JSONDecoder().decode(
    [String: [String: String]].self,
    from: Data(contentsOf: manifestRoot.appendingPathComponent("Sources/SpeakCore/Resources/ReleaseTrains.json"))
)
let trainConfiguration = trainCatalogue[releaseTrain]!
let stableConfiguration = trainCatalogue["stable"]!
let isAlphaBuild = releaseTrain == "alpha"
func trainValue(_ key: String) -> String { trainConfiguration[key]! }
func trainIdentifier(_ stable: String) -> String {
    guard isAlphaBuild else { return stable }
    let parent = stableConfiguration["iosBundleIdentifier"]!
    if stable == parent || stable.hasPrefix(parent + ".") {
        return trainValue("iosBundleIdentifier") + stable.dropFirst(parent.count)
    }
    return stable + ".alpha"
}
// Generate Alpha plists/entitlements without modifying their Stable originals.
func trainPlistPath(_ original: String) -> String {
    guard isAlphaBuild else { return original }
    let data = try! Data(contentsOf: manifestRoot.appendingPathComponent(original))
    let plist = try! PropertyListSerialization.propertyList(from: data, format: nil)
    func transform(_ value: Any) -> Any {
        if let string = value as? String {
            var result = string
            let keys = ["iosBundleIdentifier", "iosAppGroup", "watchAppGroup", "iosCloudContainer",
                        "cloudContainer", "macKVStoreIdentifier", "iosKVStoreIdentifier", "transportServiceType", "feedURL", "arm64FeedURL"]
            for key in keys.sorted(by: { stableConfiguration[$0]!.count > stableConfiguration[$1]!.count }) {
                let old = stableConfiguration[key]!
                // Whole identifiers, including entitlement team-prefix variables.
                if result == old || result.hasSuffix(")" + old) {
                    result = result.replacingOccurrences(of: old, with: trainValue(key))
                    break
                }
            }
            if result.hasSuffix("com.justspeaktoit.shared") { result += ".alpha" }
            return result
        }
        if let array = value as? [Any] { return array.map(transform) }
        if let dictionary = value as? [String: Any] { return dictionary.mapValues(transform) }
        return value
    }
    var transformed = transform(plist) as! [String: Any]
    if original.hasSuffix(".plist") {
        transformed["SpeakReleaseTrain"] = releaseTrain
        transformed["CFBundleDisplayName"] = trainValue("displayName")
        transformed["CFBundleName"] = trainValue("displayName")
        if original.hasPrefix("Config/AppInfo") { transformed["CFBundleIconFile"] = "AppIconAlpha" }
    }
    let relative = ".build/release-train/alpha/" + original
    let target = manifestRoot.appendingPathComponent(relative)
    try! FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! PropertyListSerialization.data(fromPropertyList: transformed, format: .xml, options: 0).write(to: target)
    return relative
}

// Read version from VERSION file
let version: String = {
    let versionFile = URL(fileURLWithPath: #file)
        .deletingLastPathComponent()
        .appendingPathComponent("VERSION")
    return (try? String(contentsOf: versionFile, encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0.1.0"
}()

let appProfileName = ProcessInfo.processInfo.environment["APP_PROFILE_NAME"]
let widgetProfileName = ProcessInfo.processInfo.environment["WIDGET_PROFILE_NAME"]
let keyboardProfileName = ProcessInfo.processInfo.environment["KEYBOARD_PROFILE_NAME"]
// Tuist forwards only `TUIST_`-prefixed variables into manifest evaluation.
let shareProfileName = ProcessInfo.processInfo.environment["TUIST_SHARE_PROFILE_NAME"]
    ?? ProcessInfo.processInfo.environment["SHARE_PROFILE_NAME"]
let watchProfileName = ProcessInfo.processInfo.environment["TUIST_WATCH_PROFILE_NAME"]
let watchWidgetProfileName = ProcessInfo.processInfo.environment["TUIST_WATCH_WIDGET_PROFILE_NAME"]
let macAppStoreProfileName = ProcessInfo.processInfo.environment["TUIST_MAC_PROFILE_NAME"]
    ?? ProcessInfo.processInfo.environment["MAC_PROFILE_NAME"]

var iosAppSettings: [String: SettingValue] = [
    "ASSETCATALOG_COMPILER_APPICON_NAME": .string(isAlphaBuild ? "AppIconAlpha" : "AppIcon"),
    "CURRENT_PROJECT_VERSION": "1",
    "MARKETING_VERSION": "\(version)"
]

// Build-time feature flags for iOS. The keyboard extension and its direct
// capture path are independent rollout decisions: TestFlight can ship the
// handoff-only keyboard without touching microphone/Speech permissions in the
// extension process.
// `TUIST_IOS_KEYBOARD=1 tuist generate` is the only way to include the custom
// keyboard extension in the generated project and host app. The matching Swift
// condition gates app activation and setup UI (see SpeakiOSApp/FeatureFlags.swift).
let iosKeyboardFlag = (ProcessInfo.processInfo.environment["TUIST_IOS_KEYBOARD"] ?? "").lowercased()
let isIOSKeyboardEnabled = ["1", "true", "yes"].contains(iosKeyboardFlag)
let iosKeyboardDirectCaptureFlag = (
    ProcessInfo.processInfo.environment["TUIST_IOS_KEYBOARD_DIRECT_CAPTURE"] ?? ""
).lowercased()
let isIOSKeyboardDirectCaptureEnabled = ["1", "true", "yes"].contains(iosKeyboardDirectCaptureFlag)
// Only the owner-only Alpha worker and its unsigned CI fixture opt in.
// Never infer WebKit capture from the train or the legacy native flag.
let isIOSKeyboardWebCaptureEnabled = ProcessInfo.processInfo.environment["TUIST_IOS_KEYBOARD_WEB_CAPTURE"] == "1"
if isIOSKeyboardWebCaptureEnabled {
    precondition(isAlphaBuild && isIOSKeyboardEnabled && !isIOSKeyboardDirectCaptureEnabled,
                 "Web capture requires the Alpha keyboard with native capture disabled")
}
// `TUIST_WATCH_APP=1 tuist generate` includes the Apple Watch companion app
// and defines `WATCH_APP_FEATURE`, which gates the iPhone-side
// WatchConnectivity receiver (see SpeakiOSApp/FeatureFlags.swift). Off by
// default so CI and release signing are unaffected until a provisioning
// profile exists for the watch bundle id.
let watchAppFlag = (ProcessInfo.processInfo.environment["TUIST_WATCH_APP"] ?? "").lowercased()
let isWatchAppEnabled = ["1", "true", "yes"].contains(watchAppFlag)
// `TUIST_IOS_SHARE_EXTENSION=1 tuist generate` includes the Share Sheet
// extension for existing recordings (issue #1020) and defines
// `IOS_SHARE_EXTENSION_FEATURE`. Off by default for the same reason the watch
// app and the keyboard are: an extension needs its own App ID, its own App
// Group registration and its own provisioning profile, and release signing
// must not start failing before those exist. The App Group inbox the
// extension writes to is drained by the app whether or not the extension is
// built, so nothing in the shipped app changes while the flag is off.
let shareExtensionFlag = (
    ProcessInfo.processInfo.environment["TUIST_IOS_SHARE_EXTENSION"] ?? ""
).lowercased()
let isShareExtensionEnabled = ["1", "true", "yes"].contains(shareExtensionFlag)
var iosActiveCompilationConditions: [String] = []
var iosTestSettings: [String: SettingValue] = [:]
// Bundle the same train-specific entitlements used by the signed targets.
func iosTestEntitlements(_ path: String) -> ResourceFileElement {
    .glob(pattern: .relativeToRoot(trainPlistPath(path)))
}
var iosTestResourceElements: [ResourceFileElement] = [
    iosTestEntitlements("SpeakiOS.entitlements"),
    iosTestEntitlements("JustSpeakToItWidgetExtension/JustSpeakToItWidgetExtension.entitlements")
]

if isIOSKeyboardEnabled {
    iosActiveCompilationConditions.append("IOS_KEYBOARD_FEATURE")
    iosTestSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = "$(inherited) IOS_KEYBOARD_FEATURE"
    iosTestResourceElements.append(iosTestEntitlements("JustSpeakKeyboard/JustSpeakKeyboard.entitlements"))
}
if isIOSKeyboardEnabled, isIOSKeyboardDirectCaptureEnabled {
    iosActiveCompilationConditions.append("IOS_KEYBOARD_DIRECT_CAPTURE")
    iosTestSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] =
        "$(inherited) IOS_KEYBOARD_FEATURE IOS_KEYBOARD_DIRECT_CAPTURE"
}
if isIOSKeyboardWebCaptureEnabled {
    // Unit tests compile the routing code with a fake capture engine.
    iosActiveCompilationConditions.append("IOS_KEYBOARD_WEB_CAPTURE")
}
if isWatchAppEnabled {
    iosActiveCompilationConditions.append("WATCH_APP_FEATURE")
}
if isShareExtensionEnabled {
    iosActiveCompilationConditions.append("IOS_SHARE_EXTENSION_FEATURE")
    iosTestResourceElements.append(iosTestEntitlements("JustSpeakShare/JustSpeakShare.entitlements"))
}
if !iosActiveCompilationConditions.isEmpty {
    iosAppSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = .string(
        "$(inherited) \(iosActiveCompilationConditions.joined(separator: " "))"
    )
}

// Distribution channel selection for macOS. The app compiles from one codebase into
// two flavours: Developer ID / direct download (default) and Mac App Store. Generate
// with `TUIST_APP_STORE=1 tuist generate` to produce a sandboxed App Store build: it
// defines the `APP_STORE` Swift active compilation condition (gates Sparkle self-update
// and external executable model runtimes — see SpeakCore's DistributionChannel.swift)
// and selects the sandboxed entitlements file.
//
// NOTE: the env var MUST be `TUIST_`-prefixed. Tuist only forwards environment variables
// whose names start with `TUIST_` into the manifest evaluation process, so a plain
// `APP_STORE=1` is silently ignored here and the manifest would fall back to the direct
// (non-sandboxed) entitlements. The Swift compilation condition itself stays `APP_STORE`
// (that is what the `#if !APP_STORE` source guards check).
// Parse an explicit truthy value so `TUIST_APP_STORE=0` (or an empty value) predictably
// selects the direct build instead of silently enabling the App Store variant.
let appStoreFlag = (ProcessInfo.processInfo.environment["TUIST_APP_STORE"] ?? "").lowercased()
let isAppStoreBuild = ["1", "true", "yes"].contains(appStoreFlag)
let macEntitlementsPath = isAppStoreBuild
    ? "Config/SpeakMacOS.AppStore.entitlements"
    : "Config/SpeakMacOS.entitlements"
let macInfoPlistPath = isAppStoreBuild
    ? "Config/AppInfo.AppStore.plist"
    : "Config/AppInfo.plist"
// Keep the existing direct-download identity stable for Sparkle updates while giving
// the App Store build its own LaunchServices identity. A distinct identifier is
// required for both variants to coexist and for TestFlight's Open button to resolve
// the App Store build instead of an already-installed direct build.
let macProductName = trainValue(isAppStoreBuild ? "storeMacProductName" : "directMacProductName")
let macBundleIdentifier = trainValue(isAppStoreBuild ? "storeMacBundleIdentifier" : "directMacBundleIdentifier")
var macAppSettings: [String: SettingValue] = [
    "DEVELOPMENT_TEAM": "8X4ZN58TYH",
    "CODE_SIGN_STYLE": "Automatic",
    "CODE_SIGN_IDENTITY": "Apple Development",
    "PRODUCT_BUNDLE_IDENTIFIER": .string(macBundleIdentifier)
]

// Paid access is compiled dark in every normal build. Internal builds opt in
// explicitly with `TUIST_PAID_ACCESS=1 tuist generate`; the Swift condition is
// also enforced at routing time, so stale UserDefaults cannot turn it on in a
// public build merely because the subscription code is present.
let paidAccessFlag = (ProcessInfo.processInfo.environment["TUIST_PAID_ACCESS"] ?? "").lowercased()
let isPaidAccessBuild = ["1", "true", "yes"].contains(paidAccessFlag)
var macActiveCompilationConditions = ["$(inherited)"]
if isPaidAccessBuild {
    macActiveCompilationConditions.append("PAID_ACCESS")
}

var iosWidgetSettings: [String: SettingValue] = [
    "SPEAK_RELEASE_TRAIN": .string(releaseTrain),
    "SPEAK_GIT_COMMIT_SHA": .string(ProcessInfo.processInfo.environment["TUIST_RELEASE_SOURCE"] ?? "development"),
    "CURRENT_PROJECT_VERSION": "1",
    "MARKETING_VERSION": "\(version)"
]

var iosShareSettings: [String: SettingValue] = [
    "APPLICATION_EXTENSION_API_ONLY": "YES",
    "SPEAK_RELEASE_TRAIN": .string(releaseTrain),
    "SPEAK_GIT_COMMIT_SHA": .string(ProcessInfo.processInfo.environment["TUIST_RELEASE_SOURCE"] ?? "development"),
    "CURRENT_PROJECT_VERSION": "1",
    "MARKETING_VERSION": "\(version)",
    "SKIP_INSTALL": "YES"
]

var iosKeyboardSettings: [String: SettingValue] = [
    "APPLICATION_EXTENSION_API_ONLY": "YES",
    "SPEAK_RELEASE_TRAIN": .string(releaseTrain),
    "SPEAK_GIT_COMMIT_SHA": .string(ProcessInfo.processInfo.environment["TUIST_RELEASE_SOURCE"] ?? "development"),
    "CURRENT_PROJECT_VERSION": "1",
    "MARKETING_VERSION": "\(version)",
    "SKIP_INSTALL": "YES"
]
var iosKeyboardDependencies: [TargetDependency] = [.package(product: "SpeakCore")]
if isIOSKeyboardWebCaptureEnabled {
    iosKeyboardDependencies.append(.package(product: "FluidAudio"))
} else {
    iosKeyboardSettings["EXCLUDED_SOURCE_FILE_NAMES"] =
        "$(inherited) KeyboardWebAudioCapture.swift KeyboardWebSpeechEngine.swift KeyboardParakeet*.swift"
}
let keyboardCaptureConditions = [
    isIOSKeyboardDirectCaptureEnabled ? "IOS_KEYBOARD_DIRECT_CAPTURE" : nil,
    isIOSKeyboardWebCaptureEnabled ? "IOS_KEYBOARD_WEB_CAPTURE" : nil
].compactMap { $0 }
if !keyboardCaptureConditions.isEmpty {
    iosKeyboardSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] =
        .string("$(inherited) " + keyboardCaptureConditions.joined(separator: " "))
}

// All keyboard configurations use the same plist. Keep microphone and
// speech purpose strings in every archive, including app-owned builds.
// The binary verifier enforces which builds can actually use WebKit.
let iosKeyboardInfoPlist: InfoPlist = .file(
    path: .relativeToRoot(trainPlistPath("JustSpeakKeyboard/Info.plist"))
)

var watchAppSettings: [String: SettingValue] = [
    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
    "CURRENT_PROJECT_VERSION": "1",
    "MARKETING_VERSION": "\(version)"
]

// The watch widget extension shares source with the watch app (the record
// intent and the shared-container payloads); `WATCH_WIDGET_EXTENSION` selects
// the extension-side branch of `StartWatchRecordingIntent`, which cannot touch
// the microphone from a widget process.
var watchWidgetSettings: [String: SettingValue] = [
    "SPEAK_RELEASE_TRAIN": .string(releaseTrain),
    "SPEAK_GIT_COMMIT_SHA": .string(ProcessInfo.processInfo.environment["TUIST_RELEASE_SOURCE"] ?? "development"),
    "CURRENT_PROJECT_VERSION": "1",
    "MARKETING_VERSION": "\(version)",
    "SKIP_INSTALL": "YES",
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(inherited) WATCH_WIDGET_EXTENSION"
]

func configureManualSigning(for settings: inout [String: SettingValue], profileName: String) {
    settings["PROVISIONING_PROFILE_SPECIFIER"] = .string(profileName)
    settings["CODE_SIGN_STYLE"] = "Manual"
    settings["CODE_SIGN_IDENTITY"] = "Apple Distribution"
}

if let appProfileName {
    configureManualSigning(for: &iosAppSettings, profileName: appProfileName)
}

if let widgetProfileName {
    configureManualSigning(for: &iosWidgetSettings, profileName: widgetProfileName)
}

if let keyboardProfileName {
    configureManualSigning(for: &iosKeyboardSettings, profileName: keyboardProfileName)
}

if let shareProfileName {
    configureManualSigning(for: &iosShareSettings, profileName: shareProfileName)
}

if let watchProfileName {
    configureManualSigning(for: &watchAppSettings, profileName: watchProfileName)
}

if let watchWidgetProfileName {
    configureManualSigning(for: &watchWidgetSettings, profileName: watchWidgetProfileName)
}

if isAppStoreBuild {
    macActiveCompilationConditions.append("APP_STORE")
    macAppSettings["CODE_SIGN_IDENTITY"] = "Apple Distribution"
    if let macAppStoreProfileName, !macAppStoreProfileName.isEmpty {
        configureManualSigning(for: &macAppSettings, profileName: macAppStoreProfileName)
    }
}

macAppSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = .string(
    macActiveCompilationConditions.joined(separator: " ")
)

// The `.remote` requirements below must mirror the same packages' requirements
// in the root Package.swift. Xcode resolves the local package's graph and this
// list together, and a mismatch fails resolution for every Tuist target
// (issue #757; Dependabot only edits Package.swift). `ManifestParityTests`
// enforces this.
var projectPackages: [Package] = [
    .remote(url: "https://github.com/weichsel/ZIPFoundation.git", requirement: .exact("0.9.20")),
    .package(path: .relativeToRoot(".")),
    .remote(url: "https://github.com/jaywcjlove/PermissionFlow.git", requirement: .exact("2.11.4")),
    .remote(url: "https://github.com/getsentry/sentry-cocoa.git", requirement: .upToNextMajor(from: "9.3.0")),
    .remote(url: "https://github.com/argmaxinc/argmax-oss-swift.git", requirement: .upToNextMajor(from: "1.1.0")),
    .remote(url: "https://github.com/FluidInference/FluidAudio.git", requirement: .exact("0.18.7"))
]
if !isAppStoreBuild {
    macAppSettings["INFOPLIST_KEY_PostHogProjectKey"] = "$(POSTHOG_PROJECT_KEY)"
    macAppSettings["INFOPLIST_KEY_PostHogHost"] = "https://eu.i.posthog.com"
    projectPackages += [
        .remote(url: "https://github.com/sparkle-project/Sparkle.git", requirement: .upToNextMajor(from: "2.6.0"))
    ]
}

var macAppDependencies: [TargetDependency] = [
    .package(product: "ZIPFoundation"),
    .package(product: "SpeakCore"),
    .package(product: "SpeakSync"),
    .package(product: "SpeakHotKeys"),
    .package(product: "PermissionFlow"),
    .package(product: "WhisperKit"),
    .package(product: "FluidAudio"),
    .package(product: "Sentry")
]
if !isAppStoreBuild {
    macAppDependencies += [
        .package(product: "Sparkle")
    ]
}

var iosAppDependencies: [TargetDependency] = [
    .package(product: "SpeakCore"),
    .package(product: "SpeakiOSLib"),
    .package(product: "SpeakSync"),
    .package(product: "Sentry"),
    // Downloaded local transcription models (issue #1650); runs Core ML in process.
    .package(product: "WhisperKit"),
    // Downloaded FluidAudio Core ML models (Parakeet TDT v2/v3, Cohere Transcribe).
    .package(product: "FluidAudio"),
    // Downloaded local cleanup models (issue #1650); llama.cpp compiled in, never downloaded code.
    .package(product: "SpeakiOSLlama"),
    .target(name: "JustSpeakToItWidgetExtension")
]
if isIOSKeyboardEnabled {
    iosAppDependencies.append(.target(name: "JustSpeakKeyboard"))
}
if isWatchAppEnabled {
    iosAppDependencies.append(.target(name: "JustSpeakWatchApp"))
}
if isShareExtensionEnabled {
    iosAppDependencies.append(.target(name: "JustSpeakShare"))
}

let macAppTarget: Target = .target(
    name: "SpeakApp",
    destinations: .macOS,
    product: .app,
    productName: macProductName,
    bundleId: macBundleIdentifier,
    deploymentTargets: .macOS("14.0"),
    infoPlist: .file(path: .relativeToRoot(trainPlistPath(macInfoPlistPath))),
    sources: ["Sources/SpeakApp/**"],
    resources: [
        .glob(pattern: .relativeToRoot(isAlphaBuild ? "Resources/AppIconAlpha.icns" : "Resources/AppIcon.icns")),
        .glob(pattern: "Resources/Sounds/**"),
        .glob(pattern: .relativeToRoot(
            "Sources/SpeakApp/Resources/\(isAppStoreBuild ? "AppStore" : "Direct")/PrivacyInfo.xcprivacy"
        )),
        // Pinned Phonon-2 runtime requirements; SwiftPM bundles the same file for `swift build`.
        .glob(pattern: "Sources/SpeakApp/Resources/phonon-requirements.txt")
    ],
    entitlements: .file(path: .relativeToRoot(trainPlistPath(macEntitlementsPath))),
    dependencies: macAppDependencies,
    settings: .settings(base: macAppSettings)
)

var iosAppInfoPlist: [String: Plist.Value] = [
    "UILaunchStoryboardName": "LaunchScreen",
    "UIRequiresFullScreen": false,
    "CFBundleDisplayName": .string(trainValue("displayName")),
    "SpeakReleaseTrain": .string(releaseTrain),
    "GitCommitSHA": .string(ProcessInfo.processInfo.environment["TUIST_RELEASE_SOURCE"] ?? "development"),
    "CFBundleShortVersionString": "$(MARKETING_VERSION)",
    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
    // Purpose strings are read verbatim by App Review (guideline 5.1.1), so
    // each one names the data, the feature that needs it and where the data
    // goes. "A linked library requires this" is the wording that gets an app
    // rejected; so is a string that understates off-device transmission.
    "NSMicrophoneUsageDescription": .string(
        "Just Speak to It records your voice so it can be turned into text. Recordings are sent to the "
            + "transcription provider you choose in Settings, or stay on this device when you choose an "
            + "on-device model."
    ),
    "NSSpeechRecognitionUsageDescription": .string(
        "Apple's speech recognition turns your recorded voice into text. Apple processes some audio on "
            + "its servers when on-device recognition is unavailable."
    ),
    // The camera is used by QRScannerCoordinator, reached from
    // Settings -> Transfer from Mac, to read the configuration QR code the
    // Mac app displays.
    "NSCameraUsageDescription": .string(
        "Just Speak to It uses the camera to scan the QR code shown by the Mac app, so your settings and "
            + "API keys transfer to this iPhone."
    ),
    // Encryption uses Apple CryptoKit, Security and URLSession only; the iOS
    // dependency graph contains no third-party cryptographic implementation.
    // Apple's OS-encryption documentation exemption applies (see submission docs).
    "ITSAppUsesNonExemptEncryption": false,
    "NSSupportsLiveActivities": true,
    // Send to Mac (#1640): Settings -> Sync & Transfer browses for the Mac
    // receiver's Bonjour service, pairs with its code and sends finished
    // transcripts to it. The service type follows the release train.
    "NSLocalNetworkUsageDescription": .string(
        "Just Speak to It looks for your Mac on the local network so you can pair with it and send it "
            + "transcripts you choose. Transcripts go straight to your Mac, encrypted, and nowhere else."
    ),
    "NSBonjourServices": [.string(trainValue("transportServiceType"))],
    // The "Continue on Mac" Handoff pointer (issue #1006). The payload is
    // the History entry id, never the transcript itself.
    "NSUserActivityTypes": ["com.justspeaktoit.transcript"],
    // Tuist's default is ["armv7"], a 32-bit capability no device running
    // this iOS 17, arm64-only app can report.
    "UIRequiredDeviceCapabilities": ["arm64"],
    "UIBackgroundModes": ["audio", "remote-notification"],
    "UIApplicationShortcutItems": [
        [
            "UIApplicationShortcutItemType": "com.justspeaktoit.ios.quickaction.transcribe",
            "UIApplicationShortcutItemTitle": "Transcribe Voice",
            "UIApplicationShortcutItemSubtitle": "Start or stop recording",
            "UIApplicationShortcutItemIconSymbolName": "mic.fill"
        ]
    ],
    "CFBundleURLTypes": [
        [
            "CFBundleURLName": .string(trainValue("iosBundleIdentifier")),
            "CFBundleURLSchemes": [.string(trainValue("urlScheme"))]
        ]
    ]
]
let iosAppTarget: Target = .target(
    name: "SpeakiOS",
    destinations: .iOS,
    product: .app,
    productName: isAlphaBuild ? "JustSpeakToItAlpha" : "JustSpeakToIt",
    bundleId: trainIdentifier("com.justspeaktoit.ios"),
    deploymentTargets: .iOS("17.0"),
    infoPlist: .extendingDefault(with: iosAppInfoPlist),
    // Crash reporting shares the Mac's collection contract and credential
    // scrubber by compiling the same two files. Extensions stay without Sentry:
    // its crash handler and session tracking do not fit their memory limits.
    sources: [
        "SpeakiOSApp/**",
        "Sources/SpeakApp/Analytics/SentryManager.swift",
        "Sources/SpeakApp/Analytics/SentryEventScrubber.swift"
    ],
    resources: [
        "SpeakiOSApp/Assets.xcassets",
        .glob(pattern: "Resources/Sounds/**"),
        "SpeakiOSApp/Resources/LaunchScreen.storyboard",
        "SpeakiOSApp/PrivacyInfo.xcprivacy"
    ],
    entitlements: .file(path: .relativeToRoot(trainPlistPath("SpeakiOS.entitlements"))),
    dependencies: iosAppDependencies,
    settings: .settings(base: iosAppSettings)
)

let watchAppTarget: Target = .target(
    name: "JustSpeakWatchApp",
    destinations: [.appleWatch],
    product: .app,
    productName: "JustSpeakToItWatch",
    // Watch app bundle ids must be prefixed with the companion iOS app's
    // bundle id.
    bundleId: trainIdentifier("com.justspeaktoit.ios.watchkitapp"),
    deploymentTargets: .watchOS("10.0"),
    infoPlist: .extendingDefault(with: [
        "WKApplication": true,
        "WKCompanionAppBundleIdentifier": .string(trainValue("iosBundleIdentifier")),
        "CFBundleDisplayName": .string(trainValue("displayName")),
        "SpeakReleaseTrain": .string(releaseTrain),
        "GitCommitSHA": .string(ProcessInfo.processInfo.environment["TUIST_RELEASE_SOURCE"] ?? "development"),
        "CFBundleShortVersionString": "$(MARKETING_VERSION)",
        "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
        "NSMicrophoneUsageDescription":
            "Just Speak to It records audio on your watch and transcribes it on your iPhone.",
        // The audio background mode is what keeps a capture running once the
        // wrist drops and the screen turns off: an AVAudioSession activated
        // while the app is frontmost stays alive for as long as audio flows.
        // Deliberately *not* one of the `WKBackgroundModes` extended-runtime
        // types (self-care/mindfulness/physical-therapy/alarm) — none of them
        // describes dictation, and all are frontmost-only. See the rationale
        // in JustSpeakWatch/WatchRecordingRuntime.swift.
        "UIBackgroundModes": ["audio"]
    ]),
    // The watch targets cannot depend on the SpeakCore package product
    // (several transitive package manifests do not declare watchOS support),
    // so they link SpeakWatchCore: the shared Foundation-only watch types,
    // with no package dependencies (issue #1123). Unit-tested via
    // SpeakWatchCoreTests. `JustSpeakWatchShared` is the source the watch app
    // and its widget extension both compile.
    sources: [
        "JustSpeakWatch/**",
        "JustSpeakWatchShared/**"
    ],
    resources: ["JustSpeakWatch/Assets.xcassets", "JustSpeakWatch/PrivacyInfo.xcprivacy"],
    entitlements: .file(path: .relativeToRoot(trainPlistPath("JustSpeakWatch/JustSpeakWatch.entitlements"))),
    dependencies: [
        .target(name: "JustSpeakWatchWidgetExtension"),
        .package(product: "SpeakWatchCore")
    ],
    settings: .settings(base: watchAppSettings)
)

// Watch-face complication + Smart Stack entry. Embedded in the watch app, so
// it is gated by the same `TUIST_WATCH_APP` flag: the complication bundle id
// needs its own provisioning profile and the App Group must be registered for
// both watch bundle ids (see Docs/watch-provisioning.md).
let watchWidgetTarget: Target = .target(
    name: "JustSpeakWatchWidgetExtension",
    destinations: [.appleWatch],
    product: .appExtension,
    // Extension bundle ids must be prefixed with the containing watch app's.
    bundleId: trainIdentifier("com.justspeaktoit.ios.watchkitapp.widget"),
    deploymentTargets: .watchOS("10.0"),
    infoPlist: .file(path: .relativeToRoot(trainPlistPath("JustSpeakWatchWidget/Info.plist"))),
    sources: [
        "JustSpeakWatchWidget/**",
        "JustSpeakWatchShared/**"
    ],
    resources: ["JustSpeakWatchWidget/PrivacyInfo.xcprivacy"],
    entitlements: .file(path: .relativeToRoot(trainPlistPath("JustSpeakWatchWidget/JustSpeakWatchWidget.entitlements"))),
    dependencies: [
        .package(product: "SpeakWatchCore")
    ],
    settings: .settings(base: watchWidgetSettings)
)

let keyboardTarget: Target = .target(
    name: "JustSpeakKeyboard",
    destinations: .iOS,
    product: .appExtension,
    bundleId: trainIdentifier("com.justspeaktoit.ios.keyboard"),
    deploymentTargets: .iOS("17.0"),
    infoPlist: iosKeyboardInfoPlist,
    sources: ["JustSpeakKeyboard/**/*.swift"],
    resources: ["JustSpeakKeyboard/PrivacyInfo.xcprivacy", "JustSpeakKeyboard/Notices/Ortholinear.txt"],
    entitlements: .file(path: .relativeToRoot(trainPlistPath("JustSpeakKeyboard/JustSpeakKeyboard.entitlements"))),
    dependencies: iosKeyboardDependencies,
    settings: .settings(base: iosKeyboardSettings)
)

// Share Sheet import for an existing recording (issue #1020). Depends on
// SpeakCore only: it copies the shared file into the App Group inbox and
// stops, so it needs neither the app's UI layer nor its credentials.
let shareTarget: Target = .target(
    name: "JustSpeakShare",
    destinations: .iOS,
    product: .appExtension,
    // Extension bundle ids must be prefixed with the containing app's, so
    // Alpha maps it (and its App Group) to the Alpha identity.
    bundleId: trainIdentifier("com.justspeaktoit.ios.share"),
    deploymentTargets: .iOS("17.0"),
    infoPlist: .file(path: .relativeToRoot(trainPlistPath("JustSpeakShare/Info.plist"))),
    sources: ["JustSpeakShare/**/*.swift"],
    resources: ["JustSpeakShare/PrivacyInfo.xcprivacy"],
    entitlements: .file(path: .relativeToRoot(trainPlistPath("JustSpeakShare/JustSpeakShare.entitlements"))),
    dependencies: [
        .package(product: "SpeakCore")
    ],
    settings: .settings(base: iosShareSettings)
)

let widgetTarget: Target = .target(
    name: "JustSpeakToItWidgetExtension",
    destinations: .iOS,
    product: .appExtension,
    bundleId: trainIdentifier("com.justspeaktoit.ios.JustSpeakToItWidgetExtension"),
    deploymentTargets: .iOS("17.0"),
    infoPlist: .file(path: .relativeToRoot(trainPlistPath("JustSpeakToItWidgetExtension/Info.plist"))),
    sources: ["JustSpeakToItWidgetExtension/**"],
    resources: ["JustSpeakToItWidgetExtension/PrivacyInfo.xcprivacy"],
    entitlements: .file(
        path: .relativeToRoot(
            trainPlistPath("JustSpeakToItWidgetExtension/JustSpeakToItWidgetExtension.entitlements")
        )
    ),
    dependencies: [
        .package(product: "SpeakCore"),
        .package(product: "SpeakiOSLib")
    ],
    settings: .settings(base: iosWidgetSettings)
)

let coreJourneyFixtureTarget: Target = .target(
    name: "CoreJourneyFixtureApp",
    destinations: .macOS,
    product: .app,
    bundleId: "com.justspeaktoit.core-journey-fixture",
    infoPlist: .default,
    sources: ["Tests/Fixtures/CoreJourneyTargetApp/**"]
)

let macUITestsTarget: Target = .target(
    name: "SpeakAppUITests",
    destinations: .macOS,
    product: .uiTests,
    bundleId: "com.justspeaktoit.uitests",
    sources: ["Tests/SpeakAppUITests/**"],
    dependencies: [
        .target(name: "SpeakApp"),
        .target(name: "CoreJourneyFixtureApp"),
        .package(product: "SpeakCore")
    ]
)

let iosUITestsTarget: Target = .target(
    name: "SpeakiOSUITests",
    destinations: .iOS,
    product: .uiTests,
    bundleId: trainIdentifier("com.justspeaktoit.ios.uitests"),
    deploymentTargets: .iOS("17.0"),
    sources: ["Tests/SpeakiOSUITests/**"],
    dependencies: [
        .target(name: "SpeakiOS")
    ],
    settings: .settings(base: iosTestSettings)
)

let iosTestsTarget: Target = .target(
    name: "SpeakiOSTests",
    destinations: .iOS,
    product: .unitTests,
    bundleId: trainIdentifier("com.justspeaktoit.ios.tests"),
    deploymentTargets: .iOS("17.0"),
    sources: isIOSKeyboardEnabled
        ? [
            "Tests/SpeakiOSTests/**",
            "JustSpeakKeyboard/DeleteRepeat.swift",
            "JustSpeakKeyboard/KeyboardTypingKey.swift",
            "JustSpeakKeyboard/KeyboardTypingRows.swift",
            "JustSpeakKeyboard/InputModeSwitchButton.swift",
            "JustSpeakKeyboard/KeyboardControlRow.swift",
            "JustSpeakKeyboard/KeyboardPickupChipRow.swift",
            "JustSpeakKeyboard/KeyboardPreviewText.swift",
            "JustSpeakKeyboard/KeyboardRootView.swift",
            "JustSpeakKeyboard/KeyboardComposer.swift",
            "JustSpeakKeyboard/KeyboardContinuationAudio.swift",
            "JustSpeakKeyboard/KeyboardEditableDraft.swift",
            "JustSpeakKeyboard/KeyboardPartDelivery.swift",
            "JustSpeakKeyboard/KeyboardWordChoices.swift",
            "JustSpeakKeyboard/KeyboardDeliveryCoordinator.swift",
            "JustSpeakKeyboard/KeyboardDictationEngine.swift",
            "JustSpeakKeyboard/KeyboardDirectCaptureSession.swift",
            "JustSpeakKeyboard/KeyboardDocumentSession.swift",
            "JustSpeakKeyboard/KeyboardHandoffController.swift",
            "JustSpeakKeyboard/KeyboardInterruptedRecoveryCoordinator.swift",
            "JustSpeakKeyboard/KeyboardLocalRoute.swift",
            "JustSpeakKeyboard/KeyboardMemoryBudget.swift",
            "JustSpeakKeyboard/KeyboardProperNounChecker.swift",
            "JustSpeakKeyboard/KeyboardStatusCopy.swift",
            "JustSpeakKeyboard/KeyboardSurfaceState.swift",
            "JustSpeakKeyboard/KeyboardViewModel.swift"
        ]
        : ["Tests/SpeakiOSTests/**"],
    resources: .resources(iosTestResourceElements),
    dependencies: [
        .target(name: "SpeakiOS"),
        .package(product: "SpeakCore"),
        .package(product: "SpeakiOSLib"),
        .package(product: "SpeakiOSLlama"),
        // Shared URLProtocol stub (issue #1124).
        .package(product: "SpeakTestSupport")
    ],
    settings: .settings(base: iosTestSettings)
)

// Targets are assembled in statements (rather than one conditional array
// expression) to keep the manifest type-checkable in reasonable time.
var projectTargets: [Target] = [macAppTarget, iosAppTarget]
if isWatchAppEnabled {
    projectTargets.append(watchAppTarget)
    projectTargets.append(watchWidgetTarget)
}
if isIOSKeyboardEnabled {
    projectTargets.append(keyboardTarget)
}
if isShareExtensionEnabled {
    projectTargets.append(shareTarget)
}
projectTargets += [widgetTarget, coreJourneyFixtureTarget, macUITestsTarget, iosUITestsTarget, iosTestsTarget]

let project = Project(
    name: "Just Speak to It",
    organizationName: "Just Speak to It",
    packages: projectPackages,
    settings: .settings(
        base: [
            "DEVELOPMENT_TEAM": "8X4ZN58TYH",
            "CODE_SIGN_STYLE": "Automatic"
        ]
    ),
    targets: projectTargets
)

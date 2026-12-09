import Foundation

/// User preferences controlling how the keyboard mic button and keyboard
/// switch trigger dictation.
public struct KeyboardGesturePreferences: Codable, Equatable, Sendable {
    public static let schemaVersion = 1
    public static let defaultPushToTalkThreshold: TimeInterval = 0.35

    public let schemaVersion: Int
    /// Hold the mic button for at least `0.35s` and release to finish
    /// dictation automatically; quick taps still toggle start/stop.
    public let pushToTalkEnabled: Bool
    /// Start dictating automatically when switching to the Just Speak keyboard
    /// in a non-secure text field.
    public let autoStartOnSwitch: Bool

    public init(
        schemaVersion: Int = Self.schemaVersion,
        pushToTalkEnabled: Bool = true,
        autoStartOnSwitch: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.pushToTalkEnabled = pushToTalkEnabled
        self.autoStartOnSwitch = autoStartOnSwitch
    }

    public static let `default` = KeyboardGesturePreferences()
}

/// Pure gesture state machine for the keyboard mic button.
///
/// Combines three behaviours without ambiguity:
/// - **Touch-down pre-roll:** when idle on a fast capture path, capture starts
///   immediately on finger-down so the first syllable is never clipped.
/// - **Slide-off cancel:** dragging the finger off the button (>12 pt) before
///   lifting cancels a pre-armed start cleanly.
/// - **Push-to-talk:** holding for at least ``KeyboardGesturePreferences/defaultPushToTalkThreshold``
///   (0.35 s) and releasing stops dictation; a shorter tap leaves recording
///   running as a normal toggle.
public struct KeyboardMicGestureMachine: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case none
        case startCapture
        case stopCapture
        case cancelPreArmedCapture
        case toggleCapture
    }

    public static let cancelDragDistance: Double = 12

    private var touchDownAt: TimeInterval?
    private var preArmedOnThisTouch = false
    private var cancelledByDrag = false

    public init() {}

    public mutating func touchDown(
        at timestamp: TimeInterval,
        isIdle: Bool,
        supportsPreRoll: Bool
    ) -> Action {
        touchDownAt = timestamp
        cancelledByDrag = false
        if isIdle, supportsPreRoll {
            preArmedOnThisTouch = true
            return .startCapture
        }
        preArmedOnThisTouch = false
        return .none
    }

    public mutating func dragMoved(distance: Double) -> Action {
        guard touchDownAt != nil, !cancelledByDrag, distance > Self.cancelDragDistance else {
            return .none
        }
        cancelledByDrag = true
        if preArmedOnThisTouch {
            preArmedOnThisTouch = false
            return .cancelPreArmedCapture
        }
        return .none
    }

    public mutating func touchUp(
        at timestamp: TimeInterval,
        preferences: KeyboardGesturePreferences
    ) -> Action {
        defer {
            touchDownAt = nil
            preArmedOnThisTouch = false
            cancelledByDrag = false
        }
        guard let startedAt = touchDownAt, !cancelledByDrag else {
            return .none
        }
        let held = max(0, timestamp - startedAt)
        if preArmedOnThisTouch {
            if preferences.pushToTalkEnabled, held >= KeyboardGesturePreferences.defaultPushToTalkThreshold {
                return .stopCapture
            }
            return .none
        }
        return .toggleCapture
    }

    public mutating func reset() {
        touchDownAt = nil
        preArmedOnThisTouch = false
        cancelledByDrag = false
    }
}

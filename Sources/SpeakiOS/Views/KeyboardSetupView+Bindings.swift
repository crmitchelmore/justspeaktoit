#if os(iOS)
import SpeakCore
import SwiftUI

extension KeyboardSetupView {
    /// Delivery, gesture, formatting, and audio preferences live in the App Group
    /// so the keyboard extension can read them; the toggles write straight through.
    var pushToTalkEnabled: Binding<Bool> {
        Binding(
            get: { gesturePreferences.pushToTalkEnabled },
            set: {
                gesturePreferences = KeyboardDictationPreferencesStore.shared.publishGesturePreferences(
                    KeyboardGesturePreferences(
                        pushToTalkEnabled: $0,
                        autoStartOnSwitch: gesturePreferences.autoStartOnSwitch
                    )
                )
            }
        )
    }

    var autoStartOnSwitch: Binding<Bool> {
        Binding(
            get: { gesturePreferences.autoStartOnSwitch },
            set: {
                gesturePreferences = KeyboardDictationPreferencesStore.shared.publishGesturePreferences(
                    KeyboardGesturePreferences(
                        pushToTalkEnabled: gesturePreferences.pushToTalkEnabled,
                        autoStartOnSwitch: $0
                    )
                )
            }
        )
    }

    var spokenFormattingEnabled: Binding<Bool> {
        Binding(
            get: { spokenFormatting.enabled },
            set: {
                var updated = spokenFormatting
                updated.enabled = $0
                spokenFormatting = KeyboardDictationPreferencesStore.shared
                    .publishSpokenFormattingOptions(updated)
            }
        )
    }

    var dictationStylePreset: Binding<DictationStylePreset> {
        Binding(
            get: { spokenFormatting.stylePreset },
            set: {
                var updated = spokenFormatting
                updated.stylePreset = $0
                spokenFormatting = KeyboardDictationPreferencesStore.shared
                    .publishSpokenFormattingOptions(updated)
            }
        )
    }

    var warmMicDuration: Binding<KeyboardWarmMicDuration> {
        Binding(
            get: { audioPreferences.warmMicDuration },
            set: {
                var updated = audioPreferences
                updated.warmMicDuration = $0
                audioPreferences = KeyboardDictationPreferencesStore.shared
                    .publishAudioPreferences(updated)
            }
        )
    }

    var voiceIsolationEnabled: Binding<Bool> {
        Binding(
            get: { audioPreferences.voiceIsolationEnabled },
            set: {
                var updated = audioPreferences
                updated.voiceIsolationEnabled = $0
                audioPreferences = KeyboardDictationPreferencesStore.shared
                    .publishAudioPreferences(updated)
            }
        )
    }

    var foundationCleanupEnabled: Binding<Bool> {
        Binding(
            get: { audioPreferences.onDeviceFoundationCleanupEnabled },
            set: {
                var updated = audioPreferences
                updated.onDeviceFoundationCleanupEnabled = $0
                audioPreferences = KeyboardDictationPreferencesStore.shared
                    .publishAudioPreferences(updated)
            }
        )
    }

    var handsBackAfterInsert: Binding<Bool> {
        Binding(
            get: { deliveryPreferences.handsBackAfterInsert },
            set: { updatePreferences(handsBack: $0) }
        )
    }

    var autoInsertsMatchingPickup: Binding<Bool> {
        Binding(
            get: { deliveryPreferences.autoInsertsMatchingPickup },
            set: { updatePreferences(autoInsert: $0) }
        )
    }

    var streamsMarkedText: Binding<Bool> {
        Binding(
            get: { deliveryPreferences.streamsMarkedText },
            set: { updatePreferences(streamsMarkedText: $0) }
        )
    }

    func updatePreferences(
        handsBack: Bool? = nil,
        autoInsert: Bool? = nil,
        streamsMarkedText: Bool? = nil
    ) {
        deliveryPreferences = KeyboardDeliveryStore.shared.publishPreferences(
            KeyboardDeliveryPreferences(
                handsBackAfterInsert: handsBack ?? deliveryPreferences.handsBackAfterInsert,
                autoInsertsMatchingPickup: autoInsert ?? deliveryPreferences.autoInsertsMatchingPickup,
                streamsMarkedText: streamsMarkedText ?? deliveryPreferences.streamsMarkedText
            )
        )
    }
}
#endif

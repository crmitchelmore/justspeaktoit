package com.justspeaktoit.android.ui

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Slider
import androidx.compose.material3.rememberSliderState
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import com.justspeaktoit.android.R
import com.justspeaktoit.android.settings.CustomRecordingSoundPolicy
import com.justspeaktoit.android.settings.RecordingCue
import com.justspeaktoit.android.settings.RecordingSoundProfile
import com.justspeaktoit.android.settings.RecordingSoundSettings
import kotlin.math.roundToInt

/** The shared start/stop sound settings: on or off, profile and volume, with a sample to hear them. */
@Composable
internal fun RecordingSoundsSection(
    choice: RecordingSoundSettings,
    onChange: (RecordingSoundSettings) -> Unit,
    onPreview: () -> Unit,
    modifier: Modifier = Modifier,
    custom: CustomSoundsState = CustomSoundsState(),
    onPreviewCue: (RecordingCue) -> Unit = {},
    onImportCustom: (RecordingCue, Uri) -> Unit = { _, _ -> },
    onResetCustom: (RecordingCue) -> Unit = {},
) {
    Column(modifier) {
        Text(
            stringResource(R.string.settings_sounds_title),
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.semantics { heading() },
        )
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .testTag(AutomationIds.SETTINGS_SOUNDS_ENABLED)
                .toggleable(
                    value = choice.enabled,
                    role = Role.Switch,
                    onValueChange = { onChange(choice.copy(enabled = it)) },
                ),
        ) {
            Text(stringResource(R.string.settings_sounds_enabled), modifier = Modifier.weight(1f))
            Switch(checked = choice.enabled, onCheckedChange = null)
        }
        Text(stringResource(R.string.settings_sounds_note), style = MaterialTheme.typography.bodyMedium)
        if (!choice.enabled) return@Column

        Text(
            stringResource(R.string.settings_sounds_profile),
            style = MaterialTheme.typography.titleSmall,
            modifier = Modifier.padding(top = 8.dp),
        )
        RecordingSoundProfile.entries.forEach { profile ->
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag(AutomationIds.soundProfile(profile.id))
                    .selectable(
                        selected = profile == choice.profile,
                        role = Role.RadioButton,
                        onClick = {
                            onChange(choice.copy(profile = profile))
                            onPreview()
                        },
                    ),
            ) {
                RadioButton(selected = profile == choice.profile, onClick = null)
                Text(profile.displayName, modifier = Modifier.padding(start = 8.dp))
            }
        }

        val volumeLabel = stringResource(R.string.settings_sounds_volume)
        val percent = stringResource(R.string.settings_sounds_volume_value, (choice.volume * 100).roundToInt())
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 8.dp)) {
            Text(volumeLabel, style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
            Text(percent, style = MaterialTheme.typography.bodyMedium)
        }
        val volumeState = rememberSliderState(
            value = choice.volume,
            trackRange = RecordingSoundSettings.VOLUME_RANGE,
        )
        volumeState.value = choice.volume
        Slider(
            state = volumeState,
            onValueChange = { onChange(choice.copy(volume = it)) },
            onValueChangeFinished = onPreview,
            modifier = Modifier
                .fillMaxWidth()
                .testTag(AutomationIds.SETTINGS_SOUNDS_VOLUME)
                .semantics {
                    contentDescription = volumeLabel
                    stateDescription = percent
                },
        )
        TextButton(onClick = onPreview, modifier = Modifier.testTag(AutomationIds.SETTINGS_SOUNDS_PREVIEW)) {
            Text(stringResource(R.string.settings_sounds_preview))
        }
        CustomSounds(custom, onPreviewCue, onImportCustom, onResetCustom)
    }
}

/** The user's own cue names and the latest import result (text, refused). */
internal data class CustomSoundsState(
    val names: Map<RecordingCue, String> = emptyMap(),
    val message: Pair<String, Boolean>? = null,
)

/** Choose, play and reset a custom start and stop sound, with the format and length guidance. */
@Composable
private fun CustomSounds(
    state: CustomSoundsState,
    onPreview: (RecordingCue) -> Unit,
    onImport: (RecordingCue, Uri) -> Unit,
    onReset: (RecordingCue) -> Unit,
) {
    // Saved, so the picker result still finds its cue after rotation recreates the Activity.
    var choosing by rememberSaveable { mutableStateOf<RecordingCue?>(null) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        val cue = choosing
        choosing = null
        if (uri != null && cue != null) onImport(cue, uri)
    }
    Text(
        stringResource(R.string.settings_sounds_custom_title),
        style = MaterialTheme.typography.titleSmall,
        modifier = Modifier.padding(top = 8.dp),
    )
    RecordingCue.entries.forEach { cue ->
        val id = cue.name.lowercase()
        val title = stringResource(
            if (cue == RecordingCue.Start) {
                R.string.settings_sounds_custom_start
            } else {
                R.string.settings_sounds_custom_stop
            },
        )
        val name = state.names[cue]
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.weight(1f)) {
                Text(title, style = MaterialTheme.typography.bodyLarge)
                Text(
                    name?.let { stringResource(R.string.settings_sounds_custom_value, it) }
                        ?: stringResource(R.string.settings_sounds_custom_none),
                    style = MaterialTheme.typography.bodySmall,
                    maxLines = 1,
                )
            }
            val chooseDescription = stringResource(R.string.settings_sounds_custom_choose_description, id)
            TextButton(
                onClick = {
                    choosing = cue
                    picker.launch(MIME_TYPES)
                },
                modifier = Modifier
                    .testTag(AutomationIds.customSoundChoose(id))
                    .semantics { contentDescription = chooseDescription },
            ) { Text(stringResource(R.string.settings_sounds_custom_choose)) }
            val playDescription = stringResource(R.string.settings_sounds_custom_play, id)
            TextButton(
                onClick = { onPreview(cue) },
                modifier = Modifier
                    .testTag(AutomationIds.customSoundPlay(id))
                    .semantics { contentDescription = playDescription },
            ) { Text(stringResource(R.string.settings_sounds_preview)) }
            val resetDescription = stringResource(R.string.settings_sounds_custom_reset_description, id)
            TextButton(
                onClick = { onReset(cue) },
                enabled = name != null,
                modifier = Modifier
                    .testTag(AutomationIds.customSoundReset(id))
                    .semantics { contentDescription = resetDescription },
            ) { Text(stringResource(R.string.settings_sounds_custom_reset)) }
        }
    }
    Text(
        CustomRecordingSoundPolicy.GUIDANCE,
        style = MaterialTheme.typography.bodySmall,
        modifier = Modifier.testTag(AutomationIds.SETTINGS_SOUNDS_CUSTOM_GUIDANCE),
    )
    state.message?.let { (text, refused) ->
        Text(
            text,
            style = MaterialTheme.typography.bodyMedium,
            color = if (refused) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier
                .testTag(AutomationIds.SETTINGS_SOUNDS_CUSTOM_MESSAGE)
                .semantics { liveRegion = LiveRegionMode.Polite },
        )
    }
}

/** What SoundPool decodes reliably; the importer still checks the file itself. */
private val MIME_TYPES = arrayOf("audio/wav", "audio/x-wav", "audio/ogg", "application/ogg", "audio/mpeg")

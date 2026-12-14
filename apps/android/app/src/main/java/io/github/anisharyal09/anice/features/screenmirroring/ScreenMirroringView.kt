// SPDX-License-Identifier: GPL-3.0-or-later
// Presents local mirroring controls and binds Android's capture prompt to the current attempt.
package io.github.anisharyal09.anice.features.screenmirroring

import android.app.Activity
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.os.Build
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.Checkbox
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import io.github.anisharyal09.anice.R
import io.github.anisharyal09.anice.features.audiosharing.phoneAudioRecordingAllowed
import io.github.anisharyal09.anice.features.audiosharing.rememberPhoneAudioPermissionRequest
import io.github.anisharyal09.anice.infrastructure.connections.displayName
import io.github.anisharyal09.anice.ui.AniCeActionButton

@Composable
internal fun ScreenMirroringView(
    controller: ScreenMirroringController,
    remoteScrcpy: RemoteScrcpyController? = null,
    openDevices: () -> Unit,
) {
    val context = LocalContext.current
    val activity = LocalActivity.current
    var consentId by rememberSaveable { mutableStateOf<String?>(null) }
    var includePhoneAudio by rememberSaveable(controller.peer?.fingerprint) { mutableStateOf(false) }
    DisposableEffect(controller, activity) {
        onDispose { if (activity?.isChangingConfigurations != true) controller.cancelConsent(consentId) }
    }
    DisposableEffect(remoteScrcpy) {
        remoteScrcpy?.setVisible(true)
        onDispose { remoteScrcpy?.setVisible(false) }
    }
    val projection = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val id = consentId
        consentId = null
        val data = result.data
        if (result.resultCode == Activity.RESULT_OK && data != null) {
            controller.completeConsent(id, ScreenMirroringGrant(result.resultCode, data))
        } else {
            controller.cancelConsent(id)
        }
    }
    fun launchProjection() {
        val id = consentId
        if (!controller.consentIsCurrent(id)) {
            consentId = null
            return
        }
        try {
            val manager = context.getSystemService(MediaProjectionManager::class.java)
            val intent = if (Build.VERSION.SDK_INT >= 34 && controller.consentIncludesAudio(id)) {
                manager.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
            } else manager.createScreenCaptureIntent()
            projection.launch(intent)
        } catch (_: RuntimeException) {
            controller.cancelConsent(id, "Android could not open the screen-capture prompt.")
            consentId = null
        }
    }
    val (_, requestAudioPermission) = rememberPhoneAudioPermissionRequest { granted ->
        if (granted) launchProjection()
        else {
            controller.cancelConsent(consentId, context.getString(R.string.screen_mirroring_audio_permission_denied))
            consentId = null
            includePhoneAudio = false
        }
    }
    fun launchConsent(request: () -> String?) {
        if (consentId != null) return
        val id = request() ?: return
        consentId = id
        val needsPermission = controller.consentIncludesAudio(id) && !phoneAudioRecordingAllowed(context)
        includePhoneAudio = false
        if (needsPermission) requestAudioPermission() else launchProjection()
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        controller.peer?.let { Text(it.displayName, style = MaterialTheme.typography.titleSmall) }
        val invite = controller.pendingInvite
        Text(when {
            controller.stopping -> "Finishing screen mirroring…"
            controller.consentPending -> stringResource(R.string.screen_mirroring_waiting_consent)
            controller.projectionBusy && !controller.active -> stringResource(R.string.screen_mirroring_phone_audio_busy)
            invite != null -> stringResource(R.string.screen_mirroring_invite_title, invite.peer.displayName)
            else -> controller.status
        }, style = MaterialTheme.typography.bodyMedium)
        if (controller.canShareAudio && !controller.busy && !controller.projectionBusy && !controller.consentPending) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 48.dp)
                    .toggleable(includePhoneAudio, role = Role.Checkbox, onValueChange = { includePhoneAudio = it }),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Checkbox(checked = includePhoneAudio, onCheckedChange = null)
                Column {
                    Text(stringResource(R.string.screen_mirroring_include_audio), style = MaterialTheme.typography.bodyMedium)
                    if (includePhoneAudio) {
                        Text(stringResource(R.string.screen_mirroring_audio_consent_note),
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
        if (controller.active) {
            controller.audioShared?.let { sharing ->
                Text(stringResource(if (sharing) R.string.screen_mirroring_audio_shared
                    else R.string.screen_mirroring_audio_unavailable), style = MaterialTheme.typography.bodySmall)
            }
        }
        when {
            controller.active -> AniCeActionButton(onClick = { controller.stop() }) {
                Text(stringResource(R.string.screen_mirroring_stop))
            }
            invite != null -> {
                AniCeActionButton(onClick = { launchConsent { controller.acceptInvite(includePhoneAudio) } },
                    prominent = true, enabled = controller.canAcceptInvite && consentId == null) {
                    Text(stringResource(R.string.screen_mirroring_invite_accept))
                }
                AniCeActionButton(onClick = controller::declineInvite) {
                    Text(stringResource(R.string.screen_mirroring_invite_decline))
                }
            }
            controller.peer == null -> AniCeActionButton(onClick = openDevices, prominent = true) {
                Text("Open Devices")
            }
            else -> AniCeActionButton(onClick = { launchConsent { controller.requestConsent(includePhoneAudio) } },
                prominent = true, enabled = controller.canStart && consentId == null) {
                Text(stringResource(R.string.screen_mirroring_start))
            }
        }
        Text(stringResource(R.string.screen_mirroring_consent_note),
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)

        if (remoteScrcpy != null && remoteScrcpy.macCapable && remoteScrcpy.hasReceivedStatus && remoteScrcpy.state != RemoteScrcpyState.DISABLED) {
            RemoteScrcpySection(remoteScrcpy)
        }
    }
}

@Composable
private fun RemoteScrcpySection(controller: RemoteScrcpyController) {
    val macName = controller.peer?.displayName ?: "Mac"
    val transportLabel = when (controller.transport) {
        RemoteScrcpyTransport.USB -> "USB"
        RemoteScrcpyTransport.WIRELESS -> "Wi-Fi"
        RemoteScrcpyTransport.NONE -> "ADB"
    }
    HorizontalDivider(modifier = Modifier.padding(vertical = 8.dp))
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            stringResource(R.string.screen_mirroring_scrcpy_title),
            style = MaterialTheme.typography.titleSmall,
        )
        Text(
            text = when (controller.state) {
                RemoteScrcpyState.READY -> stringResource(R.string.screen_mirroring_scrcpy_ready, macName, transportLabel)
                RemoteScrcpyState.RUNNING -> stringResource(R.string.screen_mirroring_scrcpy_running, macName, transportLabel)
                RemoteScrcpyState.UNAVAILABLE -> controller.detail.ifBlank {
                    stringResource(R.string.screen_mirroring_scrcpy_unavailable, macName)
                }
                RemoteScrcpyState.ERROR -> controller.detail.ifBlank {
                    stringResource(R.string.screen_mirroring_scrcpy_unavailable, macName)
                }
                RemoteScrcpyState.DISABLED -> ""
            },
            style = MaterialTheme.typography.bodyMedium,
            color = if (controller.state == RemoteScrcpyState.ERROR) {
                MaterialTheme.colorScheme.error
            } else {
                MaterialTheme.colorScheme.onSurface
            },
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            when (controller.state) {
                RemoteScrcpyState.READY -> {
                    AniCeActionButton(
                        onClick = { controller.start() },
                        prominent = true,
                        enabled = !controller.busy,
                    ) {
                        Text(stringResource(R.string.screen_mirroring_scrcpy_start))
                    }
                    AniCeActionButton(
                        onClick = { controller.queryStatus() },
                        enabled = !controller.busy,
                    ) {
                        Text(if (controller.busy) "Checking…" else stringResource(R.string.screen_mirroring_scrcpy_refresh))
                    }
                }
                RemoteScrcpyState.RUNNING -> {
                    AniCeActionButton(
                        onClick = { controller.stop() },
                        enabled = !controller.busy,
                    ) {
                        Text(if (controller.busy) "Stopping…" else stringResource(R.string.screen_mirroring_scrcpy_stop))
                    }
                }
                RemoteScrcpyState.UNAVAILABLE, RemoteScrcpyState.ERROR -> {
                    AniCeActionButton(
                        onClick = { controller.queryStatus() },
                        enabled = !controller.busy,
                    ) {
                        Text(if (controller.busy) "Checking…" else stringResource(R.string.screen_mirroring_scrcpy_refresh))
                    }
                }
                RemoteScrcpyState.DISABLED -> Unit
            }
        }
        Text(
            stringResource(R.string.screen_mirroring_scrcpy_note),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

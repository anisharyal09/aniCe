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
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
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
    settings: ScreenMirroringSettings? = null,
    openDevices: () -> Unit,
) {
    val context = LocalContext.current
    val activity = LocalActivity.current
    var consentId by rememberSaveable { mutableStateOf<String?>(null) }
    var includePhoneAudio by rememberSaveable(controller.peer?.fingerprint) { mutableStateOf(true) }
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
    val audioPermissionDeniedMessage = stringResource(R.string.screen_mirroring_audio_permission_denied)
    val (_, requestAudioPermission) = rememberPhoneAudioPermissionRequest { granted ->
        if (granted) launchProjection()
        else {
            controller.cancelConsent(consentId, audioPermissionDeniedMessage)
            consentId = null
            includePhoneAudio = false
        }
    }
    fun launchConsent(request: () -> String?) {
        if (consentId != null) return
        val id = request() ?: return
        consentId = id
        val needsPermission = controller.consentIncludesAudio(id) && !phoneAudioRecordingAllowed(context)
        if (needsPermission) requestAudioPermission() else launchProjection()
    }

    val scrcpyAvailable = remoteScrcpy != null &&
        remoteScrcpy.macCapable &&
        remoteScrcpy.hasReceivedStatus &&
        remoteScrcpy.state != RemoteScrcpyState.DISABLED
    val scrcpyRecommendedFirst = scrcpyAvailable &&
        (remoteScrcpy.state == RemoteScrcpyState.READY || remoteScrcpy.state == RemoteScrcpyState.RUNNING) &&
        !controller.active &&
        controller.pendingInvite == null

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (scrcpyRecommendedFirst) {
            RemoteScrcpyCard(remoteScrcpy, settings = settings, recommended = true)
        }

        Surface(
            shape = RoundedCornerShape(12.dp),
            color = MaterialTheme.colorScheme.surfaceContainer,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier.padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        stringResource(R.string.screen_mirroring_builtin_title),
                        style = MaterialTheme.typography.titleSmall,
                    )
                    Surface(
                        shape = RoundedCornerShape(6.dp),
                        color = MaterialTheme.colorScheme.surfaceContainerHigh,
                    ) {
                        Text(
                            stringResource(R.string.screen_mirroring_beta_badge),
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                        )
                    }
                    Spacer(Modifier.weight(1f))
                    Surface(
                        shape = RoundedCornerShape(6.dp),
                        color = MaterialTheme.colorScheme.surfaceContainerHigh,
                    ) {
                        Text(
                            stringResource(R.string.screen_mirroring_encrypted_badge),
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                        )
                    }
                }
                val invite = controller.pendingInvite
                val statusText = when {
                    controller.stopping -> "Finishing screen mirroring…"
                    controller.consentPending -> stringResource(R.string.screen_mirroring_waiting_consent)
                    controller.projectionBusy && !controller.active -> stringResource(R.string.screen_mirroring_phone_audio_busy)
                    invite != null -> stringResource(R.string.screen_mirroring_invite_title, invite.peer.displayName)
                    else -> controller.status
                }
                Text(
                    text = controller.peer?.let { "${it.displayName} · $statusText" } ?: statusText,
                    style = MaterialTheme.typography.bodyMedium,
                )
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
                            Text(stringResource(R.string.screen_mirroring_audio_consent_note),
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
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
                            prominent = !scrcpyRecommendedFirst, enabled = controller.canAcceptInvite && consentId == null) {
                            Text(stringResource(R.string.screen_mirroring_invite_accept))
                        }
                        AniCeActionButton(onClick = controller::declineInvite) {
                            Text(stringResource(R.string.screen_mirroring_invite_decline))
                        }
                    }
                    controller.peer == null -> AniCeActionButton(onClick = openDevices, prominent = !scrcpyRecommendedFirst) {
                        Text("Open Devices")
                    }
                    else -> AniCeActionButton(onClick = { launchConsent { controller.requestConsent(includePhoneAudio) } },
                        prominent = !scrcpyRecommendedFirst, enabled = controller.canStart && consentId == null) {
                        Text(stringResource(R.string.screen_mirroring_start))
                    }
                }
                Text(stringResource(R.string.screen_mirroring_builtin_security_note),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }

        if (!scrcpyRecommendedFirst) {
            if (scrcpyAvailable) {
                RemoteScrcpyCard(remoteScrcpy, settings = settings, recommended = false)
            } else {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = MaterialTheme.colorScheme.surfaceContainer,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(
                        modifier = Modifier.padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            stringResource(R.string.screen_mirroring_scrcpy_tip_title),
                            style = MaterialTheme.typography.titleSmall,
                        )
                        Text(
                            stringResource(R.string.screen_mirroring_scrcpy_tip_body),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }

        if (settings != null) {
            MirroringAccessCard(settings)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun RemoteScrcpyCard(
    controller: RemoteScrcpyController,
    settings: ScreenMirroringSettings? = null,
    recommended: Boolean,
) {
    val macName = controller.peer?.displayName ?: "Mac"
    var selectedTransportCode by rememberSaveable { mutableStateOf(RemoteScrcpyTransport.USB.code) }
    val selectedTransport = RemoteScrcpyTransport.fromCode(selectedTransportCode) ?: RemoteScrcpyTransport.USB
    val transportLabel = when {
        controller.state == RemoteScrcpyState.READY && controller.hasBothTransports -> "USB & Wireless"
        controller.transport == RemoteScrcpyTransport.USB -> "USB"
        controller.transport == RemoteScrcpyTransport.WIRELESS -> "Wireless"
        else -> "ADB"
    }
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    stringResource(R.string.screen_mirroring_scrcpy_title),
                    style = MaterialTheme.typography.titleSmall,
                )
                Spacer(Modifier.weight(1f))
                if (recommended) {
                    Surface(
                        shape = RoundedCornerShape(6.dp),
                        color = MaterialTheme.colorScheme.primaryContainer,
                    ) {
                        Text(
                            stringResource(R.string.screen_mirroring_recommended_badge),
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onPrimaryContainer,
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                        )
                    }
                }
            }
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
            if (controller.state == RemoteScrcpyState.READY && controller.hasBothTransports) {
                val options = listOf(
                    RemoteScrcpyTransport.USB to stringResource(R.string.screen_mirroring_scrcpy_usb),
                    RemoteScrcpyTransport.WIRELESS to stringResource(R.string.screen_mirroring_scrcpy_wireless),
                )
                io.github.anisharyal09.anice.ui.AniCeSegmentedControl(
                    options = options,
                    selected = selectedTransport,
                    onSelected = { selectedTransportCode = it.code },
                    enabled = !controller.busy,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            if (settings?.allowRemoteScrcpy == false && controller.state != RemoteScrcpyState.RUNNING) {
                Text(
                    stringResource(R.string.screen_mirroring_remote_scrcpy_disabled),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                when (controller.state) {
                    RemoteScrcpyState.READY -> {
                        val preferred = if (controller.hasBothTransports) selectedTransport else RemoteScrcpyTransport.NONE
                        AniCeActionButton(
                            onClick = { controller.start(preferred) },
                            prominent = true,
                            enabled = !controller.busy && settings?.allowRemoteScrcpy != false,
                        ) {
                            Text(stringResource(R.string.screen_mirroring_scrcpy_start))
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
                stringResource(R.string.screen_mirroring_scrcpy_security_note),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun MirroringAccessCard(settings: ScreenMirroringSettings) {
    var expanded by rememberSaveable { mutableStateOf(false) }
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 48.dp)
                    .clickable { expanded = !expanded }
                    .padding(horizontal = 16.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    stringResource(R.string.screen_mirroring_access_title),
                    style = MaterialTheme.typography.titleSmall,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    if (expanded) "Hide" else "Show",
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            AnimatedVisibility(visible = expanded) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(start = 16.dp, end = 16.dp, bottom = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
                    MirroringSettingSwitchRow(
                        title = stringResource(R.string.screen_mirroring_allow_mac_invites),
                        subtitle = stringResource(R.string.screen_mirroring_allow_mac_invites_note),
                        checked = settings.allowMacInvites,
                        onCheckedChange = settings::updateAllowMacInvites,
                    )
                    MirroringSettingSwitchRow(
                        title = stringResource(R.string.screen_mirroring_allow_remote_scrcpy),
                        subtitle = stringResource(R.string.screen_mirroring_allow_remote_scrcpy_note),
                        checked = settings.allowRemoteScrcpy,
                        onCheckedChange = settings::updateAllowRemoteScrcpy,
                    )
                    MirroringSettingSwitchRow(
                        title = stringResource(R.string.screen_mirroring_notifications_toggle),
                        subtitle = stringResource(R.string.screen_mirroring_notifications_note),
                        checked = settings.notificationsEnabled,
                        onCheckedChange = settings::updateNotificationsEnabled,
                    )
                }
            }
        }
    }
}

@Composable
private fun MirroringSettingSwitchRow(
    title: String,
    subtitle: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .toggleable(value = checked, role = Role.Switch, onValueChange = onCheckedChange),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(title, style = MaterialTheme.typography.bodyMedium)
            Text(
                subtitle,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Switch(checked = checked, onCheckedChange = null)
    }
}

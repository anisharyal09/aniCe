// SPDX-License-Identifier: GPL-3.0-or-later
// Presents local mirroring controls and binds Android's capture prompt to the current attempt.
package io.github.anisharyal09.anice.features.screenmirroring

import android.app.Activity
import android.media.projection.MediaProjectionManager
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import io.github.anisharyal09.anice.R
import io.github.anisharyal09.anice.infrastructure.connections.displayName
import io.github.anisharyal09.anice.ui.AniCeActionButton

@Composable
internal fun ScreenMirroringView(controller: ScreenMirroringController, openDevices: () -> Unit) {
    val context = LocalContext.current
    val activity = LocalActivity.current
    var consentId by rememberSaveable { mutableStateOf<String?>(null) }
    DisposableEffect(controller, activity) {
        onDispose { if (activity?.isChangingConfigurations != true) controller.cancelConsent(consentId) }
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
    fun launchConsent(id: String?) {
        if (id == null || consentId != null) return
        consentId = id
        try {
            val manager = context.getSystemService(MediaProjectionManager::class.java)
            projection.launch(manager.createScreenCaptureIntent())
        } catch (_: RuntimeException) {
            controller.cancelConsent(id, "Android could not open the screen-capture prompt.")
            consentId = null
        }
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
        when {
            controller.active -> AniCeActionButton(onClick = { controller.stop() }) {
                Text(stringResource(R.string.screen_mirroring_stop))
            }
            invite != null -> {
                AniCeActionButton(onClick = { launchConsent(controller.acceptInvite()) },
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
            else -> AniCeActionButton(onClick = { launchConsent(controller.requestConsent()) },
                prominent = true, enabled = controller.canStart && consentId == null) {
                Text(stringResource(R.string.screen_mirroring_start))
            }
        }
        Text(stringResource(R.string.screen_mirroring_consent_note),
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

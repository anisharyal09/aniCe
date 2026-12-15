// SPDX-License-Identifier: GPL-3.0-or-later
// Handles notification action buttons for built-in mirroring invitations and remote scrcpy stop.
package io.github.anisharyal09.anice.features.screenmirroring

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import io.github.anisharyal09.anice.AniCeApplication

class ScreenMirroringActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext as? AniCeApplication ?: return
        when (intent.action) {
            ACTION_DECLINE_INVITE -> app.screenMirroring.declineInvite()
            ACTION_STOP_SCRCPY -> app.remoteScrcpy.stop()
        }
    }

    companion object {
        const val ACTION_DECLINE_INVITE = "io.github.anisharyal09.anice.action.DECLINE_MIRROR_INVITE"
        const val ACTION_STOP_SCRCPY = "io.github.anisharyal09.anice.action.STOP_REMOTE_SCRCPY"
    }
}

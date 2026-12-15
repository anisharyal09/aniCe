// SPDX-License-Identifier: GPL-3.0-or-later
// Posts Android notifications for Mac mirroring invitations and active scrcpy sessions with quick actions.
package io.github.anisharyal09.anice.features.screenmirroring

import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import io.github.anisharyal09.anice.MainActivity
import io.github.anisharyal09.anice.R
import io.github.anisharyal09.anice.infrastructure.connections.displayName

class ScreenMirroringNotification(
    private val context: Context,
    private val settings: ScreenMirroringSettings,
) {
    private val manager = context.getSystemService(NotificationManager::class.java)
    private var lastInviteId: String? = null

    init {
        manager.createNotificationChannel(
            NotificationChannel(
                INVITE_CHANNEL_ID,
                context.getString(R.string.screen_mirroring_invite_channel_name),
                NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                setShowBadge(false)
            },
        )
        manager.createNotificationChannel(
            NotificationChannel(
                SCRCPY_CHANNEL_ID,
                context.getString(R.string.screen_mirroring_scrcpy_channel_name),
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                setSound(null, null)
                enableVibration(false)
                setShowBadge(false)
            },
        )
    }

    @SuppressLint("NotificationPermission")
    fun updateInvite(invite: ScreenMirroringInvite?) {
        // High-priority invitation alert is cancelled whenever no invite is pending or notifications are disabled.
        if (invite == null || !settings.notificationsEnabled) {
            manager.cancel(INVITE_NOTIFICATION_ID)
            lastInviteId = null
            return
        }
        // Deduplicate identical stream invitations so repeated state emissions don't re-alert.
        if (lastInviteId == invite.streamId) return
        lastInviteId = invite.streamId
        val notice = NotificationCompat.Builder(context, INVITE_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification_small)
            .setContentTitle(context.getString(R.string.screen_mirroring_invite_notif_title))
            .setContentText(context.getString(R.string.screen_mirroring_invite_notif_body, invite.peer.displayName))
            .setContentIntent(openMirroringIntent(requestCode = 10))
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .addAction(
                android.R.drawable.ic_menu_close_clear_cancel,
                context.getString(R.string.screen_mirroring_invite_decline),
                actionIntent(ScreenMirroringActionReceiver.ACTION_DECLINE_INVITE, requestCode = 11),
            )
            .build()
        manager.notify(INVITE_NOTIFICATION_ID, notice)
    }

    @SuppressLint("NotificationPermission")
    fun updateScrcpy(state: RemoteScrcpyState, peerName: String?, transport: RemoteScrcpyTransport) {
        // Silent ongoing notification while remote scrcpy is active, offering a quick Stop action.
        if (state != RemoteScrcpyState.RUNNING || !settings.notificationsEnabled) {
            manager.cancel(SCRCPY_NOTIFICATION_ID)
            return
        }
        val transportLabel = when (transport) {
            RemoteScrcpyTransport.USB -> context.getString(R.string.screen_mirroring_scrcpy_usb)
            RemoteScrcpyTransport.WIRELESS -> context.getString(R.string.screen_mirroring_scrcpy_wireless)
            RemoteScrcpyTransport.NONE -> "ADB"
        }
        val target = peerName ?: "Mac"
        val notice = NotificationCompat.Builder(context, SCRCPY_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification_small)
            .setContentTitle(context.getString(R.string.screen_mirroring_scrcpy_notif_title))
            .setContentText(context.getString(R.string.screen_mirroring_scrcpy_notif_body, target, transportLabel))
            .setContentIntent(openMirroringIntent(requestCode = 20))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setShowWhen(false)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .addAction(
                android.R.drawable.ic_menu_close_clear_cancel,
                context.getString(R.string.screen_mirroring_stop),
                actionIntent(ScreenMirroringActionReceiver.ACTION_STOP_SCRCPY, requestCode = 21),
            )
            .build()
        manager.notify(SCRCPY_NOTIFICATION_ID, notice)
    }

    private fun openMirroringIntent(requestCode: Int): PendingIntent =
        PendingIntent.getActivity(
            context,
            requestCode,
            Intent(context, MainActivity::class.java)
                .putExtra(ScreenMirroringService.OPEN, true)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

    private fun actionIntent(action: String, requestCode: Int): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            requestCode,
            Intent(context, ScreenMirroringActionReceiver::class.java).setAction(action),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

    companion object {
        const val INVITE_CHANNEL_ID = "anice_screen_mirroring_requests"
        const val SCRCPY_CHANNEL_ID = "anice_scrcpy_active"
        const val INVITE_NOTIFICATION_ID = 4110
        const val SCRCPY_NOTIFICATION_ID = 4111
    }
}

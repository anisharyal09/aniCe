// SPDX-License-Identifier: GPL-3.0-or-later
// Keeps an active RAM-only temporary guest session alive in background via a connected-device foreground service.
package io.github.anisharyal09.anice.app

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import io.github.anisharyal09.anice.AniCeApplication
import io.github.anisharyal09.anice.MainActivity
import io.github.anisharyal09.anice.R
import io.github.anisharyal09.anice.infrastructure.connections.ConnectionState
import io.github.anisharyal09.anice.infrastructure.connections.GuestLanController
import io.github.anisharyal09.anice.infrastructure.connections.GuestPhase
import io.github.anisharyal09.anice.infrastructure.connections.displayName

class GuestSessionService : Service() {
    private val app get() = application as AniCeApplication

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val guestLan = app.guestLan
        ensureChannel(this)
        val notification = buildNotification(this, guestLan)
        try {
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE,
            )
        } catch (_: SecurityException) {
            app.guestSessionServiceStopped()
            stopSelf(startId)
            return START_NOT_STICKY
        } catch (_: IllegalStateException) {
            app.guestSessionServiceStopped()
            stopSelf(startId)
            return START_NOT_STICKY
        }
        if (guestLan.ephemeralStore.current == null || guestLan.phase == GuestPhase.IDLE) {
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            app.guestSessionServiceStopped()
            stopSelf(startId)
            return START_NOT_STICKY
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        app.guestSessionServiceStopped()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        const val CHANNEL_ID = "guest_session"
        const val NOTIFICATION_ID = 4210

        private fun ensureChannel(context: Context) {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            if (manager.getNotificationChannel(CHANNEL_ID) != null) return
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Temporary sessions", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Keeps an active temporary Mac session connected while switching apps"
                    setShowBadge(false)
                },
            )
        }

        private fun buildNotification(context: Context, guestLan: GuestLanController): Notification {
            val peerName = guestLan.authenticatedPeer?.displayName
                ?: guestLan.ephemeralStore.current?.peer?.displayName
                ?: "Guest Mac"
            val ttl = guestLan.ephemeralStore.current?.ttlMinutes
            val timeLabel = when {
                guestLan.draining -> "Expiring"
                ttl == 0 -> "Until ended"
                guestLan.remainingSeconds != null -> "${maxOf(1, (guestLan.remainingSeconds!! + 59) / 60)}m left"
                else -> "Temporary"
            }
            val text = when {
                guestLan.draining -> "Expiring · finishing active transfer with $peerName"
                guestLan.state == ConnectionState.SECURED -> "Connected to $peerName · $timeLabel"
                guestLan.phase == GuestPhase.RECONNECTING -> "Reconnecting to $peerName…"
                else -> "Connecting to $peerName…"
            }
            val openIntent = PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                },
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val disconnectIntent = PendingIntent.getBroadcast(
                context,
                1,
                Intent(context, GuestSessionActionReceiver::class.java).setAction(GuestSessionActionReceiver.ACTION_DISCONNECT),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            return NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_notification_small)
                .setContentTitle("Temporary session")
                .setContentText(text)
                .setContentIntent(openIntent)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Disconnect", disconnectIntent)
                .build()
        }

        @SuppressLint("MissingPermission")
        fun updateNotification(context: Context, guestLan: GuestLanController) {
            if (guestLan.ephemeralStore.current == null || guestLan.phase == GuestPhase.IDLE) {
                cancelNotification(context)
                return
            }
            ensureChannel(context)
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            runCatching { manager.notify(NOTIFICATION_ID, buildNotification(context, guestLan)) }
        }

        fun cancelNotification(context: Context) {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            manager.cancel(NOTIFICATION_ID)
        }
    }
}

class GuestSessionActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_DISCONNECT) return
        val app = context.applicationContext as? AniCeApplication ?: return
        app.guestLan.endSession("Ended from notification.")
    }

    companion object {
        const val ACTION_DISCONNECT = "io.github.anisharyal09.anice.action.DISCONNECT_GUEST"
    }
}

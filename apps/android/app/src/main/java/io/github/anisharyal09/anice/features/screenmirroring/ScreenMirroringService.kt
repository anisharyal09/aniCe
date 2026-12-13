// SPDX-License-Identifier: GPL-3.0-or-later
// Owns the mediaProjection foreground service and native H.264 screen capture for one mirroring session.
package io.github.anisharyal09.anice.features.screenmirroring

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import androidx.core.app.ServiceCompat
import io.github.anisharyal09.anice.AniCeApplication
import io.github.anisharyal09.anice.MainActivity
import io.github.anisharyal09.anice.R
import io.github.anisharyal09.anice.infrastructure.connections.displayName
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class ScreenMirroringService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val app get() = application as AniCeApplication
    private val controller get() = app.screenMirroring
    private val handler = Handler(Looper.getMainLooper())
    private var request: ScreenMirroringRequest? = null
    private var capture: ScreenMirroringCapture? = null
    private var notificationJob: Job? = null
    private var wakeJob: Job? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val id = intent?.getStringExtra(STREAM) ?: return rejectStart(startId)
        val instance = intent.getStringExtra(INSTANCE) ?: return rejectStart(startId)
        if (intent.action == STOP) {
            if (request != null && controller.request(id, instance) === request) controller.stop()
            else if (request == null) stopSelfResult(startId)
            return START_NOT_STICKY
        }

        val ticket = controller.request(id, instance) ?: return rejectStart(startId)
        if (request === ticket) return START_NOT_STICKY
        if (request != null) return START_NOT_STICKY

        val resultCode = intent.getIntExtra(RESULT_CODE, Activity.RESULT_CANCELED)
        val projection = projectionData(intent)
        // Consume and strip the single-use projection token immediately.
        intent.removeExtra(RESULT_DATA)
        if (resultCode != Activity.RESULT_OK || projection == null) {
            controller.captureFailed(ticket, "Screen capture consent is required for screen mirroring.")
            return rejectStart(startId)
        }

        request = ticket
        var attached = false
        try {
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL,
                    getString(R.string.screen_mirroring_notification_title),
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    setSound(null, null)
                    enableVibration(false)
                    setShowBadge(false)
                },
            )
            // Android 14+ requires FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION before getMediaProjection.
            ServiceCompat.startForeground(
                this,
                ID,
                notification(ticket),
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION,
            )
            val mediaProjection = getSystemService(MediaProjectionManager::class.java)
                .getMediaProjection(resultCode, projection)
                ?: throw IllegalStateException("MediaProjection was not available")

            val native = try {
                ScreenMirroringCapture(
                    context = this,
                    projection = mediaProjection,
                    includeAudio = ticket.includeAudio,
                    callbacks = object : ScreenMirroringCaptureCallbacks {
                        override fun onCodecConfig(
                            generation: Long,
                            profile: ScreenMirroringProfile,
                            params: H264ParameterSets,
                        ) {
                            controller.onCodecConfig(ticket, generation, profile, params)
                        }

                        override fun onEncodedFrame(frame: ScreenMirroringEncodedFrame) {
                            controller.onEncodedFrame(ticket, frame)
                        }

                        override fun onAudioPacket(sequence: Long, pcm: ByteArray) {
                            controller.onAudioPacket(ticket, sequence, pcm)
                        }

                        override fun onAudioUnavailable() {
                            handler.post { controller.onAudioUnavailable(ticket) }
                        }

                        override fun onStopped(cause: ScreenMirroringStopCause, detail: String?) {
                            handler.post {
                                if (request === ticket) {
                                    controller.onCaptureStopped(ticket, cause, detail)
                                }
                            }
                        }
                    },
                )
            } catch (error: Exception) {
                mediaProjection.stop()
                throw error
            }

            capture = native
            if (!controller.serviceAttached(ticket, this, native)) {
                request = null
                native.close()
                capture = null
                stopSelfResult(startId)
                return START_NOT_STICKY
            }
            attached = true
            if (controller.request(id, instance) !== ticket) {
                stopSelfResult(startId)
                return START_NOT_STICKY
            }
            startWake(ticket)
            notificationJob = scope.launch {
                var displayedState = 1L
                var displayedAudio: Boolean? = null
                while (request === ticket && controller.request(id, instance) === ticket) {
                    if (displayedState != controller.state || displayedAudio != controller.audioShared) {
                        displayedState = controller.state
                        displayedAudio = controller.audioShared
                        manager.notify(ID, notification(ticket))
                    }
                    delay(1000L)
                }
            }
        } catch (_: SecurityException) {
            failStart(ticket, startId, attached, "Screen mirroring service was not authorized.")
        } catch (_: IllegalStateException) {
            failStart(ticket, startId, attached, "Screen mirroring service could not start.")
        } catch (_: IllegalArgumentException) {
            failStart(ticket, startId, attached, "Screen mirroring setup was rejected.")
        }
        return START_NOT_STICKY
    }

    private fun failStart(
        ticket: ScreenMirroringRequest,
        startId: Int,
        attached: Boolean,
        message: String,
    ) {
        if (!attached && request === ticket) {
            request = null
            capture?.close()
            capture = null
        }
        controller.captureFailed(ticket, message)
        stopSelfResult(startId)
    }

    private fun projectionData(intent: Intent): Intent? =
        if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(RESULT_DATA, Intent::class.java)
        else @Suppress("DEPRECATION") intent.getParcelableExtra(RESULT_DATA)

    private fun rejectStart(startId: Int): Int {
        if (request == null) stopSelfResult(startId)
        return START_NOT_STICKY
    }

    private fun notification(ticket: ScreenMirroringRequest): Notification {
        val stop = PendingIntent.getService(
            this,
            0,
            Intent(this, ScreenMirroringService::class.java)
                .setAction(STOP)
                .setData(
                    Uri.Builder().scheme("anice-screen-mirroring").authority("stop")
                        .appendPath(ticket.id).appendPath(ticket.descriptor.instance).build(),
                )
                .putExtra(STREAM, ticket.id)
                .putExtra(INSTANCE, ticket.descriptor.instance),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).putExtra(OPEN, true),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_notification_small)
            .setContentTitle(getString(R.string.screen_mirroring_notification_title))
            .setContentText(
                when (controller.state) {
                    2L -> getString(
                        if (controller.audioShared == true) R.string.screen_mirroring_notification_active_audio
                        else R.string.screen_mirroring_notification_active, ticket.descriptor.peer.displayName,
                    )
                    4L -> getString(R.string.screen_mirroring_renewing)
                    else -> getString(R.string.screen_mirroring_preparing)
                },
            )
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .addAction(Notification.Action.Builder(null, getString(R.string.screen_mirroring_stop), stop).build())
            .build()
    }

    private fun startWake(ticket: ScreenMirroringRequest) {
        wakeJob?.cancel()
        wakeJob = scope.launch {
            val wake = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "aniCe:ScreenMirroring")
            wake.setReferenceCounted(false)
            try {
                while (request === ticket) {
                    wake.acquire(WAKE_SLICE_MS)
                    delay(WAKE_RENEW_MS)
                }
            } catch (_: CancellationException) {
                throw CancellationException()
            } finally {
                if (wake.isHeld) wake.release()
            }
        }
    }

    override fun onDestroy() {
        notificationJob?.cancel()
        notificationJob = null
        wakeJob?.cancel()
        wakeJob = null
        val owned = request
        request = null
        capture?.close()
        capture = null
        if (owned != null) controller.serviceDestroyed(owned, this)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        const val CHANNEL = "anice_screen_mirroring"
        const val ID = 4109
        const val STOP = "io.github.anisharyal09.anice.action.STOP_SCREEN_MIRRORING"
        const val STREAM = "stream_id"
        const val INSTANCE = "channel_instance"
        const val RESULT_CODE = "result_code"
        const val RESULT_DATA = "result_data"
        const val OPEN = "open_screen_mirroring"
        private const val WAKE_SLICE_MS = 60_000L
        private const val WAKE_RENEW_MS = 45_000L
    }
}

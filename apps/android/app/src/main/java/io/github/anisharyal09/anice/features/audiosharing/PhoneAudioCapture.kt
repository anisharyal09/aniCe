// SPDX-License-Identifier: GPL-3.0-or-later
// Captures only eligible app playback using an externally user-authorized, foreground-owned projection.
package io.github.anisharyal09.anice.features.audiosharing

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.AudioTimestamp
import android.media.projection.MediaProjection
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import java.util.concurrent.atomic.AtomicBoolean

internal enum class PhoneAudioStopCause { LOCAL, REVOKED, FAILURE }

internal enum class PhoneAudioReadDecision { CONTINUE, END, RETRY, FAIL }

/** Pure read policy so normal Stop/close races are testable without a native record. */
internal object PhoneAudioReadPolicy {
    private const val BYTES_PER_STEREO_FRAME = 4
    fun decide(stopRequested: Boolean, count: Int): PhoneAudioReadDecision = when {
        stopRequested -> PhoneAudioReadDecision.END
        count > 0 && count % BYTES_PER_STEREO_FRAME == 0 -> PhoneAudioReadDecision.CONTINUE
        count == 0 -> PhoneAudioReadDecision.RETRY
        else -> PhoneAudioReadDecision.FAIL
    }
}

/** The caller must own the mediaProjection foreground service and RECORD_AUDIO grant.
 * Standalone capture stops its projection; mirroring retains projection ownership.
 * The PCM callback must not block on LAN. */
internal class PhoneAudioCapture(
    private val context: Context,
    private val projection: MediaProjection,
    private val onStopped: (PhoneAudioStopCause) -> Unit = {},
    private val diagnostics: PhoneAudioDiagnostics? = null,
    private val ownsProjection: Boolean = true,
) : AutoCloseable {
    private val stopped = AtomicBoolean(false)
    private val notified = AtomicBoolean(false)
    private val main = Handler(Looper.getMainLooper())
    private var cause: PhoneAudioStopCause? = null
    private var record: AudioRecord? = null
    private var capturing = false
    private val callback = object : MediaProjection.Callback() {
        override fun onStop() {
            finish(PhoneAudioStopCause.REVOKED)
        }
    }

    init {
        projection.registerCallback(callback, Handler(Looper.getMainLooper()))
    }

    val available: Boolean get() = !stopped.get()

    @Synchronized fun prepare() {
        check(!stopped.get()) { "Capture is already stopped" }
        check(record == null) { "Capture is already prepared" }
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED) {
            finishLocked(PhoneAudioStopCause.FAILURE)
            throw SecurityException("Playback capture permission is not granted")
        }
        val minimum = AudioRecord.getMinBufferSize(48000, AudioFormat.CHANNEL_IN_STEREO,
            AudioFormat.ENCODING_PCM_16BIT)
        check(minimum in 1..153600) { "Native capture buffer unsupported" }
        val builder = AudioPlaybackCaptureConfiguration.Builder(projection)
            .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
            .addMatchingUsage(AudioAttributes.USAGE_GAME)
            .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
        if (!ownsProjection) builder.excludeUid(context.applicationInfo.uid)
        val configuration = builder.build()
        val native = try {
            AudioRecord.Builder()
                .setAudioFormat(AudioFormat.Builder().setSampleRate(48000)
                    .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                .setAudioPlaybackCaptureConfig(configuration)
                .setBufferSizeInBytes(maxOf(minimum, 15360)).build()
        } catch (error: Exception) {
            finishLocked(PhoneAudioStopCause.FAILURE)
            throw error
        }
        try {
            check(native.state == AudioRecord.STATE_INITIALIZED)
            native.startRecording()
            check(native.recordingState == AudioRecord.RECORDSTATE_RECORDING)
            record = native
            diagnostics?.let {
                val effective = try { native.bufferSizeInFrames } catch (_: Exception) { null }
                it.prepared(maxOf(minimum, 15360) / 4, effective)
            }
        } catch (error: Exception) {
            native.release()
            finishLocked(PhoneAudioStopCause.FAILURE)
            throw error
        }
    }

    /** Owned capture worker. Stop/close unblocks reads and is reported as a normal end, not a crash. */
    fun run(emit: (Long, ByteArray) -> Unit) = readPackets { _, sequence, pcm -> emit(sequence, pcm) }

    /** Time the first PCM sample against the same monotonic clock as the screen encoder surface. */
    fun runTimestamped(emit: (Long, ByteArray) -> Unit) {
        val timestamp = AudioTimestamp()
        var previousPtsUs = -1L
        var untimedPackets = 0
        readPackets { native, sequence, pcm ->
            val packetStart = (sequence - 1) * 960
            val hasTimestamp = try {
                native.getTimestamp(timestamp, AudioTimestamp.TIMEBASE_MONOTONIC) == AudioRecord.SUCCESS
            } catch (_: IllegalStateException) {
                false
            }
            val pts = if (hasTimestamp) {
                playbackPacketTimeUs(packetStart, timestamp.framePosition, timestamp.nanoTime, System.nanoTime())
            } else null
            if (pts == null) {
                if (++untimedPackets >= 50) finish(PhoneAudioStopCause.FAILURE)
                return@readPackets
            }
            untimedPackets = 0
            // Keep the normal sample spacing; let actual clock drift or an input gap re-anchor it.
            val next = if (previousPtsUs < 0) pts else previousPtsUs + PACKET_US
            if (pts < next - 4_000) return@readPackets
            val start = if (pts > next + 4_000) pts else next
            previousPtsUs = start
            emit(start, pcm)
        }
    }

    private fun readPackets(emit: (AudioRecord, Long, ByteArray) -> Unit) {
        val native = synchronized(this) {
            check(!stopped.get()) { "Capture is already stopped" }
            val active = checkNotNull(record) { "Capture is not prepared" }
            capturing = true
            active
        }
        val scratch = ByteArray(AudioSharingMessage.PCM_BYTES)
        val packetizer = PhoneAudioPacketizer()
        var readErrors = 0L
        var emptyReads = 0
        var consecutiveErrors = 0
        try {
            while (true) {
                val readStarted = diagnostics?.timestamp()
                val count = try {
                    native.read(scratch, 0, scratch.size, AudioRecord.READ_BLOCKING)
                } catch (_: IllegalStateException) {
                    diagnostics?.readFinished(readStarted, -1, stopped.get())
                    if (!stopped.get()) readErrors++
                    break
                }
                diagnostics?.readFinished(readStarted, count, stopped.get())
                when (PhoneAudioReadPolicy.decide(stopped.get(), count)) {
                    PhoneAudioReadDecision.CONTINUE -> {
                        emptyReads = 0
                        consecutiveErrors = 0
                        packetizer.accept(scratch, count) { sequence, pcm ->
                            if (!stopped.get()) {
                                try {
                                    emit(native, sequence, pcm)
                                } catch (_: Exception) {
                                    diagnostics?.emissionFailed()
                                }
                            }
                        }
                    }
                    PhoneAudioReadDecision.END -> break
                    PhoneAudioReadDecision.RETRY -> {
                        if (++emptyReads >= MAX_EMPTY_READS) {
                            readErrors++
                            break
                        }
                        try { Thread.sleep(5) }
                        catch (_: InterruptedException) { break }
                        if (stopped.get()) break
                    }
                    PhoneAudioReadDecision.FAIL -> {
                        readErrors++
                        if (++consecutiveErrors >= MAX_CONSECUTIVE_ERRORS) break
                    }
                }
            }
        } finally {
            scratch.fill(0)
            packetizer.discardPartial()
            synchronized(this) {
                capturing = false
                finishLocked(if (readErrors > 0 && cause == null) {
                    PhoneAudioStopCause.FAILURE
                } else {
                    PhoneAudioStopCause.LOCAL
                })
            }
        }
    }

    @Synchronized override fun close() {
        finishLocked(PhoneAudioStopCause.LOCAL)
    }

    @Synchronized private fun finish(next: PhoneAudioStopCause) {
        finishLocked(next)
    }

    private fun finishLocked(next: PhoneAudioStopCause) {
        cause = cause ?: next
        stopped.set(true)
        releaseLocked()
        val result = cause!!
        if (notified.compareAndSet(false, true)) main.post { onStopped(result) }
    }

    private fun releaseLocked() {
        try {
            record?.stop()
        } catch (_: Exception) {
        }
        // Defer native release until an active READ_BLOCKING call has unwound in run()'s finally block.
        if (!capturing) {
            val native = record
            record = null
            try {
                native?.release()
            } catch (_: Exception) {
            }
        }
        try {
            projection.unregisterCallback(callback)
        } catch (_: Exception) {
        }
        if (ownsProjection) {
            try {
                projection.stop()
            } catch (_: Exception) {
            }
        }
    }

    private companion object {
        const val MAX_EMPTY_READS = 10
        const val MAX_CONSECUTIVE_ERRORS = 3
        const val PACKET_US = 20_000
    }
}

internal fun playbackPacketTimeUs(firstFrame: Long, timestampFrame: Long, timestampNanos: Long, nowNanos: Long): Long? {
    if (firstFrame < 0 || timestampFrame < 0 || timestampNanos <= 0 ||
        nowNanos - timestampNanos !in -5_000_000..1_000_000_000
    ) return null
    val framesFromTimestamp = firstFrame - timestampFrame
    if (framesFromTimestamp !in -48_000..48_000) return null
    val packetTimeUs = timestampNanos / 1_000 + framesFromTimestamp * 1_000_000 / 48_000
    return packetTimeUs.takeIf { it >= 0 && nowNanos / 1_000 - it in -5_000..1_000_000 }
}

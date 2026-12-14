// SPDX-License-Identifier: GPL-3.0-or-later
// Bounded in-flight video frame window with IDR recovery and 2-frame pending slot for low-latency mirroring.
package io.github.anisharyal09.anice.features.screenmirroring

/** One encoded H.264 access unit ready to send on a specific codec generation. */
data class ScreenMirroringEncodedFrame(
    val generation: Long,
    val sequence: Long,
    val ptsUs: Long,
    val isKeyframe: Boolean,
    val payload: ByteArray,
    val encodedAtNanos: Long = 0L,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is ScreenMirroringEncodedFrame) return false
        return generation == other.generation &&
            sequence == other.sequence &&
            ptsUs == other.ptsUs &&
            isKeyframe == other.isKeyframe &&
            payload.contentEquals(other.payload) &&
            encodedAtNanos == other.encodedAtNanos
    }

    override fun hashCode(): Int {
        var result = generation.hashCode()
        result = 31 * result + sequence.hashCode()
        result = 31 * result + ptsUs.hashCode()
        result = 31 * result + isKeyframe.hashCode()
        result = 31 * result + payload.contentHashCode()
        result = 31 * result + encodedAtNanos.hashCode()
        return result
    }
}

/**
 * Tracks unacknowledged in-flight video frames (max 4 frames / 384 KiB) plus up to 2 unsent
 * pending frames. Keep the queued pictures if a later P-frame is dropped; only a fresh IDR can
 * bridge the resulting gap. No dependent frames are submitted after a rejected frame.
 */
internal class ScreenMirroringSendWindow(
    private val maxInFlightFrames: Int = MAX_IN_FLIGHT_FRAMES,
    private val maxInFlightBytes: Int = MAX_IN_FLIGHT_BYTES,
    private val maxPendingFrames: Int = MAX_PENDING_FRAMES,
) {
    private data class InFlightEntry(val sequence: Long, val bytes: Int, val takenAtNanos: Long)

    private val inFlight = ArrayDeque<InFlightEntry>()
    private var inFlightBytes = 0
    private val pending = ArrayDeque<DequeuedFrame>()
    private var currentGeneration = 0L
    private var awaitingKeyframe = true
    private var discontinuityPending = false

    var droppedFrames = 0L
        private set

    fun reset(generation: Long) {
        clear()
        currentGeneration = generation
    }

    fun startStream() {
        clear()
        droppedFrames = 0
    }

    fun clear() {
        currentGeneration = 0
        inFlight.clear()
        inFlightBytes = 0
        pending.clear()
        awaitingKeyframe = true
        discontinuityPending = false
    }

    /** Returns true when the encoder still has to produce a keyframe to bridge the gap. */
    fun requestKeyframe(): Boolean {
        val newest = pending.lastOrNull()
        if (newest?.frame?.isKeyframe == true) {
            // The queued IDR already follows the gap; the receiver accepts it without a reset marker.
            if (pending.size > 1) droppedFrames += pending.size - 1
            pending.clear()
            pending.addLast(newest)
            awaitingKeyframe = false
            discontinuityPending = false
            return false
        }
        awaitingKeyframe = true
        discontinuityPending = true
        if (pending.isNotEmpty()) {
            droppedFrames += pending.size
            pending.clear()
        }
        return true
    }

    fun reject(generation: Long, sequence: Long): Boolean {
        if (generation != currentGeneration) return false
        val rejected = inFlight.lastOrNull() ?: return false
        if (rejected.sequence != sequence) return false
        inFlight.removeLast()
        inFlightBytes -= rejected.bytes
        droppedFrames++
        return requestKeyframe()
    }

    /**
     * Offers a newly encoded frame. Returns `true` if the caller should request a sync frame (IDR)
     * from the encoder because a P-frame was dropped or rejected.
     */
    fun offer(frame: ScreenMirroringEncodedFrame, oversized: Boolean = false): Boolean {
        if (frame.generation != currentGeneration) return false
        if (oversized || frame.payload.size > ScreenMirroringMessage.MAX_PAYLOAD_BYTES || reservedBytes(frame) > maxInFlightBytes) {
            droppedFrames++
            return markGap(frame.isKeyframe)
        }
        if (awaitingKeyframe && !frame.isKeyframe) {
            droppedFrames++
            return false
        }
        if (frame.isKeyframe) {
            // A newer IDR supersedes whatever was waiting; the sent stream still ends at the last dequeued frame.
            if (pending.isNotEmpty()) droppedFrames += pending.size
            pending.clear()
            var flags = ScreenMirroringMessage.FRAME_FLAG_KEYFRAME
            if (discontinuityPending) flags = flags or ScreenMirroringMessage.FRAME_FLAG_DISCONTINUITY
            pending.addLast(DequeuedFrame(frame, flags))
            awaitingKeyframe = false
            discontinuityPending = false
        } else if (pending.size >= maxPendingFrames) {
            // The queued frames still connect to what we sent. Only the new frame breaks the chain.
            droppedFrames++
            return markGap()
        } else {
            pending.addLast(DequeuedFrame(frame, 0))
        }
        return false
    }

    private fun markGap(droppedKeyframe: Boolean = false): Boolean {
        val needsRequest = !awaitingKeyframe || droppedKeyframe
        awaitingKeyframe = true
        discontinuityPending = true
        return needsRequest
    }

    fun canSendNext(maxFrames: Int = maxInFlightFrames, maxBytes: Int = maxInFlightBytes): Boolean {
        val next = pending.firstOrNull()?.frame ?: return false
        val bytes = reservedBytes(next)
        if (inFlight.isEmpty()) return bytes <= maxInFlightBytes
        return inFlight.size < minOf(maxFrames, maxInFlightFrames) &&
            inFlightBytes + bytes <= minOf(maxBytes, maxInFlightBytes)
    }

    data class DequeuedFrame(val frame: ScreenMirroringEncodedFrame, val flags: Long)

    fun expirePending(nowNanos: Long): Boolean {
        val frame = pending.firstOrNull()?.frame ?: return false
        // Keep a usable recovery point when the source has stopped moving.
        if (frame.isKeyframe || frame.encodedAtNanos == 0L ||
            nowNanos - frame.encodedAtNanos <= MAX_PENDING_AGE_NANOS
        ) return false
        val newest = pending.lastOrNull()
        if (newest?.frame?.isKeyframe == true) {
            if (pending.size > 1) droppedFrames += pending.size - 1
            pending.clear()
            pending.addLast(newest)
            awaitingKeyframe = false
            discontinuityPending = false
            return false
        }
        droppedFrames += pending.size
        pending.clear()
        return requestKeyframe()
    }

    fun takeNextToSend(
        nowNanos: Long = 0,
        maxFrames: Int = maxInFlightFrames,
        maxBytes: Int = maxInFlightBytes,
    ): DequeuedFrame? {
        if (!canSendNext(maxFrames, maxBytes)) return null
        val next = pending.removeFirstOrNull() ?: return null
        val bytes = reservedBytes(next.frame)
        inFlight.addLast(InFlightEntry(next.frame.sequence, bytes, nowNanos))
        inFlightBytes += bytes
        return next
    }

    fun acknowledge(generation: Long, ackSequence: Long, nowNanos: Long = 0): Long {
        if (generation != currentGeneration) return 0
        var oldestAcknowledgedNanos = 0L
        while (inFlight.isNotEmpty() && inFlight.first().sequence <= ackSequence) {
            val removed = inFlight.removeFirst()
            inFlightBytes = (inFlightBytes - removed.bytes).coerceAtLeast(0)
            if (removed.takenAtNanos != 0L && nowNanos > removed.takenAtNanos) {
                oldestAcknowledgedNanos = maxOf(oldestAcknowledgedNanos, nowNanos - removed.takenAtNanos)
            }
        }
        return oldestAcknowledgedNanos
    }

    val inFlightCount get() = inFlight.size
    val inFlightByteCount get() = inFlightBytes
    val hasPending get() = pending.isNotEmpty()
    val isAwaitingKeyframe get() = awaitingKeyframe

    private fun reservedBytes(frame: ScreenMirroringEncodedFrame) = frame.payload.size + FRAME_ENVELOPE_BUDGET

    companion object {
        const val MAX_IN_FLIGHT_FRAMES = 4
        const val MAX_IN_FLIGHT_BYTES = 393_216
        const val MAX_PENDING_FRAMES = 2
        private const val MAX_PENDING_AGE_NANOS = 150_000_000L
        // Reserve the wire contract's full allowance for a frame's CBOR envelope.
        const val FRAME_ENVELOPE_BUDGET =
            ScreenMirroringMessage.MAX_FRAME_RECORD_BYTES - ScreenMirroringMessage.MAX_PAYLOAD_BYTES
    }
}

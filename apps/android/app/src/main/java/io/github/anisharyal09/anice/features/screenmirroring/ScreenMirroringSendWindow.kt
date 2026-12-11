// SPDX-License-Identifier: GPL-3.0-or-later
// Bounded in-flight video frame window with IDR recovery and 1-frame pending slot for low-latency mirroring.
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
 * Tracks unacknowledged in-flight video frames (max 3 frames / 256 KiB) plus at most 1 unsent
 * pending frame. Obsolete P-frames are dropped before sealing; once a P-frame is dropped or
 * rejected, subsequent P-frames are suppressed until a fresh IDR arrives.
 */
internal class ScreenMirroringSendWindow(
    private val maxInFlightFrames: Int = MAX_IN_FLIGHT_FRAMES,
    private val maxInFlightBytes: Int = MAX_IN_FLIGHT_BYTES,
) {
    private data class InFlightEntry(val sequence: Long, val bytes: Int)

    private val inFlight = ArrayDeque<InFlightEntry>()
    private var inFlightBytes = 0
    private var pending: ScreenMirroringEncodedFrame? = null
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
        pending = null
        awaitingKeyframe = true
        discontinuityPending = false
    }

    fun requestKeyframe() {
        awaitingKeyframe = true
        discontinuityPending = true
        val queued = pending
        if (queued != null && !queued.isKeyframe) {
            pending = null
            droppedFrames++
        }
    }

    fun reject(generation: Long, sequence: Long): Boolean {
        if (generation != currentGeneration) return false
        val rejected = inFlight.lastOrNull() ?: return false
        if (rejected.sequence != sequence) return false
        inFlight.removeLast()
        inFlightBytes -= rejected.bytes
        droppedFrames++
        requestKeyframe()
        return true
    }

    /**
     * Offers a newly encoded frame. Returns `true` if the caller should request a sync frame (IDR)
     * from the encoder because a P-frame was dropped or rejected.
     */
    fun offer(frame: ScreenMirroringEncodedFrame, oversized: Boolean = false): Boolean {
        if (frame.generation != currentGeneration) return false
        if (oversized || frame.payload.size > ScreenMirroringMessage.MAX_PAYLOAD_BYTES || reservedBytes(frame) > maxInFlightBytes) {
            droppedFrames++
            requestKeyframe()
            return true
        }
        if (awaitingKeyframe && !frame.isKeyframe) {
            droppedFrames++
            return false
        }
        val previous = pending
        if (previous != null) {
            if (frame.isKeyframe) {
                // A fresh IDR always supersedes an older queued frame.
                droppedFrames++
                pending = frame
                awaitingKeyframe = false
                return false
            }
            if (previous.isKeyframe) {
                // Never overwrite a queued IDR with a P-frame; drop the P-frame and wait for IDR to send.
                droppedFrames++
                awaitingKeyframe = true
                discontinuityPending = true
                return true
            }
            // Drop the obsolete P-frame and wait for a fresh IDR rather than sending a broken P-frame chain.
            pending = null
            droppedFrames += 2
            awaitingKeyframe = true
            discontinuityPending = true
            return true
        }
        pending = frame
        if (frame.isKeyframe) awaitingKeyframe = false
        return false
    }

    fun canSendNext(): Boolean {
        val next = pending ?: return false
        return inFlight.size < maxInFlightFrames && inFlightBytes + reservedBytes(next) <= maxInFlightBytes
    }

    data class DequeuedFrame(val frame: ScreenMirroringEncodedFrame, val flags: Long)

    fun takeNextToSend(): DequeuedFrame? {
        if (!canSendNext()) return null
        val frame = pending ?: return null
        pending = null
        val bytes = reservedBytes(frame)
        inFlight.addLast(InFlightEntry(frame.sequence, bytes))
        inFlightBytes += bytes
        var flags = 0L
        if (frame.isKeyframe) flags = flags or ScreenMirroringMessage.FRAME_FLAG_KEYFRAME
        if (discontinuityPending) {
            flags = flags or ScreenMirroringMessage.FRAME_FLAG_DISCONTINUITY
            discontinuityPending = false
        }
        return DequeuedFrame(frame, flags)
    }

    fun acknowledge(generation: Long, ackSequence: Long) {
        if (generation != currentGeneration) return
        while (inFlight.isNotEmpty() && inFlight.first().sequence <= ackSequence) {
            val removed = inFlight.removeFirst()
            inFlightBytes = (inFlightBytes - removed.bytes).coerceAtLeast(0)
        }
    }

    val inFlightCount get() = inFlight.size
    val inFlightByteCount get() = inFlightBytes
    val hasPending get() = pending != null
    val isAwaitingKeyframe get() = awaitingKeyframe

    private fun reservedBytes(frame: ScreenMirroringEncodedFrame) = frame.payload.size + FRAME_ENVELOPE_BUDGET

    companion object {
        const val MAX_IN_FLIGHT_FRAMES = 3
        const val MAX_IN_FLIGHT_BYTES = 262144
        // Reserve the wire contract's full allowance for a frame's CBOR envelope.
        const val FRAME_ENVELOPE_BUDGET =
            ScreenMirroringMessage.MAX_FRAME_RECORD_BYTES - ScreenMirroringMessage.MAX_PAYLOAD_BYTES
    }
}

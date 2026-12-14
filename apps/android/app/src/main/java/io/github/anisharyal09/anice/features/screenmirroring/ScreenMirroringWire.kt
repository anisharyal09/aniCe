// SPDX-License-Identifier: GPL-3.0-or-later
// Validates bounded screen-mirroring envelopes and H.264 access-unit payloads inside authenticated LAN DATA.
package io.github.anisharyal09.anice.features.screenmirroring

import io.github.anisharyal09.anice.infrastructure.session.Cbor
import io.github.anisharyal09.anice.infrastructure.session.SessionCbor

class ScreenMirroringWireException : Exception("Invalid screen mirroring message")

data class ScreenMirroringMessage(val kind: Long, val fields: List<Cbor>) {
    fun text(index: Int) = (fields[index] as Cbor.Text).value
    fun number(index: Int) = (fields[index] as Cbor.Integer).value
    fun flag(index: Int) = (fields[index] as Cbor.Bool).value
    fun bytes(index: Int) = (fields[index] as Cbor.Bytes).value

    fun encode(): ByteArray {
        validate()
        val limit = if (kind == KIND_FRAME) MAX_FRAME_RECORD_BYTES else MAX_CONTROL_BYTES
        return SessionCbor.encode(
            Cbor.Array(listOf(Cbor.Text(tagFor(kind)), Cbor.Integer(VERSION), Cbor.Integer(kind), Cbor.Array(fields))),
            maximumBytes = limit,
        )
    }

    fun validate() {
        fun requireWire(valid: Boolean) {
            if (!valid) throw ScreenMirroringWireException()
        }
        fun integer(index: Int, minimum: Long, maximum: Long) =
            (fields.getOrNull(index) as? Cbor.Integer)?.value?.let { it in minimum..maximum } == true
        fun evenInteger(index: Int, minimum: Long, maximum: Long) =
            (fields.getOrNull(index) as? Cbor.Integer)?.value?.let { it in minimum..maximum && it % 2L == 0L } == true
        fun uuid(index: Int) =
            (fields.getOrNull(index) as? Cbor.Text)?.value?.let(::isLowercaseUuidV4) == true
        fun rotation(index: Int) =
            (fields.getOrNull(index) as? Cbor.Integer)?.value?.let { it in VALID_ROTATIONS } == true
        fun blob(index: Int, minimum: Int, maximum: Int) =
            (fields.getOrNull(index) as? Cbor.Bytes)?.value?.size?.let { it in minimum..maximum } == true

        when (kind) {
            KIND_CAPABILITY -> requireWire(
                fields.size == 4 &&
                    evenInteger(0, MIN_LONG_EDGE, MAX_DIMENSION) &&
                    integer(1, MIN_FPS, MAX_FPS) &&
                    integer(2, MIN_MAX_FRAME_BYTES, MAX_FRAME_RECORD_BYTES.toLong()) &&
                    fields[3] is Cbor.Bool,
            )
            KIND_INVITE -> requireWire(
                fields.size == 3 &&
                    uuid(0) &&
                    evenInteger(1, MIN_LONG_EDGE, MAX_DIMENSION) &&
                    integer(2, MIN_FPS, MAX_FPS),
            )
            KIND_START -> requireWire(
                fields.size == 6 &&
                    uuid(0) &&
                    integer(1, CODEC_H264, CODEC_H264) &&
                    evenInteger(2, MIN_DIMENSION, MAX_DIMENSION) &&
                    evenInteger(3, MIN_DIMENSION, MAX_DIMENSION) &&
                    rotation(4) &&
                    integer(5, MIN_FPS, MAX_FPS),
            )
            KIND_START_RESULT -> requireWire(
                fields.size == 2 &&
                    uuid(0) &&
                    integer(1, 0, MAX_RESULT_CODE),
            )
            KIND_CODEC_CONFIG -> requireWire(
                fields.size == 7 &&
                    uuid(0) &&
                    integer(1, 1, MAX_GENERATION) &&
                    evenInteger(2, MIN_DIMENSION, MAX_DIMENSION) &&
                    evenInteger(3, MIN_DIMENSION, MAX_DIMENSION) &&
                    rotation(4) &&
                    blob(5, 1, MAX_PARAMETER_SET_BYTES) &&
                    blob(6, 1, MAX_PARAMETER_SET_BYTES),
            )
            KIND_FRAME -> requireWire(
                fields.size == 6 &&
                    uuid(0) &&
                    integer(1, 1, MAX_GENERATION) &&
                    integer(2, 1, Long.MAX_VALUE) &&
                    integer(3, 0, Long.MAX_VALUE) &&
                    integer(4, 0, MAX_FRAME_FLAGS) &&
                    blob(5, 1, MAX_PAYLOAD_BYTES),
            )
            KIND_FEEDBACK -> requireWire(
                fields.size == 4 &&
                    uuid(0) &&
                    integer(1, 1, MAX_GENERATION) &&
                    integer(2, 0, Long.MAX_VALUE) &&
                    integer(3, 0, MAX_FEEDBACK_FLAGS),
            )
            KIND_STOP -> requireWire(
                fields.size == 2 &&
                    uuid(0) &&
                    integer(1, 0, MAX_STOP_REASON),
            )
            KIND_AUDIO_CAPABILITY -> requireWire(fields.size == 1 && fields[0] is Cbor.Bool)
            KIND_AUDIO_STATE -> requireWire(fields.size == 2 && uuid(0) && fields[1] is Cbor.Bool)
            KIND_AUDIO_PACKET -> requireWire(
                fields.size == 4 &&
                    uuid(0) &&
                    integer(1, 1, MAX_GENERATION) &&
                    integer(2, 0, Long.MAX_VALUE) &&
                    blob(3, AUDIO_PCM_BYTES, AUDIO_PCM_BYTES),
            )
            else -> throw ScreenMirroringWireException()
        }
    }

    companion object {
        const val TAG = "aniCe screen mirroring"
        const val AUDIO_TAG = "aniCe screen mirroring audio"
        const val VERSION = 1L

        const val KIND_CAPABILITY = 0L
        const val KIND_INVITE = 1L
        const val KIND_START = 2L
        const val KIND_START_RESULT = 3L
        const val KIND_CODEC_CONFIG = 4L
        const val KIND_FRAME = 5L
        const val KIND_FEEDBACK = 6L
        const val KIND_STOP = 7L
        const val KIND_AUDIO_CAPABILITY = 8L
        const val KIND_AUDIO_STATE = 9L
        const val KIND_AUDIO_PACKET = 10L
        const val AUDIO_PCM_BYTES = 3840

        const val CODEC_H264 = 1L

        const val FRAME_FLAG_KEYFRAME = 1L
        const val FRAME_FLAG_DISCONTINUITY = 2L
        const val MAX_FRAME_FLAGS = 3L

        const val FEEDBACK_FLAG_REQUEST_IDR = 1L
        const val FEEDBACK_FLAG_CONGESTED = 2L
        const val MAX_FEEDBACK_FLAGS = 3L

        const val MAX_CONTROL_BYTES = 4000
        const val MAX_FRAME_RECORD_BYTES = 262144
        const val MAX_PAYLOAD_BYTES = 261888
        const val MAX_PARAMETER_SET_BYTES = 1024
        const val MIN_MAX_FRAME_BYTES = 16384L
        const val MIN_LONG_EDGE = 320L
        const val MIN_DIMENSION = 160L
        const val MAX_DIMENSION = 3840L
        const val MIN_FPS = 15L
        const val MAX_FPS = 60L
        const val MAX_GENERATION = Int.MAX_VALUE.toLong()
        const val MAX_RESULT_CODE = 9L
        const val MAX_STOP_REASON = 8L

        private val VALID_ROTATIONS = setOf(0L, 90L, 180L, 270L)
        private fun isLowercaseUuidV4(value: String): Boolean {
            if (value.length != 36) return false
            for (i in 0 until 36) {
                val c = value[i]
                when (i) {
                    8, 13, 18, 23 -> if (c != '-') return false
                    14 -> if (c != '4') return false
                    19 -> if (c != '8' && c != '9' && c != 'a' && c != 'b') return false
                    else -> if (c !in '0'..'9' && c !in 'a'..'f') return false
                }
            }
            return true
        }
        private val videoPrefix = prefix(TAG)
        private val audioPrefix = prefix(AUDIO_TAG)

        private fun prefix(tag: String) = byteArrayOf(0x84.toByte()) + SessionCbor.encode(Cbor.Text(tag))
        private fun tagFor(kind: Long) = if (kind in KIND_AUDIO_CAPABILITY..KIND_AUDIO_PACKET) AUDIO_TAG else TAG

        private fun ByteArray.startsWith(prefix: ByteArray) =
            size >= prefix.size && prefix.indices.all { this[it] == prefix[it] }

        internal fun hasEnvelopePrefix(bytes: ByteArray): Boolean =
            bytes.startsWith(videoPrefix) || bytes.startsWith(audioPrefix)

        fun decode(bytes: ByteArray): ScreenMirroringMessage? {
            // Avoid materializing large unrelated LAN DATA payloads (e.g., 512 KiB file transfer chunks).
            val maximum = when {
                bytes.startsWith(audioPrefix) -> MAX_CONTROL_BYTES
                bytes.startsWith(videoPrefix) -> MAX_FRAME_RECORD_BYTES
                else -> 0
            }
            val fitsMirroring = maximum != 0 && bytes.size <= maximum
            val row = (SessionCbor.decode(
                bytes,
                maximumBytes = if (fitsMirroring) maximum else 524416,
                materializeBytes = fitsMirroring,
            ) as? Cbor.Array)?.value ?: return null
            val tag = (row.firstOrNull() as? Cbor.Text)?.value
            if (tag != TAG && tag != AUDIO_TAG) return null
            if (!fitsMirroring || row.size != 4 || row[1] != Cbor.Integer(VERSION)) {
                throw ScreenMirroringWireException()
            }
            val kind = (row[2] as? Cbor.Integer)?.value ?: throw ScreenMirroringWireException()
            val fields = (row[3] as? Cbor.Array)?.value ?: throw ScreenMirroringWireException()
            if (tag != tagFor(kind) || (kind != KIND_FRAME && bytes.size > MAX_CONTROL_BYTES)) {
                throw ScreenMirroringWireException()
            }
            return ScreenMirroringMessage(kind, fields).also { it.validate() }
        }

        fun capability(
            maxLongEdge: Long,
            maxFps: Long,
            maxFrameBytes: Long,
            enabled: Boolean,
        ) = ScreenMirroringMessage(
            KIND_CAPABILITY,
            listOf(
                Cbor.Integer(maxLongEdge),
                Cbor.Integer(maxFps),
                Cbor.Integer(maxFrameBytes),
                Cbor.Bool(enabled),
            ),
        ).also { it.validate() }

        fun invite(streamId: String, maxLongEdge: Long, maxFps: Long) = ScreenMirroringMessage(
            KIND_INVITE,
            listOf(Cbor.Text(streamId), Cbor.Integer(maxLongEdge), Cbor.Integer(maxFps)),
        ).also { it.validate() }

        fun start(
            streamId: String,
            width: Long,
            height: Long,
            rotation: Long,
            maxFps: Long,
        ) = ScreenMirroringMessage(
            KIND_START,
            listOf(
                Cbor.Text(streamId),
                Cbor.Integer(CODEC_H264),
                Cbor.Integer(width),
                Cbor.Integer(height),
                Cbor.Integer(rotation),
                Cbor.Integer(maxFps),
            ),
        ).also { it.validate() }

        fun startResult(streamId: String, result: Long) = ScreenMirroringMessage(
            KIND_START_RESULT,
            listOf(Cbor.Text(streamId), Cbor.Integer(result)),
        ).also { it.validate() }

        fun codecConfig(
            streamId: String,
            generation: Long,
            width: Long,
            height: Long,
            rotation: Long,
            sps: ByteArray,
            pps: ByteArray,
        ) = ScreenMirroringMessage(
            KIND_CODEC_CONFIG,
            listOf(
                Cbor.Text(streamId),
                Cbor.Integer(generation),
                Cbor.Integer(width),
                Cbor.Integer(height),
                Cbor.Integer(rotation),
                Cbor.Bytes(sps),
                Cbor.Bytes(pps),
            ),
        ).also { it.validate() }

        fun frame(
            streamId: String,
            generation: Long,
            sequence: Long,
            ptsUs: Long,
            flags: Long,
            payload: ByteArray,
        ) = ScreenMirroringMessage(
            KIND_FRAME,
            listOf(
                Cbor.Text(streamId),
                Cbor.Integer(generation),
                Cbor.Integer(sequence),
                Cbor.Integer(ptsUs),
                Cbor.Integer(flags),
                Cbor.Bytes(payload),
            ),
        ).also { it.validate() }

        fun feedback(
            streamId: String,
            generation: Long,
            ackSequence: Long,
            flags: Long,
        ) = ScreenMirroringMessage(
            KIND_FEEDBACK,
            listOf(
                Cbor.Text(streamId),
                Cbor.Integer(generation),
                Cbor.Integer(ackSequence),
                Cbor.Integer(flags),
            ),
        ).also { it.validate() }

        fun stop(streamId: String, reason: Long) = ScreenMirroringMessage(
            KIND_STOP,
            listOf(Cbor.Text(streamId), Cbor.Integer(reason)),
        ).also { it.validate() }

        fun audioCapability(enabled: Boolean) = ScreenMirroringMessage(KIND_AUDIO_CAPABILITY, listOf(Cbor.Bool(enabled)))

        fun audioState(streamId: String, available: Boolean) = ScreenMirroringMessage(
            KIND_AUDIO_STATE, listOf(Cbor.Text(streamId), Cbor.Bool(available)),
        ).also { it.validate() }

        fun audioPacket(streamId: String, generation: Long, ptsUs: Long, pcm: ByteArray) = ScreenMirroringMessage(
            KIND_AUDIO_PACKET, listOf(Cbor.Text(streamId), Cbor.Integer(generation), Cbor.Integer(ptsUs), Cbor.Bytes(pcm)),
        ).also { it.validate() }
    }
}

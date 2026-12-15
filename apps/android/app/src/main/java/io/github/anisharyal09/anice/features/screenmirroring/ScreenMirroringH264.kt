// SPDX-License-Identifier: GPL-3.0-or-later
// Converts H.264 Annex-B MediaCodec buffers to AVCC length-prefixed access units and computes hardware-aligned profiles.
package io.github.anisharyal09.anice.features.screenmirroring

import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Target video profile for Android screen capture and encoding. */
data class ScreenMirroringProfile(
    val width: Int,
    val height: Int,
    val fps: Int,
    val bitrateBps: Int,
    val rotation: Int = 0,
) {
    init {
        require(width in 160..3840 && width % 2 == 0) { "width must be even in 160..3840: $width" }
        require(height in 160..3840 && height % 2 == 0) { "height must be even in 160..3840: $height" }
        require(fps in 15..60) { "fps out of bounds: $fps" }
        require(bitrateBps > 0) { "bitrate must be positive: $bitrateBps" }
        require(rotation in VALID_ROTATIONS) { "invalid rotation: $rotation" }
    }

    companion object {
        const val DEFAULT_MAX_LONG_EDGE = 1600
        const val DEFAULT_FPS = 60
        const val DEFAULT_BITRATE_BPS = 6_000_000

        const val FALLBACK_MAX_LONG_EDGE = 1280
        const val FALLBACK_FPS = 30
        const val FALLBACK_BITRATE_BPS = 3_500_000

        private val VALID_ROTATIONS = setOf(0, 90, 180, 270)

        /**
         * Scales source display dimensions to fit within [maxLongEdge] while preserving aspect ratio
         * and snapping both edges to hardware-friendly multiples (default 16, minimum 2).
         */
        fun compute(
            sourceWidth: Int,
            sourceHeight: Int,
            maxLongEdge: Int = DEFAULT_MAX_LONG_EDGE,
            fps: Int = DEFAULT_FPS,
            bitrateBps: Int = DEFAULT_BITRATE_BPS,
            rotation: Int = 0,
            widthAlignment: Int = 16,
            heightAlignment: Int = 16,
            minWidth: Int = 160,
            minHeight: Int = 160,
            maxWidth: Int = 3840,
            maxHeight: Int = 3840,
        ): ScreenMirroringProfile {
            require(sourceWidth > 0 && sourceHeight > 0) { "source dimensions must be positive" }
            val safeLongEdge = maxLongEdge.coerceIn(320, 3840)
            val safeFps = fps.coerceIn(15, 60)
            val alignW = max(2, if (widthAlignment % 2 == 0) widthAlignment else widthAlignment * 2)
            val alignH = max(2, if (heightAlignment % 2 == 0) heightAlignment else heightAlignment * 2)

            val longEdge = max(sourceWidth, sourceHeight)
            val scale = if (longEdge > safeLongEdge) safeLongEdge.toDouble() / longEdge.toDouble() else 1.0
            val rawW = (sourceWidth * scale).roundToInt()
            val rawH = (sourceHeight * scale).roundToInt()

            val clampedMinW = alignUp(max(160, minWidth), alignW)
            val clampedMinH = alignUp(max(160, minHeight), alignH)
            val clampedMaxW = alignDown(min(safeLongEdge, maxWidth), alignW)
            val clampedMaxH = alignDown(min(safeLongEdge, maxHeight), alignH)

            val width = alignNearest(rawW, alignW).coerceIn(clampedMinW, clampedMaxW)
            val height = alignNearest(rawH, alignH).coerceIn(clampedMinH, clampedMaxH)
            val normalizedRotation = if (rotation in VALID_ROTATIONS) rotation else 0
            return ScreenMirroringProfile(width, height, safeFps, bitrateBps, normalizedRotation)
        }

        private fun alignUp(value: Int, alignment: Int): Int {
            val rem = value % alignment
            return if (rem == 0) value else value + (alignment - rem)
        }

        private fun alignDown(value: Int, alignment: Int): Int =
            (value / alignment) * alignment

        private fun alignNearest(value: Int, alignment: Int): Int =
            ((value + alignment / 2) / alignment) * alignment
    }
}

/** Extracted H.264 Sequence Parameter Set and Picture Parameter Set (raw NALU bytes without start codes). */
data class H264ParameterSets(val sps: ByteArray, val pps: ByteArray) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is H264ParameterSets) return false
        return sps.contentEquals(other.sps) && pps.contentEquals(other.pps)
    }

    override fun hashCode(): Int = 31 * sps.contentHashCode() + pps.contentHashCode()
}

/** Pure H.264 Annex-B <-> AVCC NALU utilities for Android MediaCodec output buffers. */
object H264Framing {
    const val NALU_TYPE_IDR = 5
    const val NALU_TYPE_SPS = 7
    const val NALU_TYPE_PPS = 8
    const val NALU_TYPE_AUD = 9

    private inline fun forEachAnnexBNalu(
        data: ByteArray,
        offset: Int,
        end: Int,
        onNalu: (start: Int, end: Int) -> Unit,
    ) {
        var foundAny = false
        var currentStart = -1
        var i = offset
        while (i + 2 < end) {
            if (data[i] == 0.toByte() && data[i + 1] == 0.toByte()) {
                val payloadStart = when {
                    data[i + 2] == 1.toByte() -> i + 3
                    i + 3 < end && data[i + 2] == 0.toByte() && data[i + 3] == 1.toByte() -> i + 4
                    else -> -1
                }
                if (payloadStart != -1) {
                    if (currentStart >= 0 && i > currentStart) onNalu(currentStart, i)
                    foundAny = true
                    currentStart = payloadStart
                    i = payloadStart
                    continue
                }
            }
            i++
        }
        if (!foundAny) {
            // Some encoders pass a single raw NALU without a start code in csd-0/csd-1.
            onNalu(offset, end)
        } else if (currentStart in 0 until end) {
            onNalu(currentStart, end)
        }
    }

    /** Splits an Annex-B byte buffer (3-byte or 4-byte start codes) into raw NALU payloads. */
    fun splitAnnexB(data: ByteArray, offset: Int = 0, length: Int = data.size - offset): List<ByteArray> {
        val end = (offset + length).coerceAtMost(data.size)
        if (offset < 0 || offset >= end) return emptyList()
        val nalus = ArrayList<ByteArray>(4)
        forEachAnnexBNalu(data, offset, end) { start, stop -> nalus.add(data.copyOfRange(start, stop)) }
        return nalus
    }

    /** Extracts SPS and PPS NALUs from MediaCodec csd-0/csd-1 or a combined codec-config buffer. */
    fun extractParameterSets(csd0: ByteArray?, csd1: ByteArray? = null): H264ParameterSets? {
        var sps: ByteArray? = null
        var pps: ByteArray? = null
        fun scan(bytes: ByteArray?) {
            if (bytes == null || bytes.isEmpty()) return
            forEachAnnexBNalu(bytes, 0, bytes.size) { start, stop ->
                when (bytes[start].toInt() and 0x1F) {
                    NALU_TYPE_SPS -> sps = bytes.copyOfRange(start, stop)
                    NALU_TYPE_PPS -> pps = bytes.copyOfRange(start, stop)
                }
            }
        }
        scan(csd0)
        scan(csd1)
        val validSps = sps?.takeIf { it.size in 1..ScreenMirroringMessage.MAX_PARAMETER_SET_BYTES } ?: return null
        val validPps = pps?.takeIf { it.size in 1..ScreenMirroringMessage.MAX_PARAMETER_SET_BYTES } ?: return null
        return H264ParameterSets(validSps, validPps)
    }

    /**
     * Converts an Annex-B encoded access unit into 4-byte big-endian AVCC length-prefixed NALUs.
     * Strips inline SPS/PPS/AUD NALUs (which are carried separately via `codec-config`).
     */
    class AvccAccessUnit(
        val payload: ByteArray,
        val isKeyframe: Boolean,
        val inlineParameterSets: H264ParameterSets?,
    )

    fun annexBToAvcc(
        data: ByteArray,
        offset: Int = 0,
        length: Int = data.size - offset,
    ): AvccAccessUnit? {
        val end = (offset + length).coerceAtMost(data.size)
        if (offset < 0 || offset >= end) return null

        var sps: ByteArray? = null
        var pps: ByteArray? = null
        var isKeyframe = false
        var videoCount = 0
        var videoStarts = IntArray(8)
        var videoLengths = IntArray(8)
        var totalBytes = 0

        forEachAnnexBNalu(data, offset, end) { start, stop ->
            val naluLen = stop - start
            when (data[start].toInt() and 0x1F) {
                NALU_TYPE_SPS -> sps = data.copyOfRange(start, stop)
                NALU_TYPE_PPS -> pps = data.copyOfRange(start, stop)
                NALU_TYPE_AUD -> Unit
                else -> {
                    if ((data[start].toInt() and 0x1F) == NALU_TYPE_IDR) isKeyframe = true
                    if (videoCount == videoStarts.size) {
                        videoStarts = videoStarts.copyOf(videoCount * 2)
                        videoLengths = videoLengths.copyOf(videoCount * 2)
                    }
                    videoStarts[videoCount] = start
                    videoLengths[videoCount] = naluLen
                    videoCount++
                    totalBytes += 4 + naluLen
                }
            }
        }

        val inlineParams = if (sps != null && pps != null &&
            sps.size <= ScreenMirroringMessage.MAX_PARAMETER_SET_BYTES &&
            pps.size <= ScreenMirroringMessage.MAX_PARAMETER_SET_BYTES
        ) H264ParameterSets(sps, pps) else null

        if (videoCount == 0) {
            return if (inlineParams != null) AvccAccessUnit(ByteArray(0), false, inlineParams) else null
        }
        val out = ByteArray(totalBytes)
        var writePos = 0
        for (idx in 0 until videoCount) {
            val naluLen = videoLengths[idx]
            out[writePos] = (naluLen ushr 24).toByte()
            out[writePos + 1] = (naluLen ushr 16).toByte()
            out[writePos + 2] = (naluLen ushr 8).toByte()
            out[writePos + 3] = naluLen.toByte()
            System.arraycopy(data, videoStarts[idx], out, writePos + 4, naluLen)
            writePos += 4 + naluLen
        }
        return AvccAccessUnit(out, isKeyframe, inlineParams)
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Captures the Android display via a single VirtualDisplay and hardware H.264 MediaCodec surface encoder.
package io.github.anisharyal09.anice.features.screenmirroring

import android.content.Context
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.util.DisplayMetrics
import android.view.Surface
import android.view.WindowManager
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

internal enum class ScreenMirroringStopCause { LOCAL, REVOKED, FAILURE }

internal interface ScreenMirroringCaptureCallbacks {
    fun onCodecConfig(generation: Long, profile: ScreenMirroringProfile, params: H264ParameterSets)
    fun onEncodedFrame(frame: ScreenMirroringEncodedFrame)
    fun onStopped(cause: ScreenMirroringStopCause, detail: String?)
}

internal interface ScreenMirroringCaptureControl {
    fun start(maxLongEdge: Int, maxFps: Int)
    fun requestKeyframe()
    fun switchToFallbackProfile()
    fun pauseForwarding()
    fun resumeForwarding()
    fun close()
    val available: Boolean
}

/**
 * Owns one single-use [MediaProjection], one [VirtualDisplay], and one hardware surface H.264 [MediaCodec].
 * On Android 14+ (API 34+), handles [MediaProjection.Callback.onCapturedContentResize] by resizing
 * the existing VirtualDisplay and swapping the encoder input surface without requesting a new grant.
 */
internal class ScreenMirroringCapture(
    private val context: Context,
    private val projection: MediaProjection,
    private val callbacks: ScreenMirroringCaptureCallbacks,
) : ScreenMirroringCaptureControl {
    private val lock = Any()
    private val closed = AtomicBoolean(false)
    private val forwardingPaused = AtomicBoolean(false)
    private val generationCounter = AtomicLong(0L)
    private val sequenceCounter = AtomicLong(0L)

    private var workerThread: HandlerThread? = null
    private var workerHandler: Handler? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var encoder: MediaCodec? = null
    private var inputSurface: Surface? = null
    private var activeProfile: ScreenMirroringProfile? = null
    private var currentParams: H264ParameterSets? = null
    private var requestedMaxLongEdge = ScreenMirroringProfile.DEFAULT_MAX_LONG_EDGE
    private var requestedMaxFps = ScreenMirroringProfile.DEFAULT_FPS
    private var requestedBitrateBps = ScreenMirroringProfile.DEFAULT_BITRATE_BPS
    private var lastSourceWidth = 0
    private var lastSourceHeight = 0
    private var displayDensityDpi = DisplayMetrics.DENSITY_DEFAULT
    private var usingFallback = false

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            teardown(ScreenMirroringStopCause.REVOKED, "Screen capture permission was revoked.")
        }

        override fun onCapturedContentResize(width: Int, height: Int) {
            if (closed.get() || width <= 0 || height <= 0) return
            workerHandler?.post {
                if (closed.get()) return@post
                synchronized(lock) {
                    if (width == lastSourceWidth && height == lastSourceHeight) return@post
                    lastSourceWidth = width
                    lastSourceHeight = height
                }
                reconfigureEncoder(width, height)
            }
        }
    }

    override val available: Boolean
        get() = !closed.get()

    override fun start(maxLongEdge: Int, maxFps: Int) {
        if (closed.get()) return
        synchronized(lock) {
            if (workerThread != null) return
            requestedMaxLongEdge = maxLongEdge.coerceIn(320, 3840)
            requestedMaxFps = maxFps.coerceIn(15, 60)
            requestedBitrateBps = if (requestedMaxLongEdge <= ScreenMirroringProfile.FALLBACK_MAX_LONG_EDGE &&
                requestedMaxFps <= ScreenMirroringProfile.FALLBACK_FPS
            ) {
                ScreenMirroringProfile.FALLBACK_BITRATE_BPS
            } else {
                ScreenMirroringProfile.DEFAULT_BITRATE_BPS
            }
            val thread = HandlerThread("aniCe screen mirroring encoder").apply { start() }
            workerThread = thread
            val handler = Handler(thread.looper)
            workerHandler = handler
            projection.registerCallback(projectionCallback, handler)
            handler.post { startInternal() }
        }
    }

    override fun requestKeyframe() {
        if (closed.get()) return
        workerHandler?.post {
            if (closed.get()) return@post
            try {
                val params = Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) }
                synchronized(lock) { encoder }?.setParameters(params)
            } catch (_: Exception) {
            }
        }
    }

    override fun switchToFallbackProfile() {
        if (closed.get()) return
        workerHandler?.post {
            if (closed.get()) return@post
            val dims = synchronized(lock) {
                if (usingFallback) return@post
                usingFallback = true
                requestedMaxLongEdge = minOf(requestedMaxLongEdge, ScreenMirroringProfile.FALLBACK_MAX_LONG_EDGE)
                requestedMaxFps = minOf(requestedMaxFps, ScreenMirroringProfile.FALLBACK_FPS)
                requestedBitrateBps = ScreenMirroringProfile.FALLBACK_BITRATE_BPS
                lastSourceWidth to lastSourceHeight
            }
            if (dims.first > 0 && dims.second > 0) {
                reconfigureEncoder(dims.first, dims.second)
            }
        }
    }

    override fun pauseForwarding() {
        forwardingPaused.set(true)
    }

    override fun resumeForwarding() {
        if (closed.get()) return
        forwardingPaused.set(false)
        workerHandler?.post {
            if (closed.get()) return@post
            val profile = synchronized(lock) { activeProfile } ?: return@post
            val params = synchronized(lock) { currentParams }
            if (params != null) {
                val generation = generationCounter.incrementAndGet()
                callbacks.onCodecConfig(generation, profile, params)
            }
            requestKeyframe()
        }
    }

    override fun close() {
        teardown(ScreenMirroringStopCause.LOCAL, null)
    }

    private fun startInternal() {
        try {
            val (sourceW, sourceH, dpi) = queryDisplayMetrics()
            synchronized(lock) {
                lastSourceWidth = sourceW
                lastSourceHeight = sourceH
                displayDensityDpi = dpi
            }
            val (codec, profile, surface) = createEncoderWithFallback(sourceW, sourceH)
            val display = projection.createVirtualDisplay(
                "aniCe-screen-mirroring",
                profile.width,
                profile.height,
                dpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                surface,
                null,
                workerHandler,
            ) ?: throw IllegalStateException("VirtualDisplay could not be created")

            synchronized(lock) {
                if (closed.get()) {
                    display.release()
                    releaseCodecQuietly(codec, surface)
                    return
                }
                encoder = codec
                inputSurface = surface
                virtualDisplay = display
                activeProfile = profile
            }
            codec.start()
        } catch (error: Exception) {
            teardown(ScreenMirroringStopCause.FAILURE, error.message ?: "Screen encoder could not start.")
        }
    }

    private fun reconfigureEncoder(sourceWidth: Int, sourceHeight: Int) {
        try {
            val (newCodec, newProfile, newSurface) = createEncoderWithFallback(sourceWidth, sourceHeight)
            val oldCodec: MediaCodec?
            val oldSurface: Surface?
            val display: VirtualDisplay?
            val dpi: Int
            synchronized(lock) {
                if (closed.get()) {
                    releaseCodecQuietly(newCodec, newSurface)
                    return
                }
                oldCodec = encoder
                oldSurface = inputSurface
                display = virtualDisplay
                dpi = displayDensityDpi
                encoder = newCodec
                inputSurface = newSurface
                activeProfile = newProfile
                currentParams = null
            }
            display?.surface = newSurface
            display?.resize(newProfile.width, newProfile.height, dpi)
            newCodec.start()
            releaseCodecQuietly(oldCodec, oldSurface)
        } catch (error: Exception) {
            teardown(ScreenMirroringStopCause.FAILURE, error.message ?: "Screen encoder reconfiguration failed.")
        }
    }

    private fun createEncoderWithFallback(
        sourceWidth: Int,
        sourceHeight: Int,
    ): Triple<MediaCodec, ScreenMirroringProfile, Surface> {
        val primary = ScreenMirroringProfile.compute(
            sourceWidth = sourceWidth,
            sourceHeight = sourceHeight,
            maxLongEdge = requestedMaxLongEdge,
            fps = requestedMaxFps,
            bitrateBps = requestedBitrateBps,
        )
        return try {
            createConfiguredEncoder(primary)
        } catch (primaryError: Exception) {
            if (usingFallback) throw primaryError
            usingFallback = true
            val fallback = ScreenMirroringProfile.compute(
                sourceWidth = sourceWidth,
                sourceHeight = sourceHeight,
                maxLongEdge = minOf(requestedMaxLongEdge, ScreenMirroringProfile.FALLBACK_MAX_LONG_EDGE),
                fps = minOf(requestedMaxFps, ScreenMirroringProfile.FALLBACK_FPS),
                bitrateBps = ScreenMirroringProfile.FALLBACK_BITRATE_BPS,
            )
            createConfiguredEncoder(fallback)
        }
    }

    private fun createConfiguredEncoder(
        profile: ScreenMirroringProfile,
    ): Triple<MediaCodec, ScreenMirroringProfile, Surface> {
        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        val alignedProfile = alignProfileToCodecCapabilities(codec, profile)
        val format = MediaFormat.createVideoFormat(
            MediaFormat.MIMETYPE_VIDEO_AVC,
            alignedProfile.width,
            alignedProfile.height,
        ).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, alignedProfile.bitrateBps)
            setInteger(MediaFormat.KEY_FRAME_RATE, alignedProfile.fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
            setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
            // Explicit SDR BT.709 color tags so VideoToolbox renders consistent SDR colors.
            setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
            setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
            setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
            if (Build.VERSION.SDK_INT >= 30) {
                setInteger(MediaFormat.KEY_PRIORITY, 0)
            }
        }
        val handler = workerHandler
        val generation = generationCounter.incrementAndGet()
        codec.setCallback(EncoderCallback(codec, generation, alignedProfile), handler)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val surface = codec.createInputSurface()
        return Triple(codec, alignedProfile, surface)
    }

    private fun alignProfileToCodecCapabilities(
        codec: MediaCodec,
        requested: ScreenMirroringProfile,
    ): ScreenMirroringProfile {
        val videoCaps = try {
            codec.codecInfo.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC).videoCapabilities
        } catch (_: Exception) {
            null
        } ?: return requested

        return ScreenMirroringProfile.compute(
            sourceWidth = requested.width,
            sourceHeight = requested.height,
            maxLongEdge = maxOf(requested.width, requested.height),
            fps = requested.fps,
            bitrateBps = requested.bitrateBps,
            rotation = requested.rotation,
            widthAlignment = videoCaps.widthAlignment,
            heightAlignment = videoCaps.heightAlignment,
            minWidth = videoCaps.supportedWidths.lower,
            minHeight = videoCaps.supportedHeights.lower,
            maxWidth = videoCaps.supportedWidths.upper,
            maxHeight = videoCaps.supportedHeights.upper,
        )
    }

    private inner class EncoderCallback(
        private val codecRef: MediaCodec,
        private val generation: Long,
        private val profile: ScreenMirroringProfile,
    ) : MediaCodec.Callback() {
        override fun onInputBufferAvailable(codec: MediaCodec, index: Int) = Unit

        override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) {
            if (closed.get() || synchronized(lock) { encoder !== codecRef }) return
            val csd0 = format.getByteBuffer("csd-0")?.let { copyByteBuffer(it) }
            val csd1 = format.getByteBuffer("csd-1")?.let { copyByteBuffer(it) }
            val params = H264Framing.extractParameterSets(csd0, csd1) ?: return
            synchronized(lock) { currentParams = params }
            if (!forwardingPaused.get()) {
                callbacks.onCodecConfig(generation, profile, params)
            }
        }

        override fun onOutputBufferAvailable(
            codec: MediaCodec,
            index: Int,
            info: MediaCodec.BufferInfo,
        ) {
            if (closed.get() || synchronized(lock) { encoder !== codecRef }) {
                try { codec.releaseOutputBuffer(index, false) } catch (_: Exception) {}
                return
            }
            val encodedAtNanos = System.nanoTime()
            try {
                val buffer = codec.getOutputBuffer(index)
                if (buffer != null && info.size > 0) {
                    val bytes = ByteArray(info.size)
                    buffer.position(info.offset)
                    buffer.limit(info.offset + info.size)
                    buffer.get(bytes)

                    val isConfig = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                    if (isConfig) {
                        val params = H264Framing.extractParameterSets(bytes)
                        if (params != null) {
                            synchronized(lock) { currentParams = params }
                            if (!forwardingPaused.get()) {
                                callbacks.onCodecConfig(generation, profile, params)
                            }
                        }
                    } else if (!forwardingPaused.get()) {
                        val avcc = H264Framing.annexBToAvcc(bytes)
                        if (avcc != null) {
                            if (avcc.inlineParameterSets != null &&
                                synchronized(lock) { currentParams != avcc.inlineParameterSets }
                            ) {
                                synchronized(lock) { currentParams = avcc.inlineParameterSets }
                                callbacks.onCodecConfig(generation, profile, avcc.inlineParameterSets)
                            }
                            val isKey = avcc.isKeyframe ||
                                (info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
                            val seq = sequenceCounter.incrementAndGet()
                            val ptsUs = info.presentationTimeUs.coerceAtLeast(0L)
                            callbacks.onEncodedFrame(
                                ScreenMirroringEncodedFrame(
                                    generation = generation,
                                    sequence = seq,
                                    ptsUs = ptsUs,
                                    isKeyframe = isKey,
                                    payload = avcc.payload,
                                    encodedAtNanos = encodedAtNanos,
                                ),
                            )
                        }
                    }
                }
            } finally {
                try { codec.releaseOutputBuffer(index, false) } catch (_: Exception) {}
            }
        }

        override fun onError(codec: MediaCodec, e: MediaCodec.CodecException) {
            if (closed.get() || synchronized(lock) { encoder !== codecRef }) return
            teardown(ScreenMirroringStopCause.FAILURE, e.diagnosticInfo ?: "Hardware H.264 encoder error.")
        }
    }

    private fun queryDisplayMetrics(): Triple<Int, Int, Int> {
        val wm = context.getSystemService(WindowManager::class.java)
        val dpi = context.resources.displayMetrics.densityDpi.coerceAtLeast(120)
        return if (Build.VERSION.SDK_INT >= 30) {
            val bounds = wm.maximumWindowMetrics.bounds
            Triple(bounds.width().coerceAtLeast(320), bounds.height().coerceAtLeast(320), dpi)
        } else {
            val metrics = DisplayMetrics()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(metrics)
            Triple(metrics.widthPixels.coerceAtLeast(320), metrics.heightPixels.coerceAtLeast(320), dpi)
        }
    }

    private fun copyByteBuffer(buffer: java.nio.ByteBuffer): ByteArray {
        val dup = buffer.duplicate()
        val out = ByteArray(dup.remaining())
        dup.get(out)
        return out
    }

    private fun releaseCodecQuietly(codec: MediaCodec?, surface: Surface?) {
        try { codec?.stop() } catch (_: Exception) {}
        try { codec?.release() } catch (_: Exception) {}
        try { surface?.release() } catch (_: Exception) {}
    }

    private fun teardown(cause: ScreenMirroringStopCause, detail: String?) {
        if (!closed.compareAndSet(false, true)) return
        val oldCodec: MediaCodec?
        val oldSurface: Surface?
        val oldDisplay: VirtualDisplay?
        val oldThread: HandlerThread?
        synchronized(lock) {
            oldCodec = encoder
            oldSurface = inputSurface
            oldDisplay = virtualDisplay
            oldThread = workerThread
            encoder = null
            inputSurface = null
            virtualDisplay = null
            workerThread = null
            workerHandler = null
            activeProfile = null
            currentParams = null
        }
        try { projection.unregisterCallback(projectionCallback) } catch (_: Exception) {}
        try { oldDisplay?.release() } catch (_: Exception) {}
        releaseCodecQuietly(oldCodec, oldSurface)
        try { projection.stop() } catch (_: Exception) {}
        try { oldThread?.quitSafely() } catch (_: Exception) {}
        callbacks.onStopped(cause, detail)
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Captures the Android display via a single VirtualDisplay and hardware H.264 MediaCodec surface encoder.
package io.github.anisharyal09.anice.features.screenmirroring

import android.content.Context
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.Process
import android.util.DisplayMetrics
import android.view.Display
import android.view.Surface
import android.view.WindowManager
import io.github.anisharyal09.anice.features.audiosharing.AudioSharingAudioWorker
import io.github.anisharyal09.anice.features.audiosharing.PhoneAudioCapture
import io.github.anisharyal09.anice.features.audiosharing.PhoneAudioStopCause
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

internal enum class ScreenMirroringStopCause { LOCAL, REVOKED, FAILURE }

internal interface ScreenMirroringCaptureCallbacks {
    fun onCodecConfig(generation: Long, profile: ScreenMirroringProfile, params: H264ParameterSets)
    fun onEncodedFrame(frame: ScreenMirroringEncodedFrame)
    fun onAudioPacket(sequence: Long, pcm: ByteArray)
    fun onAudioUnavailable()
    fun onStopped(cause: ScreenMirroringStopCause, detail: String?)
}

internal interface ScreenMirroringCaptureControl {
    fun start(maxLongEdge: Int, maxFps: Int)
    fun requestKeyframe()
    fun switchToFallbackProfile()
    fun pauseForwarding()
    fun resumeForwarding()
    fun stopAudio() = Unit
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
    private val includeAudio: Boolean,
) : ScreenMirroringCaptureControl {
    private val lock = Any()
    private val closed = AtomicBoolean(false)
    private val keyframeRequestQueued = AtomicBoolean(false)
    private var forwardingPaused = false
    private var generation = 0L
    private var sequence = 0L

    private var workerThread: HandlerThread? = null
    @Volatile private var workerHandler: Handler? = null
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
    private var audioDisabled = false
    private var audioCapture: PhoneAudioCapture? = null
    private var audioWorker: AudioSharingAudioWorker? = null
    // Reused exclusively on workerThread to avoid allocating a full-frame staging buffer every frame.
    private var outputScratch: ByteArray? = null

    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = Unit
        override fun onDisplayRemoved(displayId: Int) = Unit
        override fun onDisplayChanged(displayId: Int) {
            if (displayId != android.view.Display.DEFAULT_DISPLAY) return
            val (width, height) = queryDisplayMetrics()
            resizeCapture(width, height)
        }
    }

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            teardown(ScreenMirroringStopCause.REVOKED, "Screen capture permission was revoked.")
        }

        override fun onCapturedContentResize(width: Int, height: Int) {
            resizeCapture(width, height)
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
            val thread = HandlerThread("aniCe screen mirroring encoder", Process.THREAD_PRIORITY_DISPLAY).apply { start() }
            workerThread = thread
            val handler = Handler(thread.looper)
            workerHandler = handler
            handler.post { startInternal() }
        }
    }

    override fun requestKeyframe() {
        val handler = workerHandler ?: return
        if (closed.get() || !keyframeRequestQueued.compareAndSet(false, true)) return
        val posted = handler.post {
            keyframeRequestQueued.set(false)
            if (closed.get()) return@post
            try {
                val params = Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) }
                synchronized(lock) { encoder }?.setParameters(params)
            } catch (_: Exception) {
            }
        }
        if (!posted) keyframeRequestQueued.set(false)
    }

    override fun switchToFallbackProfile() {
        if (closed.get()) return
        workerHandler?.post {
            if (closed.get()) return@post
            if (usingFallback) return@post
            selectFallback()
            if (lastSourceWidth > 0 && lastSourceHeight > 0) reconfigureEncoder(lastSourceWidth, lastSourceHeight)
        }
    }

    override fun pauseForwarding() {
        workerHandler?.post { forwardingPaused = true }
    }

    override fun resumeForwarding() {
        if (closed.get()) return
        workerHandler?.post {
            if (closed.get()) return@post
            forwardingPaused = false
            val profile = synchronized(lock) { activeProfile } ?: return@post
            currentParams?.let { publishCodecConfig(profile, it) }
            requestKeyframe()
        }
    }

    override fun close() {
        teardown(ScreenMirroringStopCause.LOCAL, null)
    }

    private fun startInternal() {
        try {
            synchronized(lock) {
                if (closed.get()) return
                projection.registerCallback(projectionCallback, workerHandler)
                if (Build.VERSION.SDK_INT < 34) {
                    context.getSystemService(DisplayManager::class.java)
                        .registerDisplayListener(displayListener, workerHandler)
                }
            }
            val (sourceW, sourceH, dpi) = queryDisplayMetrics()
            lastSourceWidth = sourceW
            lastSourceHeight = sourceH
            displayDensityDpi = dpi
            val (codec, profile, surface) = createEncoderWithFallback(sourceW, sourceH)
            if (closed.get()) {
                releaseCodecQuietly(codec, surface)
                return
            }
            val display = projection.createVirtualDisplay(
                "aniCe-screen-mirroring", profile.width, profile.height, dpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, surface, null, workerHandler,
            ) ?: run {
                releaseCodecQuietly(codec, surface)
                throw IllegalStateException("VirtualDisplay could not be created")
            }
            val abandoned = synchronized(lock) {
                if (closed.get()) {
                    true
                } else {
                    encoder = codec
                    inputSurface = surface
                    activeProfile = profile
                    virtualDisplay = display
                    false
                }
            }
            if (abandoned) {
                try { display.release() } catch (_: Exception) {}
                releaseCodecQuietly(codec, surface)
                return
            }
            if (includeAudio) startAudioCapture()
        } catch (error: Exception) {
            teardown(ScreenMirroringStopCause.FAILURE, error.message ?: "Screen encoder could not start.")
        }
    }

    private fun startAudioCapture() {
        try {
            synchronized(lock) {
                if (closed.get() || audioDisabled) return
                val native = PhoneAudioCapture(context, projection, ownsProjection = false, onStopped = { cause ->
                    if (cause == PhoneAudioStopCause.REVOKED) closeAudio() else disableAudio()
                })
                audioCapture = native
                val worker = AudioSharingAudioWorker("aniCe mirroring audio capture")
                audioWorker = worker
                CoroutineScope(worker.dispatcher).launch {
                    try {
                        native.prepare()
                        native.run { sequence, pcm -> callbacks.onAudioPacket(sequence, pcm) }
                    } catch (_: Exception) {
                        native.close()
                    }
                }
            }
        } catch (_: Exception) {
            disableAudio()
        }
    }

    override fun stopAudio() {
        closeAudio()
    }

    private fun disableAudio() {
        if (closeAudio()) callbacks.onAudioUnavailable()
    }

    private fun closeAudio(): Boolean {
        val owned = synchronized(lock) {
            if (audioDisabled) return false
            audioDisabled = true
            (audioCapture to audioWorker).also {
                audioCapture = null
                audioWorker = null
            }
        }
        owned.first?.close()
        owned.second?.close()
        return true
    }

    private fun resizeCapture(width: Int, height: Int) {
        if (closed.get() || width <= 0 || height <= 0 ||
            (width == lastSourceWidth && height == lastSourceHeight)
        ) return
        lastSourceWidth = width
        lastSourceHeight = height
        reconfigureEncoder(width, height)
    }

    private fun reconfigureEncoder(sourceWidth: Int, sourceHeight: Int) {
        try {
            val (oldCodec, oldSurface, existingDisplay) = synchronized(lock) {
                if (closed.get()) return
                val pair = Triple(encoder, inputSurface, virtualDisplay)
                encoder = null
                inputSurface = null
                pair
            }
            existingDisplay?.surface = null
            // Some devices have only one available hardware encoder instance.
            releaseCodecQuietly(oldCodec, oldSurface)
            val (newCodec, newProfile, newSurface) = createEncoderWithFallback(sourceWidth, sourceHeight)
            val displayToUpdate = synchronized(lock) {
                if (closed.get()) null
                else {
                    encoder = newCodec
                    inputSurface = newSurface
                    activeProfile = newProfile
                    currentParams = null
                    virtualDisplay
                }
            }
            if (closed.get()) {
                releaseCodecQuietly(newCodec, newSurface)
                return
            }
            displayToUpdate?.resize(newProfile.width, newProfile.height, displayDensityDpi)
            displayToUpdate?.surface = newSurface
        } catch (error: Exception) {
            teardown(ScreenMirroringStopCause.FAILURE, error.message ?: "Screen encoder reconfiguration failed.")
        }
    }

    private fun createEncoderWithFallback(
        sourceWidth: Int,
        sourceHeight: Int,
    ): Triple<MediaCodec, ScreenMirroringProfile, Surface> {
        val requested = ScreenMirroringProfile.compute(
            sourceWidth = sourceWidth,
            sourceHeight = sourceHeight,
            maxLongEdge = requestedMaxLongEdge,
            fps = requestedMaxFps,
            bitrateBps = requestedBitrateBps,
        )
        return try {
            createConfiguredEncoder(requested)
        } catch (primaryError: Exception) {
            if (usingFallback) throw primaryError
            selectFallback()
            createEncoderWithFallback(sourceWidth, sourceHeight)
        }
    }

    private fun selectFallback() {
        usingFallback = true
        requestedMaxLongEdge = minOf(requestedMaxLongEdge, ScreenMirroringProfile.FALLBACK_MAX_LONG_EDGE)
        requestedMaxFps = minOf(requestedMaxFps, ScreenMirroringProfile.FALLBACK_FPS)
        requestedBitrateBps = ScreenMirroringProfile.FALLBACK_BITRATE_BPS
    }

    private fun createConfiguredEncoder(
        profile: ScreenMirroringProfile,
    ): Triple<MediaCodec, ScreenMirroringProfile, Surface> {
        val mime = MediaFormat.MIMETYPE_VIDEO_AVC
        var lastError: Exception? = null
        for (info in MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos) {
            if (!info.isEncoder || !info.isHardwareAccelerated || mime !in info.supportedTypes) continue
            if (Build.VERSION.SDK_INT >= 29 && info.isAlias) continue
            val caps = info.getCapabilitiesForType(mime)
            if (MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface !in caps.colorFormats) continue
            val videoCapabilities = caps.videoCapabilities ?: continue
            val aligned = try {
                alignProfileToCodecCapabilities(videoCapabilities, profile)
            } catch (_: IllegalArgumentException) {
                continue
            }
            if (!videoCapabilities.areSizeAndRateSupported(aligned.width, aligned.height, aligned.fps.toDouble())) {
                continue
            }
            val format = MediaFormat.createVideoFormat(mime, aligned.width, aligned.height).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE, aligned.bitrateBps)
                setInteger(MediaFormat.KEY_FRAME_RATE, aligned.fps)
                setFloat(MediaFormat.KEY_MAX_FPS_TO_ENCODER, aligned.fps.toFloat())
                setInteger(MediaFormat.KEY_PRIORITY, 0)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 5)
                setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
                setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
                setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
                setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
            }
            // Some vendor codecs reject latency or operating-rate hints rather than ignoring them.
            val realtimeLowLatencyFormat = MediaFormat(format).apply {
                setInteger(MediaFormat.KEY_LATENCY, 1)
                setInteger(MediaFormat.KEY_OPERATING_RATE, aligned.fps)
            }
            val lowLatencyFormat = MediaFormat(format).apply { setInteger(MediaFormat.KEY_LATENCY, 1) }
            for (configuration in listOf(realtimeLowLatencyFormat, lowLatencyFormat, format)) {
                var codec: MediaCodec? = null
                var surface: Surface? = null
                try {
                    val candidate = MediaCodec.createByCodecName(info.name)
                    codec = candidate
                    candidate.setCallback(EncoderCallback(candidate, aligned), workerHandler)
                    candidate.configure(configuration, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                    surface = candidate.createInputSurface()
                    candidate.start()
                    return Triple(candidate, aligned, surface)
                } catch (error: Exception) {
                    releaseCodecQuietly(codec, surface)
                    lastError = error
                }
            }
        }
        throw IllegalStateException("No hardware H.264 encoder supports this mirroring profile.", lastError)
    }

    private fun alignProfileToCodecCapabilities(
        videoCaps: MediaCodecInfo.VideoCapabilities,
        requested: ScreenMirroringProfile,
    ): ScreenMirroringProfile {
        return ScreenMirroringProfile.compute(
            sourceWidth = requested.width,
            sourceHeight = requested.height,
            maxLongEdge = maxOf(requested.width, requested.height),
            fps = requested.fps,
            bitrateBps = requested.bitrateBps.coerceIn(videoCaps.bitrateRange.lower, videoCaps.bitrateRange.upper),
            rotation = requested.rotation,
            widthAlignment = videoCaps.widthAlignment,
            heightAlignment = videoCaps.heightAlignment,
            minWidth = videoCaps.supportedWidths.lower,
            minHeight = videoCaps.supportedHeights.lower,
            maxWidth = minOf(videoCaps.supportedWidths.upper, maxOf(requested.width, requested.height)),
            maxHeight = minOf(videoCaps.supportedHeights.upper, maxOf(requested.width, requested.height)),
        )
    }

    private fun publishCodecConfig(profile: ScreenMirroringProfile, params: H264ParameterSets) {
        if (!forwardingPaused) callbacks.onCodecConfig(++generation, profile, params)
    }

    private fun updateCodecConfig(profile: ScreenMirroringProfile, params: H264ParameterSets) {
        if (params == currentParams) return
        currentParams = params
        publishCodecConfig(profile, params)
    }

    private inner class EncoderCallback(
        private val codecRef: MediaCodec,
        private val profile: ScreenMirroringProfile,
    ) : MediaCodec.Callback() {
        override fun onInputBufferAvailable(codec: MediaCodec, index: Int) = Unit

        override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) {
            if (closed.get() || synchronized(lock) { encoder !== codecRef }) return
            val csd0 = format.getByteBuffer("csd-0")?.let { copyByteBuffer(it) }
            val csd1 = format.getByteBuffer("csd-1")?.let { copyByteBuffer(it) }
            val params = H264Framing.extractParameterSets(csd0, csd1) ?: return
            updateCodecConfig(profile, params)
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
                    var scratch = outputScratch
                    if (scratch == null || scratch.size < info.size) {
                        scratch = ByteArray(maxOf(info.size, 65_536))
                        outputScratch = scratch
                    }
                    buffer.position(info.offset)
                    buffer.limit(info.offset + info.size)
                    buffer.get(scratch, 0, info.size)

                    val isConfig = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                    if (isConfig) {
                        H264Framing.extractParameterSets(scratch.copyOf(info.size))?.let { updateCodecConfig(profile, it) }
                    } else if (!forwardingPaused) {
                        val avcc = H264Framing.annexBToAvcc(scratch, 0, info.size)
                        if (avcc != null) {
                            avcc.inlineParameterSets?.let { updateCodecConfig(profile, it) }
                            if (avcc.payload.isEmpty() || currentParams == null || generation == 0L) return
                            val ptsUs = info.presentationTimeUs.coerceAtLeast(0L)
                            callbacks.onEncodedFrame(
                                ScreenMirroringEncodedFrame(
                                    generation = generation,
                                    sequence = ++sequence,
                                    ptsUs = ptsUs,
                                    isKeyframe = avcc.isKeyframe,
                                    payload = avcc.payload,
                                    encodedAtNanos = encodedAtNanos,
                                ),
                            )
                        }
                    }
                }
            } catch (error: IllegalStateException) {
                if (!closed.get()) teardown(ScreenMirroringStopCause.FAILURE, error.message)
            } finally {
                try { codec.releaseOutputBuffer(index, false) } catch (_: Exception) {}
            }
        }

        override fun onError(codec: MediaCodec, e: MediaCodec.CodecException) {
            if (closed.get() || synchronized(lock) { encoder !== codecRef }) return
            teardown(ScreenMirroringStopCause.FAILURE, e.diagnosticInfo.ifBlank { "Hardware H.264 encoder error." })
        }
    }

    private fun queryDisplayMetrics(): Triple<Int, Int, Int> {
        val display = context.getSystemService(DisplayManager::class.java)?.getDisplay(Display.DEFAULT_DISPLAY)
        val displayContext = if (display != null) context.createDisplayContext(display) else context
        val dpi = displayContext.resources.displayMetrics.densityDpi.coerceAtLeast(120)
        if (Build.VERSION.SDK_INT >= 30 && display != null) {
            val windowBounds = runCatching {
                val windowContext = displayContext.createWindowContext(
                    WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                    null,
                )
                windowContext.getSystemService(WindowManager::class.java).maximumWindowMetrics.bounds
            }.getOrNull()
            if (windowBounds != null) {
                return Triple(windowBounds.width().coerceAtLeast(320), windowBounds.height().coerceAtLeast(320), dpi)
            }
        }
        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        (display ?: context.getSystemService(WindowManager::class.java).defaultDisplay).getRealMetrics(metrics)
        return Triple(metrics.widthPixels.coerceAtLeast(320), metrics.heightPixels.coerceAtLeast(320), dpi)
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
            outputScratch = null
        }
        val releaseNative = Runnable {
            closeAudio()
            try {
                if (Build.VERSION.SDK_INT < 34) {
                    context.getSystemService(DisplayManager::class.java).unregisterDisplayListener(displayListener)
                }
            } catch (_: Exception) {}
            try { projection.unregisterCallback(projectionCallback) } catch (_: Exception) {}
            try { oldDisplay?.release() } catch (_: Exception) {}
            releaseCodecQuietly(oldCodec, oldSurface)
            try { projection.stop() } catch (_: Exception) {}
            try { oldThread?.quitSafely() } catch (_: Exception) {}
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            Thread(releaseNative, "aniCe mirroring teardown").start()
        } else {
            releaseNative.run()
        }
        callbacks.onStopped(cause, detail)
    }
}

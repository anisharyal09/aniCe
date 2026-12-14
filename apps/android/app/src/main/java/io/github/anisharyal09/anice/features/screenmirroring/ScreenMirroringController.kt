// SPDX-License-Identifier: GPL-3.0-or-later
// Owns one user-authorized Android-to-Mac screen mirroring session with bounded in-flight video and IDR recovery.
package io.github.anisharyal09.anice.features.screenmirroring

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.anisharyal09.anice.BuildConfig
import io.github.anisharyal09.anice.features.audiosharing.PhoneAudioPacket
import io.github.anisharyal09.anice.features.audiosharing.PhoneAudioSendWindow
import io.github.anisharyal09.anice.infrastructure.connections.ChannelDescriptor
import io.github.anisharyal09.anice.infrastructure.connections.ChannelMaintenance
import io.github.anisharyal09.anice.infrastructure.connections.DataHandling
import io.github.anisharyal09.anice.infrastructure.connections.SecuredChannel
import io.github.anisharyal09.anice.infrastructure.connections.WorkerFeatureHandler
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.session.SessionBackpressure
import io.github.anisharyal09.anice.infrastructure.session.SessionException
import io.github.anisharyal09.anice.infrastructure.session.SessionProfile
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

/** Single-use MediaProjection grant; never persisted or replayed after service handoff. */
internal class ScreenMirroringGrant(val resultCode: Int, intent: Any) {
    private var projection: Any? = intent
    @Synchronized fun consume(): Any? = projection.also { projection = null }
    @Synchronized fun discard() { projection = null }
    val unused: Boolean @Synchronized get() = projection != null
}

private data class ScreenMirroringConsentRequest(
    val id: String,
    val streamId: String,
    val descriptor: ChannelDescriptor,
    val generation: Int,
    val maxLongEdge: Int,
    val maxFps: Int,
    val includeAudio: Boolean,
)

/** Pending Mac-initiated invitation awaiting explicit local user approval on Android. */
data class ScreenMirroringInvite(
    val streamId: String,
    val peer: DeviceIdentity,
    val maxLongEdge: Int,
    val maxFps: Int,
    internal val descriptor: ChannelDescriptor,
)

internal class ScreenMirroringRequest(
    val id: String,
    val descriptor: ChannelDescriptor,
    val startedAt: Long,
    val maintenanceAtStart: Long,
    val requestedMaxLongEdge: Int,
    val requestedMaxFps: Int,
    val includeAudio: Boolean = false,
) {
    @Volatile var ready = false
    var captureStarted = false
    var serviceOwner: Any? = null
    var control: ScreenMirroringCaptureControl? = null
    var maintenanceActive = false
    var maintenanceTotal = maintenanceAtStart
    var codecGeneration = 0L
    var awaitingCodecConfig = true
    var lastAudioSequence = 0L
    var audioAnnounced = false
    @Volatile var audioEnded = false
    var fallbackRequested = false
    var dropWindowStartedAt = 0L
    var dropWindowCount = 0L
    val timing = if (BuildConfig.MIRRORING_COMPARISON) ScreenMirroringTiming(startedAt) else null
}

internal class ScreenMirroringTiming(private var startedAt: Long) {
    var encoded = 0L
    var submitted = 0L
    var captureMaxUs: Long? = null
    var submitMaxUs: Long? = null
    var ackMaxUs: Long? = null
    private var previousDrops = 0L

    fun report(now: Long, droppedFrames: Long): String? {
        val elapsed = now - startedAt
        if (elapsed < 5_000) return null
        val report = "video_elapsed_ms=$elapsed encoded=$encoded submitted=$submitted drops=${droppedFrames - previousDrops} " +
            "capture_to_encoder_max_us=${captureMaxUs ?: "na"} encoder_to_submit_max_us=${submitMaxUs ?: "na"} " +
            "dequeue_to_ack_max_us=${ackMaxUs ?: "na"}"
        startedAt = now
        previousDrops = droppedFrames
        encoded = 0
        submitted = 0
        captureMaxUs = null
        submitMaxUs = null
        ackMaxUs = null
        return report
    }
}

class ScreenMirroringController internal constructor(
    private val now: () -> Long = { android.os.SystemClock.elapsedRealtime() },
    dispatcher: CoroutineDispatcher = Dispatchers.Main.immediate,
    private val automaticTicks: Boolean = true,
    sendDispatcher: CoroutineDispatcher = if (dispatcher === Dispatchers.Main.immediate) {
        Dispatchers.IO.limitedParallelism(1)
    } else {
        dispatcher
    },
) : WorkerFeatureHandler {
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val sendScope = CoroutineScope(SupervisorJob() + sendDispatcher)
    private val lock = Any()

    @Volatile private var channel: SecuredChannel? = null
    @Volatile private var current: ScreenMirroringRequest? = null
    private var stoppingService: ScreenMirroringRequest? = null
    private var consentRequest: ScreenMirroringConsentRequest? = null

    private val sendWindow = ScreenMirroringSendWindow()
    private val outgoingControl = ArrayDeque<ScreenMirroringMessage>()
    private val audioWindow = PhoneAudioSendWindow()
    private var terminal: ScreenMirroringMessage? = null
    private var waitingForCapacity = false
    private var capacityRevision = 0L
    private var sendJob: Job? = null
    private var sendingMedia = false
    private var tickJob: Job? = null
    private var channelGeneration = 0
    private var peerMaxLongEdge = ScreenMirroringProfile.DEFAULT_MAX_LONG_EDGE
    private var peerMaxFps = ScreenMirroringProfile.DEFAULT_FPS
    private var peerMaxFrameBytes = ScreenMirroringMessage.MAX_FRAME_RECORD_BYTES

    /** 0 = idle, 1 = preparing, 2 = active, 4 = renewing. */
    var state by mutableStateOf(0L)
        private set
    var status by mutableStateOf("Connect your trusted Mac over local network to mirror your screen.")
        private set
    var peer by mutableStateOf<DeviceIdentity?>(null)
        private set
    var macSupported by mutableStateOf(false)
        private set
    private var macAudioSupported by mutableStateOf(false)
    var audioShared by mutableStateOf<Boolean?>(null)
        private set
    var active by mutableStateOf(false)
        private set
    var consentPending by mutableStateOf(false)
        private set
    var stopping by mutableStateOf(false)
        private set
    var droppedFrames by mutableStateOf(0L)
        private set
    var pendingInvite by mutableStateOf<ScreenMirroringInvite?>(null)
        private set
    internal var openWorkspaceRequest by mutableStateOf(false)
        private set

    internal fun openWorkspace() { openWorkspaceRequest = true }
    internal fun workspaceOpened() { openWorkspaceRequest = false }
    internal val projectionBusy get() = projectionConflict()
    internal val canShareAudio get() = macSupported && macAudioSupported && !audioConflict()
    internal val audioBusy get() = consentRequest?.includeAudio == true ||
        current?.let { it.includeAudio && !it.audioEnded } == true || stoppingService?.includeAudio == true

    val busy get() = active || stopping
    val canStart get() = peer != null && macSupported && !busy && !consentPending && pendingInvite == null &&
        !projectionConflict() && channel?.maintenance?.active != true &&
        channel?.descriptor?.supportsMirroring == true
    val canAcceptInvite get() = pendingInvite != null && macSupported && !busy && !consentPending &&
        !projectionConflict() && channel?.maintenance?.active != true

    /** Mutual exclusion hook for PhoneAudioController (`FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION`). */
    internal var projectionConflict: () -> Boolean = { false }
    internal var audioConflict: () -> Boolean = { false }
    internal var onLanRequired: () -> Unit = {}
    internal var startService: (ScreenMirroringRequest, ScreenMirroringGrant) -> Unit = { _, _ ->
        throw IllegalStateException("Screen mirroring service is unavailable")
    }
    internal var stopService: (ScreenMirroringRequest) -> Unit = {}
    internal var serviceOwnershipChanged: (ScreenMirroringRequest, Any, Boolean) -> Unit = { _, _, _ -> }
    internal var activeChanged: (Boolean) -> Unit = {}

    /** Local action entry point; binds a single-use consent request to the current channel and stream ID. */
    internal fun requestConsent(includeAudio: Boolean = false): String? {
        if (pendingInvite != null) return null
        return requestConsent(java.util.UUID.randomUUID().toString(), peerMaxLongEdge, peerMaxFps, includeAudio)
    }

    private fun requestConsent(
        streamId: String,
        maxLongEdge: Int,
        maxFps: Int,
        includeAudio: Boolean,
    ): String? {
        if (consentPending || !admitStart()) return null
        val descriptor = channel?.descriptor ?: return null
        val boundedEdge = minOf(maxLongEdge, peerMaxLongEdge).coerceIn(320, ScreenMirroringProfile.DEFAULT_MAX_LONG_EDGE)
        val boundedFps = minOf(maxFps, peerMaxFps).coerceIn(15, ScreenMirroringProfile.DEFAULT_FPS)
        val attempt = ScreenMirroringConsentRequest(
            id = java.util.UUID.randomUUID().toString(),
            streamId = streamId,
            descriptor = descriptor,
            generation = channelGeneration,
            maxLongEdge = boundedEdge,
            maxFps = boundedFps,
            includeAudio = includeAudio && canShareAudio,
        )
        consentRequest = attempt
        consentPending = true
        pendingInvite = null
        return attempt.id
    }

    internal fun acceptInvite(includeAudio: Boolean = false): String? {
        val invite = pendingInvite ?: return null
        if (channel?.descriptor != invite.descriptor) {
            pendingInvite = null
            return null
        }
        return requestConsent(invite.streamId, invite.maxLongEdge, invite.maxFps, includeAudio)
    }

    fun declineInvite() {
        val invite = pendingInvite ?: return
        if (channel?.descriptor == invite.descriptor) {
            stop(message = "Screen mirroring request declined.")
        } else {
            pendingInvite = null
        }
    }

    internal fun consentIsCurrent(id: String?): Boolean {
        val attempt = consentRequest ?: return false
        return attempt.id == id && attempt.generation == channelGeneration &&
            channel?.descriptor == attempt.descriptor
    }

    internal fun consentIncludesAudio(id: String?) = consentIsCurrent(id) && consentRequest?.includeAudio == true

    internal fun completeConsent(id: String?, authorization: ScreenMirroringGrant) {
        val attempt = consentRequest
        if (attempt == null || !consentIsCurrent(id)) {
            authorization.discard()
            return
        }
        consentRequest = null
        consentPending = false
        if (!authorization.unused || !admitStart()) {
            authorization.discard()
            sendControl(ScreenMirroringMessage.stop(attempt.streamId, STOP_BUSY))
            return
        }
        begin(authorization, attempt)
    }

    internal fun cancelConsent(id: String?, message: String = "Screen capture consent was cancelled.") {
        if (id == null || !consentIsCurrent(id)) return
        stop(message = message)
    }

    private fun begin(
        authorization: ScreenMirroringGrant,
        attempt: ScreenMirroringConsentRequest,
    ) {
        try {
            val activeChannel = channel ?: return
            val request = ScreenMirroringRequest(
                id = attempt.streamId,
                descriptor = activeChannel.descriptor,
                startedAt = now(),
                maintenanceAtStart = activeChannel.maintenance?.elapsedMillis ?: 0L,
                requestedMaxLongEdge = minOf(attempt.maxLongEdge, peerMaxLongEdge)
                    .coerceIn(320, ScreenMirroringProfile.DEFAULT_MAX_LONG_EDGE),
                requestedMaxFps = minOf(attempt.maxFps, peerMaxFps)
                    .coerceIn(15, ScreenMirroringProfile.DEFAULT_FPS),
                includeAudio = attempt.includeAudio && canShareAudio,
            )
            synchronized(lock) {
                current = request
                sendWindow.startStream()
            }
            active = true
            state = 1L
            droppedFrames = 0L
            pendingInvite = null
            status = "Preparing to mirror this phone’s screen…"
            activeChanged(true)
            startTicks()
            try {
                startService(request, authorization)
            } catch (_: SecurityException) {
                failed(request, STOP_ENCODER_FAILURE, "Screen mirroring service was blocked.", notify = true)
                return
            } catch (_: IllegalStateException) {
                failed(request, STOP_ENCODER_FAILURE, "Open aniCe on the phone, then retry.", notify = true)
                return
            }
            if (current === request) {
                val initialWidth = request.requestedMaxLongEdge.let { if (it % 2 == 0) it else it - 1 }
                val initialHeight = (initialWidth / 2).let { if (it % 2 == 0) it else it - 1 }.coerceAtLeast(160)
                sendControl(
                    ScreenMirroringMessage.start(
                        streamId = request.id,
                        width = initialWidth.toLong(),
                        height = initialHeight.toLong(),
                        rotation = 0L,
                        maxFps = request.requestedMaxFps.toLong(),
                    ),
                )
            }
        } finally {
            authorization.discard()
        }
    }

    private fun admitStart(): Boolean {
        if (current != null) return false
        if (stopping) {
            status = "Finishing the previous screen mirroring session…"
            return false
        }
        val activeChannel = channel
        if (activeChannel == null) {
            onLanRequired()
            status = "Connect your trusted Mac over local network first."
            return false
        }
        if (!activeChannel.descriptor.supportsMirroring) {
            status = "Update aniCe on your Mac for screen mirroring support."
            return false
        }
        if (!macSupported) {
            status = "Screen mirroring is not ready on your Mac."
            return false
        }
        if (projectionConflict()) {
            status = "Stop phone audio before starting screen mirroring."
            return false
        }
        if (activeChannel.maintenance?.active == true) {
            status = "Wait for secure LAN renewal, then retry."
            return false
        }
        return true
    }

    fun stop(
        reason: Long = STOP_USER,
        message: String = "Screen mirroring stopped.",
        notify: Boolean = true,
    ) {
        val request: ScreenMirroringRequest?
        val staleSend: Job?
        val finalDropCount: Long
        val wasActive = active
        val pending = consentRequest?.let { it.streamId to it.descriptor }
            ?: pendingInvite?.let { it.streamId to it.descriptor }
        synchronized(lock) {
            request = current
            channelGeneration += 1
            current = null
            staleSend = sendJob
            sendJob = null
            sendingMedia = false
            finalDropCount = sendWindow.droppedFrames
            sendWindow.clear()
            audioWindow.clear()
            outgoingControl.clear()
            terminal = null
        }
        staleSend?.cancel()
        droppedFrames = finalDropCount
        active = false
        audioShared = null
        consentRequest = null
        consentPending = false
        pendingInvite = null
        tickJob?.cancel()
        tickJob = null
        state = 0L
        status = message
        if (wasActive) activeChanged(false)

        if (request != null) {
            val owner = request.serviceOwner
            if (owner != null) {
                stoppingService = request
                stopping = true
            }
            try {
                request.control?.close()
            } catch (_: Exception) {
                status = "Screen mirroring ended, but cleanup failed."
            } finally {
                try {
                    if (owner != null) serviceOwnershipChanged(request, owner, false)
                } finally {
                    try {
                        stopService(request)
                    } catch (_: Exception) {
                    }
                }
            }
        }

        val stream = request?.let { it.id to it.descriptor } ?: pending
        if (notify && stream != null && channel?.descriptor == stream.second) {
            synchronized(lock) {
                terminal = ScreenMirroringMessage.stop(stream.first, reason.coerceIn(0L, ScreenMirroringMessage.MAX_STOP_REASON))
            }
            pump()
        }
    }

    internal fun invalidate() {
        stop(reason = STOP_USER, message = "Device trust changed.", notify = false)
        synchronized(lock) {
            channel = null
            sendWindow.clear()
            outgoingControl.clear()
            terminal = null
            waitingForCapacity = false
        }
        peer = null
        macSupported = false
        macAudioSupported = false
        pendingInvite = null
    }

    override fun available(channel: SecuredChannel) {
        val descriptor = channel.descriptor
        if (descriptor.transport != "lan" || descriptor.peer.platform != "macos") return
        if (this.channel?.descriptor == descriptor) return
        this.channel?.let { retired(it.descriptor) }
        synchronized(lock) {
            this.channel = channel
            channelGeneration += 1
            sendWindow.clear()
            outgoingControl.clear()
            terminal = null
            waitingForCapacity = false
        }
        peer = descriptor.peer
        macSupported = false
        macAudioSupported = false
        pendingInvite = null
        state = 0L
        status = if (descriptor.supportsMirroring) {
            "Waiting for Mac screen mirroring capability…"
        } else {
            "Update aniCe on your Mac for screen mirroring support."
        }
        if (descriptor.supportsMirroring) {
            sendControl(
                ScreenMirroringMessage.capability(
                    maxLongEdge = ScreenMirroringProfile.DEFAULT_MAX_LONG_EDGE.toLong(),
                    maxFps = ScreenMirroringProfile.DEFAULT_FPS.toLong(),
                    maxFrameBytes = ScreenMirroringMessage.MAX_FRAME_RECORD_BYTES.toLong(),
                    enabled = true,
                ),
            )
        }
    }

    override fun retired(descriptor: ChannelDescriptor) {
        if (channel?.descriptor != descriptor) return
        stop(reason = STOP_DISCONNECTED, message = "Local network ended. Start mirroring again after reconnecting.", notify = false)
        synchronized(lock) {
            channel = null
            sendWindow.clear()
            outgoingControl.clear()
            terminal = null
            waitingForCapacity = false
        }
        peer = null
        macSupported = false
        macAudioSupported = false
        pendingInvite = null
    }

    override fun capacityAvailable(descriptor: ChannelDescriptor) {
        if (channel?.descriptor != descriptor) return
        synchronized(lock) {
            capacityRevision++
            waitingForCapacity = false
        }
        reflectMaintenance()
        pump()
    }

    override fun handleOnWorker(descriptor: ChannelDescriptor, bytes: ByteArray): DataHandling {
        if (channel?.descriptor != descriptor || !descriptor.supportsMirroring ||
            bytes.size > ScreenMirroringMessage.MAX_CONTROL_BYTES ||
            !ScreenMirroringMessage.hasEnvelopePrefix(bytes)
        ) return DataHandling.UNRECOGNIZED
        val message = try {
            ScreenMirroringMessage.decode(bytes) ?: return DataHandling.UNRECOGNIZED
        } catch (_: ScreenMirroringWireException) {
            return DataHandling.UNRECOGNIZED
        } catch (_: SessionException) {
            return DataHandling.UNRECOGNIZED
        }
        if (message.kind != ScreenMirroringMessage.KIND_FEEDBACK) return DataHandling.UNRECOGNIZED
        return handleFeedback(message)
    }

    private fun handleFeedback(message: ScreenMirroringMessage): DataHandling {
        val request = current ?: return DataHandling.DISCARDED
        if (!request.ready || message.text(0) != request.id) return DataHandling.DISCARDED
        val generation = message.number(1)
        val ackSequence = message.number(2)
        val flags = message.number(3)
        var needIdr = false
        var needFallback = false
        synchronized(lock) {
            if (generation != request.codecGeneration || !canForward(request, channel?.maintenance)) {
                return DataHandling.DISCARDED
            }
            val timing = request.timing
            val ackAge = sendWindow.acknowledge(generation, ackSequence, if (timing != null) System.nanoTime() else 0)
            if (timing != null && ackAge > 0) timing.ackMaxUs = maxOf(timing.ackMaxUs ?: 0, ackAge / 1_000)
            if ((flags and ScreenMirroringMessage.FEEDBACK_FLAG_REQUEST_IDR) != 0L) {
                needIdr = sendWindow.requestKeyframe()
            }
            if ((flags and ScreenMirroringMessage.FEEDBACK_FLAG_CONGESTED) != 0L) {
                needFallback = requestFallback(request)
            }
        }
        if (needFallback) request.control?.switchToFallbackProfile()
        if (needIdr) request.control?.requestKeyframe()
        pump()
        return DataHandling.HANDLED
    }

    override suspend fun handle(descriptor: ChannelDescriptor, bytes: ByteArray): DataHandling {
        if (channel?.descriptor != descriptor || !descriptor.supportsMirroring ||
            !ScreenMirroringMessage.hasEnvelopePrefix(bytes)
        ) return DataHandling.UNRECOGNIZED
        val message = try {
            ScreenMirroringMessage.decode(bytes) ?: return DataHandling.UNRECOGNIZED
        } catch (_: ScreenMirroringWireException) {
            stop(reason = STOP_PROTOCOL_ERROR, message = "Invalid screen mirroring message.")
            return DataHandling.DISCARDED
        } catch (_: SessionException) {
            stop(reason = STOP_PROTOCOL_ERROR, message = "Invalid screen mirroring message.")
            return DataHandling.DISCARDED
        }

        return when (message.kind) {
            ScreenMirroringMessage.KIND_AUDIO_CAPABILITY -> {
                macAudioSupported = message.flag(0)
                if (!macAudioSupported) current?.takeIf { it.includeAudio }?.let {
                    onAudioUnavailable(it)
                    it.control?.stopAudio()
                }
                DataHandling.HANDLED
            }
            ScreenMirroringMessage.KIND_CAPABILITY -> {
                val enabled = message.flag(3)
                peerMaxLongEdge = message.number(0).toInt()
                peerMaxFps = message.number(1).toInt()
                synchronized(lock) { peerMaxFrameBytes = message.number(2).toInt() }
                macSupported = enabled
                if (!enabled) {
                    consentRequest = null
                    consentPending = false
                    pendingInvite = null
                    if (current != null) {
                        stop(reason = STOP_USER, message = "Screen mirroring is disabled on your Mac.", notify = false)
                    } else {
                        status = "Screen mirroring is disabled on your Mac."
                    }
                } else if (current == null) {
                    status = "Ready to mirror your phone’s screen to your Mac."
                }
                DataHandling.HANDLED
            }
            ScreenMirroringMessage.KIND_INVITE -> {
                val streamId = message.text(0)
                val reqEdge = message.number(1).toInt()
                val reqFps = message.number(2).toInt()
                if (pendingInvite?.streamId == streamId && macSupported) return DataHandling.HANDLED
                if (!macSupported || busy || consentPending || pendingInvite != null || projectionConflict() ||
                    channel?.maintenance?.active == true
                ) {
                    sendControl(ScreenMirroringMessage.stop(streamId, STOP_BUSY))
                    return DataHandling.HANDLED
                }
                pendingInvite = ScreenMirroringInvite(
                    streamId = streamId,
                    peer = descriptor.peer,
                    maxLongEdge = reqEdge,
                    maxFps = reqFps,
                    descriptor = descriptor,
                )
                status = "Your Mac requested to mirror this phone’s screen."
                DataHandling.HANDLED
            }
            ScreenMirroringMessage.KIND_START_RESULT -> {
                val request = current ?: return DataHandling.DISCARDED
                if (!macSupported || request.ready || message.text(0) != request.id) return DataHandling.DISCARDED
                receiveStartResult(request, message.number(1))
                DataHandling.HANDLED
            }
            ScreenMirroringMessage.KIND_FEEDBACK -> handleFeedback(message)
            ScreenMirroringMessage.KIND_STOP -> {
                val streamId = message.text(0)
                if (consentRequest?.streamId == streamId) {
                    consentRequest = null
                    consentPending = false
                    status = "Mac cancelled the screen mirroring request."
                    return DataHandling.HANDLED
                }
                val invite = pendingInvite
                if (invite != null && invite.streamId == streamId) {
                    pendingInvite = null
                    status = "Mac cancelled the screen mirroring request."
                    return DataHandling.HANDLED
                }
                val request = current
                if (request != null && request.id == streamId) {
                    stop(reason = message.number(1), message = "Screen mirroring ended on your Mac.", notify = false)
                    DataHandling.HANDLED
                } else {
                    DataHandling.DISCARDED
                }
            }
            else -> DataHandling.DISCARDED
        }
    }

    internal fun request(id: String, instance: String): ScreenMirroringRequest? =
        current?.takeIf { it.id == id && it.descriptor.instance == instance }

    internal fun serviceAttached(
        request: ScreenMirroringRequest,
        owner: Any,
        control: ScreenMirroringCaptureControl,
    ): Boolean {
        val excluded = maxOf(0L, (channel?.maintenance?.elapsedMillis ?: 0L) - request.maintenanceAtStart)
        if (current !== request || request.control != null ||
            now() - request.startedAt - excluded >= START_TIMEOUT_MS
        ) {
            return false
        }
        request.serviceOwner = owner
        synchronized(lock) { request.control = control }
        serviceOwnershipChanged(request, owner, true)
        startCaptureIfReady(request)
        return true
    }

    internal fun serviceDestroyed(request: ScreenMirroringRequest, owner: Any) {
        serviceOwnershipChanged(request, owner, false)
        if (stoppingService === request && request.serviceOwner === owner) {
            stoppingService = null
            stopping = false
        }
        if (current === request && request.serviceOwner === owner) {
            request.serviceOwner = null
            stop(reason = STOP_SLEEP_OR_QUIT, message = "Screen mirroring service ended.")
        }
    }

    internal fun onCodecConfig(
        request: ScreenMirroringRequest,
        generation: Long,
        profile: ScreenMirroringProfile,
        params: H264ParameterSets,
    ) {
            synchronized(lock) {
                if (current !== request || generation <= request.codecGeneration ||
                    !canForward(request, channel?.maintenance)
                ) return
                request.codecGeneration = generation
                request.awaitingCodecConfig = false
                request.dropWindowCount = 0
                sendWindow.reset(generation)
                audioWindow.clear()
                outgoingControl.removeAll { it.kind == ScreenMirroringMessage.KIND_CODEC_CONFIG }
            enqueueControlLocked(ScreenMirroringMessage.codecConfig(
                streamId = request.id,
                generation = generation,
                width = profile.width.toLong(),
                height = profile.height.toLong(),
                rotation = profile.rotation.toLong(),
                sps = params.sps,
                pps = params.pps,
            ), essential = true)
        }
        pump()
    }

    internal fun foregroundChanged(foreground: Boolean) {
        synchronized(lock) {
            audioWindow.foregroundChanged(foreground)
        }
    }

    internal fun onAudioPacket(request: ScreenMirroringRequest, sequence: Long, pcm: ByteArray) {
        synchronized(lock) {
            if (current !== request || !request.includeAudio || request.audioEnded || !request.ready ||
                request.codecGeneration <= 0L || request.awaitingCodecConfig ||
                pcm.size != ScreenMirroringMessage.AUDIO_PCM_BYTES ||
                !canForward(request, channel?.maintenance)
            ) return
            if (sequence <= request.lastAudioSequence) return
            request.lastAudioSequence = sequence
            if (!request.audioAnnounced) {
                request.audioAnnounced = true
                enqueueControlLocked(ScreenMirroringMessage.audioState(request.id, true), essential = true)
                scope.launch {
                    if (current === request && synchronized(lock) { !request.audioEnded }) audioShared = true
                }
            }
            audioWindow.offer(PhoneAudioPacket(sequence, pcm))
        }
        pump()
    }

    internal fun onAudioUnavailable(request: ScreenMirroringRequest) {
        synchronized(lock) {
            if (current !== request || !request.includeAudio || request.audioEnded) return
            request.audioEnded = true
            audioWindow.clear()
            outgoingControl.removeAll { it.kind == ScreenMirroringMessage.KIND_AUDIO_STATE }
            if (request.ready) {
                enqueueControlLocked(ScreenMirroringMessage.audioState(request.id, false), essential = true)
            }
        }
        audioShared = false
        pump()
    }

    internal fun onEncodedFrame(request: ScreenMirroringRequest, frame: ScreenMirroringEncodedFrame) {
        val control: ScreenMirroringCaptureControl?
        val needFallback: Boolean
        val needIdr = synchronized(lock) {
            if (current !== request || !request.ready || frame.generation != request.codecGeneration ||
                !canForward(request, channel?.maintenance)
            ) return
            control = request.control
            request.timing?.let { timing ->
                timing.encoded++
                val ageUs = frame.encodedAtNanos / 1_000 - frame.ptsUs
                if (ageUs in 0..1_000_000) timing.captureMaxUs = maxOf(timing.captureMaxUs ?: 0, ageUs)
            }
            val tooLarge = frame.payload.size + ScreenMirroringSendWindow.FRAME_ENVELOPE_BUDGET > peerMaxFrameBytes
            val previousDrops = sendWindow.droppedFrames
            val needsKeyframe = sendWindow.offer(frame, oversized = tooLarge)
            val sustainedDrops = recordVideoDrops(request, sendWindow.droppedFrames - previousDrops)
            needFallback = (sustainedDrops || tooLarge && frame.isKeyframe) && requestFallback(request)
            needsKeyframe
        }
        if (needFallback) control?.switchToFallbackProfile()
        else if (needIdr) control?.requestKeyframe()
        pump()
    }

    // Brief bursts and codec reconfiguration should keep the current video profile.
    private fun recordVideoDrops(request: ScreenMirroringRequest, dropped: Long): Boolean {
        if (dropped == 0L || request.fallbackRequested) return false
        val time = now()
        if (request.dropWindowCount == 0L || time - request.dropWindowStartedAt >= 3_000) {
            request.dropWindowStartedAt = time
            request.dropWindowCount = 0
        }
        request.dropWindowCount += dropped
        return request.dropWindowCount >= 18 && time - request.dropWindowStartedAt >= 1_000
    }

    private fun requestFallback(request: ScreenMirroringRequest): Boolean {
        if (request.fallbackRequested) return false
        request.fallbackRequested = true
        return true
    }

    internal fun onCaptureStopped(
        request: ScreenMirroringRequest,
        cause: ScreenMirroringStopCause,
        detail: String?,
    ) {
        if (current !== request) return
        when (cause) {
            ScreenMirroringStopCause.LOCAL -> Unit
            ScreenMirroringStopCause.REVOKED ->
                stop(reason = STOP_USER, message = "Screen capture permission was revoked.")
            ScreenMirroringStopCause.FAILURE ->
                stop(reason = STOP_ENCODER_FAILURE, message = detail ?: "Screen encoder stopped unexpectedly.")
        }
    }

    internal fun captureFailed(request: ScreenMirroringRequest, message: String) {
        if (current !== request) return
        failed(request, STOP_ENCODER_FAILURE, message, notify = true)
    }

    private fun receiveStartResult(request: ScreenMirroringRequest, code: Long) {
        if (code == 0L) {
            request.ready = true
            state = 2L
            status = "Mirroring this phone’s screen to your Mac."
            if (request.audioEnded) sendControl(ScreenMirroringMessage.audioState(request.id, false))
            startCaptureIfReady(request)
        } else {
            val detail = when (code) {
                1L -> "Screen mirroring is disabled on your Mac."
                2L -> "Your Mac is already mirroring another device."
                3L -> "Your Mac rejected the video format."
                5L -> "Screen mirroring was declined on your Mac."
                6L -> "Your Mac could not open the mirroring viewer."
                7L -> "Your Mac could not initialize its video decoder."
                9L -> "Screen mirroring timed out on your Mac."
                else -> "Screen mirroring could not start on your Mac."
            }
            failed(request, STOP_USER, detail, notify = false)
        }
    }

    private fun startCaptureIfReady(request: ScreenMirroringRequest) {
        if (current !== request || !request.ready || request.captureStarted) return
        val control = request.control ?: return
        if (channel?.maintenance?.active == true || request.maintenanceActive) return
        request.captureStarted = true
        control.start(request.requestedMaxLongEdge, request.requestedMaxFps)
    }

    private fun failed(request: ScreenMirroringRequest, reason: Long, message: String, notify: Boolean) {
        if (current !== request) return
        stop(reason = reason, message = message, notify = notify)
    }

    private fun startTicks() {
        if (!automaticTicks) return
        tickJob?.cancel()
        tickJob = scope.launch {
            while (current != null) {
                tick()
                delay(250L)
            }
        }
    }

    internal fun tick() {
        reflectMaintenance()
        val request = current ?: return
        val (drops, report) = synchronized(lock) {
            val drops = sendWindow.droppedFrames
            drops to request.timing?.report(now(), drops)
        }
        droppedFrames = drops
        if (report != null) android.util.Log.i("AniCeMirroring", report)
        val configured = synchronized(lock) { request.codecGeneration != 0L }
        if ((!request.ready || !configured) && channel?.maintenance?.active != true) {
            val excluded = maxOf(0L, (channel?.maintenance?.elapsedMillis ?: 0L) - request.maintenanceAtStart)
            if (now() - request.startedAt - excluded >= START_TIMEOUT_MS) {
                val detail = if (request.ready) "The screen encoder did not start in time."
                    else "Your Mac did not respond in time."
                stop(reason = STOP_TIMEOUT, message = detail)
            }
        }
    }

    private fun reflectMaintenance() {
        val request = current ?: return
        val maintenance = channel?.maintenance
        val maintenanceActive = maintenance?.active == true
        val total = maintenance?.elapsedMillis ?: 0L
        val staleMediaSend = synchronized(lock) {
            val completed = !maintenanceActive && total > request.maintenanceTotal
            if (maintenanceActive == request.maintenanceActive && !completed) return
            request.maintenanceActive = maintenanceActive
            request.maintenanceTotal = total
            request.awaitingCodecConfig = true
            request.dropWindowCount = 0
            sendWindow.clear()
            audioWindow.clear()
            outgoingControl.removeAll { it.kind == ScreenMirroringMessage.KIND_CODEC_CONFIG }
            if (!maintenanceActive) {
                capacityRevision++
                waitingForCapacity = false
            }
            if (sendingMedia) sendJob else null
        }
        // Session admission remains cancellable until the record is sealed.
        staleMediaSend?.cancel()
        if (maintenanceActive) {
            state = 4L
            status = "Renewing secure LAN…"
            request.control?.pauseForwarding()
        } else {
            if (request.captureStarted && request.control?.available != true) {
                stop(reason = STOP_USER, message = "Screen capture permission ended during LAN renewal.")
                return
            }
            state = if (request.ready) 2L else 1L
            status = if (request.ready) "Mirroring this phone’s screen to your Mac." else "Preparing to mirror this phone’s screen…"
            if (request.captureStarted) request.control?.resumeForwarding()
            startCaptureIfReady(request)
            pump()
        }
    }

    private fun sendControl(message: ScreenMirroringMessage) {
        synchronized(lock) {
            enqueueControlLocked(message, essential = message.kind != ScreenMirroringMessage.KIND_STOP)
        }
        pump()
    }

    private fun enqueueControlLocked(message: ScreenMirroringMessage, essential: Boolean) {
        if (outgoingControl.size == 8) {
            if (!essential) return
            outgoingControl.removeLast()
        }
        outgoingControl.addLast(message)
    }

    private fun canForward(request: ScreenMirroringRequest, maintenance: ChannelMaintenance?) =
        !request.maintenanceActive && maintenance?.let { !it.active && it.elapsedMillis <= request.maintenanceTotal } != false

    private fun videoInFlightLimits(request: ScreenMirroringRequest): Pair<Int, Int> =
        if (request.includeAudio && !request.audioEnded) {
            3 to 327_680
        } else {
            ScreenMirroringSendWindow.MAX_IN_FLIGHT_FRAMES to ScreenMirroringSendWindow.MAX_IN_FLIGHT_BYTES
        }

    private fun hasPendingSend(channel: SecuredChannel) = terminal != null || outgoingControl.isNotEmpty() ||
        (current?.let {
            if (!it.ready || !canForward(it, channel.maintenance)) false
            else {
                val (maxFrames, maxBytes) = videoInFlightLimits(it)
                sendWindow.canSendNext(maxFrames, maxBytes) || audioWindow.size > 0
            }
        } == true)

    private fun pump() {
        val work = synchronized(lock) {
            val activeChannel = channel ?: return
            if (sendJob != null || waitingForCapacity || activeChannel.maintenance?.active == true ||
                !hasPendingSend(activeChannel)
            ) return
            val token = channelGeneration
            sendScope.launch(start = CoroutineStart.LAZY) { drainOutgoing(activeChannel, token) }.also { sendJob = it }
        }
        work.start()
    }

    private suspend fun drainOutgoing(activeChannel: SecuredChannel, token: Int) {
        var failed = false
        try {
            while (true) {
                var capacityAtSend = 0L
                var isTerminal = false
                var requestFreshFrame: ScreenMirroringCaptureControl? = null
                var encodedAtNanos = 0L
                var pendingAudio: Triple<String, Long, PhoneAudioPacket>? = null
                var pendingFrame: Pair<String, ScreenMirroringSendWindow.DequeuedFrame>? = null
                val controlMessage = synchronized(lock) {
                    if (token != channelGeneration || activeChannel.maintenance?.active == true) return
                    capacityAtSend = capacityRevision
                    val control = terminal?.also { isTerminal = true; terminal = null } ?: outgoingControl.removeFirstOrNull()
                    if (control != null) return@synchronized control
                    val request = current ?: return
                    if (!request.ready || !canForward(request, activeChannel.maintenance)) return
                    val takeTime = System.nanoTime()
                    if (sendWindow.expirePending(takeTime)) requestFreshFrame = request.control
                    if (audioWindow.size > 0) {
                        val audio = audioWindow.take()
                        if (audio != null) {
                            sendingMedia = true
                            pendingAudio = Triple(request.id, request.codecGeneration, audio)
                            return@synchronized null
                        }
                    }
                    val (maxFrames, maxBytes) = videoInFlightLimits(request)
                    val dequeued = sendWindow.takeNextToSend(takeTime, maxFrames, maxBytes) ?: return@synchronized null
                    encodedAtNanos = dequeued.frame.encodedAtNanos
                    sendingMedia = true
                    pendingFrame = request.id to dequeued
                    null
                }
                requestFreshFrame?.requestKeyframe()
                val message = controlMessage
                    ?: pendingAudio?.let { (streamId, generation, audio) ->
                        ScreenMirroringMessage.audioPacket(streamId, generation, audio.sequence * AUDIO_PACKET_US, audio.pcm)
                    }
                    ?: pendingFrame?.let { (streamId, dequeued) ->
                        val frame = dequeued.frame
                        ScreenMirroringMessage.frame(streamId, frame.generation, frame.sequence, frame.ptsUs, dequeued.flags, frame.payload)
                    }
                    ?: return
                try {
                    currentCoroutineContext().ensureActive()
                    activeChannel.sendData(message.encode())
                    if (message.kind == ScreenMirroringMessage.KIND_FRAME) {
                        synchronized(lock) {
                            val request = current
                            if (token == channelGeneration && request?.codecGeneration == message.number(1) &&
                                canForward(request, activeChannel.maintenance)
                            ) {
                                request.timing?.let {
                                    it.submitted++
                                    if (encodedAtNanos != 0L) {
                                        it.submitMaxUs = maxOf(it.submitMaxUs ?: 0, (System.nanoTime() - encodedAtNanos) / 1_000)
                                    }
                                }
                            }
                        }
                    }
                } catch (_: SessionBackpressure) {
                    val keyframeControl = synchronized(lock) {
                        if (token != channelGeneration) return
                        waitingForCapacity = capacityAtSend == capacityRevision
                        when {
                            message.kind == ScreenMirroringMessage.KIND_FRAME ->
                                current?.control?.takeIf { sendWindow.reject(message.number(1), message.number(2)) }
                            message.kind == ScreenMirroringMessage.KIND_AUDIO_PACKET -> null
                            isTerminal -> { terminal = message; null }
                            else -> {
                                if (message.kind == ScreenMirroringMessage.KIND_AUDIO_STATE &&
                                    message.flag(1) && current?.audioEnded != false
                                ) return@synchronized null
                                if (message.kind != ScreenMirroringMessage.KIND_CODEC_CONFIG ||
                                    current?.codecGeneration == message.number(1) &&
                                    current?.let { canForward(it, activeChannel.maintenance) } == true
                                ) {
                                    if (outgoingControl.size == 8) outgoingControl.removeLast()
                                    outgoingControl.addFirst(message)
                                }
                                null
                            }
                        }
                    }
                    keyframeControl?.requestKeyframe()
                    return
                } finally {
                    synchronized(lock) { if (token == channelGeneration) sendingMedia = false }
                }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            failed = true
            scope.launch {
                if (synchronized(lock) { token == channelGeneration }) {
                    stop(reason = STOP_DISCONNECTED, message = "Screen mirroring send failed.", notify = false)
                }
            }
        } finally {
            val repump = synchronized(lock) {
                if (token != channelGeneration) false
                else {
                    sendJob = null
                    !failed && !waitingForCapacity && activeChannel.maintenance?.active != true && hasPendingSend(activeChannel)
                }
            }
            if (repump) pump()
        }
    }

    private val ChannelDescriptor.supportsMirroring: Boolean
        get() = maximumDataBytes == SessionProfile.LAN_TRANSFER_512.maximumPlaintext

    companion object {
        const val START_TIMEOUT_MS = 5000L
        private const val AUDIO_PACKET_US = 20_000L

        const val STOP_USER = 0L
        const val STOP_DISCONNECTED = 1L
        const val STOP_BUSY = 2L
        const val STOP_ENCODER_FAILURE = 3L
        const val STOP_DECODER_FAILURE = 4L
        const val STOP_TIMEOUT = 5L
        const val STOP_WINDOW_CLOSED = 6L
        const val STOP_SLEEP_OR_QUIT = 7L
        const val STOP_PROTOCOL_ERROR = 8L
    }
}

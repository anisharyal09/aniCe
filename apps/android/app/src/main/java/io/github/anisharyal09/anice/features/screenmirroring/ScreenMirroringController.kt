// SPDX-License-Identifier: GPL-3.0-or-later
// Owns one user-authorized Android-to-Mac screen mirroring session with bounded in-flight video and IDR recovery.
package io.github.anisharyal09.anice.features.screenmirroring

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.anisharyal09.anice.infrastructure.connections.ChannelDescriptor
import io.github.anisharyal09.anice.infrastructure.connections.ChannelMaintenance
import io.github.anisharyal09.anice.infrastructure.connections.DataHandling
import io.github.anisharyal09.anice.infrastructure.connections.FeatureHandler
import io.github.anisharyal09.anice.infrastructure.connections.SecuredChannel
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
) {
    @Volatile var ready = false
    var captureStarted = false
    var serviceOwner: Any? = null
    var control: ScreenMirroringCaptureControl? = null
    var maintenanceActive = false
    var maintenanceTotal = maintenanceAtStart
    var codecGeneration = 0L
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
) : FeatureHandler {
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val sendScope = CoroutineScope(SupervisorJob() + sendDispatcher)
    private val lock = Any()

    @Volatile private var channel: SecuredChannel? = null
    @Volatile private var current: ScreenMirroringRequest? = null
    private var stoppingService: ScreenMirroringRequest? = null
    private var consentRequest: ScreenMirroringConsentRequest? = null

    private val sendWindow = ScreenMirroringSendWindow()
    private val outgoingControl = ArrayDeque<ScreenMirroringMessage>()
    private var terminal: ScreenMirroringMessage? = null
    private var waitingForCapacity = false
    private var capacityRevision = 0L
    private var sendJob: Job? = null
    private var sendingFrame = false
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

    val busy get() = active || stopping
    val canStart get() = peer != null && macSupported && !busy && !consentPending && pendingInvite == null &&
        !projectionConflict() && channel?.maintenance?.active != true &&
        channel?.descriptor?.supportsMirroring == true
    val canAcceptInvite get() = pendingInvite != null && macSupported && !busy && !consentPending &&
        !projectionConflict() && channel?.maintenance?.active != true

    /** Mutual exclusion hook for PhoneAudioController (`FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION`). */
    internal var projectionConflict: () -> Boolean = { false }
    internal var onLanRequired: () -> Unit = {}
    internal var startService: (ScreenMirroringRequest, ScreenMirroringGrant) -> Unit = { _, _ ->
        throw IllegalStateException("Screen mirroring service is unavailable")
    }
    internal var stopService: (ScreenMirroringRequest) -> Unit = {}
    internal var serviceOwnershipChanged: (ScreenMirroringRequest, Any, Boolean) -> Unit = { _, _, _ -> }
    internal var activeChanged: (Boolean) -> Unit = {}

    /** Local action entry point; binds a single-use consent request to the current channel and stream ID. */
    internal fun requestConsent(): String? {
        if (pendingInvite != null) return null
        return requestConsent(java.util.UUID.randomUUID().toString(), peerMaxLongEdge, peerMaxFps)
    }

    private fun requestConsent(
        streamId: String,
        maxLongEdge: Int,
        maxFps: Int,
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
        )
        consentRequest = attempt
        consentPending = true
        pendingInvite = null
        return attempt.id
    }

    internal fun acceptInvite(): String? {
        val invite = pendingInvite ?: return null
        if (channel?.descriptor != invite.descriptor) {
            pendingInvite = null
            return null
        }
        return requestConsent(invite.streamId, invite.maxLongEdge, invite.maxFps)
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
        begin(authorization, attempt.streamId, attempt.maxLongEdge, attempt.maxFps)
    }

    internal fun cancelConsent(id: String?, message: String = "Screen capture consent was cancelled.") {
        if (id == null || !consentIsCurrent(id)) return
        stop(message = message)
    }

    private fun begin(
        authorization: ScreenMirroringGrant,
        streamId: String,
        maxLongEdge: Int,
        maxFps: Int,
    ) {
        try {
            val activeChannel = channel ?: return
            val request = ScreenMirroringRequest(
                id = streamId,
                descriptor = activeChannel.descriptor,
                startedAt = now(),
                maintenanceAtStart = activeChannel.maintenance?.elapsedMillis ?: 0L,
                requestedMaxLongEdge = minOf(maxLongEdge, peerMaxLongEdge)
                    .coerceIn(320, ScreenMirroringProfile.DEFAULT_MAX_LONG_EDGE),
                requestedMaxFps = minOf(maxFps, peerMaxFps)
                    .coerceIn(15, ScreenMirroringProfile.DEFAULT_FPS),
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
            sendingFrame = false
            finalDropCount = sendWindow.droppedFrames
            sendWindow.clear()
            outgoingControl.clear()
            terminal = null
        }
        staleSend?.cancel()
        droppedFrames = finalDropCount
        active = false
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
            ScreenMirroringMessage.KIND_FEEDBACK -> {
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
                    sendWindow.acknowledge(generation, ackSequence)
                    if ((flags and ScreenMirroringMessage.FEEDBACK_FLAG_REQUEST_IDR) != 0L) {
                        sendWindow.requestKeyframe()
                        needIdr = true
                    }
                    if ((flags and ScreenMirroringMessage.FEEDBACK_FLAG_CONGESTED) != 0L) {
                        needFallback = true
                    }
                }
                if (needFallback) request.control?.switchToFallbackProfile()
                if (needIdr) request.control?.requestKeyframe()
                pump()
                DataHandling.HANDLED
            }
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
            sendWindow.reset(generation)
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

    internal fun onEncodedFrame(request: ScreenMirroringRequest, frame: ScreenMirroringEncodedFrame) {
        val control: ScreenMirroringCaptureControl?
        val tooLarge: Boolean
        val needIdr = synchronized(lock) {
            if (current !== request || !request.ready || frame.generation != request.codecGeneration ||
                !canForward(request, channel?.maintenance)
            ) return
            control = request.control
            tooLarge = frame.payload.size + ScreenMirroringSendWindow.FRAME_ENVELOPE_BUDGET > peerMaxFrameBytes
            sendWindow.offer(frame, oversized = tooLarge)
        }
        if (needIdr) control?.requestKeyframe()
        if (tooLarge && frame.isKeyframe) control?.switchToFallbackProfile()
        pump()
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
        droppedFrames = synchronized(lock) { sendWindow.droppedFrames }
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
        val staleFrameSend = synchronized(lock) {
            val completed = !maintenanceActive && total > request.maintenanceTotal
            if (maintenanceActive == request.maintenanceActive && !completed) return
            request.maintenanceActive = maintenanceActive
            request.maintenanceTotal = total
            sendWindow.clear()
            outgoingControl.removeAll { it.kind == ScreenMirroringMessage.KIND_CODEC_CONFIG }
            if (!maintenanceActive) {
                capacityRevision++
                waitingForCapacity = false
            }
            if (sendingFrame) sendJob else null
        }
        // Session admission remains cancellable until the record is sealed.
        staleFrameSend?.cancel()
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

    private fun hasPendingSend(channel: SecuredChannel) = terminal != null || outgoingControl.isNotEmpty() ||
        (current?.let { it.ready && canForward(it, channel.maintenance) } == true && sendWindow.canSendNext())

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
                val message = synchronized(lock) {
                    if (token != channelGeneration || activeChannel.maintenance?.active == true) return
                    capacityAtSend = capacityRevision
                    val control = terminal?.also { isTerminal = true; terminal = null } ?: outgoingControl.removeFirstOrNull()
                    if (control != null) return@synchronized control
                    val request = current ?: return
                    if (!request.ready || !canForward(request, activeChannel.maintenance)) return
                    val (frame, flags) = sendWindow.takeNextToSend() ?: return
                    sendingFrame = true
                    ScreenMirroringMessage.frame(request.id, frame.generation, frame.sequence, frame.ptsUs, flags, frame.payload)
                }
                try {
                    currentCoroutineContext().ensureActive()
                    activeChannel.sendData(message.encode())
                } catch (_: SessionBackpressure) {
                    val keyframeControl = synchronized(lock) {
                        if (token != channelGeneration) return
                        waitingForCapacity = capacityAtSend == capacityRevision
                        when {
                            sendingFrame -> current?.control?.takeIf { sendWindow.reject(message.number(1), message.number(2)) }
                            isTerminal -> { terminal = message; null }
                            else -> {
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
                    synchronized(lock) { if (token == channelGeneration) sendingFrame = false }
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

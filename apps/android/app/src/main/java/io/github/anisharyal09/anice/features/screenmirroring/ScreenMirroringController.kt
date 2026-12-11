// SPDX-License-Identifier: GPL-3.0-or-later
// Owns one user-authorized Android-to-Mac screen mirroring session with bounded in-flight video and IDR recovery.
package io.github.anisharyal09.anice.features.screenmirroring

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.anisharyal09.anice.infrastructure.connections.ChannelDescriptor
import io.github.anisharyal09.anice.infrastructure.connections.DataHandling
import io.github.anisharyal09.anice.infrastructure.connections.FeatureHandler
import io.github.anisharyal09.anice.infrastructure.connections.SecuredChannel
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.session.SessionBackpressure
import io.github.anisharyal09.anice.infrastructure.session.SessionException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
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
    var codecGeneration = 0L
    var width = 0
    var height = 0
    var fps = requestedMaxFps
    var rotation = 0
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
    private val sameDispatcher = dispatcher === sendDispatcher
    private val lock = Any()

    @Volatile private var channel: SecuredChannel? = null
    @Volatile private var current: ScreenMirroringRequest? = null
    private var stoppingService: ScreenMirroringRequest? = null
    private var consentRequest: ScreenMirroringConsentRequest? = null

    private val sendWindow = ScreenMirroringSendWindow()
    private val outgoingControl = ArrayDeque<ScreenMirroringMessage>()
    private var terminal: ScreenMirroringMessage? = null
    private var sending = false
    private var waitingForCapacity = false
    private var capacityRevision = 0L
    private var sendJob: Job? = null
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

    val busy get() = active || stopping
    val canStart get() = peer != null && macSupported && !busy && !consentPending &&
        !projectionConflict() && channel?.maintenance?.active != true &&
        (channel?.descriptor?.maximumDataBytes ?: 0) >= ScreenMirroringMessage.MAX_FRAME_RECORD_BYTES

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
    internal fun requestConsent(
        streamId: String = java.util.UUID.randomUUID().toString(),
        maxLongEdge: Int = peerMaxLongEdge,
        maxFps: Int = peerMaxFps,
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
        pendingInvite = null
        if (channel?.descriptor == invite.descriptor) {
            sendControl(ScreenMirroringMessage.stop(invite.streamId, STOP_USER))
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
        begin(authorization, attempt.streamId, attempt.maxLongEdge, attempt.maxFps)
    }

    internal fun cancelConsent(id: String?, message: String = "Screen capture consent was cancelled.") {
        if (consentRequest?.id != id || id == null) return
        val attempt = consentRequest
        consentRequest = null
        consentPending = false
        if (!active) status = message
        if (attempt != null && channel?.descriptor == attempt.descriptor) {
            sendControl(ScreenMirroringMessage.stop(attempt.streamId, STOP_USER))
        }
    }

    internal fun begin(
        authorization: ScreenMirroringGrant,
        streamId: String = java.util.UUID.randomUUID().toString(),
        maxLongEdge: Int = peerMaxLongEdge,
        maxFps: Int = peerMaxFps,
    ) {
        try {
            if (!authorization.unused || !admitStart()) return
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
                sendWindow.clear()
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
                failed(request, 4L, "Screen mirroring service was blocked.", notify = false)
                return
            } catch (_: IllegalStateException) {
                failed(request, 4L, "Open aniCe on the phone, then retry.", notify = false)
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
        if (activeChannel.descriptor.maximumDataBytes < ScreenMirroringMessage.MAX_FRAME_RECORD_BYTES) {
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
        val wasActive = active
        synchronized(lock) {
            request = current
            channelGeneration += 1
            current = null
            staleSend = sendJob
            sendJob = null
            sending = false
            sendWindow.clear()
            outgoingControl.clear()
            terminal = null
        }
        staleSend?.cancel()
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

        if (notify && request != null && channel?.descriptor == request.descriptor) {
            synchronized(lock) {
                terminal = ScreenMirroringMessage.stop(request.id, reason.coerceIn(0L, ScreenMirroringMessage.MAX_STOP_REASON))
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
        status = if (descriptor.maximumDataBytes >= ScreenMirroringMessage.MAX_FRAME_RECORD_BYTES) {
            "Waiting for Mac screen mirroring capability…"
        } else {
            "Update aniCe on your Mac for screen mirroring support."
        }
        if (descriptor.maximumDataBytes >= ScreenMirroringMessage.MAX_FRAME_RECORD_BYTES) {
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
        if (channel?.descriptor != descriptor) return DataHandling.UNRECOGNIZED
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
                peerMaxFrameBytes = message.number(2).toInt()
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
                if (!macSupported || busy || consentPending || projectionConflict()) {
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
                if (request.ready || message.text(0) != request.id) return DataHandling.DISCARDED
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
                    if (generation == request.codecGeneration) {
                        sendWindow.acknowledge(generation, ackSequence)
                        if ((flags and ScreenMirroringMessage.FEEDBACK_FLAG_REQUEST_IDR) != 0L) {
                            sendWindow.requestKeyframe()
                            needIdr = true
                        }
                        if ((flags and ScreenMirroringMessage.FEEDBACK_FLAG_CONGESTED) != 0L) {
                            needFallback = true
                        }
                    }
                }
                if (needFallback) request.control?.switchToFallbackProfile()
                if (needIdr) request.control?.requestKeyframe()
                pump()
                DataHandling.HANDLED
            }
            ScreenMirroringMessage.KIND_STOP -> {
                val streamId = message.text(0)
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
        request.control = control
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
        if (current !== request) return
        synchronized(lock) {
            request.codecGeneration = generation
            request.width = profile.width
            request.height = profile.height
            request.fps = profile.fps
            request.rotation = profile.rotation
            sendWindow.reset(generation)
        }
        sendControl(
            ScreenMirroringMessage.codecConfig(
                streamId = request.id,
                generation = generation,
                width = profile.width.toLong(),
                height = profile.height.toLong(),
                rotation = profile.rotation.toLong(),
                sps = params.sps,
                pps = params.pps,
            ),
        )
    }

    internal fun onEncodedFrame(request: ScreenMirroringRequest, frame: ScreenMirroringEncodedFrame) {
        if (current !== request || !request.ready || request.maintenanceActive) return
        val needIdr: Boolean
        val dropped: Long
        synchronized(lock) {
            if (current !== request || frame.generation != request.codecGeneration) return
            needIdr = sendWindow.offer(frame)
            dropped = sendWindow.droppedFrames
        }
        if (needIdr) request.control?.requestKeyframe()
        if (dropped != droppedFrames) {
            scope.launch { if (current === request) droppedFrames = dropped }
        }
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
        if (!request.ready) {
            val excluded = maxOf(0L, (channel?.maintenance?.elapsedMillis ?: 0L) - request.maintenanceAtStart)
            if (now() - request.startedAt - excluded >= START_TIMEOUT_MS) {
                stop(reason = STOP_TIMEOUT, message = "Your Mac did not respond in time.")
            }
        }
    }

    private fun reflectMaintenance() {
        val request = current ?: return
        val maintenanceActive = channel?.maintenance?.active == true
        if (maintenanceActive == request.maintenanceActive) return
        request.maintenanceActive = maintenanceActive
        if (maintenanceActive) {
            state = 4L
            status = "Renewing secure LAN…"
            synchronized(lock) { sendWindow.clear() }
            request.control?.pauseForwarding()
        } else {
            if (request.control?.available != true) {
                stop(reason = STOP_USER, message = "Screen capture permission ended during LAN renewal.")
                return
            }
            state = if (request.ready) 2L else 1L
            status = if (request.ready) "Mirroring this phone’s screen to your Mac." else "Preparing to mirror this phone’s screen…"
            request.control?.resumeForwarding()
            pump()
        }
    }

    private fun sendControl(message: ScreenMirroringMessage) {
        synchronized(lock) {
            outgoingControl.addLast(message)
        }
        pump()
    }

    private fun pump() {
        val activeChannel: SecuredChannel
        val gen: Int
        synchronized(lock) {
            if (sending || waitingForCapacity) return
            activeChannel = channel ?: return
            val hasWork = outgoingControl.isNotEmpty() || terminal != null || sendWindow.canSendNext()
            if (!hasWork) return
            sending = true
            gen = channelGeneration
        }
        val start = if (sameDispatcher) CoroutineStart.UNDISPATCHED else CoroutineStart.DEFAULT
        sendJob = sendScope.launch(start = start) {
            try {
                while (true) {
                    val nextBytes: ByteArray? = synchronized(lock) {
                        if (channel !== activeChannel || channelGeneration != gen) return@synchronized null
                        val control = outgoingControl.removeFirstOrNull()
                        if (control != null) {
                            control.encode()
                        } else {
                            val term = terminal
                            if (term != null) {
                                terminal = null
                                term.encode()
                            } else {
                                val req = current
                                if (req != null && req.ready && !req.maintenanceActive) {
                                    sendWindow.takeNextToSend()?.let { (frame, flags) ->
                                        ScreenMirroringMessage.frame(
                                            streamId = req.id,
                                            generation = frame.generation,
                                            sequence = frame.sequence,
                                            ptsUs = frame.ptsUs,
                                            flags = flags,
                                            payload = frame.payload,
                                        ).encode()
                                    }
                                } else {
                                    null
                                }
                            }
                        }
                    }
                    if (nextBytes == null) break
                    try {
                        activeChannel.sendData(nextBytes)
                    } catch (_: SessionBackpressure) {
                        synchronized(lock) {
                            waitingForCapacity = true
                        }
                        break
                    }
                }
            } catch (_: CancellationException) {
                throw CancellationException()
            } catch (_: Exception) {
                scope.launch {
                    if (channel === activeChannel && current != null) {
                        stop(reason = STOP_DISCONNECTED, message = "Screen mirroring send failed.", notify = false)
                    }
                }
            } finally {
                val shouldRepump = synchronized(lock) {
                    sending = false
                    !waitingForCapacity && channel === activeChannel && channelGeneration == gen &&
                        (outgoingControl.isNotEmpty() || terminal != null || sendWindow.canSendNext())
                }
                if (shouldRepump) pump()
            }
        }
    }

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

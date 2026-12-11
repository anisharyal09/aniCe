// SPDX-License-Identifier: GPL-3.0-or-later
// Owns one user-authorized phone-to-Mac capture operation with a bounded current-audio window.
package io.github.anisharyal09.anice.features.audiosharing

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.anisharyal09.anice.infrastructure.connections.ChannelDescriptor
import io.github.anisharyal09.anice.infrastructure.connections.ChannelMaintenance
import io.github.anisharyal09.anice.infrastructure.connections.DataHandling
import io.github.anisharyal09.anice.infrastructure.connections.FeatureHandler
import io.github.anisharyal09.anice.infrastructure.connections.SecuredChannel
import io.github.anisharyal09.anice.infrastructure.connections.displayName
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.session.Cbor
import io.github.anisharyal09.anice.infrastructure.session.SessionBackpressure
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

/** The activity's single-use projection grant. No owner retains it after the service handoff. */
internal class PhoneAudioGrant(val resultCode: Int, intent: Any) {
    private var projection: Any? = intent
    @Synchronized fun consume(): Any? = projection.also { projection = null }
    @Synchronized fun discard() { projection = null }
    val unused: Boolean @Synchronized get() = projection != null
}

private data class PhoneAudioConsentRequest(val id: String, val descriptor: ChannelDescriptor, val generation: Int)

/** Exposes a prepared native capture to the owner without granting it permission or projection ownership. */
internal interface PhoneAudioCaptureControl {
    fun start()
    fun close()
    val available: Boolean get() = true
}

internal data class PhoneAudioPacket(val sequence: Long, val pcm: ByteArray, val capturedAtNanos: Long? = null)

/** Holds the newest unsent PCM; the sender can own one additional packet. */
internal class PhoneAudioSendWindow {
    private val packets = ArrayDeque<PhoneAudioPacket>()
    private var capacity = FOREGROUND_CAPACITY
    var dropped = 0L
        private set

    fun offer(packet: PhoneAudioPacket) {
        packets.addLast(packet)
        trim()
    }

    fun foregroundChanged(foreground: Boolean): Long {
        capacity = if (foreground) FOREGROUND_CAPACITY else BACKGROUND_CAPACITY
        val before = dropped
        trim()
        return dropped - before
    }

    private fun trim() {
        while (packets.size > capacity) {
            packets.removeFirst()
            dropped++
        }
    }

    fun take(): PhoneAudioPacket? = packets.removeFirstOrNull()

    fun clear() = packets.clear()

    val size get() = packets.size

    private companion object {
        const val FOREGROUND_CAPACITY = 3
        const val BACKGROUND_CAPACITY = 6
    }
}

internal class PhoneAudioRequest(
    val id: String,
    val descriptor: ChannelDescriptor,
    val startedAt: Long,
    val maintenanceAtStart: Long,
    val diagnostics: PhoneAudioDiagnostics? = null,
) {
    @Volatile var ready = false
    var captureStarted = false
    var capturePrepared = false
    var serviceOwner: Any? = null
    var control: PhoneAudioCaptureControl? = null
    var maintenanceActive = false
    var maintenanceTotal = maintenanceAtStart
    var lastCapturedSequence = 0L
    var droppedPackets = 0L
}

class PhoneAudioController internal constructor(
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
    @Volatile private var channel: SecuredChannel? = null
    @Volatile private var current: PhoneAudioRequest? = null
    private var stoppingService: PhoneAudioRequest? = null
    private var consentRequest: PhoneAudioConsentRequest? = null
    private val window = PhoneAudioSendWindow()
    private val lock = Any()
    private val outgoing = ArrayDeque<PhoneAudioMessage>()
    private var terminal: PhoneAudioMessage? = null
    private var sending = false
    private var inFlightKind: Long? = null
    private var waitingForCapacity = false
    private var capacityRevision = 0L
    private var queueWakeAt: Long? = null
    private var uiSyncScheduled = false
    private var sendJob: Job? = null
    private var tickJob: Job? = null
    private var generation = 0
    private var diagnosticRun = 0L
    internal var diagnosticsEnabled = false
    internal var diagnosticNanoTime: () -> Long = System::nanoTime
    internal var diagnosticSink: (PhoneAudioDiagnosticReport) -> Unit = {}
    internal var diagnosticActivity: () -> Triple<Boolean?, Boolean?, Boolean?> = { Triple(null, null, null) }

    var state by mutableStateOf(0L)
        private set
    var status by mutableStateOf("Connect your trusted Mac over LAN, then allow phone audio on the Mac.")
        private set
    var peer by mutableStateOf<DeviceIdentity?>(null)
        private set
    var macReceiving by mutableStateOf(false)
        private set
    var active by mutableStateOf(false)
        private set
    var callActive by mutableStateOf(false)
        private set
    var droppedPackets by mutableStateOf(0L)
        private set
    var consentPending by mutableStateOf(false)
        private set
    var stopping by mutableStateOf(false)
        private set
    var controlPending by mutableStateOf(false)
        private set
    val busy get() = active || stopping
    internal val projectionBusy get() = projectionConflict()
    val canStart get() = peer != null && macReceiving && !busy && !consentPending &&
        !controlPending && !forwardActive() && !projectionBusy && channel?.maintenance?.active != true

    internal var forwardActive: () -> Boolean = { false }
    internal var projectionConflict: () -> Boolean = { false }
    internal var onLanRequired: () -> Unit = {}
    internal var startService: (PhoneAudioRequest, PhoneAudioGrant) -> Unit = { _, _ ->
        throw IllegalStateException("Phone audio service is unavailable")
    }
    internal var stopService: (PhoneAudioRequest) -> Unit = {}
    internal var serviceOwnershipChanged: (PhoneAudioRequest, Any, Boolean) -> Unit = { _, _, _ -> }

    /** The native prompt is bound to the channel selected by this local action, not a later connection. */
    internal fun requestConsent(): String? {
        if (consentPending || !admitStart()) return null
        val descriptor = channel?.descriptor ?: return null
        val attempt = PhoneAudioConsentRequest(java.util.UUID.randomUUID().toString(), descriptor, generation)
        consentRequest = attempt
        consentPending = true
        return attempt.id
    }

    internal fun consentIsCurrent(id: String?): Boolean {
        val attempt = consentRequest ?: return false
        return attempt.id == id && attempt.generation == generation && channel?.descriptor == attempt.descriptor
    }

    internal fun completeConsent(id: String?, authorization: PhoneAudioGrant) {
        if (!consentIsCurrent(id)) {
            authorization.discard()
            return
        }
        consentRequest = null
        consentPending = false
        begin(authorization)
    }

    /** Internal local-action entry point; no DATA handler or persisted preference can supply a grant. */
    internal fun begin(authorization: PhoneAudioGrant) {
        try {
            if (!authorization.unused || !admitStart()) return
            val channel = channel ?: return
            val request = PhoneAudioRequest(java.util.UUID.randomUUID().toString(), channel.descriptor,
                now(), channel.maintenance?.elapsedMillis ?: 0,
                if (diagnosticsEnabled) PhoneAudioDiagnostics(++diagnosticRun, diagnosticNanoTime) else null)
            synchronized(lock) { current = request }
            active = true
            callActive = false
            state = 1
            droppedPackets = 0
            status = "Preparing to send this phone's audio…"
            startTicks()
            try { startService(request, authorization) }
            catch (_: SecurityException) { failed(request, 4, "Phone audio background service was blocked.", notify = false); return }
            catch (_: IllegalStateException) { failed(request, 4, "Open aniCe on the phone, then retry.", notify = false); return }
            if (current === request) sendControl(AudioSharingMessage.start(request.id))
        } finally { authorization.discard() }
    }

    private fun admitStart(): Boolean {
        if (current != null) return false
        if (stopping || controlPending) { status = "Finishing the previous phone audio operation…"; return false }
        if (channel == null) {
            onLanRequired()
            status = "Connect your trusted Mac over LAN first."
            return false
        }
        if (!macReceiving) { status = "Allow phone audio on your Mac first."; return false }
        if (forwardActive()) { status = "Stop listening to this Mac before sending phone audio."; return false }
        if (projectionBusy) { status = "Stop screen mirroring before sending phone audio."; return false }
        if (channel?.maintenance?.active == true) { status = "Wait for secure LAN renewal, then retry."; return false }
        return true
    }

    fun stop(reason: Long = 0, message: String = "Phone audio stopped.", notify: Boolean = true) {
        val request: PhoneAudioRequest?
        val staleSend: Job?
        synchronized(lock) {
            request = current
            generation += 1
            current = null
            staleSend = sendJob
            sendJob = null
            sending = false
            inFlightKind = null
            queueWakeAt = null
            window.clear()
            outgoing.clear()
            terminal = null
        }
        staleSend?.cancel()
        active = false
        callActive = false
        consentRequest = null
        consentPending = false
        tickJob?.cancel(); tickJob = null
        state = 0
        status = message
        if (request != null) {
            val owner = request.serviceOwner
            if (owner != null) { stoppingService = request; stopping = true }
            try { request.control?.close() }
            catch (_: Exception) { status = "Phone audio ended, but native cleanup failed." }
            finally {
                try { if (owner != null) serviceOwnershipChanged(request, owner, false) }
                finally { try { stopService(request) } catch (_: Exception) {} }
            }
        }
        if (notify && request != null && channel?.descriptor == request.descriptor) {
            synchronized(lock) {
                terminal = reverse(AudioSharingMessage(4, listOf(Cbor.Text(request.id), Cbor.Integer(reason))))
            }
            pump()
        }
        if (request != null) reportDiagnostics(request, terminal = true)
        reflectControlPending()
    }

    internal fun capturePermissionDenied(id: String?) = cancelConsent(id, "Audio capture permission is required.")
    internal fun captureConsentDenied(id: String?) = cancelConsent(id, "Screen capture consent was cancelled.")
    private fun cancelConsent(id: String?, message: String) {
        if (consentRequest?.id != id || id == null) return
        consentRequest = null
        consentPending = false
        if (!active) status = message
    }

    override fun available(channel: SecuredChannel) {
        val descriptor = channel.descriptor
        if (descriptor.transport != "lan" || descriptor.peer.platform != "macos") return
        if (this.channel?.descriptor == descriptor) return
        this.channel?.let { retired(it.descriptor) }
        synchronized(lock) {
            this.channel = channel
            window.clear()
            outgoing.clear()
            terminal = null
            waitingForCapacity = false
            queueWakeAt = null
        }
        peer = descriptor.peer
        macReceiving = false
        state = 0
        status = "Waiting for this Mac to allow phone audio."
        reflectControlPending()
    }

    override fun retired(descriptor: ChannelDescriptor) {
        if (channel?.descriptor != descriptor) return
        stop(reason = 3, message = "LAN ended. Start phone audio again after reconnecting.", notify = false)
        synchronized(lock) {
            channel = null
            window.clear()
            outgoing.clear()
            terminal = null
            waitingForCapacity = false
            queueWakeAt = null
        }
        peer = null
        macReceiving = false
        reflectControlPending()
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
            PhoneAudioMessage.decode(bytes) ?: return DataHandling.UNRECOGNIZED
        } catch (_: AudioSharingWireException) {
            stop(reason = 5, message = "Invalid phone audio message.")
            return DataHandling.DISCARDED
        } catch (_: io.github.anisharyal09.anice.infrastructure.session.SessionException) {
            stop(reason = 5, message = "Invalid phone audio message.")
            return DataHandling.DISCARDED
        }
        return when (message.kind) {
            0L -> {
                macReceiving = message.flag(4)
                if (!macReceiving) {
                    consentRequest = null
                    consentPending = false
                }
                if (!macReceiving && current != null) stop(message = "Phone audio was disabled on the Mac.", notify = false)
                else if (current == null) status = if (macReceiving) "Ready to send this phone's audio to the Mac."
                    else "Allow phone audio on your Mac first."
                DataHandling.HANDLED
            }
            2L -> {
                val request = current ?: return DataHandling.DISCARDED
                if (request.ready || message.text(0) != request.id) return DataHandling.DISCARDED
                receiveResult(request, message.number(1))
                DataHandling.HANDLED
            }
            4L -> {
                val request = current
                if (request != null && message.text(0) == request.id) {
                    stop(reason = message.number(1), message = "Phone audio ended on the Mac.", notify = false)
                    DataHandling.HANDLED
                } else DataHandling.DISCARDED
            }
            else -> DataHandling.DISCARDED
        }
    }

    internal fun request(id: String, instance: String): PhoneAudioRequest? =
        current?.takeIf { it.id == id && it.descriptor.instance == instance }

    internal fun serviceAttached(request: PhoneAudioRequest, owner: Any, control: PhoneAudioCaptureControl): Boolean {
        val excluded = maxOf(0, (channel?.maintenance?.elapsedMillis ?: 0) - request.maintenanceAtStart)
        if (current !== request || request.control != null ||
            now() - request.startedAt - excluded >= 5000) return false
        request.serviceOwner = owner
        request.control = control
        serviceOwnershipChanged(request, owner, true)
        startCaptureIfReady(request)
        return true
    }

    internal fun serviceDestroyed(request: PhoneAudioRequest, owner: Any) {
        serviceOwnershipChanged(request, owner, false)
        if (stoppingService === request && request.serviceOwner === owner) {
            stoppingService = null
            stopping = false
        }
        if (current === request && request.serviceOwner === owner) {
            request.serviceOwner = null
            stop(reason = 7, message = "Phone audio service ended.")
        }
    }

    internal fun foregroundChanged(foreground: Boolean) {
        val trimmed = synchronized(lock) {
            val dropped = window.foregroundChanged(foreground)
            current?.let {
                it.droppedPackets += dropped
                it.diagnostics?.queued(window.size, dropped)
            }
            dropped
        }
        if (trimmed > 0) syncPresentation()
    }

    /** Called from the capture worker; never blocks on LAN or Main UI rendering. */
    internal fun capturePacket(request: PhoneAudioRequest, sequence: Long, pcm: ByteArray) {
        val droppedNow = synchronized(lock) {
            if (current !== request || !request.ready || pcm.size != AudioSharingMessage.PCM_BYTES) return
            if (sequence <= request.lastCapturedSequence) return
            request.lastCapturedSequence = sequence
            val capturedAt = request.diagnostics?.captured()
            val before = request.droppedPackets
            if (!canForwardAudio(request, channel?.maintenance)) {
                request.droppedPackets += 1
                request.diagnostics?.maintenanceDiscarded(1)
            } else {
                val droppedBefore = window.dropped
                window.offer(PhoneAudioPacket(sequence, pcm, capturedAt))
                request.droppedPackets += window.dropped - droppedBefore
                request.diagnostics?.queued(window.size, window.dropped - droppedBefore)
                if (!sending && queueWakeAt == null) queueWakeAt = capturedAt
            }
            request.droppedPackets != before
        }
        if (droppedNow) syncPresentation()
        pump()
    }

    internal fun callActiveChanged(request: PhoneAudioRequest, activeCall: Boolean) {
        if (current !== request || callActive == activeCall) return
        callActive = activeCall
        if (request.capturePrepared && !request.maintenanceActive) {
            status = sendingStatus(request)
        }
    }

    private fun sendingStatus(request: PhoneAudioRequest): String =
        if (callActive) "Phone or voice call active — Android excludes call audio while sharing."
        else "Sending this phone's audio to ${request.descriptor.peer.displayName}."

    internal fun captureStopped(request: PhoneAudioRequest, cause: PhoneAudioStopCause) {
        if (current !== request) return
        when (cause) {
            PhoneAudioStopCause.LOCAL -> stop(reason = 0, message = "Phone audio capture ended.")
            PhoneAudioStopCause.REVOKED ->
                stop(reason = 0, message = "Screen capture consent ended. Start again to send audio.")
            PhoneAudioStopCause.FAILURE -> stop(reason = 6, message = "Phone audio capture failed.")
        }
    }

    internal fun captureFailed(request: PhoneAudioRequest, message: String) {
        if (current !== request) return
        failed(request, if (request.ready) 6 else 4, message)
    }

    fun invalidate() {
        stop(reason = 7, message = "Device trust or local identity changed.", notify = false)
        synchronized(lock) {
            channel = null
            window.clear()
            outgoing.clear()
            terminal = null
            waitingForCapacity = false
            queueWakeAt = null
        }
        peer = null
        macReceiving = false
        reflectControlPending()
    }

    override suspend fun drain(descriptor: ChannelDescriptor) {
        if (channel?.descriptor == descriptor) stop(reason = 3, message = "Mac closed LAN.", notify = false)
    }

    private fun receiveResult(request: PhoneAudioRequest, result: Long) {
        if (current !== request) return
        if (request.ready) return
        val excluded = maxOf(0, (channel?.maintenance?.elapsedMillis ?: 0) - request.maintenanceAtStart)
        if (now() - request.startedAt - excluded >= 5000) {
            failed(request, 9, "The Mac did not accept phone audio in time.")
            return
        }
        if (result != 0L) {
            stop(reason = stopReasonForResult(result), message = resultMessage(result), notify = false)
            return
        }
        request.ready = true
        startCaptureIfReady(request)
    }

    private fun startCaptureIfReady(request: PhoneAudioRequest) {
        val control = request.control ?: return
        if (current !== request || !request.ready || request.captureStarted) return
        try {
            check(control.available)
            request.captureStarted = true
            control.start()
            if (current === request && !request.capturePrepared) {
                state = if (channel?.maintenance?.active == true) 4 else 1
                status = if (state == 4L) "Renewing secure LAN…" else "Starting phone audio capture…"
            }
        } catch (_: Exception) { failed(request, 6, "Phone audio capture could not start.") }
    }

    internal fun capturePrepared(request: PhoneAudioRequest) {
        if (current !== request || !request.ready || !request.captureStarted) return
        val excluded = maxOf(0, (channel?.maintenance?.elapsedMillis ?: 0) - request.maintenanceAtStart)
        if (now() - request.startedAt - excluded >= 5000) {
            failed(request, 9, "Phone audio capture preparation timed out.")
            return
        }
        request.capturePrepared = true
        state = if (channel?.maintenance?.active == true) 4 else 2
        status = if (state == 4L) "Renewing secure LAN…" else sendingStatus(request)
    }

    private fun failed(request: PhoneAudioRequest, result: Long, message: String, notify: Boolean = true) {
        if (current !== request) return
        stop(reason = stopReasonForResult(result), message = message, notify = notify)
    }

    private fun stopReasonForResult(result: Long): Long = when (result) {
        1L -> 0L
        4L, 9L -> 7L
        else -> 6L
    }

    private fun reflectMaintenance() {
        val request = current ?: return
        val active = channel?.maintenance?.active == true
        val total = channel?.maintenance?.elapsedMillis ?: 0
        val completed = !active && total > request.maintenanceTotal
        if (active == request.maintenanceActive && !completed) return
        if (!active && request.captureStarted && request.control?.available != true) {
            failed(request, 6, "Phone audio capture ended during LAN renewal.")
            return
        }
        val currentSendJob: Job?
        val currentInFlight: Long?
        synchronized(lock) {
            request.maintenanceActive = active
            request.maintenanceTotal = total
            request.droppedPackets += window.size
            request.diagnostics?.maintenanceDiscarded(window.size)
            window.clear()
            queueWakeAt = null
            droppedPackets = request.droppedPackets
            currentInFlight = inFlightKind
            currentSendJob = sendJob
            if (!active) {
                capacityRevision++
                waitingForCapacity = false
            }
        }
        // Cancellation applies only before sealing; the session still owns sealed ordered records.
        if (currentInFlight == 3L) currentSendJob?.cancel()
        if (active) {
            state = 4
            status = "Renewing secure LAN…"
        } else if (request.capturePrepared) {
            state = 2
            status = sendingStatus(request)
        } else {
            state = 1
            status = "Preparing to send this phone's audio…"
        }
    }

    private fun startTicks() {
        if (!automaticTicks) return
        tickJob = scope.launch {
            while (current != null) { tick(); delay(100) }
        }
    }

    internal fun tick() {
        val request = current ?: return
        reportDiagnostics(request)
        reflectMaintenance()
        if (current !== request) return
        if (channel?.maintenance?.active != true && (!request.ready || !request.capturePrepared)) {
            val excluded = maxOf(0, (channel?.maintenance?.elapsedMillis ?: 0) - request.maintenanceAtStart)
            if (now() - request.startedAt - excluded >= 5000) {
                failed(request, 9, if (request.ready) "Phone audio capture preparation timed out."
                    else "The Mac did not accept phone audio in time.")
                return
            }
        }
        pump()
    }

    private fun sendControl(message: AudioSharingMessage) {
        synchronized(lock) {
            if (outgoing.size >= 8) return
            outgoing.addLast(reverse(message))
        }
        reflectControlPending()
        pump()
    }

    private fun pump() {
        val channel: SecuredChannel
        val token: Int
        val wakeAt: Long?
        val wakeDiagnostics: PhoneAudioDiagnostics?
        synchronized(lock) {
            val activeChannel = this.channel ?: return
            if (sending || waitingForCapacity || activeChannel.maintenance?.active == true) return
            if (!hasPendingSendLocked(activeChannel)) return
            channel = activeChannel
            token = generation
            wakeAt = queueWakeAt
            wakeDiagnostics = current?.diagnostics
            queueWakeAt = null
            sending = true
        }
        val work = sendScope.launch(start = CoroutineStart.LAZY) {
            var failed = false
            try {
                wakeDiagnostics?.senderReady(wakeAt)
                while (true) {
                    var packet: PhoneAudioPacket? = null
                    var request: PhoneAudioRequest? = null
                    var capacityAtSend = 0L
                    val control = synchronized(lock) {
                        if (token != generation || channel.maintenance?.active == true) return@synchronized null
                        request = current
                        capacityAtSend = capacityRevision
                        val next = terminal?.also { terminal = null } ?: outgoing.removeFirstOrNull()
                        if (next == null && request?.let { it.ready && canForwardAudio(it, channel.maintenance) } == true) {
                            packet = window.take()
                        }
                        inFlightKind = next?.kind ?: packet?.let { 3L }
                        next
                    }
                    val audio = packet
                    if (control == null && audio == null) break
                    val isAudio = audio != null
                    if (!isAudio) syncPresentation()
                    val diagnostics = if (isAudio) request?.diagnostics else null
                    diagnostics?.dequeued(audio?.capturedAtNanos)
                    val encodeStarted = diagnostics?.timestamp()
                    val message = control ?: run {
                        val captured = requireNotNull(audio)
                        reverse(AudioSharingMessage.audio(requireNotNull(request).id, captured.sequence, captured.pcm))
                    }
                    val encoded = message.encode()
                    diagnostics?.encoded(encodeStarted)
                    val submissionStarted = diagnostics?.timestamp()
                    try {
                        currentCoroutineContext().ensureActive()
                        channel.sendData(encoded)
                        diagnostics?.submitted(submissionStarted, succeeded = true)
                    } catch (_: SessionBackpressure) {
                        diagnostics?.submitted(submissionStarted, succeeded = false)
                        diagnostics?.backpressured()
                        synchronized(lock) {
                            if (token == generation) {
                                retainControlOrDropAudioLocked(message, request)
                                // A capacity event during the failed send already permits another attempt.
                                waitingForCapacity = capacityAtSend == capacityRevision
                            }
                        }
                        if (isAudio) syncPresentation()
                        break
                    } catch (error: CancellationException) {
                        diagnostics?.submitted(submissionStarted, succeeded = false)
                        diagnostics?.sendCancelled()
                        synchronized(lock) {
                            if (token == generation) retainControlOrDropAudioLocked(message, request)
                        }
                        if (isAudio) syncPresentation()
                        throw error
                    } finally {
                        synchronized(lock) {
                            if (token == generation) inFlightKind = null
                        }
                        if (!isAudio) syncPresentation()
                    }
                }
            } catch (_: CancellationException) {
            } catch (_: Exception) {
                failed = true
                scope.launch {
                    val valid = synchronized(lock) { token == generation }
                    if (valid) stop(reason = 3, message = "Phone audio DATA could not be sent.", notify = false)
                }
            } finally {
                val pending = if (failed) false else synchronized(lock) {
                    if (token == generation) {
                        sending = false
                        sendJob = null
                        inFlightKind = null
                        !waitingForCapacity && channel.maintenance?.active != true &&
                            hasPendingSendLocked(channel)
                    } else false
                }
                if (pending) sendScope.launch { pump() }
            }
        }
        val currentSend = synchronized(lock) {
            if (token != generation) false else {
                sendJob = work
                true
            }
        }
        if (currentSend) work.start() else work.cancel()
    }

    // The native session can publish a complete renewal before Main observes either transition.
    private fun canForwardAudio(request: PhoneAudioRequest, maintenance: ChannelMaintenance?): Boolean =
        !request.maintenanceActive && maintenance?.let { !it.active && it.elapsedMillis <= request.maintenanceTotal } != false

    private fun hasPendingSendLocked(channel: SecuredChannel): Boolean =
        terminal != null || outgoing.isNotEmpty() || (window.size > 0 && current?.let {
            it.ready && canForwardAudio(it, channel.maintenance)
        } == true)

    private fun retainControlOrDropAudioLocked(message: PhoneAudioMessage, request: PhoneAudioRequest?) {
        when (message.kind) {
            4L -> terminal = message
            3L -> if (current === request && request != null) {
                request.droppedPackets += 1
            }
            else -> {
                if (outgoing.size == 8) outgoing.removeLast()
                outgoing.addFirst(message)
            }
        }
    }

    private fun syncPresentation() {
        if (sameDispatcher) {
            reflectControlPending()
            val dropped = synchronized(lock) { current?.droppedPackets }
            dropped?.let { droppedPackets = it }
        } else {
            scheduleUiSync()
        }
    }

    private fun scheduleUiSync() {
        synchronized(lock) {
            if (uiSyncScheduled) return
            uiSyncScheduled = true
        }
        scope.launch {
            val dropped = synchronized(lock) {
                uiSyncScheduled = false
                current?.droppedPackets
            }
            reflectControlPending()
            dropped?.let { droppedPackets = it }
        }
    }

    private fun reflectControlPending() {
        controlPending = synchronized(lock) {
            terminal != null || outgoing.isNotEmpty() || (inFlightKind != null && inFlightKind != 3L)
        }
    }

    private fun reportDiagnostics(request: PhoneAudioRequest, terminal: Boolean = false) {
        val diagnostics = request.diagnostics ?: return
        if (!terminal && !diagnostics.enabled) return
        // Observational failures must never stop capture, change consent or block native teardown.
        try {
            val activity = diagnosticActivity()
            val context = synchronized(lock) {
                PhoneAudioDiagnosticContext(state, window.size, inFlightKind == 3L,
                    channel?.maintenance?.active == true, request.control?.available,
                    activity.first, activity.second, activity.third)
            }
            diagnostics.report(context, terminal)?.let(diagnosticSink)
        } catch (_: Exception) {}
    }

    private fun reverse(message: AudioSharingMessage) = PhoneAudioMessage.from(message)

    private fun resultMessage(result: Long): String = when (result) {
        1L -> "Allow phone audio on the Mac first."
        2L -> "The Mac is already receiving phone audio."
        3L -> "The Mac does not support this phone audio format."
        4L -> "The Mac blocked phone audio startup."
        5L -> "The Mac could not take audio focus."
        6L -> "The Mac audio output is unavailable."
        7L -> "The Mac could not set up its notification."
        8L -> "The Mac could not start phone audio."
        else -> "The Mac did not accept phone audio in time."
    }
}

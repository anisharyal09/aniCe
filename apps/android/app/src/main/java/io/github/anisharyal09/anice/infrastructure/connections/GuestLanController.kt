// SPDX-License-Identifier: GPL-3.0-or-later
// Owns Android-side Guest LAN bootstrap, session lifecycle, and symmetric TTL drain.
package io.github.anisharyal09.anice.infrastructure.connections

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.identity.IdentityService
import io.github.anisharyal09.anice.infrastructure.lan.AndroidLanDiscovery
import io.github.anisharyal09.anice.infrastructure.lan.AndroidLanTransport
import io.github.anisharyal09.anice.infrastructure.lan.LanEndpoint
import io.github.anisharyal09.anice.infrastructure.pairing.EphemeralPeerStore
import io.github.anisharyal09.anice.infrastructure.pairing.GuestBootstrapFramer
import io.github.anisharyal09.anice.infrastructure.pairing.GuestExpiryState
import io.github.anisharyal09.anice.infrastructure.pairing.GuestPairingEngine
import io.github.anisharyal09.anice.infrastructure.pairing.GuestPeerRecord
import io.github.anisharyal09.anice.infrastructure.pairing.GuestQR
import io.github.anisharyal09.anice.infrastructure.pairing.PairingMethod
import io.github.anisharyal09.anice.infrastructure.session.SessionConnection
import io.github.anisharyal09.anice.infrastructure.session.SessionException
import io.github.anisharyal09.anice.infrastructure.session.SessionFailure
import io.github.anisharyal09.anice.infrastructure.session.SessionHandshakeEngine
import io.github.anisharyal09.anice.infrastructure.session.SessionProfile
import java.io.InputStream
import java.io.OutputStream
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal data class GuestPinHost(
    val serviceName: String,
    val network: Network,
    val port: Int,
    val addresses: List<InetAddress>,
)

internal fun mergePinHost(existing: List<GuestPinHost>, endpoint: LanEndpoint): List<GuestPinHost> {
    val name = endpoint.serviceName?.takeIf { it.isNotBlank() } ?: endpoint.address.hostAddress ?: "Mac"
    val index = existing.indexOfFirst { it.serviceName == name && it.port == endpoint.port }
    if (index < 0) {
        return existing + GuestPinHost(name, endpoint.network, endpoint.port, listOf(endpoint.address))
    }
    val current = existing[index]
    val newHost = endpoint.address.hostAddress
    if (current.addresses.any { it.hostAddress == newHost }) return existing
    val combined = current.addresses + endpoint.address
    val sorted = combined.filterIsInstance<Inet4Address>() + combined.filterNot { it is Inet4Address }
    return existing.toMutableList().apply {
        this[index] = current.copy(addresses = sorted)
    }
}

enum class GuestPhase {
    IDLE,
    DISCOVERING,
    AUTHENTICATING,
    AWAITING_APPROVAL,
    CONNECTED,
    RECONNECTING,
    DRAINING,
}

class GuestLanController(
    private val context: Context?,
    private val identity: IdentityService,
    val ephemeralStore: EphemeralPeerStore = EphemeralPeerStore(),
    val dispatch: FeatureDispatch = FeatureDispatch(),
    private val isConflictingPeer: (DeviceIdentity) -> Boolean = { false },
    private val isConflictingFingerprint: (String) -> Boolean = { false },
    private val isTransferBusy: () -> Boolean = { false },
    private val onDrainChanged: (Boolean) -> Unit = {},
    private val onPeerCommitted: (GuestPeerRecord) -> Unit = {},
    private val onStatusChanged: () -> Unit = {},
    private val onSessionEnded: () -> Unit = {},
    private val elapsedRealtime: () -> Long = SystemClock::elapsedRealtime,
    private val wifiNetworkProvider: (() -> Network?)? = null,
    private val autoReconnectDelaysMillis: List<Long> = listOf(2_000L, 5_000L),
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val connectivity = context?.getSystemService(ConnectivityManager::class.java)
    private var activeCloseFlush: AtomicBoolean? = null

    var phase by mutableStateOf(GuestPhase.IDLE)
        private set
    var state by mutableStateOf(ConnectionState.DISCONNECTED)
        private set
    var status by mutableStateOf("Scan a Mac guest QR code or enter a guest PIN.")
        private set
    var draining by mutableStateOf(false)
        private set
    var pendingApproval by mutableStateOf<Pair<DeviceIdentity, Int>?>(null)
        private set
    var localApproved by mutableStateOf(false)
        private set
    var authenticatedPeer by mutableStateOf<DeviceIdentity?>(null)
        private set
    var remainingSeconds by mutableStateOf<Int?>(null)
        private set
    internal var pinCandidates by mutableStateOf<List<GuestPinHost>>(emptyList())
        private set

    private var generation = 0L
    private var worker: Job? = null
    private var receiverJob: Job? = null
    private var maintenanceJob: Job? = null
    private var reconnectJob: Job? = null
    private var autoReconnectAttempts = 0
    private var bootstrapSocket: Socket? = null
    private var pairingEngine: GuestPairingEngine? = null
    private var transport: AndroidLanTransport? = null
    private var connection: SessionConnection? = null
    private var activeInstance: String? = null
    private var lastEndpoint: LanEndpoint? = null
    private val lastMaintenanceRevision = AtomicLong(0L)

    fun joinWithQR(qrText: String) {
        val qr = try {
            GuestQR.decode(qrText.trim())
        } catch (_: Throwable) {
            status = "Invalid guest QR code."
            return
        }
        val fpHex = qr.macFingerprint.joinToString("") { "%02x".format(it) }
        if (isConflictingFingerprint(fpHex)) {
            status = "This Mac is already paired as a primary or trusted device."
            return
        }
        val network = resolveWifiNetwork()
        if (network == null) {
            status = "Connect to the same Wi-Fi network first."
            return
        }
        endSession("Starting guest QR connection…")
        val op = ++generation
        phase = GuestPhase.AUTHENTICATING
        state = ConnectionState.CONNECTING
        status = "Connecting to guest Mac…"
        worker = scope.launch {
            runBootstrapQR(op, network, qr)
        }
    }

    fun discoverPinHosts() {
        val network = resolveWifiNetwork()
        if (network == null) {
            status = "Connect to the same Wi-Fi network first."
            return
        }
        val op = ++generation
        phase = GuestPhase.DISCOVERING
        pinCandidates = emptyList()
        status = "Searching for guest Mac invitations…"
        worker?.cancel()
        worker = scope.launch {
            try {
                val links = { connectivity?.getLinkProperties(network) }
                val ctx = requireNotNull(context)
                val discovery = AndroidLanDiscovery(
                    context = ctx,
                    profile = SessionProfile.LAN_TRANSFER_512,
                    customServiceType = AndroidLanDiscovery.GUEST_TYPE,
                    acceptGuestV1 = true,
                )
                discovery.endpoints(network, links).collect { endpoint ->
                    if (op != generation) return@collect
                    pinCandidates = mergePinHost(pinCandidates, endpoint)
                    status = if (pinCandidates.size == 1) {
                        "Enter the six-digit code shown on your Mac."
                    } else {
                        "Select a Mac and enter its six-digit code."
                    }
                }
                if (op != generation) return@launch
                phase = GuestPhase.IDLE
                if (pinCandidates.isEmpty()) {
                    status = "No temporary Mac invitations found on Wi-Fi."
                }
            } catch (error: Throwable) {
                if (op != generation) return@launch
                phase = GuestPhase.IDLE
                status = error.message ?: "Guest discovery failed."
            }
        }
    }

    internal fun joinWithPin(host: GuestPinHost, pin: String) {
        val trimmed = pin.trim()
        if (trimmed.length != 6 || !trimmed.all { it.isDigit() }) {
            status = "Enter the 6-digit guest PIN."
            return
        }
        endSession("Connecting with guest PIN…")
        val op = ++generation
        phase = GuestPhase.AUTHENTICATING
        state = ConnectionState.CONNECTING
        status = "Authenticating guest PIN…"
        worker = scope.launch {
            runBootstrapEndpoint(
                op = op,
                network = host.network,
                addresses = host.addresses,
                bootstrapPort = host.port,
                method = PairingMethod.PIN,
                qr = null,
                pin = trimmed.toByteArray(),
            )
        }
    }

    fun approvePending() {
        if (phase != GuestPhase.AWAITING_APPROVAL || localApproved) return
        val engine = pairingEngine ?: return
        localApproved = true
        status = "Approved on this phone. Waiting for Mac to approve…"
        scope.launch(Dispatchers.IO) {
            runCatching { engine.approve() }.onFailure {
                scope.launch {
                    if (phase == GuestPhase.AWAITING_APPROVAL) {
                        localApproved = false
                        status = "Could not approve temporary Mac. Try again."
                    }
                }
            }
        }
    }

    fun declinePending() {
        val engine = pairingEngine
        if (engine == null) {
            endSession("Guest invitation declined.")
            return
        }
        scope.launch(Dispatchers.IO) {
            runCatching { engine.cancel() }
        }
        endSession("Guest invitation declined.")
    }

    fun reconnect(automatic: Boolean = false) {
        val record = ephemeralStore.current ?: run {
            status = "No active guest session to reconnect."
            return
        }
        if (ephemeralStore.evaluateExpiry(elapsedRealtime(), isTransferBusy()) == GuestExpiryState.EXPIRED) {
            endSession("Guest session time expired.")
            return
        }
        val network = resolveWifiNetwork() ?: run {
            if (automatic) {
                endSession("Wi-Fi unavailable. Temporary session ended.")
            } else {
                status = "Connect to Wi-Fi to reconnect."
            }
            return
        }
        val addresses = record.ipv4Hints.mapNotNull { runCatching { InetAddress.getByName(it) }.getOrNull() }
            .ifEmpty { listOfNotNull(lastEndpoint?.address) }
        val address = addresses.firstOrNull() ?: run {
            if (automatic) {
                endSession("Guest Mac address unavailable.")
            } else {
                status = "Guest Mac address unavailable."
            }
            return
        }
        val op = ++generation
        reconnectJob?.cancel()
        reconnectJob = null
        worker?.cancel()
        closeTransportOnly()
        phase = GuestPhase.RECONNECTING
        state = ConnectionState.CONNECTING
        status = "Reconnecting to guest Mac…"
        onStatusChanged()
        val endpoint = LanEndpoint(network, address, record.sessionPort, SessionProfile.LAN_TRANSFER_512)
        worker = scope.launch {
            connectSession(op, endpoint, record)
        }
    }

    fun foregroundChanged(foreground: Boolean) {
        if (foreground && ephemeralStore.current != null && connection == null && phase == GuestPhase.RECONNECTING && !draining) {
            autoReconnectAttempts = 0
            reconnect()
        }
    }

    fun screenLocked() {
        // Keep the guest LAN session alive across screen locks; TTL, explicit Disconnect, or network loss govern expiry.
    }

    fun noteTransferProgress() {
        ephemeralStore.noteTransferProgress(elapsedRealtime())
    }

    fun endSession(reason: String = "Guest session ended.") {
        activeCloseFlush?.set(true)
        generation++
        reconnectJob?.cancel()
        reconnectJob = null
        autoReconnectAttempts = 0
        worker?.cancel()
        worker = null
        closeTransportOnly()
        pairingEngine = null
        runCatching { bootstrapSocket?.close() }
        bootstrapSocket = null
        ephemeralStore.wipe()
        val wasDraining = draining
        draining = false
        if (wasDraining) onDrainChanged(false)
        pendingApproval = null
        localApproved = false
        authenticatedPeer = null
        remainingSeconds = null
        pinCandidates = emptyList()
        lastEndpoint = null
        phase = GuestPhase.IDLE
        state = ConnectionState.DISCONNECTED
        status = reason
        onSessionEnded()
    }

    private suspend fun runBootstrapQR(op: Long, network: Network, qr: GuestQR) {
        val qrAddresses = qr.ipv4s.mapNotNull { ip ->
            runCatching { InetAddress.getByAddress(ip) }.getOrNull()
        }
        var addresses = qrAddresses
        var bootstrapPort = qr.bootstrapPort
        if (addresses.isNotEmpty()) {
            val connected = runBootstrapEndpoint(
                op = op,
                network = network,
                addresses = addresses,
                bootstrapPort = bootstrapPort,
                method = PairingMethod.QR,
                qr = qr,
                pin = qr.secret,
                allowFallback = true,
            )
            if (connected || op != generation) return
        }
        val discovered = discoverGuestEndpoints(network)
        if (op != generation) return
        addresses = discovered.map { it.address }
        discovered.firstOrNull()?.let { bootstrapPort = it.port }
        if (addresses.isEmpty()) {
            if (op == generation) endSession("Could not find guest Mac on Wi-Fi.")
            return
        }
        runBootstrapEndpoint(
            op = op,
            network = network,
            addresses = addresses,
            bootstrapPort = bootstrapPort,
            method = PairingMethod.QR,
            qr = qr,
            pin = qr.secret,
        )
    }

    private suspend fun discoverGuestEndpoints(network: Network): List<LanEndpoint> =
        runCatching {
            val ctx = context ?: return@runCatching emptyList()
            val links = { connectivity?.getLinkProperties(network) }
            AndroidLanDiscovery(
                context = ctx,
                profile = SessionProfile.LAN_TRANSFER_512,
                customServiceType = AndroidLanDiscovery.GUEST_TYPE,
                acceptGuestV1 = true,
            ).endpoints(network, links).toList()
        }.getOrDefault(emptyList())

    private suspend fun runBootstrapEndpoint(
        op: Long,
        network: Network,
        addresses: List<InetAddress>,
        bootstrapPort: Int,
        method: PairingMethod,
        qr: GuestQR?,
        pin: ByteArray,
        allowFallback: Boolean = false,
    ): Boolean {
        var socket: Socket? = null
        for (address in addresses) {
            if (op != generation) return false
            socket = withContext(Dispatchers.IO) {
                runCatching {
                    Socket().also { s ->
                        network.bindSocket(s)
                        s.soTimeout = 120_000
                        s.connect(InetSocketAddress(address, bootstrapPort), 5_000)
                    }
                }.getOrNull()
            }
            if (socket != null) {
                lastEndpoint = LanEndpoint(network, address, bootstrapPort, SessionProfile.LAN_TRANSFER_512)
                break
            }
        }
        if (socket == null) {
            if (!allowFallback && op == generation) endSession("Could not connect to guest Mac bootstrap port.")
            return false
        }
        if (op != generation) {
            runCatching { socket.close() }
            return false
        }
        bootstrapSocket = socket
        val framer = GuestBootstrapFramer(elapsedRealtime)
        val out: OutputStream = socket.getOutputStream()
        val input: InputStream = socket.getInputStream()
        var committedRecord: GuestPeerRecord? = null

        val engine = GuestPairingEngine(
            method = method,
            qr = qr,
            pin = pin,
            identity = identity,
            ephemeralStore = ephemeralStore,
            ipv4Hints = addresses.mapNotNull { it.hostAddress },
            isConflictingPeer = isConflictingPeer,
            isConflictingFingerprint = isConflictingFingerprint,
            send = { payload ->
                val framed = GuestBootstrapFramer.encode(payload)
                synchronized(out) {
                    out.write(framed)
                    out.flush()
                }
            },
            event = { name, peer ->
                when (name) {
                    "paired" -> {
                        val record = ephemeralStore.current
                        committedRecord = record
                        runCatching { socket.shutdownOutput() }
                        runCatching { socket.close() }
                        scope.launch {
                            if (op != generation) return@launch
                            localApproved = false
                            pendingApproval = null
                            authenticatedPeer = peer
                            phase = GuestPhase.RECONNECTING
                            state = ConnectionState.CONNECTING
                            status = "Connecting encrypted LAN session…"
                            record?.let(onPeerCommitted)
                        }
                    }
                    "cancelled" -> scope.launch {
                        if (op == generation) endSession("Guest pairing cancelled.")
                    }
                    "failed" -> scope.launch {
                        if (op == generation) endSession("Guest pairing failed.")
                    }
                }
            },
            onApproval = { peer, ttl ->
                scope.launch {
                    if (op != generation) return@launch
                    localApproved = false
                    pendingApproval = peer to ttl
                    phase = GuestPhase.AWAITING_APPROVAL
                    status = "Approve temporary guest with ${peer.deviceName}?"
                }
            },
            isCurrent = { op == generation },
            nowMillis = elapsedRealtime,
        )
        pairingEngine = engine

        try {
            withContext(Dispatchers.IO) {
                val buffer = ByteArray(4096)
                while (op == generation && ephemeralStore.current == null && !socket.isClosed) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    var start = 0
                    while (start < read) {
                        val frame = framer.feed(buffer, start, read - start)
                        start += framer.consumed
                        if (frame != null) {
                            engine.receive(frame)
                        }
                    }
                }
            }
        } catch (error: Throwable) {
            if (op == generation && ephemeralStore.current == null && committedRecord == null) {
                endSession(error.message ?: "Guest bootstrap failed.")
                return true
            }
        } finally {
            framer.end()
            runCatching { socket.close() }
            if (bootstrapSocket === socket) bootstrapSocket = null
            pairingEngine = null
        }

        val record = ephemeralStore.current ?: committedRecord
        if (op != generation || record == null) return true
        val sessionAddress = lastEndpoint?.address ?: addresses.first()
        val sessionEndpoint = LanEndpoint(network, sessionAddress, record.sessionPort, SessionProfile.LAN_TRANSFER_512)
        lastEndpoint = sessionEndpoint
        connectSession(op, sessionEndpoint, record)
        return true
    }

    private suspend fun connectSession(op: Long, endpoint: LanEndpoint, record: GuestPeerRecord) {
        if (op != generation) return
        val instanceId = "guest-$op"
        val newTransport = AndroidLanTransport(scope, SessionProfile.LAN_TRANSFER_512) {
            scope.launch {
                if (op == generation) dispatch.capacityAvailable(TRANSPORT_NAME)
            }
        }
        transport = newTransport
        val allowCloseFlush = AtomicBoolean(false)
        activeCloseFlush = allowCloseFlush
        try {
            withContext(Dispatchers.IO) {
                newTransport.connect(endpoint)
            }
            val handshake = SessionHandshakeEngine.guestInitiator(
                identity = identity,
                ephemeralStore = ephemeralStore,
                selected = record.peer,
                wallClockMillis = elapsedRealtime,
                now = elapsedRealtime,
            )
            val securedSignal = CompletableDeferred<Unit>()
            lateinit var conn: SessionConnection
            conn = SessionConnection(
                handshake = handshake,
                responder = false,
                capacity = { bytes -> op == generation && newTransport.hasCapacity(bytes) },
                submit = { bytes ->
                    if (op != generation && !allowCloseFlush.get()) throw SessionException(SessionFailure.CANCELLED)
                    newTransport.submit(bytes)
                },
                data = { bytes ->
                    if (op == generation) {
                        withContext(Dispatchers.Main.immediate) {
                            if (op == generation) {
                                dispatch.handle(TRANSPORT_NAME, instanceId, bytes)
                            }
                        }
                    }
                },
                secured = {
                    withContext(Dispatchers.Main.immediate) {
                        if (op == generation) {
                            newTransport.markSecured()
                            activeInstance = instanceId
                            val descriptor = ChannelDescriptor(
                                instance = instanceId,
                                transport = TRANSPORT_NAME,
                                peer = record.peer,
                                maximumDataBytes = SessionProfile.LAN_TRANSFER_512.maximumPlaintext,
                            )
                            dispatch.available(descriptor) { bytes ->
                                withContext(Dispatchers.IO) { conn.sendData(bytes) }
                            }
                            autoReconnectAttempts = 0
                            reconnectJob?.cancel()
                            reconnectJob = null
                            authenticatedPeer = record.peer
                            phase = if (draining) GuestPhase.DRAINING else GuestPhase.CONNECTED
                            state = ConnectionState.SECURED
                            status = if (draining) {
                                "Guest session expiring; finishing active transfer."
                            } else {
                                "Connected to guest ${record.peer.deviceName}."
                            }
                            onStatusChanged()
                        }
                    }
                    securedSignal.complete(Unit)
                },
                controls = true,
                now = elapsedRealtime,
                renew = true,
                changed = {
                    if (op == generation) {
                        connection?.let { active ->
                            val snapshot = active.maintenanceSnapshot
                            if (lastMaintenanceRevision.getAndSet(snapshot.revision) != snapshot.revision) {
                                scope.launch {
                                    if (op == generation) {
                                        dispatch.maintenance(TRANSPORT_NAME, instanceId, snapshot)
                                    }
                                }
                            }
                        }
                    }
                },
                profile = SessionProfile.LAN_TRANSFER_512,
                drain = {
                    withContext(Dispatchers.Main.immediate) {
                        if (op == generation) dispatch.drain(TRANSPORT_NAME, instanceId)
                    }
                },
                renewalHandshake = {
                    SessionHandshakeEngine.guestInitiator(
                        identity = identity,
                        ephemeralStore = ephemeralStore,
                        selected = record.peer,
                        wallClockMillis = elapsedRealtime,
                        now = elapsedRealtime,
                    )
                },
                pingAfterMillis = 10_000L,
                pongWithinMillis = 10_000L,
            )
            if (op != generation) {
                conn.close()
                newTransport.close()
                return
            }
            connection = conn
            receiverJob = scope.launch(Dispatchers.IO) {
                try {
                    newTransport.receive(
                        drained = {
                            withContext(Dispatchers.Main.immediate) {
                                if (op == generation && connection === conn) {
                                    dispatch.drain(TRANSPORT_NAME, instanceId)
                                }
                            }
                        },
                    ) { bytes ->
                        conn.receive(bytes)
                        if (conn.closedByPeer || conn.isClosed) throw SessionException(SessionFailure.CANCELLED)
                    }
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Throwable) {
                    val peerEnded = conn.closedByPeer
                    securedSignal.completeExceptionally(error)
                    withContext(Dispatchers.Main.immediate) {
                        if (op == generation && connection === conn) {
                            handleSessionClosed(op, error, peerClosed = peerEnded)
                        }
                    }
                }
            }
            withContext(Dispatchers.IO) { conn.start() }
            securedSignal.await()
            startMaintenanceLoop(op, conn)
        } catch (error: Throwable) {
            if (op != generation) return
            handleSessionClosed(op, error)
        }
    }

    private fun startMaintenanceLoop(op: Long, conn: SessionConnection) {
        maintenanceJob?.cancel()
        var lastRemainingMinutes: Int? = null
        maintenanceJob = scope.launch {
            while (isActive && op == generation && connection === conn) {
                updateRemainingSeconds()
                val currentMinutes = remainingSeconds?.let { maxOf(1, (it + 59) / 60) }
                if (currentMinutes != lastRemainingMinutes) {
                    lastRemainingMinutes = currentMinutes
                    onStatusChanged()
                }
                when (ephemeralStore.evaluateExpiry(elapsedRealtime(), isTransferBusy())) {
                    GuestExpiryState.ENTER_DRAIN -> {
                        draining = true
                        phase = GuestPhase.DRAINING
                        status = "Guest time expired. Finishing active transfer…"
                        onDrainChanged(true)
                        onStatusChanged()
                    }
                    GuestExpiryState.DRAINING -> Unit
                    GuestExpiryState.EXPIRED -> {
                        endSession("Guest session time expired.")
                        return@launch
                    }
                    GuestExpiryState.ACTIVE, GuestExpiryState.NONE -> Unit
                }
                runCatching {
                    withContext(Dispatchers.IO) {
                        conn.checkDeadlines()
                        conn.tick()
                    }
                }.onFailure { error ->
                    if (op == generation && connection === conn) {
                        handleSessionClosed(op, error)
                    }
                    return@launch
                }
                delay(500L)
            }
        }
    }

    private fun handleSessionClosed(op: Long, error: Throwable?, peerClosed: Boolean = false) {
        if (op != generation) return
        val endedByPeer = peerClosed || connection?.closedByPeer == true
        closeTransportOnly()
        if (endedByPeer) {
            endSession("Temporary session ended by Mac.")
            return
        }
        if (ephemeralStore.current == null || draining) {
            endSession("Guest session ended.")
            return
        }
        if (ephemeralStore.evaluateExpiry(elapsedRealtime(), isTransferBusy()) == GuestExpiryState.EXPIRED) {
            endSession("Guest session time expired.")
            return
        }
        phase = GuestPhase.RECONNECTING
        state = ConnectionState.DISCONNECTED
        val delayMillis = autoReconnectDelaysMillis.getOrNull(autoReconnectAttempts)
        if (delayMillis != null) {
            autoReconnectAttempts++
            status = "Guest connection interrupted. Reconnecting…"
            onStatusChanged()
            reconnectJob?.cancel()
            reconnectJob = scope.launch {
                delay(delayMillis)
                if (op == generation && phase == GuestPhase.RECONNECTING) {
                    if (ephemeralStore.current == null || draining ||
                        ephemeralStore.evaluateExpiry(elapsedRealtime(), isTransferBusy()) == GuestExpiryState.EXPIRED
                    ) {
                        endSession("Guest session time expired.")
                    } else {
                        reconnect(automatic = true)
                    }
                }
            }
        } else {
            endSession(error?.message?.let { "Temporary session disconnected: $it" } ?: "Temporary session disconnected.")
        }
    }

    private fun closeTransportOnly() {
        maintenanceJob?.cancel()
        maintenanceJob = null
        receiverJob?.cancel()
        receiverJob = null
        if (activeInstance != null) {
            activeInstance = null
            dispatch.retired(TRANSPORT_NAME)
        }
        val shouldFlush = activeCloseFlush?.get() == true
        activeCloseFlush = null
        val oldConn = connection
        connection = null
        val oldTransport = transport
        transport = null
        if (oldConn != null || oldTransport != null) {
            scope.launch(Dispatchers.IO) {
                runCatching { oldConn?.close() }
                if (shouldFlush) delay(120L)
                runCatching { oldTransport?.close() }
            }
        }
    }

    private fun updateRemainingSeconds() {
        val expires = ephemeralStore.current?.expiresAtMillis ?: run {
            remainingSeconds = null
            return
        }
        val delta = (expires - elapsedRealtime()).coerceAtLeast(0L)
        remainingSeconds = ((delta + 999L) / 1000L).toInt()
    }

    @Suppress("DEPRECATION") // allNetworks is required to bind local-only Wi-Fi LANs while another network is active.
    private fun resolveWifiNetwork(): Network? {
        wifiNetworkProvider?.invoke()?.let { return it }
        val cm = connectivity ?: return null
        return cm.allNetworks.firstOrNull { network ->
            val caps = cm.getNetworkCapabilities(network) ?: return@firstOrNull false
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
        }
    }

    companion object {
        const val TRANSPORT_NAME = "lan"
    }
}

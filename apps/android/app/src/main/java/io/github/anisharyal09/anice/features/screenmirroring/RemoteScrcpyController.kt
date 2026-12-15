// SPDX-License-Identifier: GPL-3.0-or-later
// Queries Mac's opt-in scrcpy ADB readiness on demand and triggers or stops mirroring from Android.
package io.github.anisharyal09.anice.features.screenmirroring

import android.os.Build
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.anisharyal09.anice.infrastructure.connections.ChannelDescriptor
import io.github.anisharyal09.anice.infrastructure.connections.DataHandling
import io.github.anisharyal09.anice.infrastructure.connections.FeatureHandler
import io.github.anisharyal09.anice.infrastructure.connections.SecuredChannel
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class RemoteScrcpyController(
    private val localModelProvider: () -> String = { Build.MODEL.orEmpty() },
    dispatcher: CoroutineDispatcher = Dispatchers.Main.immediate,
    private val requestTimeoutMillis: Long = 12_000L,
) : FeatureHandler {
    private class Link(val channel: SecuredChannel) {
        var capable by mutableStateOf(false)
    }

    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val links = mutableStateMapOf<String, Link>()
    private var screenVisible = false
    private var requestId = 0L
    private var activeRequestChannel: ChannelDescriptor? = null
    private var sendJob: Job? = null
    private var timeoutJob: Job? = null

    var state by mutableStateOf(RemoteScrcpyState.DISABLED); private set
    var transport by mutableStateOf(RemoteScrcpyTransport.NONE); private set
    var availableTransports by mutableStateOf(0); private set
    var detail by mutableStateOf(""); private set
    var busy by mutableStateOf(false); private set
    var hasReceivedStatus by mutableStateOf(false); private set

    var allowRemoteScrcpy: () -> Boolean = { true }
    var onStateChanged: (RemoteScrcpyState, DeviceIdentity?, RemoteScrcpyTransport) -> Unit = { _, _, _ -> }

    val hasUsbTransport: Boolean get() = (availableTransports and RemoteScrcpyTransport.USB.bitmask) != 0
    val hasWirelessTransport: Boolean get() = (availableTransports and RemoteScrcpyTransport.WIRELESS.bitmask) != 0
    val hasBothTransports: Boolean get() = hasUsbTransport && hasWirelessTransport

    private val selectedLink: Link?
        get() = sequenceOf("lan", "ble").mapNotNull { links[it] }.firstOrNull { it.capable }

    val peer: DeviceIdentity? get() = selectedLink?.channel?.descriptor?.peer
    val macCapable: Boolean get() = selectedLink != null

    private fun live(descriptor: ChannelDescriptor): Boolean =
        links[descriptor.transport]?.channel?.descriptor == descriptor

    override fun available(channel: SecuredChannel) {
        val descriptor = channel.descriptor
        if (descriptor.peer.platform != "macos") return
        if (live(descriptor)) return
        if (activeRequestChannel?.transport == descriptor.transport) {
            clearInFlightRequest()
        }
        links[descriptor.transport] = Link(channel)
    }

    override fun retired(descriptor: ChannelDescriptor) {
        if (!live(descriptor)) return
        links.remove(descriptor.transport)
        if (activeRequestChannel == descriptor) {
            clearInFlightRequest()
        }
        if (selectedLink == null) {
            resetState()
        }
    }

    override fun capacityAvailable(descriptor: ChannelDescriptor) {}

    override suspend fun handle(descriptor: ChannelDescriptor, bytes: ByteArray): DataHandling {
        val message = try {
            RemoteScrcpyMessage.decode(bytes) ?: return DataHandling.UNRECOGNIZED
        } catch (_: RemoteScrcpyWireException) {
            return DataHandling.DISCARDED
        }
        if (!live(descriptor)) return DataHandling.DISCARDED
        val link = links[descriptor.transport] ?: return DataHandling.DISCARDED
        return when (message) {
            is RemoteScrcpyMessage.Capability -> {
                link.capable = message.enabled
                if (!message.enabled && activeRequestChannel == descriptor) {
                    clearInFlightRequest()
                }
                if (message.enabled && screenVisible) {
                    queryStatus()
                } else if (!message.enabled && selectedLink == null) {
                    resetState()
                }
                DataHandling.HANDLED
            }
            is RemoteScrcpyMessage.Status -> {
                state = message.state
                transport = message.transport
                availableTransports = message.availableTransports
                detail = message.detail
                clearInFlightRequest()
                hasReceivedStatus = true
                onStateChanged(state, peer, transport)
                DataHandling.HANDLED
            }
            is RemoteScrcpyMessage.Query, is RemoteScrcpyMessage.Command -> DataHandling.HANDLED
        }
    }

    fun setVisible(visible: Boolean) {
        screenVisible = visible
        if (visible && macCapable) {
            queryStatus()
        }
    }

    fun queryStatus() = sendRequest(RemoteScrcpyMessage.Query(localModelProvider()))

    fun start(preferredTransport: RemoteScrcpyTransport = RemoteScrcpyTransport.NONE) {
        if (!allowRemoteScrcpy()) {
            detail = "Remote scrcpy control is disabled on this phone."
            return
        }
        sendRequest(
            RemoteScrcpyMessage.Command(RemoteScrcpyAction.START, localModelProvider(), preferredTransport)
        )
    }

    fun stop() = sendRequest(RemoteScrcpyMessage.Command(RemoteScrcpyAction.STOP, localModelProvider()))

    fun invalidate() {
        links.clear()
        resetState()
    }

    private fun clearInFlightRequest() {
        requestId += 1
        activeRequestChannel = null
        sendJob?.cancel()
        sendJob = null
        timeoutJob?.cancel()
        timeoutJob = null
        busy = false
    }

    private fun resetState() {
        clearInFlightRequest()
        state = RemoteScrcpyState.DISABLED
        transport = RemoteScrcpyTransport.NONE
        availableTransports = 0
        detail = ""
        hasReceivedStatus = false
        onStateChanged(state, peer, transport)
    }

    private fun sendRequest(message: RemoteScrcpyMessage) {
        val link = selectedLink ?: return
        if (busy) return
        val bytes = try {
            message.encode()
        } catch (_: Exception) {
            return
        }
        val currentId = ++requestId
        activeRequestChannel = link.channel.descriptor
        busy = true
        timeoutJob?.cancel()
        timeoutJob = scope.launch {
            delay(requestTimeoutMillis)
            if (requestId == currentId && busy) {
                clearInFlightRequest()
            }
        }
        sendJob?.cancel()
        sendJob = scope.launch {
            try {
                link.channel.sendData(bytes)
            } catch (_: Exception) {
                if (requestId == currentId) {
                    clearInFlightRequest()
                }
            }
        }
    }
}

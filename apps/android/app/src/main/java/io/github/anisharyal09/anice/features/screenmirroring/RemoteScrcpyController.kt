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
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

class RemoteScrcpyController(
    private val localModelProvider: () -> String = { Build.MODEL.orEmpty() },
    dispatcher: CoroutineDispatcher = Dispatchers.Main.immediate,
) : FeatureHandler {
    private class Link(val channel: SecuredChannel) {
        var capable by mutableStateOf(false)
    }

    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val links = mutableStateMapOf<String, Link>()
    private var screenVisible = false

    var state by mutableStateOf(RemoteScrcpyState.DISABLED); private set
    var transport by mutableStateOf(RemoteScrcpyTransport.NONE); private set
    var detail by mutableStateOf(""); private set
    var busy by mutableStateOf(false); private set
    var hasReceivedStatus by mutableStateOf(false); private set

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
        links[descriptor.transport] = Link(channel)
    }

    override fun retired(descriptor: ChannelDescriptor) {
        if (!live(descriptor)) return
        links.remove(descriptor.transport)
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
                detail = message.detail
                busy = false
                hasReceivedStatus = true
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

    fun queryStatus() {
        val link = selectedLink ?: return
        if (busy) return
        busy = true
        send(RemoteScrcpyMessage.Query(localModelProvider()), link)
    }

    fun start() {
        val link = selectedLink ?: return
        if (busy) return
        busy = true
        send(RemoteScrcpyMessage.Command(RemoteScrcpyAction.START, localModelProvider()), link)
    }

    fun stop() {
        val link = selectedLink ?: return
        if (busy) return
        busy = true
        send(RemoteScrcpyMessage.Command(RemoteScrcpyAction.STOP, localModelProvider()), link)
    }

    fun invalidate() {
        links.clear()
        resetState()
    }

    private fun resetState() {
        state = RemoteScrcpyState.DISABLED
        transport = RemoteScrcpyTransport.NONE
        detail = ""
        busy = false
        hasReceivedStatus = false
    }

    private fun send(message: RemoteScrcpyMessage, link: Link) {
        val bytes = try {
            message.encode()
        } catch (_: Exception) {
            busy = false
            return
        }
        scope.launch {
            try {
                link.channel.sendData(bytes)
            } catch (_: Exception) {
                busy = false
            }
        }
    }
}

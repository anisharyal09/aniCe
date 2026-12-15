// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies remote scrcpy CBOR envelopes and Android controller state transitions over Bluetooth/LAN.
package io.github.anisharyal09.anice.features.screenmirroring

import io.github.anisharyal09.anice.infrastructure.connections.ChannelDescriptor
import io.github.anisharyal09.anice.infrastructure.connections.ChannelMaintenance
import io.github.anisharyal09.anice.infrastructure.connections.DataHandling
import io.github.anisharyal09.anice.infrastructure.connections.SecuredChannel
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.session.Cbor
import io.github.anisharyal09.anice.infrastructure.session.SessionCbor
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RemoteScrcpyAndroidTests {
    private val macPeer = DeviceIdentity(
        identitySchemaVersion = 1,
        deviceId = "11111111-2222-4333-8444-555555555555",
        deviceName = "MacBook Pro",
        platform = "macos",
        algorithm = "ECDSA_P256_SHA256",
        publicKey = "AQID",
        fingerprint = "a".repeat(64),
    )

    private class FakeChannel(
        override val descriptor: ChannelDescriptor,
    ) : SecuredChannel {
        override val maintenance = ChannelMaintenance { 0L }
        val sent = mutableListOf<RemoteScrcpyMessage>()
        override suspend fun sendData(bytes: ByteArray) {
            sent.add(requireNotNull(RemoteScrcpyMessage.decode(bytes)))
        }
    }

    @Test
    fun wireCodecRoundTripsAndIgnoresOtherTags() {
        val messages = listOf(
            RemoteScrcpyMessage.Capability(true),
            RemoteScrcpyMessage.Capability(false),
            RemoteScrcpyMessage.Query("SM-A346E"),
            RemoteScrcpyMessage.Status(RemoteScrcpyState.READY, RemoteScrcpyTransport.USB, "", availableTransports = 3),
            RemoteScrcpyMessage.Status(RemoteScrcpyState.RUNNING, RemoteScrcpyTransport.WIRELESS, ""),
            RemoteScrcpyMessage.Status(RemoteScrcpyState.ERROR, RemoteScrcpyTransport.NONE, "ADB failed"),
            RemoteScrcpyMessage.Command(RemoteScrcpyAction.START, "SM-A346E"),
            RemoteScrcpyMessage.Command(RemoteScrcpyAction.START, "SM-A346E", RemoteScrcpyTransport.WIRELESS),
            RemoteScrcpyMessage.Command(RemoteScrcpyAction.STOP, "SM-A346E"),
        )
        for (message in messages) {
            assertEquals(message, RemoteScrcpyMessage.decode(message.encode()))
        }

        val longEmoji = "😀".repeat(80) // 320 UTF-8 bytes, surrogate pairs in UTF-16
        val encodedLong = RemoteScrcpyMessage.Status(RemoteScrcpyState.ERROR, RemoteScrcpyTransport.NONE, longEmoji).encode()
        val decodedLong = RemoteScrcpyMessage.decode(encodedLong) as RemoteScrcpyMessage.Status
        assertTrue(decodedLong.detail.toByteArray(Charsets.UTF_8).size <= 256)
        assertEquals("😀".repeat(64), decodedLong.detail)

        val other = SessionCbor.encode(Cbor.Array(listOf(Cbor.Text("aniCe find device"), Cbor.Integer(1), Cbor.Integer(1), Cbor.Array(emptyList()))))
        assertNull(RemoteScrcpyMessage.decode(other))
        assertNull(RemoteScrcpyMessage.decode(byteArrayOf(-1, -2)))
    }

    @Test
    fun controllerClearsBusyOnTimeoutAndActiveTransportRetire() = runBlocking {
        val controller = RemoteScrcpyController(
            localModelProvider = { "SM-A346E" },
            dispatcher = Dispatchers.Default,
            requestTimeoutMillis = 40L,
        )
        val lan = FakeChannel(ChannelDescriptor("lan-1", "lan", macPeer))
        val ble = FakeChannel(ChannelDescriptor("ble-1", "ble", macPeer))
        controller.available(lan)
        controller.available(ble)
        controller.handle(lan.descriptor, RemoteScrcpyMessage.Capability(true).encode())
        controller.handle(ble.descriptor, RemoteScrcpyMessage.Capability(true).encode())

        // Retiring the in-flight LAN link while BLE stays capable must clear busy.
        controller.queryStatus()
        assertTrue(controller.busy)
        controller.retired(lan.descriptor)
        assertFalse(controller.busy)
        assertTrue(controller.macCapable)

        // Unanswered request must clear busy after timeout.
        controller.queryStatus()
        assertTrue(controller.busy)
        kotlinx.coroutines.delay(120L)
        assertFalse(controller.busy)
    }

    @Test
    fun controllerQueriesOnVisibleAndStartsStopsOverBluetooth() = runBlocking {
        val controller = RemoteScrcpyController(
            localModelProvider = { "SM-A346E" },
            dispatcher = Dispatchers.Unconfined,
        )
        val ble = FakeChannel(ChannelDescriptor("ble-1", "ble", macPeer))
        controller.available(ble)
        assertFalse(controller.macCapable)

        assertEquals(
            DataHandling.HANDLED,
            controller.handle(ble.descriptor, RemoteScrcpyMessage.Capability(true).encode()),
        )
        assertTrue(controller.macCapable)
        // Must not query Mac while Screen Mirroring UI is not open.
        assertTrue(ble.sent.isEmpty())

        controller.setVisible(true)
        assertEquals(listOf(RemoteScrcpyMessage.Query("SM-A346E")), ble.sent)
        assertTrue(controller.busy)

        assertEquals(
            DataHandling.HANDLED,
            controller.handle(
                ble.descriptor,
                RemoteScrcpyMessage.Status(RemoteScrcpyState.READY, RemoteScrcpyTransport.USB, "", availableTransports = 3).encode(),
            ),
        )
        assertFalse(controller.busy)
        assertTrue(controller.hasReceivedStatus)
        assertEquals(RemoteScrcpyState.READY, controller.state)
        assertEquals(RemoteScrcpyTransport.USB, controller.transport)
        assertTrue(controller.hasBothTransports)

        controller.start(RemoteScrcpyTransport.WIRELESS)
        assertEquals(
            RemoteScrcpyMessage.Command(RemoteScrcpyAction.START, "SM-A346E", RemoteScrcpyTransport.WIRELESS),
            ble.sent.last(),
        )
        controller.handle(
            ble.descriptor,
            RemoteScrcpyMessage.Status(RemoteScrcpyState.RUNNING, RemoteScrcpyTransport.USB, "").encode(),
        )
        assertEquals(RemoteScrcpyState.RUNNING, controller.state)

        controller.stop()
        assertEquals(RemoteScrcpyMessage.Command(RemoteScrcpyAction.STOP, "SM-A346E"), ble.sent.last())

        controller.retired(ble.descriptor)
        assertFalse(controller.macCapable)
        assertEquals(RemoteScrcpyState.DISABLED, controller.state)
    }

    @Test
    fun remoteScrcpyAccessControlBlocksStartAndNotifiesStateChanges() = runBlocking {
        val controller = RemoteScrcpyController(localModelProvider = { "SM-A346E" }, dispatcher = Dispatchers.Unconfined)
        val lan = FakeChannel(ChannelDescriptor("lan-1", "lan", macPeer))
        var allowRemote = false
        val observed = mutableListOf<RemoteScrcpyState>()
        controller.allowRemoteScrcpy = { allowRemote }
        controller.onStateChanged = { state, _, _ -> observed.add(state) }

        controller.available(lan)
        controller.handle(lan.descriptor, RemoteScrcpyMessage.Capability(true).encode())
        controller.handle(
            lan.descriptor,
            RemoteScrcpyMessage.Status(RemoteScrcpyState.READY, RemoteScrcpyTransport.USB, "").encode(),
        )
        assertEquals(RemoteScrcpyState.READY, observed.last())

        val sentBefore = lan.sent.size
        controller.start()
        assertEquals(sentBefore, lan.sent.size)
        assertTrue(controller.detail.contains("disabled"))

        allowRemote = true
        controller.start()
        assertEquals(sentBefore + 1, lan.sent.size)
        assertEquals(RemoteScrcpyMessage.Command(RemoteScrcpyAction.START, "SM-A346E"), lan.sent.last())
    }
}

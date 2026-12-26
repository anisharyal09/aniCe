// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies Guest LAN handshake expiry, conflict guards, and symmetric TTL drain on Android.
package io.github.anisharyal09.anice.infrastructure.connections

import io.github.anisharyal09.anice.features.clipboard.ClipboardController
import io.github.anisharyal09.anice.features.clipboard.ClipboardHistory
import io.github.anisharyal09.anice.features.clipboard.ClipboardPreferences
import io.github.anisharyal09.anice.features.clipboard.ClipboardSample
import io.github.anisharyal09.anice.features.clipboard.NativeClipboard
import io.github.anisharyal09.anice.features.transfer.TransferAutoReceivePreferences
import io.github.anisharyal09.anice.features.transfer.TransferController
import io.github.anisharyal09.anice.features.transfer.TransferMessage
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.session.SessionProfile
import io.github.anisharyal09.anice.infrastructure.identity.IdentityCrypto
import io.github.anisharyal09.anice.infrastructure.identity.IdentityJournal
import io.github.anisharyal09.anice.infrastructure.identity.IdentityKeyStore
import io.github.anisharyal09.anice.infrastructure.identity.IdentityMetadataStore
import io.github.anisharyal09.anice.infrastructure.identity.IdentityService
import io.github.anisharyal09.anice.infrastructure.identity.KeyProtection
import io.github.anisharyal09.anice.infrastructure.lan.LanEndpoint
import io.github.anisharyal09.anice.infrastructure.pairing.EphemeralPeerStore
import io.github.anisharyal09.anice.infrastructure.pairing.GuestExpiryState
import io.github.anisharyal09.anice.infrastructure.pairing.GuestPeerRecord
import io.github.anisharyal09.anice.infrastructure.pairing.GuestQR
import io.github.anisharyal09.anice.infrastructure.session.SessionHandshakeEngine
import java.net.InetAddress
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class GuestLanTests {
    private class MemoryKeys : IdentityKeyStore {
        val values = mutableMapOf<String, KeyPair>()
        override fun aliases() = values.keys.toSet()
        override fun create(alias: String) {
            values[alias] = KeyPairGenerator.getInstance("EC").run {
                initialize(ECGenParameterSpec("secp256r1"))
                generateKeyPair()
            }
        }
        override fun publicKey(alias: String) = values[alias]?.let { IdentityCrypto.exportPublicKey(it.public) }
        override fun protection(alias: String) = KeyProtection.PLATFORM
        override fun sign(alias: String, message: ByteArray): ByteArray =
            Signature.getInstance("SHA256withECDSA").run {
                initSign(values[alias]!!.private)
                update(message)
                sign()
            }
        override fun delete(alias: String) { values.remove(alias) }
    }

    private class MemoryMetadata : IdentityMetadataStore {
        var record: IdentityJournal? = null
        override fun read() = record
        override fun write(journal: IdentityJournal) { record = journal }
    }

    private fun makeIdentity(name: String = "Guest Phone"): IdentityService =
        IdentityService(MemoryMetadata(), MemoryKeys(), { name })

    private fun generatePeer(id: String, name: String): DeviceIdentity {
        val gen = KeyPairGenerator.getInstance("EC")
        gen.initialize(ECGenParameterSpec("secp256r1"))
        val kp = gen.generateKeyPair()
        val raw = IdentityCrypto.exportPublicKey(kp.public)
        val b64 = Base64.getEncoder().encodeToString(raw)
        val fp = MessageDigest.getInstance("SHA-256").digest(raw).joinToString("") { "%02x".format(it) }
        return DeviceIdentity(id, name, "macos", b64, fp)
    }

    @Test
    fun guestInitiatorRespectsEphemeralExpiry() = runBlocking {
        val identity = makeIdentity("Guest Phone")
        val local = identity.getOrCreateIdentity().identity
        val peer = generatePeer("mac-1", "Mac")
        val store = EphemeralPeerStore()
        assertTrue(
            store.commit(
                store.wipeGeneration,
                GuestPeerRecord(
                    peer = peer,
                    localFingerprint = local.fingerprint,
                    ttlMinutes = 1,
                    committedAtMillis = 1_000L,
                    expiresAtMillis = 61_000L,
                    sessionPort = 9000,
                    ipv4Hints = listOf("127.0.0.1"),
                ),
            ),
        )

        var now = 10_000L
        SessionHandshakeEngine.guestInitiator(
            identity = identity,
            ephemeralStore = store,
            selected = peer,
            now = { now },
            wallClockMillis = { now },
        )
        assertEquals(listOf(peer), store.activePeers(local.fingerprint, now))

        now = 62_000L
        assertTrue(store.activePeers(local.fingerprint, now).isEmpty())
    }

    @Test
    fun controllerRejectsConflictingFingerprintAndInvalidQr() {
        val identity = makeIdentity("Guest Phone")
        val macPeer = generatePeer("primary-mac", "Primary Mac")
        val controller =
            GuestLanController(
                context = null,
                identity = identity,
                isConflictingFingerprint = { it.equals(macPeer.fingerprint, ignoreCase = true) },
            )

        controller.joinWithQR("not-a-valid-qr")
        assertEquals("Invalid guest QR code.", controller.status)
        assertEquals(GuestPhase.IDLE, controller.phase)

        val macFpBytes = ByteArray(32) { i -> macPeer.fingerprint.substring(i * 2, i * 2 + 2).toInt(16).toByte() }
        val qr =
            GuestQR(
                ttlMinutes = 60,
                bootstrapPort = 4000,
                sessionPort = 4001,
                rendezvous = ByteArray(16) { 1 },
                secret = ByteArray(32) { 2 },
                macFingerprint = macFpBytes,
                ipv4s = listOf(byteArrayOf(192.toByte(), 168.toByte(), 1, 10)),
            )
        controller.joinWithQR(qr.text())
        assertEquals("This Mac is already paired as a primary or trusted device.", controller.status)
        assertEquals(GuestPhase.IDLE, controller.phase)
    }

    @Test
    fun endSessionWipesEphemeralStoreAndResetsDrainState() {
        val identity = makeIdentity("Guest Phone")
        val local = identity.getOrCreateIdentity().identity
        val store = EphemeralPeerStore()
        val peer = generatePeer("mac-2", "Guest Mac")
        assertTrue(
            store.commit(
                store.wipeGeneration,
                GuestPeerRecord(
                    peer = peer,
                    localFingerprint = local.fingerprint,
                    ttlMinutes = 1,
                    committedAtMillis = 1_000L,
                    expiresAtMillis = 61_000L,
                    sessionPort = 9000,
                    ipv4Hints = listOf("127.0.0.1"),
                ),
            ),
        )
        assertEquals(GuestExpiryState.ENTER_DRAIN, store.evaluateExpiry(61_000L, transferBusy = true))

        var ended = false
        val controller =
            GuestLanController(
                context = null,
                identity = identity,
                ephemeralStore = store,
                onSessionEnded = { ended = true },
            )
        controller.endSession("User ended")
        assertNull(store.current)
        assertTrue(ended)
        assertFalse(controller.draining)
        assertEquals(GuestPhase.IDLE, controller.phase)
        assertEquals(ConnectionState.DISCONNECTED, controller.state)
    }

    @Test
    fun guestFeatureDispatchAcceptsLanTransportAndNegotiatesCapabilities() = runBlocking {
        assertEquals("lan", GuestLanController.TRANSPORT_NAME)
        val dispatch = FeatureDispatch(now = { 0L }, presentation = Dispatchers.Unconfined)
        val transfer =
            TransferController(
                context = null,
                dispatcher = Dispatchers.Unconfined,
                allowAutoReceive = false,
                useCustomDestinationPreferences = false,
                customAutoReceivePreferences = TransferAutoReceivePreferences(storage = null, defaultEnabled = false),
            )
        val nativeClipboard =
            object : NativeClipboard {
                override fun token(): String? = null
                override fun read(): ClipboardSample? = null
                override fun write(text: String, sensitive: Boolean): Boolean = false
                override fun observe(enabled: Boolean, changed: () -> Unit) {}
            }
        val clipboard =
            ClipboardController(
                native = nativeClipboard,
                preferences = ClipboardPreferences(storage = null),
                dispatcher = Dispatchers.Unconfined,
                history = ClipboardHistory(dispatcher = Dispatchers.Unconfined),
                allowAutomatic = false,
                allowOpenLink = false,
            )
        dispatch.register(transfer)
        dispatch.register(clipboard)

        val peer = generatePeer("mac-guest", "Guest Mac")
        val descriptor = ChannelDescriptor(
            "guest-1",
            GuestLanController.TRANSPORT_NAME,
            peer,
            SessionProfile.LAN_TRANSFER_512.maximumPlaintext,
        )
        dispatch.available(descriptor) { _ -> }

        assertTrue(transfer.peerConnected)
        assertFalse(transfer.peerCompatible)

        val capability = TransferMessage.capability(version = 4L, maxChunkBytes = 524288L, maxWindow = 8L)
            .encode(524288)
        dispatch.handle(GuestLanController.TRANSPORT_NAME, "guest-1", capability)

        assertTrue(transfer.peerConnected)
        assertTrue(transfer.peerCompatible)
        assertTrue(clipboard.connected(peer))
        transfer.invalidate()
        clipboard.shutdown()
    }

    @Test
    fun foregroundChangedFalseKeepsGuestSessionAlive() {
        val identity = makeIdentity("Guest Phone")
        val local = identity.getOrCreateIdentity().identity
        val store = EphemeralPeerStore()
        val peer = generatePeer("mac-bg", "Background Mac")
        assertTrue(
            store.commit(
                store.wipeGeneration,
                GuestPeerRecord(
                    peer = peer,
                    localFingerprint = local.fingerprint,
                    ttlMinutes = 30,
                    committedAtMillis = 1_000L,
                    expiresAtMillis = 1_801_000L,
                    sessionPort = 9000,
                    ipv4Hints = listOf("127.0.0.1"),
                ),
            ),
        )
        var ended = false
        val controller =
            GuestLanController(
                context = null,
                identity = identity,
                ephemeralStore = store,
                onSessionEnded = { ended = true },
            )
        controller.foregroundChanged(false)
        controller.screenLocked()
        assertFalse(ended)
        assertEquals(peer, store.current?.peer)
    }

    @Test
    fun mergePinHostDeduplicatesMultiAddressMacAndPrefersIpv4() {
        val unsafeField = sun.misc.Unsafe::class.java.getDeclaredField("theUnsafe").apply { isAccessible = true }
        val unsafe = unsafeField.get(null) as sun.misc.Unsafe
        val network = unsafe.allocateInstance(android.net.Network::class.java) as android.net.Network

        val v6LinkLocal = InetAddress.getByName("fe80::1")
        val v4 = InetAddress.getByName("192.168.1.42")
        val v6Ula = InetAddress.getByName("fd00::42")
        val otherV4 = InetAddress.getByName("192.168.1.99")

        var hosts = emptyList<GuestPinHost>()
        hosts = mergePinHost(hosts, LanEndpoint(network, v6LinkLocal, 51000, SessionProfile.LAN_TRANSFER_512, "Anishs-Mac"))
        hosts = mergePinHost(hosts, LanEndpoint(network, v4, 51000, SessionProfile.LAN_TRANSFER_512, "Anishs-Mac"))
        hosts = mergePinHost(hosts, LanEndpoint(network, v6Ula, 51000, SessionProfile.LAN_TRANSFER_512, "Anishs-Mac"))
        hosts = mergePinHost(hosts, LanEndpoint(network, otherV4, 51001, SessionProfile.LAN_TRANSFER_512, "Other-Mac"))

        assertEquals(2, hosts.size)
        assertEquals("Anishs-Mac", hosts[0].serviceName)
        assertEquals(listOf(v4, v6LinkLocal, v6Ula), hosts[0].addresses)
        assertEquals("Other-Mac", hosts[1].serviceName)
        assertEquals(listOf(otherV4), hosts[1].addresses)
    }

    @Test
    fun automaticReconnectAndTtlExpiryEndSessionAndNotifyTeardown() {
        val identity = makeIdentity("Guest Phone")
        val local = identity.getOrCreateIdentity().identity
        val store = EphemeralPeerStore()
        val peer = generatePeer("mac-exp", "Expiring Mac")
        var now = 1_000L
        assertTrue(
            store.commit(
                store.wipeGeneration,
                GuestPeerRecord(
                    peer = peer,
                    localFingerprint = local.fingerprint,
                    ttlMinutes = 1,
                    committedAtMillis = 1_000L,
                    expiresAtMillis = 61_000L,
                    sessionPort = 9000,
                    ipv4Hints = listOf("127.0.0.1"),
                ),
            ),
        )
        var endedCount = 0
        val controller =
            GuestLanController(
                context = null,
                identity = identity,
                ephemeralStore = store,
                elapsedRealtime = { now },
                wifiNetworkProvider = { null },
                onSessionEnded = { endedCount++ },
            )

        // Automatic reconnect without Wi-Fi ends the session and stops background service.
        controller.reconnect(automatic = true)
        assertEquals(1, endedCount)
        assertEquals(GuestPhase.IDLE, controller.phase)
        assertNull(store.current)

        // Re-commit with expired clock: even manual reconnect immediately ends the session.
        assertTrue(
            store.commit(
                store.wipeGeneration,
                GuestPeerRecord(
                    peer = peer,
                    localFingerprint = local.fingerprint,
                    ttlMinutes = 1,
                    committedAtMillis = 1_000L,
                    expiresAtMillis = 61_000L,
                    sessionPort = 9000,
                    ipv4Hints = listOf("127.0.0.1"),
                ),
            ),
        )
        now = 62_000L
        controller.reconnect(automatic = false)
        assertEquals(2, endedCount)
        assertEquals(GuestPhase.IDLE, controller.phase)
        assertNull(store.current)
    }
}

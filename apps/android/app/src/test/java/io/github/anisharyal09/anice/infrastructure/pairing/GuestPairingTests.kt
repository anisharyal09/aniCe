// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies Guest LAN QR, 0x10 framing, domain separation, EphemeralPeerStore, and GuestPairingEngine bounds.
package io.github.anisharyal09.anice.infrastructure.pairing

import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.identity.IdentityCrypto
import io.github.anisharyal09.anice.infrastructure.identity.IdentityJournal
import io.github.anisharyal09.anice.infrastructure.identity.IdentityKeyStore
import io.github.anisharyal09.anice.infrastructure.identity.IdentityMetadataStore
import io.github.anisharyal09.anice.infrastructure.identity.IdentityService
import io.github.anisharyal09.anice.infrastructure.identity.KeyProtection
import io.github.anisharyal09.anice.infrastructure.session.SessionException
import java.math.BigInteger
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECPrivateKeySpec
import java.util.Base64
import java.util.UUID
import javax.crypto.KeyAgreement
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class GuestPairingTests {
    private val vector =
        JSONObject(
            javaClass.classLoader!!.getResource("lan/guest-lan-vectors.json")!!.readText()
        )

    private fun hex(value: String): ByteArray =
        value.chunked(2).map { it.toInt(16).toByte() }.toByteArray()

    private class MemoryKeys : IdentityKeyStore {
        val values = mutableMapOf<String, KeyPair>()

        override fun aliases() = values.keys.toSet()

        override fun create(alias: String) {
            values[alias] =
                KeyPairGenerator.getInstance("EC").run {
                    initialize(ECGenParameterSpec("secp256r1"))
                    generateKeyPair()
                }
        }

        override fun publicKey(alias: String) =
            values[alias]?.let { IdentityCrypto.exportPublicKey(it.public) }

        override fun protection(alias: String) = KeyProtection.PLATFORM

        override fun sign(alias: String, message: ByteArray): ByteArray =
            Signature.getInstance("SHA256withECDSA").run {
                initSign(values[alias]!!.private)
                update(message)
                sign()
            }

        override fun delete(alias: String) {
            values.remove(alias)
        }
    }

    private class MemoryMetadata : IdentityMetadataStore {
        var record: IdentityJournal? = null

        override fun read() = record

        override fun write(journal: IdentityJournal) {
            record = journal
        }
    }

    private fun makeAndroidIdentity(name: String): IdentityService {
        val keys = MemoryKeys()
        val meta = MemoryMetadata()
        return IdentityService(meta, keys, { name })
    }

    private fun makeMacPeer(name: String = "Host Mac"): Pair<DeviceIdentity, KeyPair> {
        val keyPair =
            KeyPairGenerator.getInstance("EC").run {
                initialize(ECGenParameterSpec("secp256r1"))
                generateKeyPair()
            }
        val pubBytes = IdentityCrypto.exportPublicKey(keyPair.public)
        val fpHex = PairingCodec.hash(pubBytes).joinToString("") { "%02x".format(it) }
        val peer =
            DeviceIdentity(
                deviceId = UUID.randomUUID().toString().lowercase(),
                deviceName = name,
                platform = "macos",
                publicKey = Base64.getEncoder().encodeToString(pubBytes),
                fingerprint = fpHex,
            )
        return peer to keyPair
    }

    private fun signWith(keyPair: KeyPair, message: ByteArray): ByteArray =
        Signature.getInstance("SHA256withECDSA").run {
            initSign(keyPair.private)
            update(message)
            sign()
        }

    @Test
    fun guestQrAndBootstrapFrameVectors() {
        assertEquals(1, vector.getInt("fixtureVersion"))

        val validQR = vector.getJSONArray("validQR")
        assertTrue(validQR.length() >= 5)
        repeat(validQR.length()) { i ->
            val row = validQR.getJSONObject(i)
            val qr = GuestQR.decode(row.getString("text"))
            assertEquals(row.getString("text"), qr.text())
            assertEquals(row.getInt("ttlMinutes"), qr.ttlMinutes)
            assertEquals(row.getInt("bootstrapPort"), qr.bootstrapPort)
            assertEquals(row.getInt("sessionPort"), qr.sessionPort)
            assertEquals(row.getInt("ipv4Count"), qr.ipv4s.size)
        }

        val invalidQR = vector.getJSONArray("invalidQR")
        assertTrue(invalidQR.length() >= 15)
        repeat(invalidQR.length()) { i ->
            val row = invalidQR.getJSONObject(i)
            try {
                GuestQR.decode(row.getString("text"))
                fail("Expected rejection for ${row.getString("name")}")
            } catch (_: IllegalArgumentException) {}
        }

        val validFrames = vector.getJSONArray("validFrames")
        assertTrue(validFrames.length() >= 4)
        repeat(validFrames.length()) { i ->
            val row = validFrames.getJSONObject(i)
            val frame = hex(row.getString("frameHex"))
            val framer = GuestBootstrapFramer()
            val payload = framer.feed(frame, 0, frame.size)
            assertEquals(frame.size, framer.consumed)
            assertArrayEquals(hex(row.getString("payloadHex")), payload)
            framer.end()
        }

        val invalidFrames = vector.getJSONArray("invalidFrames")
        assertTrue(invalidFrames.length() >= 12)
        repeat(invalidFrames.length()) { i ->
            val row = invalidFrames.getJSONObject(i)
            val frame = hex(row.getString("frameHex"))
            try {
                val framer = GuestBootstrapFramer()
                var offset = 0
                while (offset < frame.size) {
                    framer.feed(frame, offset, frame.size - offset)
                    offset += framer.consumed
                }
                framer.end()
                fail("Expected rejection for ${row.getString("name")}")
            } catch (_: SessionException) {}
        }
    }

    @Test
    fun guestCryptoTraceAndCrossDomainRejection() {
        val qrCrypto = vector.getJSONObject("qrCrypto")
        val transcript = hex(qrCrypto.getString("transcriptHex"))
        val h = hex(qrCrypto.getString("transcriptHashHex"))
        val bootstrapKey = hex(qrCrypto.getString("bootstrapKeyHex"))
        assertArrayEquals(h, PairingCodec.hash(transcript))

        val serverPublic = IdentityCrypto.publicKey(hex(qrCrypto.getString("serverPublicHex"))) as ECPublicKey
        val clientPrivate =
            KeyFactory.getInstance("EC")
                .generatePrivate(ECPrivateKeySpec(BigInteger.ONE, serverPublic.params))
        val shared =
            KeyAgreement.getInstance("ECDH").run {
                init(clientPrivate)
                doPhase(serverPublic, true)
                generateSecret()
            }
        val derived =
            PairingCodec.hkdf(
                shared,
                hex(qrCrypto.getString("secretHex")),
                PairingCodec.fields(PairingDomain.GUEST.qrBootstrapInfo.toByteArray(), h),
            )
        assertArrayEquals(bootstrapKey, derived)
        assertArrayEquals(
            hex(qrCrypto.getString("serverMacHex")),
            PairingCodec.mac(
                PairingCodec.derive(bootstrapKey, "server-auth", h, PairingDomain.GUEST),
                transcript,
            ),
        )
        assertArrayEquals(
            hex(qrCrypto.getString("clientMacHex")),
            PairingCodec.mac(
                PairingCodec.derive(bootstrapKey, "client-auth", h, PairingDomain.GUEST),
                transcript,
            ),
        )

        val guestClient = PairingChannel(bootstrapKey, transcript, false, PairingDomain.GUEST)
        val guestServer = PairingChannel(bootstrapKey, transcript, true, PairingDomain.GUEST)
        val standardServer = PairingChannel(bootstrapKey, transcript, true, PairingDomain.STANDARD)
        assertArrayEquals(hex(qrCrypto.getString("confirmationHex")), guestClient.confirm())
        val wire = guestClient.seal(PairingCodec.message(12))
        assertArrayEquals(hex(qrCrypto.getString("encryptedApprovalHex")), wire)
        try {
            standardServer.open(wire)
            fail("Standard channel must reject guest ciphertext")
        } catch (_: Exception) {}
        assertArrayEquals(PairingCodec.message(12), guestServer.open(wire))

        val clientId = qrCrypto.getString("clientIdentityJson").toByteArray()
        val serverId = qrCrypto.getString("serverIdentityJson").toByteArray()
        val ttl = qrCrypto.getInt("ttlMinutes")
        val port = qrCrypto.getInt("sessionPort")
        assertArrayEquals(
            hex(qrCrypto.getString("clientProofInputHex")),
            PairingCodec.guestProof(h, clientId, serverId, ttl, port, 1),
        )
        assertArrayEquals(
            hex(qrCrypto.getString("serverProofInputHex")),
            PairingCodec.guestProof(h, clientId, serverId, ttl, port, 2),
        )
        assertFalse(
            PairingCodec.guestProof(h, clientId, serverId, ttl, port, 1)
                .contentEquals(PairingCodec.guestProof(h, clientId, serverId, ttl + 1, port, 1))
        )
        assertFalse(
            PairingCodec.guestProof(h, clientId, serverId, ttl, port, 1)
                .contentEquals(PairingCodec.guestProof(h, clientId, serverId, ttl, port + 1, 1))
        )

        val pinCrypto = vector.getJSONObject("pinCrypto")
        val pinHash = hex(pinCrypto.getString("transcriptHashHex"))
        val pinKey = hex(pinCrypto.getString("bootstrapKeyHex"))
        assertArrayEquals(
            hex(pinCrypto.getString("confirmKeyHex")),
            PairingCodec.derive(pinKey, "channel-confirm", pinHash, PairingDomain.GUEST),
        )
    }

    @Test
    fun ephemeralStoreTtlDrainStallCapAndWipeFencing() {
        val store = EphemeralPeerStore()
        val local = makeAndroidIdentity("Phone").getOrCreateIdentity().identity
        val (peer, _) = makeMacPeer("Mac")
        val gen0 = store.wipeGeneration
        store.wipe()

        val record =
            GuestPeerRecord(
                peer = peer,
                localFingerprint = local.fingerprint,
                ttlMinutes = 15,
                committedAtMillis = 1_000L,
                expiresAtMillis = 901_000L,
                sessionPort = 45124,
                ipv4Hints = listOf("192.168.1.10"),
            )
        assertFalse(store.commit(gen0, record))
        assertNull(store.current)

        assertTrue(store.commit(store.wipeGeneration, record))
        assertEquals(1, store.activePeers(local.fingerprint, 500_000L).size)
        assertEquals(GuestExpiryState.ACTIVE, store.evaluateExpiry(900_999L, true))
        assertEquals(GuestExpiryState.EXPIRED, store.evaluateExpiry(901_000L, false))
        assertEquals(GuestExpiryState.ENTER_DRAIN, store.evaluateExpiry(901_000L, true))
        assertEquals(GuestExpiryState.DRAINING, store.evaluateExpiry(910_000L, true))
        assertEquals(GuestExpiryState.EXPIRED, store.evaluateExpiry(916_000L, true))
        assertTrue(store.activePeers(local.fingerprint, 916_000L).isEmpty())

        store.wipe()
        assertTrue(store.commit(store.wipeGeneration, record))
        assertEquals(GuestExpiryState.ENTER_DRAIN, store.evaluateExpiry(901_000L, true))
        store.noteTransferProgress(1_195_000L)
        assertEquals(GuestExpiryState.DRAINING, store.evaluateExpiry(1_200_000L, true))
        assertEquals(GuestExpiryState.EXPIRED, store.evaluateExpiry(1_201_000L, true))
    }

    @Test
    fun guestPairingEngineRejectsConflictsAndType13Receipt() {
        val (macPub, macKeys) = makeMacPeer("Host Mac")
        val phoneIdentity = makeAndroidIdentity("Guest Phone")
        val store = EphemeralPeerStore()

        val qr =
            GuestQR(
                ttlMinutes = 30,
                bootstrapPort = 45123,
                sessionPort = 45124,
                rendezvous = PairingCodec.random(16),
                secret = PairingCodec.random(32),
                macFingerprint = hex(macPub.fingerprint),
                ipv4s = listOf(byteArrayOf(192.toByte(), 168.toByte(), 1, 10)),
            )

        // Early QR conflict rejection before any networking.
        try {
            GuestPairingEngine(
                method = PairingMethod.QR,
                qr = qr,
                pin = byteArrayOf(),
                identity = phoneIdentity,
                ephemeralStore = store,
                isConflictingFingerprint = {
                    EphemeralPeerStore.isConflictingFingerprint(it, listOf(macPub), null)
                },
                send = {},
                event = { _, _ -> },
            )
            fail("Expected early QR conflict rejection")
        } catch (_: IllegalArgumentException) {}

        // Full QR handshake through GuestPairingEngine commits ephemeral trust and rejects type 13.
        val serverKey =
            KeyPairGenerator.getInstance("EC").run {
                initialize(ECGenParameterSpec("secp256r1"))
                generateKeyPair()
            }
        val serverNonce = PairingCodec.random(32)
        val sent = mutableListOf<ByteArray>()
        var approvedTtl: Int? = null
        var pairedPeer: DeviceIdentity? = null
        val engine =
            GuestPairingEngine(
                method = PairingMethod.QR,
                qr = qr,
                pin = byteArrayOf(),
                identity = phoneIdentity,
                ephemeralStore = store,
                send = { sent.add(it) },
                event = { state, peer -> if (state == "paired") pairedPeer = peer },
                onApproval = { _, ttl -> approvedTtl = ttl },
                nowMillis = { 10_000L },
            )
        engine.receive(
            PairingCodec.message(
                2,
                byteArrayOf(1),
                qr.rendezvous,
                serverNonce,
                PairingCodec.number(30, 2),
                PairingCodec.number(45124, 2),
            )
        )
        val clientHello = PairingCodec.unpack(sent.last(), 3, 4)
        val t =
            PairingCodec.fields(
                PairingDomain.GUEST.transcriptPrefix.toByteArray(),
                byteArrayOf(1),
                qr.rendezvous,
                PairingCodec.number(30, 2),
                PairingCodec.number(45124, 2),
                clientHello[2],
                serverNonce,
                clientHello[3],
                IdentityCrypto.exportPublicKey(serverKey.public),
            )
        val h = PairingCodec.hash(t)
        val shared =
            KeyAgreement.getInstance("ECDH").run {
                init(serverKey.private)
                doPhase(IdentityCrypto.publicKey(clientHello[3]), true)
                generateSecret()
            }
        val bootstrap =
            PairingCodec.hkdf(
                shared,
                qr.secret,
                PairingCodec.fields(PairingDomain.GUEST.qrBootstrapInfo.toByteArray(), h),
            )
        val serverMac =
            PairingCodec.mac(
                PairingCodec.derive(bootstrap, "server-auth", h, PairingDomain.GUEST), t)
        engine.receive(
            PairingCodec.message(
                4,
                serverNonce,
                IdentityCrypto.exportPublicKey(serverKey.public),
                serverMac,
            )
        )
        val clientFinish = PairingCodec.unpack(sent.last(), 5, 1)
        assertArrayEquals(
            PairingCodec.mac(
                PairingCodec.derive(bootstrap, "client-auth", h, PairingDomain.GUEST), t),
            clientFinish[0],
        )
        val serverChannel = PairingChannel(bootstrap, t, true, PairingDomain.GUEST)
        engine.receive(PairingCodec.message(6, serverChannel.confirm()))
        val clientIdMsg = serverChannel.open(sent.last())
        val clientIdBytes = PairingCodec.unpack(clientIdMsg, 10, 1)[0]
        val macBytes = macPub.toJson().toString().toByteArray()
        engine.receive(serverChannel.seal(PairingCodec.message(10, macBytes)))
        val clientProofMsg = serverChannel.open(sent.last())
        assertEquals(11, clientProofMsg[0].toInt())
        val macSig =
            signWith(
                macKeys,
                PairingCodec.guestProof(
                    serverChannel.hash, clientIdBytes, macBytes, 30, 45124, 2))
        engine.receive(serverChannel.seal(PairingCodec.message(11, macSig)))
        assertEquals(30, approvedTtl)

        // Type 13 receipt must be rejected.
        try {
            engine.receive(serverChannel.seal(PairingCodec.message(13, ByteArray(64))))
            fail("Expected type 13 receipt rejection")
        } catch (_: IllegalArgumentException) {}
        catch (_: PairingException) {}

        // Note: engine rejected type 13 cleanly; run a second clean approval commit.
        val store2 = EphemeralPeerStore()
        val sent2 = mutableListOf<ByteArray>()
        var paired2: DeviceIdentity? = null
        val engine2 =
            GuestPairingEngine(
                method = PairingMethod.QR,
                qr = qr,
                pin = byteArrayOf(),
                identity = phoneIdentity,
                ephemeralStore = store2,
                send = { sent2.add(it) },
                event = { state, peer -> if (state == "paired") paired2 = peer },
                nowMillis = { 10_000L },
            )
        engine2.receive(
            PairingCodec.message(
                2,
                byteArrayOf(1),
                qr.rendezvous,
                serverNonce,
                PairingCodec.number(30, 2),
                PairingCodec.number(45124, 2),
            )
        )
        val ch2 = PairingCodec.unpack(sent2.last(), 3, 4)
        val t2 =
            PairingCodec.fields(
                PairingDomain.GUEST.transcriptPrefix.toByteArray(),
                byteArrayOf(1),
                qr.rendezvous,
                PairingCodec.number(30, 2),
                PairingCodec.number(45124, 2),
                ch2[2],
                serverNonce,
                ch2[3],
                IdentityCrypto.exportPublicKey(serverKey.public),
            )
        val h2 = PairingCodec.hash(t2)
        val sh2 =
            KeyAgreement.getInstance("ECDH").run {
                init(serverKey.private)
                doPhase(IdentityCrypto.publicKey(ch2[3]), true)
                generateSecret()
            }
        val b2 =
            PairingCodec.hkdf(
                sh2,
                qr.secret,
                PairingCodec.fields(PairingDomain.GUEST.qrBootstrapInfo.toByteArray(), h2),
            )
        val sm2 =
            PairingCodec.mac(PairingCodec.derive(b2, "server-auth", h2, PairingDomain.GUEST), t2)
        engine2.receive(
            PairingCodec.message(4, serverNonce, IdentityCrypto.exportPublicKey(serverKey.public), sm2))
        val sc2 = PairingChannel(b2, t2, true, PairingDomain.GUEST)
        engine2.receive(PairingCodec.message(6, sc2.confirm()))
        val cIdBytes2 = PairingCodec.unpack(sc2.open(sent2.last()), 10, 1)[0]
        engine2.receive(sc2.seal(PairingCodec.message(10, macBytes)))
        val sig2 =
            signWith(
                macKeys,
                PairingCodec.guestProof(sc2.hash, cIdBytes2, macBytes, 30, 45124, 2))
        engine2.receive(sc2.seal(PairingCodec.message(11, sig2)))
        engine2.approve()
        engine2.receive(sc2.seal(PairingCodec.message(12)))
        assertEquals(macPub, paired2)
        assertEquals(macPub, store2.current?.peer)
        assertEquals(30, store2.current?.ttlMinutes)
        assertEquals(45124, store2.current?.sessionPort)
        assertNull(pairedPeer)
    }
}

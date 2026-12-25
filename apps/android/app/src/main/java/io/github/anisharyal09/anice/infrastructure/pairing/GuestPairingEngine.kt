// SPDX-License-Identifier: GPL-3.0-or-later
// Authenticates Guest LAN invitations and commits domain-separated ephemeral RAM trust.
package io.github.anisharyal09.anice.infrastructure.pairing

import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.identity.IdentityCrypto
import io.github.anisharyal09.anice.infrastructure.identity.IdentityService
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.spec.ECGenParameterSpec
import javax.crypto.KeyAgreement
import org.json.JSONObject

class GuestPairingEngine(
    private val method: PairingMethod,
    private val qr: GuestQR?,
    private var pin: ByteArray,
    private val identity: IdentityService,
    private val ephemeralStore: EphemeralPeerStore,
    private val ipv4Hints: List<String> = emptyList(),
    private val isConflictingPeer: (DeviceIdentity) -> Boolean = { false },
    private val isConflictingFingerprint: (String) -> Boolean = { false },
    private val send: (ByteArray) -> Unit,
    private val event: (String, DeviceIdentity?) -> Unit,
    private val onApproval: (DeviceIdentity, Int) -> Unit = { _, _ -> },
    private val isCurrent: () -> Boolean = { true },
    private val nowMillis: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    private val local = identity.getOrCreateIdentity().identity
    private val localBytes = local.toJson().toString().toByteArray()
    private val expectedWipeGeneration = ephemeralStore.wipeGeneration
    private var stage = 0
    private var ttlMinutes = qr?.ttlMinutes ?: 0
    private var sessionPort = qr?.sessionPort ?: 0
    private var rendezvous = byteArrayOf()
    private var serverNonce = byteArrayOf()
    private var clientNonce = byteArrayOf()
    private var clientPublic = byteArrayOf()
    private var serverPublic = byteArrayOf()
    private var ephemeral: KeyPair? = null
    private var pake: ByteArray? = null
    private var channel: PairingChannel? = null
    private var peer: DeviceIdentity? = null
    private var peerBytes: ByteArray? = null
    private var proofVerified = false
    private var localApproved = false
    private var peerApproved = false
    private var committed = false

    init {
        require(method == PairingMethod.QR || method == PairingMethod.PIN)
        if (method == PairingMethod.QR) {
            val nonNullQr = requireNotNull(qr)
            val fpHex = nonNullQr.macFingerprint.joinToString("") { "%02x".format(it) }
            require(!isConflictingFingerprint(fpHex)) { "Conflicting primary or trusted peer" }
        }
    }

    @Synchronized
    fun receive(data: ByteArray) {
        check(stage >= 0 && isCurrent() && ephemeralStore.current == null)
        when (stage) {
            0 -> {
                val f = PairingCodec.unpack(data, 2, 5)
                require(
                    f[0].contentEquals(byteArrayOf(method.wire.toByte())) &&
                        f[1].size == 16 &&
                        f[2].size == 32 &&
                        f[3].size == 2 &&
                        f[4].size == 2
                )
                val invitedTtl = PairingCodec.integer(f[3]).toInt()
                val invitedPort = PairingCodec.integer(f[4]).toInt()
                require(invitedTtl in 0..GuestQR.MAX_TTL_MINUTES && invitedPort in 1..65535)
                if (qr != null) {
                    require(
                        f[1].contentEquals(qr.rendezvous) &&
                            invitedTtl == qr.ttlMinutes &&
                            invitedPort == qr.sessionPort
                    )
                }
                ttlMinutes = invitedTtl
                sessionPort = invitedPort
                rendezvous = f[1]
                serverNonce = f[2]
                clientNonce = PairingCodec.random(32)
                if (method == PairingMethod.QR) {
                    ephemeral =
                        KeyPairGenerator.getInstance("EC").run {
                            initialize(ECGenParameterSpec("secp256r1"))
                            generateKeyPair()
                        }
                    clientPublic = IdentityCrypto.exportPublicKey(ephemeral!!.public)
                } else {
                    val out = PairingCodec.parse(NativePake.invoke(2, pin))
                    require(out.size == 2)
                    pake = out[0]
                    clientPublic = out[1]
                }
                stage = 1
                event("authenticating", null)
                send(
                    PairingCodec.message(
                        3,
                        byteArrayOf(method.wire.toByte()),
                        rendezvous,
                        clientNonce,
                        clientPublic,
                    )
                )
            }
            1 -> {
                val f = PairingCodec.unpack(data, 4, 3)
                require(f[0].contentEquals(serverNonce))
                serverPublic = f[1]
                val t = transcript()
                val h = PairingCodec.hash(t)
                val key: ByteArray
                val finish: ByteArray
                if (method == PairingMethod.QR) {
                    require(serverPublic.size == 65)
                    val shared =
                        KeyAgreement.getInstance("ECDH").run {
                            init(ephemeral!!.private)
                            doPhase(IdentityCrypto.publicKey(serverPublic), true)
                            generateSecret()
                        }
                    key =
                        PairingCodec.hkdf(
                            shared,
                            qr!!.secret,
                            PairingCodec.fields(PairingDomain.GUEST.qrBootstrapInfo.toByteArray(), h),
                        )
                    shared.fill(0)
                    ephemeral = null
                    require(
                        PairingCodec.equal(
                            f[2],
                            PairingCodec.mac(
                                PairingCodec.derive(key, "server-auth", h, PairingDomain.GUEST), t),
                        )
                    )
                    finish =
                        PairingCodec.mac(
                            PairingCodec.derive(key, "client-auth", h, PairingDomain.GUEST), t)
                } else {
                    require(f[2].isEmpty())
                    val out = PairingCodec.parse(NativePake.invoke(4, pake!!, pin, f[1], context()))
                    pake = null
                    pin.fill(0)
                    require(out.size == 2)
                    finish = out[0]
                    key =
                        PairingCodec.hkdf(
                            out[1], h, PairingDomain.GUEST.pinBootstrapContext.toByteArray())
                    out[1].fill(0)
                }
                channel = PairingChannel(key, t, false, PairingDomain.GUEST)
                stage = 2
                send(PairingCodec.message(5, finish))
            }
            2 -> {
                val f = PairingCodec.unpack(data, 6, 1)
                require(PairingCodec.equal(f[0], channel!!.confirm()))
                stage = 3
                send(channel!!.seal(PairingCodec.message(10, localBytes)))
            }
            else -> {
                val c = channel ?: throw PairingException()
                val plain = c.open(data)
                when (plain.firstOrNull()?.toInt()) {
                    10 -> {
                        require(peer == null)
                        val f = PairingCodec.unpack(plain, 10, 1)
                        require(f[0].size <= 2048)
                        val record =
                            DeviceIdentity.fromJson(JSONObject(String(f[0], Charsets.UTF_8)))
                        require(
                            record.platform == "macos" &&
                                record.deviceId != local.deviceId &&
                                !isConflictingPeer(record)
                        )
                        if (qr != null) {
                            require(
                                PairingCodec.equal(
                                    PairingCodec.hash(IdentityCrypto.decodeBase64(record.publicKey)),
                                    qr.macFingerprint,
                                )
                            )
                        }
                        peer = record
                        peerBytes = f[0]
                        val signed =
                            identity.sign(
                                PairingCodec.guestProof(
                                    c.hash, localBytes, f[0], ttlMinutes, sessionPort, 1))
                        require(signed.snapshot.identity == local)
                        send(c.seal(PairingCodec.message(11, signed.signature)))
                    }
                    11 -> {
                        require(!proofVerified && peer != null)
                        val f = PairingCodec.unpack(plain, 11, 1)
                        require(
                            IdentityCrypto.verify(
                                IdentityCrypto.decodeBase64(peer!!.publicKey),
                                PairingCodec.guestProof(
                                    c.hash, localBytes, peerBytes!!, ttlMinutes, sessionPort, 2),
                                f[0],
                            )
                        )
                        proofVerified = true
                        onApproval(peer!!, ttlMinutes)
                        event("approval", peer)
                    }
                    12 -> {
                        PairingCodec.unpack(plain, 12, 0)
                        require(proofVerified && !peerApproved)
                        peerApproved = true
                        tryCommit()
                    }
                    14 -> {
                        PairingCodec.unpack(plain, 14, 0)
                        close()
                        event("cancelled", null)
                    }
                    // Type 13 storage receipts and unknown inner messages are strictly rejected.
                    else -> throw PairingException()
                }
            }
        }
    }

    @Synchronized
    fun approve() {
        require(stage >= 3 && proofVerified && !localApproved && isCurrent())
        localApproved = true
        send(channel!!.seal(PairingCodec.message(12)))
        tryCommit()
    }

    @Synchronized
    fun cancel() {
        if (stage >= 3 && !committed) {
            channel?.let { runCatching { send(it.seal(PairingCodec.message(14))) } }
        }
        close()
    }

    @Synchronized
    fun close() {
        stage = -1
        ephemeral = null
        pin.fill(0)
        pake?.let { runCatching { NativePake.invoke(7, it) } }
        pake = null
        channel?.destroy()
        channel = null
        peer = null
        peerBytes = null
    }

    private fun tryCommit() {
        if (!localApproved || !peerApproved || !proofVerified || committed) return
        val remote = peer ?: return
        check(isCurrent())
        val now = nowMillis()
        val expiresAt = if (ttlMinutes == 0) null else now + ttlMinutes.toLong() * 60_000L
        val hints = qr?.ipv4Strings() ?: ipv4Hints
        val record =
            GuestPeerRecord(
                peer = remote,
                localFingerprint = local.fingerprint,
                ttlMinutes = ttlMinutes,
                committedAtMillis = now,
                expiresAtMillis = expiresAt,
                sessionPort = sessionPort,
                ipv4Hints = hints,
            )
        check(ephemeralStore.commit(expectedWipeGeneration, record))
        committed = true
        event("paired", remote)
        close()
    }

    private fun context() =
        PairingCodec.fields(
            PairingDomain.GUEST.pinBootstrapContext.toByteArray(),
            byteArrayOf(2),
            rendezvous,
            PairingCodec.number(ttlMinutes.toLong(), 2),
            PairingCodec.number(sessionPort.toLong(), 2),
            clientNonce,
            serverNonce,
        )

    private fun transcript() =
        if (method == PairingMethod.PIN) context()
        else
            PairingCodec.fields(
                PairingDomain.GUEST.transcriptPrefix.toByteArray(),
                byteArrayOf(1),
                rendezvous,
                PairingCodec.number(ttlMinutes.toLong(), 2),
                PairingCodec.number(sessionPort.toLong(), 2),
                clientNonce,
                serverNonce,
                clientPublic,
                serverPublic,
            )
}

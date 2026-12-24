// SPDX-License-Identifier: GPL-3.0-or-later
// Encodes Guest LAN QR invitations and frames bounded 0x10 pre-EDHOC bootstrap messages.
package io.github.anisharyal09.anice.infrastructure.pairing

import io.github.anisharyal09.anice.infrastructure.session.SessionException
import io.github.anisharyal09.anice.infrastructure.session.SessionFailure
import java.util.Base64

data class GuestQR(
    val ttlMinutes: Int,
    val bootstrapPort: Int,
    val sessionPort: Int,
    val rendezvous: ByteArray,
    val secret: ByteArray,
    val macFingerprint: ByteArray,
    val ipv4s: List<ByteArray>,
) {
    init {
        require(ttlMinutes in 0..MAX_TTL_MINUTES)
        require(bootstrapPort in 1..65535 && sessionPort in 1..65535 && bootstrapPort != sessionPort)
        require(rendezvous.size == 16 && secret.size == 32 && macFingerprint.size == 32)
        require(ipv4s.size <= MAX_IPV4_COUNT)
        val seen = HashSet<String>(ipv4s.size)
        for (ip in ipv4s) {
            require(isValidUnicastIPv4(ip))
            require(seen.add(ip.joinToString(".") { (it.toInt() and 255).toString() }))
        }
    }

    fun ipv4Strings(): List<String> = ipv4s.map { ip ->
        ip.joinToString(".") { (it.toInt() and 255).toString() }
    }

    fun text(): String {
        val total = 88 + 4 * ipv4s.size
        val raw = ByteArray(total)
        raw[0] = 1
        System.arraycopy(PairingCodec.number(ttlMinutes.toLong(), 2), 0, raw, 1, 2)
        System.arraycopy(PairingCodec.number(bootstrapPort.toLong(), 2), 0, raw, 3, 2)
        System.arraycopy(PairingCodec.number(sessionPort.toLong(), 2), 0, raw, 5, 2)
        System.arraycopy(rendezvous, 0, raw, 7, 16)
        System.arraycopy(secret, 0, raw, 23, 32)
        System.arraycopy(macFingerprint, 0, raw, 55, 32)
        raw[87] = ipv4s.size.toByte()
        for (i in ipv4s.indices) {
            System.arraycopy(ipv4s[i], 0, raw, 88 + 4 * i, 4)
        }
        return PREFIX + Base64.getUrlEncoder().withoutPadding().encodeToString(raw)
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is GuestQR) return false
        return ttlMinutes == other.ttlMinutes &&
            bootstrapPort == other.bootstrapPort &&
            sessionPort == other.sessionPort &&
            rendezvous.contentEquals(other.rendezvous) &&
            secret.contentEquals(other.secret) &&
            macFingerprint.contentEquals(other.macFingerprint) &&
            ipv4s.size == other.ipv4s.size &&
            ipv4s.indices.all { ipv4s[it].contentEquals(other.ipv4s[it]) }
    }

    override fun hashCode(): Int = text().hashCode()

    companion object {
        const val PREFIX = "anice:guest:1:"
        const val MAX_TTL_MINUTES = 1440
        const val MAX_IPV4_COUNT = 3

        fun isValidUnicastIPv4(ip: ByteArray): Boolean {
            if (ip.size != 4) return false
            val first = ip[0].toInt() and 255
            return first != 0 && first != 127 && first < 224
        }

        fun decode(text: String): GuestQR {
            require(text.startsWith(PREFIX))
            val body = text.substring(PREFIX.length)
            require(!body.contains('=') && body.length >= 118)
            val raw = Base64.getUrlDecoder().decode(body)
            require(raw.size >= 88 && raw[0] == 1.toByte())
            val ttl = PairingCodec.integer(raw.copyOfRange(1, 3)).toInt()
            val bPort = PairingCodec.integer(raw.copyOfRange(3, 5)).toInt()
            val sPort = PairingCodec.integer(raw.copyOfRange(5, 7)).toInt()
            val rendezvous = raw.copyOfRange(7, 23)
            val secret = raw.copyOfRange(23, 55)
            val fp = raw.copyOfRange(55, 87)
            val count = raw[87].toInt() and 255
            require(count <= MAX_IPV4_COUNT && raw.size == 88 + 4 * count)
            val ips = (0 until count).map { i -> raw.copyOfRange(88 + 4 * i, 88 + 4 * (i + 1)) }
            return GuestQR(ttl, bPort, sPort, rendezvous, secret, fp, ips).also {
                require(it.text() == text)
            }
        }
    }
}

class GuestBootstrapFramer(private val now: () -> Long = { System.nanoTime() / 1_000_000 }) {
    private val header = ByteArray(5)
    private var used = 0
    private var body: ByteArray? = null
    private var offset = 0
    private var cumulativeBytes = 0
    private var started = 0L
    private var failed = false

    var consumed = 0
        private set

    val nextDeadline: Long?
        get() = if (failed || used == 0) null else started + ASSEMBLY_TIMEOUT_MILLIS

    val readLimit: Int
        get() = if (used < 5) 5 - used else requireNotNull(body).size - offset

    private fun reject(reason: SessionFailure): Nothing {
        failed = true
        body = null
        throw SessionException(reason)
    }

    fun tick() {
        if (failed) throw SessionException(SessionFailure.CANCELLED)
        if (nextDeadline?.let { now() >= it } == true) reject(SessionFailure.EXPIRED)
    }

    fun feed(buffer: ByteArray, start: Int, length: Int): ByteArray? {
        tick()
        require(start >= 0 && length >= 0 && start <= buffer.size - length)
        consumed = 0
        while (consumed < length) {
            if (used == 0) started = now()
            if (used < 5) {
                val count = minOf(5 - used, length - consumed)
                System.arraycopy(buffer, start + consumed, header, used, count)
                used += count
                consumed += count
                if (header[0] != VERSION) reject(SessionFailure.UNSUPPORTED_PROFILE)
                if (used < 5) return null
                val size =
                    ((header[1].toInt() and 255) shl 24) or
                        ((header[2].toInt() and 255) shl 16) or
                        ((header[3].toInt() and 255) shl 8) or
                        (header[4].toInt() and 255)
                if (size !in MIN_PAYLOAD_BYTES..MAX_PAYLOAD_BYTES) reject(SessionFailure.MALFORMED)
                if (cumulativeBytes + size > MAX_CUMULATIVE_BYTES) reject(SessionFailure.MALFORMED)
                body = ByteArray(size)
            }
            val bytes = requireNotNull(body)
            val count = minOf(bytes.size - offset, length - consumed)
            System.arraycopy(buffer, start + consumed, bytes, offset, count)
            consumed += count
            offset += count
            if (offset == bytes.size) {
                cumulativeBytes += bytes.size
                body = null
                used = 0
                offset = 0
                return bytes
            }
        }
        return null
    }

    fun end() {
        tick()
        if (used != 0) reject(SessionFailure.MALFORMED)
    }

    companion object {
        const val VERSION: Byte = 0x10
        const val MIN_PAYLOAD_BYTES = 2
        const val MAX_PAYLOAD_BYTES = 4096
        const val MAX_CUMULATIVE_BYTES = 32768
        const val ASSEMBLY_TIMEOUT_MILLIS = 10_000L

        fun encode(payload: ByteArray): ByteArray {
            if (payload.size !in MIN_PAYLOAD_BYTES..MAX_PAYLOAD_BYTES) {
                throw SessionException(SessionFailure.MALFORMED)
            }
            return ByteArray(payload.size + 5).also { out ->
                out[0] = VERSION
                out[1] = (payload.size ushr 24).toByte()
                out[2] = (payload.size ushr 16).toByte()
                out[3] = (payload.size ushr 8).toByte()
                out[4] = payload.size.toByte()
                System.arraycopy(payload, 0, out, 5, payload.size)
            }
        }
    }
}

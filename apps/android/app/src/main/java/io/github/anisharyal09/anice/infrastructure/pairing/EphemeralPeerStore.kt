// SPDX-License-Identifier: GPL-3.0-or-later
// Retains at most one in-memory guest peer credential, TTL drain state, and same-peer conflict checks.
package io.github.anisharyal09.anice.infrastructure.pairing

import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity

data class GuestPeerRecord(
    val peer: DeviceIdentity,
    val localFingerprint: String,
    val ttlMinutes: Int,
    val committedAtMillis: Long,
    val expiresAtMillis: Long?,
    val sessionPort: Int,
    val ipv4Hints: List<String>,
    val draining: Boolean = false,
    val drainDeadlineMillis: Long? = null,
    val lastTransferProgressMillis: Long? = null,
)

enum class GuestExpiryState {
    NONE,
    ACTIVE,
    ENTER_DRAIN,
    DRAINING,
    EXPIRED,
}

class EphemeralPeerStore {
    private var record: GuestPeerRecord? = null
    private var generation: Long = 0L

    val wipeGeneration: Long
        @Synchronized get() = generation

    val current: GuestPeerRecord?
        @Synchronized get() = record

    /** Commits a guest credential only if empty and no wipe/expiry raced this handshake. */
    @Synchronized
    fun commit(expectedGeneration: Long, candidate: GuestPeerRecord): Boolean {
        if (generation != expectedGeneration || record != null) return false
        record = candidate
        return true
    }

    /** Supplies live trust for SessionHandshakeEngine and per-record SecureSession validation. */
    @Synchronized
    fun activePeers(localFingerprint: String, nowMillis: Long): List<DeviceIdentity> {
        val current = record ?: return emptyList()
        if (current.localFingerprint != localFingerprint) return emptyList()
        val expires = current.expiresAtMillis
        if (expires != null && nowMillis >= expires) {
            if (!current.draining) return emptyList()
            val drainDeadline = current.drainDeadlineMillis ?: return emptyList()
            val lastProgress = current.lastTransferProgressMillis ?: return emptyList()
            if (nowMillis >= minOf(drainDeadline, lastProgress + STALL_TIMEOUT_MILLIS)) {
                return emptyList()
            }
        }
        return listOf(current.peer)
    }

    @Synchronized
    fun noteTransferProgress(nowMillis: Long) {
        val current = record ?: return
        record = current.copy(lastTransferProgressMillis = nowMillis)
    }

    @Synchronized
    fun evaluateExpiry(nowMillis: Long, transferBusy: Boolean): GuestExpiryState {
        val current = record ?: return GuestExpiryState.NONE
        val expires = current.expiresAtMillis ?: return GuestExpiryState.ACTIVE
        if (nowMillis < expires) return GuestExpiryState.ACTIVE
        if (!transferBusy) return GuestExpiryState.EXPIRED
        if (!current.draining) {
            val progress = maxOf(current.lastTransferProgressMillis ?: expires, expires)
            record =
                current.copy(
                    draining = true,
                    drainDeadlineMillis = expires + MAX_DRAIN_GRACE_MILLIS,
                    lastTransferProgressMillis = progress,
                )
            return GuestExpiryState.ENTER_DRAIN
        }
        val cap =
            minOf(
                current.drainDeadlineMillis ?: expires,
                (current.lastTransferProgressMillis ?: expires) + STALL_TIMEOUT_MILLIS,
            )
        return if (nowMillis >= cap) GuestExpiryState.EXPIRED else GuestExpiryState.DRAINING
    }

    @Synchronized
    fun wipe() {
        generation++
        record = null
    }

    companion object {
        const val MAX_DRAIN_GRACE_MILLIS = 300_000L
        const val STALL_TIMEOUT_MILLIS = 15_000L

        fun isConflictingPeer(
            candidate: DeviceIdentity,
            trustedPeers: List<DeviceIdentity>,
            primaryPeer: DeviceIdentity?,
        ): Boolean {
            if (primaryPeer != null && matchesIdentity(candidate, primaryPeer)) return true
            return trustedPeers.any { matchesIdentity(candidate, it) }
        }

        fun isConflictingFingerprint(
            macFingerprintHex: String,
            trustedPeers: List<DeviceIdentity>,
            primaryPeer: DeviceIdentity?,
        ): Boolean {
            val lower = macFingerprintHex.lowercase()
            if (primaryPeer != null && primaryPeer.fingerprint.lowercase() == lower) return true
            return trustedPeers.any { it.fingerprint.lowercase() == lower }
        }

        private fun matchesIdentity(a: DeviceIdentity, b: DeviceIdentity): Boolean =
            a.deviceId == b.deviceId || a.fingerprint == b.fingerprint || a.publicKey == b.publicKey
    }
}

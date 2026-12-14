// SPDX-License-Identifier: GPL-3.0-or-later
// Defines bounded remote scrcpy control envelopes within authenticated application DATA.
package io.github.anisharyal09.anice.features.screenmirroring

import io.github.anisharyal09.anice.infrastructure.session.Cbor
import io.github.anisharyal09.anice.infrastructure.session.SessionCbor
import io.github.anisharyal09.anice.infrastructure.session.SessionException

enum class RemoteScrcpyState(val code: Long) {
    DISABLED(0),
    UNAVAILABLE(1),
    READY(2),
    RUNNING(3),
    ERROR(4);

    companion object {
        fun fromCode(code: Long): RemoteScrcpyState? = entries.firstOrNull { it.code == code }
    }
}

enum class RemoteScrcpyTransport(val code: Long, val bitmask: Int) {
    NONE(0, 0),
    USB(1, 1),
    WIRELESS(2, 2);

    companion object {
        fun fromCode(code: Long): RemoteScrcpyTransport? = entries.firstOrNull { it.code == code }
    }
}

enum class RemoteScrcpyAction(val code: Long) {
    STOP(0),
    START(1);

    companion object {
        fun fromCode(code: Long): RemoteScrcpyAction? = entries.firstOrNull { it.code == code }
    }
}

class RemoteScrcpyWireException : Exception()

sealed interface RemoteScrcpyMessage {
    data class Capability(val enabled: Boolean) : RemoteScrcpyMessage
    data class Query(val deviceModel: String) : RemoteScrcpyMessage
    data class Status(
        val state: RemoteScrcpyState,
        val transport: RemoteScrcpyTransport,
        val detail: String,
        val availableTransports: Int = transport.bitmask,
    ) : RemoteScrcpyMessage
    data class Command(
        val action: RemoteScrcpyAction,
        val deviceModel: String,
        val preferredTransport: RemoteScrcpyTransport = RemoteScrcpyTransport.NONE,
    ) : RemoteScrcpyMessage

    fun encode(): ByteArray {
        val (kind, fields) = when (this) {
            is Capability -> 0L to listOf(Cbor.Bool(enabled))
            is Query -> 1L to listOf(Cbor.Text(truncateUtf8(deviceModel, 128)))
            is Status -> {
                val normalized = (availableTransports and 3) or transport.bitmask
                val base = mutableListOf(
                    Cbor.Integer(state.code),
                    Cbor.Integer(transport.code),
                    Cbor.Text(truncateUtf8(detail, 256)),
                )
                if (normalized != transport.bitmask) {
                    base.add(Cbor.Integer(normalized.toLong()))
                }
                2L to base
            }
            is Command -> {
                val base = mutableListOf(
                    Cbor.Integer(action.code),
                    Cbor.Text(truncateUtf8(deviceModel, 128)),
                )
                if (preferredTransport != RemoteScrcpyTransport.NONE) {
                    base.add(Cbor.Integer(preferredTransport.code))
                }
                3L to base
            }
        }
        return SessionCbor.encode(
            Cbor.Array(listOf(Cbor.Text(TAG), Cbor.Integer(1), Cbor.Integer(kind), Cbor.Array(fields))),
            maximumBytes = MAX_BYTES,
        )
    }

    companion object {
        const val TAG = "aniCe remote scrcpy"
        const val MAX_BYTES = 1024

        fun decode(bytes: ByteArray): RemoteScrcpyMessage? {
            if (bytes.size > 4000) return null
            val decoded = try {
                SessionCbor.decode(bytes)
            } catch (_: SessionException) {
                return null
            }
            val row = (decoded as? Cbor.Array)?.value ?: return null
            if ((row.firstOrNull() as? Cbor.Text)?.value != TAG) return null
            if (bytes.size > MAX_BYTES || row.size != 4 || (row[1] as? Cbor.Integer)?.value != 1L) {
                throw RemoteScrcpyWireException()
            }
            val kind = (row[2] as? Cbor.Integer)?.value ?: throw RemoteScrcpyWireException()
            val fields = (row[3] as? Cbor.Array)?.value ?: throw RemoteScrcpyWireException()
            return when (kind) {
                0L -> {
                    if (fields.size != 1) throw RemoteScrcpyWireException()
                    val enabled = (fields[0] as? Cbor.Bool)?.value ?: throw RemoteScrcpyWireException()
                    Capability(enabled)
                }
                1L -> {
                    if (fields.size != 1) throw RemoteScrcpyWireException()
                    val model = (fields[0] as? Cbor.Text)?.value ?: throw RemoteScrcpyWireException()
                    if (model.toByteArray(Charsets.UTF_8).size > 128) throw RemoteScrcpyWireException()
                    Query(model)
                }
                2L -> {
                    if (fields.size !in 3..4) throw RemoteScrcpyWireException()
                    val stateCode = (fields[0] as? Cbor.Integer)?.value ?: throw RemoteScrcpyWireException()
                    val transportCode = (fields[1] as? Cbor.Integer)?.value ?: throw RemoteScrcpyWireException()
                    val detail = (fields[2] as? Cbor.Text)?.value ?: throw RemoteScrcpyWireException()
                    val state = RemoteScrcpyState.fromCode(stateCode) ?: throw RemoteScrcpyWireException()
                    val transport = RemoteScrcpyTransport.fromCode(transportCode) ?: throw RemoteScrcpyWireException()
                    if (detail.toByteArray(Charsets.UTF_8).size > 256) throw RemoteScrcpyWireException()
                    val available = if (fields.size == 4) {
                        val code = (fields[3] as? Cbor.Integer)?.value ?: throw RemoteScrcpyWireException()
                        if (code !in 0L..3L) throw RemoteScrcpyWireException()
                        code.toInt()
                    } else {
                        transport.bitmask
                    }
                    Status(state, transport, detail, available)
                }
                3L -> {
                    if (fields.size !in 2..3) throw RemoteScrcpyWireException()
                    val actionCode = (fields[0] as? Cbor.Integer)?.value ?: throw RemoteScrcpyWireException()
                    val model = (fields[1] as? Cbor.Text)?.value ?: throw RemoteScrcpyWireException()
                    val action = RemoteScrcpyAction.fromCode(actionCode) ?: throw RemoteScrcpyWireException()
                    if (model.toByteArray(Charsets.UTF_8).size > 128) throw RemoteScrcpyWireException()
                    val preferred = if (fields.size == 3) {
                        val preferredCode = (fields[2] as? Cbor.Integer)?.value ?: throw RemoteScrcpyWireException()
                        RemoteScrcpyTransport.fromCode(preferredCode) ?: throw RemoteScrcpyWireException()
                    } else {
                        RemoteScrcpyTransport.NONE
                    }
                    Command(action, model, preferred)
                }
                else -> throw RemoteScrcpyWireException()
            }
        }

        private fun truncateUtf8(value: String, maxBytes: Int): String {
            if (value.toByteArray(Charsets.UTF_8).size <= maxBytes) return value
            val builder = StringBuilder()
            var used = 0
            var index = 0
            while (index < value.length) {
                val cp = Character.codePointAt(value, index)
                val charCount = Character.charCount(cp)
                val utf8Size = when {
                    cp <= 0x7F -> 1
                    cp <= 0x7FF -> 2
                    cp <= 0xFFFF -> 3
                    else -> 4
                }
                if (used + utf8Size > maxBytes) break
                builder.appendCodePoint(cp)
                used += utf8Size
                index += charCount
            }
            return builder.toString()
        }
    }
}

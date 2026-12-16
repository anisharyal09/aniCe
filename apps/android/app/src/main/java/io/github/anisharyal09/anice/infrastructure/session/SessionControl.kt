// SPDX-License-Identifier: GPL-3.0-or-later
// Validates control messages and enforces compatibility, ping ordering and renewal thresholds.
package io.github.anisharyal09.anice.infrastructure.session

enum class ControlKind(val wire: Int, val field: String) {
  HELLO(1, "version"), HELLO_ACK(2, "version"), PING(3, "requestId"),
  PONG(4, "requestId"), RENEWAL_REQUEST(5, "reason"),
}

/** Exact DATA payload defined by protocol/session/control.cddl; never a new record kind. */
data class SessionControl(val kind: ControlKind, val value: Long = 1) {
  fun encode(): ByteArray {
    validate()
    return SessionCbor.encode(Cbor.Array(listOf(Cbor.Text(TAG), Cbor.Integer(1),
      Cbor.Integer(kind.wire.toLong()), Cbor.Map(listOf(Cbor.Text(kind.field) to Cbor.Integer(value))))))
  }

  private fun validate() {
    val valid = when (kind) {
      ControlKind.HELLO, ControlKind.HELLO_ACK -> value == 1L
      ControlKind.PING, ControlKind.PONG -> value in 0..0xffffffffL
      ControlKind.RENEWAL_REQUEST -> value in 1..2
    }
    if (!valid) throw SessionException(SessionFailure.MALFORMED)
  }

  companion object {
    private const val TAG = "aniCe control"
    fun decode(bytes: ByteArray): SessionControl {
      if (bytes.size > 128) throw SessionException(SessionFailure.MALFORMED)
      return fromCbor(SessionCbor.decode(bytes))
    }

    private fun fromCbor(cbor: Cbor): SessionControl {
      val row = (cbor as? Cbor.Array)?.value ?: throw SessionException(SessionFailure.MALFORMED)
      if (row.size != 4 || row[0] != Cbor.Text(TAG)) throw SessionException(SessionFailure.MALFORMED)
      val version = (row[1] as? Cbor.Integer)?.value ?: throw SessionException(SessionFailure.MALFORMED)
      if (version != 1L) throw SessionException(SessionFailure.UNSUPPORTED_PROFILE)
      val type = (row[2] as? Cbor.Integer)?.value ?: throw SessionException(SessionFailure.MALFORMED)
      val kind = ControlKind.entries.singleOrNull { it.wire.toLong() == type }
        ?: throw SessionException(SessionFailure.UNSUPPORTED_PROFILE)
      val payload = (row[3] as? Cbor.Map)?.value ?: throw SessionException(SessionFailure.MALFORMED)
      if (payload.size != 1 || payload[0].first != Cbor.Text(kind.field)) throw SessionException(SessionFailure.MALFORMED)
      val value = (payload[0].second as? Cbor.Integer)?.value ?: throw SessionException(SessionFailure.MALFORMED)
      return SessionControl(kind, value).also { it.validate() }
    }

    /** Arrays must be valid CBOR; other payloads and arrays with a different tag keep their dispatcher. */
    fun application(bytes: ByteArray, maximumBytes: Int = SessionCbor.MAX_BYTES): SessionControl? =
      (classifyApplication(bytes, maximumBytes) as? ApplicationControl.Session)?.value

    internal fun classifyApplication(bytes: ByteArray, maximumBytes: Int, lanRenewal: Boolean = false): ApplicationControl? {
      if (bytes.isEmpty() || (bytes[0].toInt() and 0xe0) != 0x80) return null
      val parsed = SessionCbor.decode(bytes, maximumBytes, materializeBytes = false)
      val row = (parsed as? Cbor.Array)?.value ?: return null
      if (lanRenewal && row.firstOrNull() == Cbor.Text(LanRenewalControl.TAG)) {
        // Only this bounded control is decoded again to materialize its 16-byte identifier, never bulk DATA.
        return ApplicationControl.LanRenewal(LanRenewalControl.decode(bytes))
      }
      if (row.firstOrNull() != Cbor.Text(TAG)) return null
      if (bytes.size > 128) throw SessionException(SessionFailure.MALFORMED)
      return ApplicationControl.Session(fromCbor(parsed))
    }
  }
}

internal sealed interface ApplicationControl {
  data class Session(val value: SessionControl) : ApplicationControl
  data class LanRenewal(val value: LanRenewalControl) : ApplicationControl
}

/** LAN-only DATA extension defined by protocol/lan/renewal.cddl. */
internal data class LanRenewalControl(val kind: Int, val id: ByteArray = byteArrayOf(), val reason: Long = 1) {
  fun encode(): ByteArray {
    if (kind !in 1..3 || id.size != (if (kind == 1) 0 else 16) || reason !in 1..2)
      throw SessionException(SessionFailure.MALFORMED)
    val fields = if (kind == 1) emptyList() else listOf(Cbor.Bytes(id)) +
      if (kind == 2) listOf(Cbor.Integer(reason)) else emptyList()
    return SessionCbor.encode(Cbor.Array(listOf(Cbor.Text(TAG), Cbor.Integer(1),
      Cbor.Integer(kind.toLong()), Cbor.Array(fields))))
  }
  companion object {
    const val TAG = "aniCe LAN renewal"
    fun decode(bytes: ByteArray): LanRenewalControl {
      if (bytes.size > 128) throw SessionException(SessionFailure.MALFORMED)
      val row = (SessionCbor.decode(bytes) as? Cbor.Array)?.value
        ?: throw SessionException(SessionFailure.MALFORMED)
      if (row.size != 4 || row[0] != Cbor.Text(TAG) || row[1] !is Cbor.Integer || row[2] !is Cbor.Integer)
        throw SessionException(SessionFailure.MALFORMED)
      val kind = (row[2] as Cbor.Integer).value
      if (row[1] != Cbor.Integer(1) || kind !in 1..3) throw SessionException(SessionFailure.UNSUPPORTED_PROFILE)
      val fields = (row[3] as? Cbor.Array)?.value ?: throw SessionException(SessionFailure.MALFORMED)
      if (fields.size != when (kind) { 1L -> 0; 2L -> 2; else -> 1 })
        throw SessionException(SessionFailure.MALFORMED)
      val id = if (kind == 1L) byteArrayOf() else (fields[0] as? Cbor.Bytes)?.value
        ?: throw SessionException(SessionFailure.MALFORMED)
      val reason = if (kind == 2L) (fields[1] as? Cbor.Integer)?.value
        ?: throw SessionException(SessionFailure.MALFORMED) else 1
      if (id.size != (if (kind == 1L) 0 else 16) || reason !in 1..2)
        throw SessionException(SessionFailure.MALFORMED)
      return LanRenewalControl(kind.toInt(), id, reason)
    }
  }
}

/** Connection-serialized policy, in monotonic milliseconds; it never owns keys or transport. */
internal class SessionLiveness(private val responder: Boolean, private var nextId: Long = 0,
  private val pingAfterMillis: Long = 60_000, private val pongWithinMillis: Long = 20_000) {
  init { require(pingAfterMillis > 0 && pongWithinMillis > 0) }
  @Volatile var support: Boolean? = null
    private set
  var pending: SessionControl? = null
    private set
  private var started = false
  private var compatibilityDeadline = 0L
  private var lastActivity = 0L
  private var helloIssued = false
  private var outstanding: Long? = null
  @Volatile private var pongDeadline: Long? = null
  val pendingPongDeadline get() = pongDeadline
  fun checkPongDeadline(now: Long) { pongDeadline?.let { if (now >= it) timeout() } }
  private var expectedPing = 0L
  @Volatile var renewalReason: Long? = null
    private set
  private var renewalSubmitted = false

  fun requestRenewal(reason: Long) {
    if (reason !in 1..2) stateFailure()
    if (support == true && renewalReason == null) renewalReason = reason
  }

  fun start(now: Long) {
    if (started) stateFailure()
    started = true
    lastActivity = now
    compatibilityDeadline = now + 10000
    if (!responder) pending = SessionControl(ControlKind.HELLO)
  }
  fun activity(now: Long) { lastActivity = now }

  fun receive(message: SessionControl, now: Long, allowRenewalPing: Boolean = false) {
    if (!started || support == false) stateFailure()
    activity(now)
    when (message.kind) {
      ControlKind.HELLO -> {
        if (!responder || support != null || pending != null || now >= compatibilityDeadline) stateFailure()
        pending = SessionControl(ControlKind.HELLO_ACK)
      }
      ControlKind.HELLO_ACK -> {
        if (responder || support != null || !helloIssued || now >= compatibilityDeadline) stateFailure()
        support = true
      }
      ControlKind.PING -> {
        if (!responder || support != true || pending != null &&
          !(allowRenewalPing && pending?.kind == ControlKind.RENEWAL_REQUEST) || message.value != expectedPing) stateFailure()
        expectedPing++ // Stored as Long so uint32 exhaustion never wraps back to zero.
        pending = SessionControl(ControlKind.PONG, message.value)
      }
      ControlKind.PONG -> {
        if (responder || support != true || outstanding != message.value || pongDeadline == null) stateFailure()
        if (now >= pongDeadline!!) timeout()
        outstanding = null
        pongDeadline = null
      }
      ControlKind.RENEWAL_REQUEST -> {
        if (responder || support != true) stateFailure()
        requestRenewal(message.value) // Local and remote threshold races coalesce into one retirement.
      }
    }
  }

  fun quiesceForLanBarrier() {
    if (pending?.kind == ControlKind.RENEWAL_REQUEST ||
      pending?.kind == ControlKind.PING && outstanding == null) pending = null
    renewalSubmitted = true
  }

  fun nextDeadline(): Long? {
    if (!started) return null
    return listOfNotNull(
      compatibilityDeadline.takeIf { support == null || pending?.kind == ControlKind.HELLO_ACK },
      pongDeadline,
      (lastActivity + pingAfterMillis).takeIf {
        !responder && support == true && renewalReason == null && pending == null && outstanding == null
      },
    ).minOrNull()
  }

  fun poll(now: Long) {
    if (!started) return
    if (support == null && now >= compatibilityDeadline) {
      support = false
      pending = null // Legacy manual operation remains usable; no further negotiation traffic.
    }
    if (pending?.kind == ControlKind.HELLO_ACK && now >= compatibilityDeadline) timeout()
    pongDeadline?.let { if (now >= it) timeout() }
    if (responder && support == true && pending == null && renewalReason != null && !renewalSubmitted) {
      pending = SessionControl(ControlKind.RENEWAL_REQUEST, renewalReason!!)
    }
    if (!responder && support == true && renewalReason == null && pending == null && outstanding == null && now - lastActivity >= pingAfterMillis) {
      if (nextId !in 0..0xffffffffL) timeout()
      pending = SessionControl(ControlKind.PING, nextId++)
    }
  }

  data class IssuingPrior(val helloIssued: Boolean, val support: Boolean?, val outstanding: Long?)

  fun issuingSnapshot(): IssuingPrior = IssuingPrior(helloIssued, support, outstanding)

  /** Called after queue preflight, before awaiting submission: a fast peer may respond immediately. */
  fun issuing(message: SessionControl, now: Long) {
    if (pending != message) stateFailure()
    when (message.kind) {
      ControlKind.HELLO -> helloIssued = true
      ControlKind.HELLO_ACK -> support = true
      ControlKind.PING -> if (outstanding == null) { outstanding = message.value; pongDeadline = now + pongWithinMillis }
      else -> Unit
    }
  }
  fun revertIssuing(message: SessionControl, prior: IssuingPrior) {
    when (message.kind) {
      ControlKind.HELLO -> if (!prior.helloIssued && support == null) helloIssued = false
      ControlKind.HELLO_ACK -> if (prior.support == null && pending == message) support = null
      ControlKind.PING -> if (prior.outstanding == null && outstanding == message.value) {
        outstanding = null
        pongDeadline = null
      }
      else -> Unit
    }
  }
  fun submitted(message: SessionControl, now: Long) {
    if (pending == message) pending = null
    if (message.kind == ControlKind.RENEWAL_REQUEST) renewalSubmitted = true
    activity(now)
  }
  private fun stateFailure(): Nothing = throw SessionException(SessionFailure.STATE)
  private fun timeout(): Nothing = throw SessionException(SessionFailure.CONTROL_TIMEOUT)
}

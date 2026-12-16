// SPDX-License-Identifier: GPL-3.0-or-later
// Owns serialized BLE sessions, native background leases and observable connection state.
package io.github.anisharyal09.anice.infrastructure.connections

import io.github.anisharyal09.anice.infrastructure.session.*
import android.Manifest
import android.annotation.SuppressLint
import android.app.Application
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.content.*
import android.content.pm.PackageManager
import android.location.LocationManager
import android.os.Build
import android.os.SystemClock
import androidx.compose.runtime.*
import androidx.core.content.ContextCompat
import io.github.anisharyal09.anice.AniCeApplication
import io.github.anisharyal09.anice.infrastructure.bluetooth.AndroidGattTransport
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.connections.sessionNotice
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.MutableStateFlow

enum class ConnectionState {
  DISCONNECTED,
  CONNECTING,
  SECURED,
  FAILED,
}

internal enum class BluetoothSetupProblem { PERMISSION, BLUETOOTH_OFF, LOCATION_OFF, UNAVAILABLE }

internal fun retainForegroundSession(requested: Boolean, presented: Boolean, state: ConnectionState, renewing: Boolean) =
  requested && presented && state == ConnectionState.SECURED && !renewing

/**
 * Application-scoped connection manager for GATT transport and EDHOC sessions.
 * Preserves active connection state across UI activity transitions.
 */
class SessionController(application: Application) {
  internal data class Progress(val state: ConnectionState, val controls: Boolean?, val renewal: Long?, val checks: Int,
    val operation: Long = 0)
  // Background owners cannot depend on Compose's snapshot apply notifications or an active Recomposer.
  internal val progress = MutableStateFlow(Progress(ConnectionState.DISCONNECTED, null, null, 0))
  private fun publishProgress() { progress.value = Progress(state, controlSupport, renewalReason, receivedChecks, operation) }
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  private var companionOwner: Any? = null
  private val app = application as AniCeApplication
  var state by mutableStateOf(ConnectionState.DISCONNECTED)
    private set

  var status by mutableStateOf("Choose Connect on your Mac, then connect here.")
    private set

  var selected by mutableStateOf<DeviceIdentity?>(null)
    private set

  var receivedChecks by mutableIntStateOf(0)
    private set
  private var checkPending = false
  var controlSupport by mutableStateOf<Boolean?>(null)
    private set
  var renewalReason by mutableStateOf<Long?>(null)
    private set
  var lastFailure: SessionFailure? = null
    private set
  var beforeDisconnect: () -> Unit = {}
  var beforeRequest: (DeviceIdentity) -> Unit = {}
  internal var beforeCancelAttempt: () -> Unit = {}
  var radioChanged: (Boolean) -> Unit = {}
  internal var bluetoothRadioRevision by mutableIntStateOf(0)
    private set
  internal var foregroundChanged: () -> Unit = {}
  internal var automaticRecoveryReserved: () -> Boolean = { false }
  internal fun automaticPolicyChanged() = reconcileWorkRecovery()
  private var automaticAttempt = false

  @Volatile private var operation = 0L
  @Volatile private var connection: SessionConnection? = null
  private var input: SessionInputQueue? = null
  // Both app activities may overlap during navigation; stopping one must not background the other.
  private val presentations = mutableSetOf<Any>()
  internal val foreground get() = presentations.isNotEmpty()
  private var awaitingPermissions = false
  private var workLease = false
  private var pickerLease = false
  private var screenOff = app.getSystemService(android.os.PowerManager::class.java)?.isInteractive == false
  private var worker: Job? = null
  private var workRecovery: Job? = null
  private var recoveryPaused = false
  private val manualGrace = ManualBleGrace()
  private var manualGraceJob: Job? = null
  private fun clearManualGrace() {
    manualGrace.clear()
    manualGraceJob?.cancel(); manualGraceJob = null
  }
  private fun retireUnowned() {
    if (companionOwner != null || workLease || pickerLease) return
    // A work lease may span screen-off. Its later release must not grant foreground
    // handoff grace while locked, even before Android delivers the Activity stop.
    if (screenOff || app.getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == true) {
      cancel()
      return
    }
    if (foreground || hasCompanionSetupLease) return
    val now = SystemClock.elapsedRealtime()
    val deadline = manualGrace.begin(now, state == ConnectionState.SECURED)
    if (deadline == null || now >= deadline) { cancel(); return }
    if (manualGraceJob?.isActive == true) return
    val token = channelToken
    manualGraceJob = scope.launch {
      delay((deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0))
      if (token == channelToken && !foreground && companionOwner == null &&
          !workLease && !pickerLease && !hasCompanionSetupLease) cancel()
      else clearManualGrace()
    }
  }
  private var foregroundRecovery: Job? = null
  var findingAutomatically by mutableStateOf(false)
    private set
  private fun stopForegroundRecovery() {
    foregroundRecovery?.cancel(); foregroundRecovery = null
    findingAutomatically = false
  }
  internal fun findTrustedForeground(peer: DeviceIdentity, candidate: BluetoothDevice? = null) {
    if (!foreground || recoveryPaused || foregroundRecovery?.isActive == true ||
        state == ConnectionState.SECURED || hasCompanionOwner || automaticRecoveryReserved()) return
    val job = scope.launch(start = CoroutineStart.LAZY) {
      findingAutomatically = true
      try {
        for (attempt in 0..2) {
          if (!foreground || recoveryPaused || missingPermissions().isNotEmpty() ||
              app.getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == true) return@launch
          if (attempt > 0) delay(if (attempt == 1) 2_000 else 5_000)
          ensureActive()
          if (!foreground || recoveryPaused || !app.sessionPeers.permits(peer)) return@launch
          connect(peer, candidate)
          progress.first { it.state != ConnectionState.CONNECTING }
          if (state == ConnectionState.FAILED && bluetoothSetupProblem() != null) return@launch
          if (state == ConnectionState.SECURED || lastFailure in listOf(SessionFailure.UNTRUSTED_PEER,
                SessionFailure.AUTHENTICATION, SessionFailure.STATE)) return@launch
        }
      } finally {
        findingAutomatically = false
        if (foregroundRecovery === currentCoroutineContext().job) foregroundRecovery = null
      }
    }
    foregroundRecovery = job
    job.start()
  }
  private var companionSetupLease: Job? = null
  private var companionSetupTarget: CompanionSetupTarget? = null
  private val hasCompanionSetupLease get() = companionSetupTarget?.let {
    companionSetupCurrent(it) && companionSetupLease?.isActive == true
  } == true
  var beforeConnect: () -> Unit = {}
  private var readySignal: CompletableDeferred<Unit>? = null
  private val maintenanceEvents = SessionMaintenance()
  private val transport =
    AndroidGattTransport(
      app,
      {},
      { readySignal?.complete(Unit) },
      { bytes ->
        if (input?.offer(bytes) != true) {
          android.util.Log.i("aniCe-ble", "input_queue_full queued=${input?.count} bytes=${input?.bytes} envelope_bytes=${bytes.size}")
          fail("Incoming connection queue was full. Retry.")
        }
      },
      { _, reason ->
        if (state == ConnectionState.SECURED) {
          cancel(preserveForegroundRecovery = true)
          status = reason?.message ?: "Bluetooth connection ended."
        } else if (state == ConnectionState.CONNECTING) {
          fail(reason?.message ?: "Connection ended. Retry.")
        }
      },
      { _, _ -> },
      trustedSession = true,
      changed = {
        val op = operation
        maintenanceEvents.request()
        scope.launch { if (op == operation && state == ConnectionState.SECURED) app.features.capacityAvailable("ble") }
      },
    )
  private val radio =
    object : BroadcastReceiver() {
      override fun onReceive(context: Context?, intent: Intent?) {
        if (intent?.action == Intent.ACTION_SCREEN_OFF) screenOff = true
        else if (intent?.action == Intent.ACTION_SCREEN_ON) screenOff = false
        if (
          (intent?.action == Intent.ACTION_SCREEN_OFF && companionOwner == null && !workLease && !pickerLease) ||
            (intent?.action == BluetoothAdapter.ACTION_STATE_CHANGED &&
              intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, -1) != BluetoothAdapter.STATE_ON)
        )
          cancel()
        if (intent?.action == BluetoothAdapter.ACTION_STATE_CHANGED) {
          bluetoothRadioRevision++
          radioChanged(intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, -1) == BluetoothAdapter.STATE_ON)
        }
      }
    }

  init {
    ContextCompat.registerReceiver(
      app,
      radio,
      IntentFilter().apply {
        addAction(Intent.ACTION_SCREEN_OFF)
        addAction(Intent.ACTION_SCREEN_ON)
        addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
      },
      ContextCompat.RECEIVER_EXPORTED,
    )
  }

  fun missingPermissions(): Array<String> =
    (if (Build.VERSION.SDK_INT >= 31)
        listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
      else listOf(Manifest.permission.ACCESS_FINE_LOCATION))
      .filter { ContextCompat.checkSelfPermission(app, it) != PackageManager.PERMISSION_GRANTED }
      .toTypedArray()

  @SuppressLint("MissingPermission")
  internal fun bluetoothSetupProblem(): BluetoothSetupProblem? {
    if (missingPermissions().isNotEmpty()) return BluetoothSetupProblem.PERMISSION
    return try {
      val adapter = app.getSystemService(BluetoothManager::class.java)?.adapter
      when {
        adapter == null -> BluetoothSetupProblem.UNAVAILABLE
        !adapter.isEnabled -> BluetoothSetupProblem.BLUETOOTH_OFF
        Build.VERSION.SDK_INT <= 30 &&
          app.getSystemService(LocationManager::class.java)?.isLocationEnabled != true -> BluetoothSetupProblem.LOCATION_OFF
        else -> null
      }
    } catch (_: SecurityException) { BluetoothSetupProblem.PERMISSION }
  }

  /** Only an explicit foreground setup may temporarily retain an already-authenticated channel for the OS dialog. */
  internal fun beginCompanionSetup(peer: DeviceIdentity): CompanionSetupTarget? {
    if (!foreground || state != ConnectionState.SECURED ||
        hasCompanionSetupLease || missingPermissions().isNotEmpty() ||
        app.getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == true ||
        !companionSetupPeerMatches(peer, selected)) return null
    val token = channelToken
    val address = try { transport.connectedAddress() } catch (_: SecurityException) { null } ?: return null
    val target = CompanionSetupTarget(peer, address, token, SystemClock.elapsedRealtime() + 60_000)
    companionSetupLease?.cancel()
    companionSetupTarget = target
    companionSetupLease = scope.launch {
      delay(60_000)
      endCompanionSetup(target)
    }
    return target
  }

  /** Enrollment uses this Bluetooth owner, never a second scan or an unauthenticated OS-selected device. */
  internal suspend fun connectForCompanionSetup(peer: DeviceIdentity) {
    check(foreground && missingPermissions().isEmpty())
    check(app.getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked != true)
    check(app.sessionPeers.permits(peer))
    if (state in listOf(ConnectionState.CONNECTING, ConnectionState.SECURED))
      check(companionSetupPeerMatches(peer, selected)) { "Another Mac is connected." }
    val recovery = foregroundRecovery?.takeIf { companionSetupPeerMatches(peer, selected) }
    val starting = recovery == null && state !in listOf(ConnectionState.CONNECTING, ConnectionState.SECURED)
    if (starting) {
      stopForegroundRecovery()
      request(peer)
    }
    val op = operation
    try {
      if (recovery != null) {
        // First-pair recovery already owns bounded fresh attempts. Wait for it rather than racing another scan.
        recovery.join()
        check(!recovery.isCancelled)
      } else {
        progress.first { operation != op || state != ConnectionState.CONNECTING || !foreground }
        check(operation == op)
      }
      check(foreground && state == ConnectionState.SECURED && companionSetupPeerMatches(peer, selected))
    } catch (error: CancellationException) {
      if (starting && operation == op && state == ConnectionState.CONNECTING) cancelAttempt()
      throw error
    }
  }

  internal fun companionSetupCurrent(target: CompanionSetupTarget): Boolean =
    companionSetupTarget === target && state == ConnectionState.SECURED &&
      target.matches(selected, channelToken, SystemClock.elapsedRealtime())

  internal fun endCompanionSetup(target: CompanionSetupTarget) {
    if (companionSetupTarget !== target) return
    companionSetupLease?.cancel()
    companionSetupLease = null
    companionSetupTarget = null
    scope.launch {
      delay(500)
      if (channelToken == target.channel && !foreground && companionOwner == null &&
          !workLease && !pickerLease && !hasCompanionSetupLease) cancel()
    }
  }

  fun request(peer: DeviceIdentity) = request(peer, candidate = null)

  internal fun requestAfterPairing(peer: DeviceIdentity,
    candidate: io.github.anisharyal09.anice.infrastructure.bluetooth.PairedBleCandidate?) {
    if (!foreground || !app.sessionPeers.permits(peer)) { candidate?.discard(); return }
    val device = candidate?.take(peer)
    if (device == null) {
      selected = peer
      fail("Pairing is saved. The immediate Bluetooth handoff expired; choose Connect for your Mac.")
      return
    }
    recoveryPaused = false
    beforeRequest(peer)
    findTrustedForeground(peer, device)
  }

  private fun request(peer: DeviceIdentity, candidate: BluetoothDevice?) {
    if (!app.sessionPeers.permits(peer)) return
    recoveryPaused = false
    beforeRequest(peer)
    if (missingPermissions().isNotEmpty()) {
      selected = peer
      awaitingPermissions = true
      status = "Allow Bluetooth access to connect."
      return
    }
    connect(peer, candidate)
  }

  fun permissionReturned() {
    if (!awaitingPermissions) return
    awaitingPermissions = false
    selected?.let {
      if (missingPermissions().isEmpty()) { beforeRequest(it); connect(it) }
      else fail("Bluetooth access is needed. Allow it in app settings, then retry.")
    }
  }

  /** Cancel retires only the current attempt, including a pending permission result. */
  fun cancelAttempt() {
    if (state == ConnectionState.SECURED) return
    beforeCancelAttempt()
    stopForegroundRecovery()
    recoveryPaused = true
    workRecovery?.cancel(); workRecovery = null
    cancel("Connection canceled.")
  }

  /** Keep the secured channel usable for metadata while preventing approved-work recovery. */
  internal fun preparePause(): () -> Unit {
    stopForegroundRecovery()
    recoveryPaused = true
    workRecovery?.cancel(); workRecovery = null
    awaitingPermissions = false
    if (state != ConnectionState.SECURED) { cancel("Connection paused."); return {} }
    val op = operation
    return { if (op == operation) disconnect(skipAutomaticPause = true) }
  }

  @SuppressLint("MissingPermission")
  fun connect(peer: DeviceIdentity, candidate: BluetoothDevice? = null, automatic: Boolean = false) {
    if (!foreground && companionOwner == null && !workLease) return
    if (!app.sessionPeers.permits(peer)) return
    if (selected?.deviceId == peer.deviceId && selected?.fingerprint == peer.fingerprint && selected?.publicKey == peer.publicKey &&
        (state == ConnectionState.CONNECTING || state == ConnectionState.SECURED)) {
      if (automatic) {
        automaticAttempt = true
        connection?.enableRenewal()
      }
      return
    }
    cancel(preserveForegroundRecovery = true)
    lastFailure = null
    automaticAttempt = automatic
    beforeConnect()
    selected = peer
    val setupProblem = bluetoothSetupProblem()
    if (setupProblem != null) {
      fail(when (setupProblem) {
        BluetoothSetupProblem.PERMISSION -> "Allow nearby device access in app settings, then retry."
        BluetoothSetupProblem.BLUETOOTH_OFF -> "Turn on Bluetooth, then retry."
        BluetoothSetupProblem.LOCATION_OFF -> "Turn on location services for nearby scanning, then retry."
        BluetoothSetupProblem.UNAVAILABLE -> "Bluetooth is unavailable on this phone."
      })
      return
    }
    state = ConnectionState.CONNECTING
    status = "Finding your trusted Mac…"
    receivedChecks = 0
    publishProgress()
    // Every callback belongs to this attempt; cancel/retry invalidates suspended results.
    val op = operation
    input = SessionInputQueue()
    readySignal = CompletableDeferred()
    worker =
      scope.launch {
        try {
          val local = withContext(Dispatchers.IO) { app.identityService.getOrCreateIdentity().identity }
          ensureActive()
          if (!app.sessionPeers.acquire(this@SessionController, peer, local.fingerprint)) {
            fail("Another transport is connected to a different device.")
            return@launch
          }
          val trust = withContext(Dispatchers.IO) { app.trustStore }
          if (candidate == null) transport.startScan(qr = true) else transport.startCandidate(candidate)
          withTimeout(30000) { readySignal?.await() }
          if (op != operation) return@launch
          val handshake = SessionHandshakeEngine.initiator(app.identityService, trust, peer, SystemClock::elapsedRealtime)
          if (op != operation) {
            handshake.close()
            return@launch
          }
          val engine =
            SessionConnection(
              handshake,
              false,
              { bytes ->
                withContext(Dispatchers.Main.immediate) {
                  op == operation && transport.hasCapacity(bytes)
                }
              },
              { bytes ->
                if (op != operation) throw SessionException(SessionFailure.CANCELLED)
                else transport.submit(bytes)
              },
              { bytes ->
                withContext(Dispatchers.Main.immediate) {
                  if (op == operation && (bytes.contentEquals(CHECK) || bytes.contentEquals(CHECK_REPLY))) {
                    when {
                      bytes.contentEquals(CHECK) -> {
                        receivedChecks++
                        status = "Bluetooth check received."
                        publishProgress()
                        scope.launch {
                          val active = connection ?: return@launch
                          if (op != operation || state != ConnectionState.SECURED) return@launch
                          try { active.sendData(CHECK_REPLY) }
                          catch (_: SessionBackpressure) {
                            if (op == operation && status == "Bluetooth check received.") {
                              status = "Bluetooth check received, but its reply could not be sent."
                            }
                          } catch (error: CancellationException) {
                            throw error
                          } catch (error: Exception) {
                            if (op == operation) finish(error, active)
                          }
                        }
                      }
                      bytes.contentEquals(CHECK_REPLY) && checkPending -> {
                        checkPending = false
                        status = "Bluetooth check confirmed."
                      }
                    }
                  } else if (op == operation) { app.features.handle("ble", channelToken, bytes) }
                }
              },
              {
                withContext(Dispatchers.Main.immediate) {
                  if (op == operation) {
                    android.util.Log.i("aniCe-ble", "secured operation=$op token=$channelToken")
                    state = ConnectionState.SECURED
                    publishChannel()
                    checkPending = false
                    status = ""
                    publishProgress()
                  }
                }
              },
              controls = true,
              // Include deep sleep: OS suspension must not extend record lifetime or PONG deadlines.
              now = { SystemClock.elapsedRealtime() },
              renew = automaticAttempt,
              drain = { withContext(Dispatchers.Main.immediate) {
                if (op == operation) app.features.drain("ble", channelToken)
              } },
              changed = {
                maintenanceEvents.request()
                scope.launch { if (op == operation && state == ConnectionState.SECURED) app.features.capacityAvailable("ble") }
              },
            )
          connection = engine
          launch {
            var controlWork: Job? = null
            try {
              while (isActive && op == operation) {
                val due = listOfNotNull(engine.nextDeadline(controlWork?.isActive != true), transport.nextDeadline).minOrNull()
                val requested = maintenanceEvents.await(due, SystemClock::elapsedRealtime)
                if (op != operation) break
                transport.tick()
                engine.checkDeadlines()
                if (requested) {
                  if (controlWork?.isActive == true) maintenanceEvents.deferWork()
                  else controlWork = launch {
                    try {
                      withContext(Dispatchers.IO) { engine.tick() }
                      if (op != operation) return@launch
                      controlSupport = engine.controlSupport
                      renewalReason = engine.renewalReason
                      publishProgress()
                      if (renewalReason != null && !automaticAttempt) {
                        this@SessionController.cancel("This session needs a fresh connection. Connect again.")
                      }
                    } catch (e: CancellationException) { throw e }
                    catch (e: Exception) { if (op == operation) finish(e, engine) }
                  }.also { work -> work.invokeOnCompletion { maintenanceEvents.resnapshot() } }
                }
              }
            } catch (e: CancellationException) {
              throw e
            } catch (e: Exception) {
              if (op == operation) finish(e, engine)
            }
          }
          engine.start()
          val queue = input ?: return@launch
          while (isActive) {
            val bytes = queue.next() ?: break
            if (op != operation) break
            withContext(Dispatchers.IO) { engine.receive(bytes) }
            if (op != operation) break
            if (engine.isClosed) {
              // CoroutineScope.cancel(String) only stops this worker; retire the controller and publish state.
              this@SessionController.cancel("Your Mac ended the connection.")
              break
            }
          }
        } catch (e: TimeoutCancellationException) {
          if (op == operation) fail("Bluetooth setup timed out. Retry the connection.")
        } catch (e: CancellationException) {
          throw e
        } catch (e: Exception) {
          if (op == operation) finish(e, connection)
        }
      }
  }

  internal fun securityInvalidated() {
    stopForegroundRecovery()
    recoveryPaused = true
    workRecovery?.cancel(); workRecovery = null
    companionSetupLease?.cancel(); companionSetupLease = null
    companionSetupTarget = null
    // Retire keys synchronously even when the mutation originates outside a presentation.
    val op = operation
    connection?.retire()
    scope.launch { if (op == operation) this@SessionController.cancel("Trust or identity changed. Connect again.") }
  }

  fun checkConnection() {
    if (state != ConnectionState.SECURED || renewalReason != null || checkPending) return
    val op = operation
    val engine = connection ?: return
    checkPending = true
    status = "Checking the Bluetooth connection…"
    scope.launch {
      try {
        engine.sendData(CHECK)
        if (op == operation && checkPending) {
          status = "Bluetooth check sent. Waiting for a reply."
          delay(5000)
          if (op == operation && checkPending) {
            checkPending = false
            status = "No reply to the Bluetooth check. Check your Mac connection."
          }
        }
      } catch (_: SessionBackpressure) {
        if (op == operation) { checkPending = false; status = "Bluetooth check could not be sent. Try again." }
      } catch (e: CancellationException) {
        throw e
      } catch (e: Exception) {
        if (op == operation) { checkPending = false; finish(e, engine) }
      }
    }
  }

  fun disconnect(skipAutomaticPause: Boolean = false) {
    stopForegroundRecovery()
    recoveryPaused = true
    workRecovery?.cancel(); workRecovery = null
    if (!skipAutomaticPause) beforeDisconnect()
    val engine = connection
    val op = operation
    state = ConnectionState.DISCONNECTED
    controlSupport = null
    status = "Disconnecting…"
    publishProgress()
    val watchdog = scope.launch {
      delay(2000)
      if (op == operation) this@SessionController.cancel()
    }
    scope.launch {
      try {
        // Peer-close submission is bounded; synchronous retirement remains necessary if it stalls.
        withTimeoutOrNull(2000) {
          try {
            engine?.disconnect()
          } catch (_: Exception) {}
        }
      } finally {
        watchdog.cancel()
        if (op == operation) this@SessionController.cancel()
      }
    }
  }

  fun cancel(message: String = "Choose Connect on your Mac to reconnect.",
    preserveForegroundRecovery: Boolean = false) {
    clearManualGrace()
    if (!preserveForegroundRecovery) stopForegroundRecovery()
    companionSetupLease?.cancel()
    companionSetupLease = null
    companionSetupTarget = null
    awaitingPermissions = false
    app.features.retired("ble")
    // Retire access synchronously; cleanup cannot rely on a scope that may be clearing.
    operation++
    controlSupport = null
    renewalReason = null
    input?.close()
    input = null
    readySignal?.cancel()
    readySignal = null
    transport.close()
    worker?.cancel()
    worker = null
    val old = connection
    connection = null
    old?.retire()
    app.sessionPeers.release(this)
    scope.launch(Dispatchers.IO) { old?.close() }
    state = ConnectionState.DISCONNECTED
    // Publish terminal feedback with state; a resumed retry may immediately replace both.
    status = message
    publishProgress()
    reconcileWorkRecovery()
  }

  private fun finish(error: Exception, engine: SessionConnection?) {
    android.util.Log.i("aniCe-ble", "session ended type=${error.javaClass.simpleName} reason=${(error as? SessionException)?.reason} state=$state expiry=${engine?.expiration} peerClosed=${engine?.closedByPeer}")
    val notice =
      sessionNotice(
        (error as? SessionException)?.reason,
        engine?.expiration,
        engine?.closedByPeer == true,
        state == ConnectionState.SECURED,
      )
    cancel(preserveForegroundRecovery = true)
    lastFailure = (error as? SessionException)?.reason
    state = notice.state
    status = if (error is java.io.IOException) error.message ?: notice.text else notice.text
    publishProgress()
  }

  private fun fail(reason: String) {
    cancel(preserveForegroundRecovery = true)
    state = ConnectionState.FAILED
    status = reason
    publishProgress()
  }

  suspend fun retireForRenewal() {
    val engine = connection ?: return
    val op = operation
    state = ConnectionState.CONNECTING
    status = "Renewing connection…"
    publishProgress()
    val watchdog = scope.launch {
      delay(2000)
      if (op == operation) cancel()
    }
    try {
      withTimeoutOrNull(2000) { withContext(Dispatchers.IO) { engine.disconnect() } }
    } catch (error: CancellationException) {
      throw error
    } catch (_: Exception) {
      // A failed close submission still retires this channel; the owned retry loop starts fresh.
    } finally {
      watchdog.cancel()
      // Stop/cancellation wins over renewal; a retired operation cannot publish another attempt.
      if (op == operation) cancel()
      withContext(NonCancellable + Dispatchers.IO) { engine.close() }
    }
  }

  fun adoptAutomatic(peer: DeviceIdentity): Boolean {
    if ((state != ConnectionState.SECURED && state != ConnectionState.CONNECTING) ||
      (!hasCompanionOwner && !foreground && !workLease) || selected?.deviceId != peer.deviceId ||
      selected?.fingerprint != peer.fingerprint || selected?.publicKey != peer.publicKey) return false
    automaticAttempt = true
    connection?.enableRenewal()
    return true
  }

  fun updateWorkLease(approved: Boolean, picking: Boolean) {
    val withdrawing = workLease || pickerLease
    workLease = approved
    pickerLease = picking && state == ConnectionState.SECURED
    if (withdrawing) retireUnowned()
    reconcileWorkRecovery()
  }

  private fun reconcileWorkRecovery() {
    if (!workLease || recoveryPaused || companionOwner != null || automaticRecoveryReserved()) {
      workRecovery?.cancel(); workRecovery = null
      return
    }
    if (workRecovery?.isActive == true) return
    val peer = selected ?: return
    workRecovery = scope.launch(start = CoroutineStart.LAZY) {
      val retry = NearbyRetry()
      while (isActive && workLease && !recoveryPaused && companionOwner == null && selected == peer) {
        if (missingPermissions().isNotEmpty()) return@launch
        if (state != ConnectionState.SECURED && state != ConnectionState.CONNECTING) connect(peer, automatic = true)
        val result = try {
          progress.first {
            retry.observeReadiness(it.state == ConnectionState.SECURED, SystemClock.elapsedRealtime())
            it.renewal != null || it.state == ConnectionState.FAILED || it.state == ConnectionState.DISCONNECTED
          }
        } finally { retry.retired() }
        if (result.renewal != null) { retireForRenewal(); continue }
        delay(retry.next(kotlin.random.Random.nextDouble(-0.1, 0.1)))
      }
    }
    workRecovery?.start()
  }

  fun onWorkServiceStopped() {
    if (!workLease) return
    workLease = false
    reconcileWorkRecovery()
    retireUnowned()
  }

  fun foreground(presentation: Any = this) {
    // Handler scheduling may pause in background; elapsed realtime remains authoritative.
    if (manualGrace.deadline != null && !manualGrace.active(SystemClock.elapsedRealtime()) &&
        companionOwner == null && !workLease && !pickerLease && !hasCompanionSetupLease) cancel()
    clearManualGrace()
    val previous = foreground
    presentations.add(presentation)
    if (!previous) foregroundChanged()
  }

  fun background(presentation: Any = this, changingConfigurations: Boolean = false) {
    val previous = foreground
    presentations.remove(presentation)
    if (!foreground) stopForegroundRecovery()
    if (previous && !foreground) foregroundChanged()
    // The system permission dialog temporarily backgrounds the app during explicit setup.
    if (!foreground && !changingConfigurations && !awaitingPermissions) retireUnowned()
  }

  fun acquireCompanion(owner: Any) {
    check(companionOwner == null || companionOwner === owner)
    companionOwner = owner
    reconcileWorkRecovery()
    companionOwnershipChanged(true)
  }

  fun releaseCompanion(owner: Any, preserveForegroundSession: Boolean = false) {
    if (companionOwner !== owner) return
    companionOwner = null
    companionOwnershipChanged(false)
    if (retainForegroundSession(preserveForegroundSession || workLease || pickerLease, foreground || workLease || pickerLease, state, renewalReason != null)) {
      automaticAttempt = false
      connection?.disableRenewal()
    } else cancel()
    reconcileWorkRecovery()
  }

  internal fun releaseForegroundAutomatic(preserve: Boolean) {
    if (!automaticAttempt || companionOwner != null) return
    if (retainForegroundSession(preserve || workLease || pickerLease, foreground || workLease || pickerLease, state, renewalReason != null)) {
      automaticAttempt = false
      connection?.disableRenewal()
    } else cancel()
  }

  fun presentationCleared() {
    beforeConnect = {}
    retireUnowned()
  }

  var companionOwnershipChanged: (Boolean)->Unit = {}
  val hasCompanionOwner get() = companionOwner != null


    private val channelToken get() = "${operation}-${System.identityHashCode(connection)}"
    private fun publishChannel() {
        val token=channelToken
        val peer=selected ?: return
        app.features.available(ChannelDescriptor(token,"ble",peer)) { bytes ->
            val engine=connection ?: throw SessionException(SessionFailure.CANCELLED)
            if(token!=channelToken || state!=ConnectionState.SECURED) throw SessionException(SessionFailure.CANCELLED)
            if(!engine.applicationAvailable || transport.hasCapacity(bytes.size+31) != true) throw SessionBackpressure()
            try { withContext(Dispatchers.IO) { engine.sendData(bytes) } }
            catch (error: SessionBackpressure) { throw error }
            catch (error: Exception) {
                if (error is kotlinx.coroutines.CancellationException && !engine.isClosed) throw error
                android.util.Log.i("aniCe-ble", "DATA submission failed type=${error.javaClass.simpleName}", error)
                if (token == channelToken && connection === engine) finish(error, engine)
                throw error
            }
        }
    }
  companion object {
    val CHECK = "aniCe connection check".toByteArray(Charsets.UTF_8)
    val CHECK_REPLY = "aniCe connection check reply".toByteArray(Charsets.UTF_8)
  }
}

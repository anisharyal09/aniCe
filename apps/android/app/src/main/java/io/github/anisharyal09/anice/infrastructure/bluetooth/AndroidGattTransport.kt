// SPDX-License-Identifier: GPL-3.0-or-later
// Serializes native GATT callbacks, bounded messages and transport deadlines.
package io.github.anisharyal09.anice.infrastructure.bluetooth

import android.annotation.SuppressLint
import android.bluetooth.*
import android.bluetooth.le.*
import android.content.Context
import android.os.*
import android.util.Log
import io.github.anisharyal09.anice.infrastructure.pairing.*
import java.util.UUID

/** Main-thread serialized GATT control pipe. Handles/addresses never leave this adapter. */
@SuppressLint("MissingPermission")
class AndroidGattTransport(
  private val context: Context,
  private val row: (Long) -> Unit,
  private val connected: () -> Unit,
  private val message: (ByteArray) -> Unit,
  private val ended: (Boolean, PairingTransportFailure?) -> Unit,
  private val progress: (String, Long) -> Unit,
  private val trustedSession: Boolean = false,
  private val changed: () -> Unit = {},
) {
  private val handler = Handler(Looper.getMainLooper())
  private val adapter
    get() = context.getSystemService(BluetoothManager::class.java)?.adapter

  private var scanner: BluetoothLeScanner? = null
  private var scan: ScanCallback? = null
  private val candidates = linkedMapOf<String, Pair<Long, BluetoothDevice>>()
  private var next = 0L
  private var client: BluetoothGatt? = null
  private var write: BluetoothGattCharacteristic? = null
  private var indicate: BluetoothGattCharacteristic? = null
  private var epoch = 0L
  private var stage = "idle"
  private var mtu = 23
  private var incoming = GattReassembler(if (trustedSession) 2 else 1, SystemClock::elapsedRealtime)

  private data class PendingFragment(
    val bytes: ByteArray,
    val logicalSize: Int = 0,
    val submitted: (() -> Unit)? = null,
  )

  private val queue = java.util.ArrayDeque<PendingFragment>()
  private val queueBudget = GattQueueBudget()
  private val pendingSends = mutableSetOf<kotlinx.coroutines.CancellableContinuation<Unit>>()
  private var writing = false
  private var highPriorityActive = false
  private val relaxPriorityRunnable = Runnable {
    highPriorityActive = false
    try {
      if (!closing) client?.requestConnectionPriority(BluetoothGatt.CONNECTION_PRIORITY_BALANCED)
    } catch (_: SecurityException) {}
  }
  private var id = 0L
  private var budget = 0
  private var closeAfterFlush = false
  private var closing = false
  private var closedCallback = false
  private val search = PairingSearchWindow<BluetoothDevice>(SystemClock::elapsedRealtime)
  private var scanDeadline = 0L
  private var connectionDeadline = 0L
  private var locating = false
  private var setupRecovery = GattSetupRecovery()
  private var lastCandidateFailure: PairingTransportFailure? = null
  private var requiredDiscoveryFlags = 0
  /** Native locator only; the connection owner must verify pinned credentials before using it for setup. */
  @SuppressLint("MissingPermission")
  internal fun connectedAddress(): String? =
    if (stage == "ready" && !closing) client?.device?.address else null
  internal fun pairedCandidate(peer: io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity): PairedBleCandidate? =
    if (!trustedSession && stage == "ready" && !closing)
      client?.device?.let { PairedBleCandidate(it, peer) } else null
  val scanEndFailure
    get() = lastCandidateFailure

  // QR lookup connects as soon as a result arrives. A nonmatching invitation resumes
  // the bounded scan, retaining only temporary device handles for this operation.
  fun nextCandidate(failure: PairingTransportFailure? = null): Boolean {
    lastCandidateFailure = failure
    closeClient()
    if (!locating || !search.canContinue()) return false
    scanForCandidates()
    return true
  }

  fun matched() {
    locating = false
    search.clear()
  }

  fun startScan(qr: Boolean = false) {
    close()
    closedCallback = false
    closing = false
    locating = qr
    requiredDiscoveryFlags = 0
    lastCandidateFailure = null
    search.begin()
    scanDeadline = search.deadline
    scanForCandidates()
  }

  private fun scanForCandidates() {
    val op = ++epoch
    stage = "scan"
    progress("scan", scanDeadline)
    val cb =
      object : ScanCallback() {
        override fun onScanResult(type: Int, result: ScanResult) {
          handler.post {
            if (epoch != op || scan !== this) return@post
            try {
              if (
                result.scanRecord
                  ?.serviceUuids
                  ?.contains(ParcelUuid(UUID.fromString(BlePayloadCodec.SERVICE_UUID))) != true
              )
                return@post
              if (SystemClock.elapsedRealtime() >= scanDeadline) return@post
              val device = result.device
              if (locating) {
                if (!search.claim(device)) return@post
                stopScan()
                connect(device)
              } else {
                val address = device.address
                if (candidates.containsKey(address) || candidates.size >= 32) return@post
                val n = ++next
                candidates[address] = n to device
                row(n)
              }
            } catch (_: SecurityException) {
              finish(false, "Bluetooth permission changed. Allow access and start again.")
            }
          }
        }

        override fun onBatchScanResults(results: MutableList<ScanResult>) {
          results.forEach { onScanResult(0, it) }
        }

        override fun onScanFailed(code: Int) {
          handler.post {
            if (epoch == op) finish(false, "Bluetooth scanning could not start. Try again.")
          }
        }
      }
    try {
      scan = cb
      scanner = adapter?.bluetoothLeScanner ?: throw PairingException()
      scanner!!.startScan(
        listOf(
          ScanFilter.Builder()
            .setServiceUuid(ParcelUuid(UUID.fromString(BlePayloadCodec.SERVICE_UUID)))
            .build()
        ),
        ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(),
        cb,
      )
    } catch (_: Exception) {
      finish(false, "Bluetooth scanning could not start. Check Bluetooth and permissions.")
    }
    handler.postDelayed(
      {
        if (epoch == op && stage == "scan") {
          // Preserve an observed setup failure instead of hiding it as a scan timeout.
          val previous = lastCandidateFailure
          if (locating && previous != null) {
            finish(false, previous.message, recovery = previous.recovery)
            return@postDelayed
          }
          finish(
            false,
            if (locating)
              "No nearby Mac matched this QR invitation. Show a fresh QR code on your Mac and try again."
            else "Scan ended. Scan again to find nearby devices.",
          )
        }
      },
      (scanDeadline - SystemClock.elapsedRealtime()).coerceAtLeast(0),
    )
  }

  /** An associated address selects a transport candidate; EDHOC still authenticates its pinned key. */
  fun startCandidate(device: BluetoothDevice, requiredDiscoveryFlags: Int = 0) {
    close()
    closedCallback = false
    closing = false
    locating = false
    this.requiredDiscoveryFlags = requiredDiscoveryFlags
    connect(device)
  }

  fun select(row: Long) {
    val device = candidates.values.firstOrNull { it.first == row }?.second ?: return
    stopScan()
    connect(device)
  }

  private fun stopScan() {
    val cb = scan
    scan = null
    candidates.clear()
    try {
      if (cb != null) scanner?.stopScan(cb)
    } catch (_: Exception) {}
    scanner = null
  }

  private fun connect(device: BluetoothDevice) {
    val op = ++epoch
    stage = "connect"
    connectionDeadline = SystemClock.elapsedRealtime() + 15000
    progress("connecting", connectionDeadline)
    incoming = GattReassembler(if (trustedSession) 2 else 1, SystemClock::elapsedRealtime)
    setupRecovery = GattSetupRecovery()
    mtu = 23
    id = 0
    budget = 0
    closing = false
    closedCallback = false
    val callback =
      object : BluetoothGattCallback() {
        private fun dispatch(g: BluetoothGatt, allowClosing: Boolean = false, block: () -> Unit) {
          handler.post {
            if (epoch != op || client !== g) {
              Log.i(
                "aniCe-ble",
                "gatt_callback_stale callback_epoch=$op current_epoch=$epoch stage=$stage " +
                  "same_gatt=${client === g} closing=$closing mtu=$mtu queued=${queue.size} writing=$writing",
              )
              return@post
            }
            if (!closing || allowClosing)
              try {
                block()
              } catch (error: Exception) {
                Log.i(
                  "aniCe-ble",
                  "gatt_callback_failed epoch=$op stage=$stage mtu=$mtu queued=${queue.size} " +
                    "writing=$writing closing=$closing",
                  error,
                )
                finish(false, reason = (error as? java.io.IOException)?.message, cause = error)
              }
          }
        }

        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, state: Int) =
          dispatch(g, allowClosing = true) {
            if (closing && state != BluetoothProfile.STATE_DISCONNECTED) return@dispatch
            Log.i(
              "aniCe-ble",
              "gatt_connection epoch=$op stage=$stage status=$status connected=${state == BluetoothProfile.STATE_CONNECTED} " +
                "mtu=$mtu queued=${queue.size} writing=$writing closing=$closing session=$trustedSession",
            )
            if (state == BluetoothProfile.STATE_DISCONNECTED) {
              finish(closing, if (!closing) "Bluetooth disconnected (GATT status $status, stage $stage)." else null)
            } else if (status != BluetoothGatt.GATT_SUCCESS) {
              finish(
                false,
                "Bluetooth connection failed (GATT status $status). Retry the connection.",
                retryCandidate = true,
              )
            } else if (state == BluetoothProfile.STATE_CONNECTED && stage == "connect") {
              stage = "mtu"
              progress("mtu", connectionDeadline)
              if (!g.requestMtu(517)) {
                services(g)
              } else
                handler.postDelayed(
                  {
                    if (epoch == op && stage == "mtu") {
                      mtu = 23
                      services(g)
                    }
                  },
                  2000,
                )
            }
          }

        override fun onMtuChanged(g: BluetoothGatt, value: Int, status: Int) =
          dispatch(g) {
            // A successful callback may arrive after the bounded MTU wait fell back to service discovery.
            // Honour the actual negotiated size for future fragments rather than remaining at 23 forever.
            if (status == BluetoothGatt.GATT_SUCCESS) mtu = value.coerceIn(23, 517)
            if (stage == "mtu") {
              if (status != BluetoothGatt.GATT_SUCCESS) mtu = 23
              services(g)
            }
            Log.d("aniCe-ble", "mtu_changed epoch=$op mtu=$mtu status=$status stage=$stage")
          }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) =
          dispatch(g) {
            if (stage != "services" && stage != "layoutRefresh") return@dispatch
            Log.i("aniCe-pairing", "service_discovery status=$status")
            require(status == BluetoothGatt.GATT_SUCCESS)
            if (setupRecovery.afterPendingOperation()) {
              services(g)
              return@dispatch
            }
            val allServices = g.services
            Log.i(
              "aniCe-pairing",
              "all_services_count=${allServices.size} uuids=${allServices.map { it.uuid }}",
            )
            val profiles =
              allServices.filter { it.uuid == UUID.fromString(BlePayloadCodec.SERVICE_UUID) }
            val complete =
              profiles.filter {
                it.getCharacteristic(UUID.fromString(PairingCodec.WRITE_UUID)) != null &&
                  it.getCharacteristic(UUID.fromString(PairingCodec.INDICATE_UUID)) != null
              }
            Log.i(
              "aniCe-pairing",
              "profile_count=${profiles.size} complete_profile_count=${complete.size}",
            )
            if (complete.size > 1) {
              if (setupRecovery.retryMissingLayout()) {
                rediscoverServices(g)
                return@dispatch
              }
              finish(
                false,
                "Duplicate aniCe Bluetooth services remain after rediscovery. Connection stopped because the service is ambiguous.",
              )
              return@dispatch
            }
            if (complete.isEmpty()) {
              if (setupRecovery.retryMissingLayout()) {
                rediscoverServices(g)
                return@dispatch
              }
              finish(
                false,
                if (profiles.isEmpty())
                  "Could not discover the Mac's pairing service. Start a fresh invitation and try again."
                else
                  "The phone could not see the Mac’s pairing channels. Make sure the updated Mac app has an invitation open. If it does, turn Bluetooth off and on in phone Settings and retry to refresh the connection.",
                retryCandidate = true,
                recovery = PairingTransportRecovery.bluetoothSettings,
              )
              return@dispatch
            }
            val s = complete.first()
            val w = s.getCharacteristic(UUID.fromString(PairingCodec.WRITE_UUID))
            val r = s.getCharacteristic(UUID.fromString(PairingCodec.INDICATE_UUID))
            Log.i(
              "aniCe-pairing",
              "profile discovery=${s.getCharacteristic(UUID.fromString(BlePayloadCodec.CHARACTERISTIC_UUID)) != null} write=${w != null} indicate=${r != null}",
            )
            require(w != null && r != null)
            require(
              w.properties and BluetoothGattCharacteristic.PROPERTY_WRITE != 0 &&
                r.properties and BluetoothGattCharacteristic.PROPERTY_INDICATE != 0
            )
            write = w
            indicate = r
            val discovery = s.getCharacteristic(UUID.fromString(BlePayloadCodec.CHARACTERISTIC_UUID))
            if (discovery == null) {
              if (setupRecovery.retryMissingLayout()) rediscoverServices(g)
              else finish(false, "The Mac's Bluetooth discovery channel is unavailable.")
              return@dispatch
            }
            stage = "profile"
            progress("services", connectionDeadline)
            readProfile(g, discovery)
          }

        @Deprecated("Legacy callback required before API 33")
        override fun onCharacteristicRead(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) {
          if (Build.VERSION.SDK_INT < 33) {
            @Suppress("DEPRECATION") val value = c.value?.clone() ?: byteArrayOf()
            profileRead(g, c, value, status)
          }
        }

        override fun onCharacteristicRead(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray, status: Int) {
          profileRead(g, c, value.clone(), status)
        }

        private fun profileRead(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray, status: Int) = dispatch(g) {
          if (stage != "profile" || c.uuid != UUID.fromString(BlePayloadCodec.CHARACTERISTIC_UUID)) return@dispatch
          if (setupRecovery.afterPendingOperation()) { services(g); return@dispatch }
          val payload = if (status == BluetoothGatt.GATT_SUCCESS) try {
            BlePayloadCodec.decode(value)
          } catch (_: IllegalArgumentException) { null } else null
          val valid = payload != null
          val comparisonAvailable = payload?.let { it.flags and PairingSas.DISCOVERY_FLAG != 0 } == true
          Log.i("aniCe-ble", "profile_read epoch=$op status=$status valid=$valid instance=${c.instanceId} session=$trustedSession comparison=$comparisonAvailable")
          if (SystemClock.elapsedRealtime() + 500 < connectionDeadline &&
              setupRecovery.retrySessionAvailability(status, comparisonAvailable, trustedSession)) {
            // A just-completed pairing may still own this fixed public service. Retry only this
            // unauthenticated read; never refresh caches, retarget a peer or replay a sealed write.
            Log.i("aniCe-ble", "profile_wait epoch=$op session=$trustedSession")
            handler.postDelayed({
              if (epoch == op && client === g && stage == "profile" && !closing) {
                if (setupRecovery.afterPendingOperation()) services(g) else readProfile(g, c)
              }
            }, 500)
            return@dispatch
          }
          if (!valid) {
            if (setupRecovery.retryProfileRead(status, trustedSession)) rediscoverServices(g)
            else finish(false, setupRecovery.profileReadFailure(status, trustedSession).message)
            return@dispatch
          }
          if (trustedSession && comparisonAvailable) {
            finish(false, "Pairing is saved, but the Mac is still finishing nearby setup. Keep aniCe open and choose Connect again.")
            return@dispatch
          }
          if (requireNotNull(payload).flags and requiredDiscoveryFlags != requiredDiscoveryFlags) {
            finish(false, "This Mac isn't offering nearby comparison right now. Open aniCe pairing on the Mac, choose Find nearby, then try again — or use Manual pair with a QR code or PIN.")
            return@dispatch
          }
          subscribe(g)
        }

        private fun subscribe(g: BluetoothGatt) {
          val r = requireNotNull(indicate)
          require(g.setCharacteristicNotification(r, true))
          val d =
            r.getDescriptor(UUID.fromString("00002902-0000-1000-8000-00805f9b34fb"))
              ?: throw PairingException()
          Log.i("aniCe-ble", "subscribe_target epoch=$op characteristic=${r.uuid} instance=${r.instanceId} descriptor=${d.uuid} properties=${r.properties}")
          stage = "subscribe"
          progress("subscribe", connectionDeadline)
          @Suppress("DEPRECATION")
          val started =
            if (Build.VERSION.SDK_INT >= 33)
              g.writeDescriptor(d, BluetoothGattDescriptor.ENABLE_INDICATION_VALUE) ==
                BluetoothStatusCodes.SUCCESS
            else {
              d.value = BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
              g.writeDescriptor(d)
            }
          Log.i("aniCe-pairing", "reply_subscription_submit accepted=$started epoch=$op")
          if (!started) finish(false, "Could not submit the Mac's Bluetooth reply subscription.", retryCandidate = true)
        }

        override fun onServiceChanged(g: BluetoothGatt) =
          dispatch(g) {
            Log.i("aniCe-pairing", "service_changed stage=$stage")
            when (stage) {
              "connect",
              "mtu",
              "services",
              "layoutRefresh",
              "profile",
              "subscribe" -> setupRecovery.invalidate()
              else ->
                finish(
                  false,
                  if (trustedSession)
                    "The Mac’s Bluetooth services changed. Pairing is still saved. Choose Allow connections on your Mac, then Connect again here."
                  else "The Mac’s Bluetooth services changed during pairing. Start a fresh invitation.",
                )
            }
          }

        override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, status: Int) =
          dispatch(g) {
            if (stage == "subscribe") {
              Log.i("aniCe-pairing", "reply_subscription status=$status epoch=$op")
              if (setupRecovery.afterPendingOperation()) {
                indicate?.let { g.setCharacteristicNotification(it, false) }
                write = null
                indicate = null
                services(g)
                return@dispatch
              }
              if (setupRecovery.retrySubscriptionLayout(status)) {
                rediscoverServices(g)
                return@dispatch
              }
              val failure = setupRecovery.subscriptionFailure(status)
              if (failure != null) {
                finish(false, failure.message, retryCandidate = true, recovery = failure.recovery)
                return@dispatch
              }
              require(d.characteristic.uuid == indicate?.uuid)
              stage = "ready"
              progress("checking", SystemClock.elapsedRealtime() + 10000)
              connected()
            }
          }

        @Deprecated("Legacy callback required before API 33")
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic) {
          if (Build.VERSION.SDK_INT < 33) {
            @Suppress("DEPRECATION") val value = c.value?.clone() ?: byteArrayOf()
            changed(g, c, value)
          }
        }

        override fun onCharacteristicChanged(
          g: BluetoothGatt,
          c: BluetoothGattCharacteristic,
          value: ByteArray,
        ) {
          changed(g, c, value.clone())
        }

        private fun changed(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray) =
          dispatch(g) {
            require(stage == "ready" && c.uuid == indicate?.uuid)
            incoming.receive(value)?.let { bytes ->
              if (!trustedSession) {
                require(budget + bytes.size <= 32768)
                budget += bytes.size
              }
              if (!trustedSession || bytes.firstOrNull() != 6.toByte())
                Log.i("aniCe-ble", "received epoch=$op envelope=${bytes.firstOrNull()} bytes=${bytes.size} session=$trustedSession")
              message(bytes)
            }
            changed()
          }

        override fun onCharacteristicWrite(
          g: BluetoothGatt,
          c: BluetoothGattCharacteristic,
          status: Int,
        ) =
          dispatch(g) {
            if (status != BluetoothGatt.GATT_SUCCESS) {
              Log.i(
                "aniCe-ble",
                "gatt_write_failed epoch=$op stage=$stage status=$status session=$trustedSession " +
                  "mtu=$mtu queued=${queue.size} writing=$writing closing=$closing",
              )
              val reason = "Bluetooth write failed (GATT status $status)."
              finish(false, reason, cause = java.io.IOException(reason))
              return@dispatch
            }
            require(c.uuid == write?.uuid && writing)
            // Only the final acknowledged fragment completes a logical-message submission.
            val completed = queue.removeFirst()
            if (completed.logicalSize != 0) {
              if (trustedSession) Log.d("aniCe-ble", "submitted epoch=$op bytes=${completed.logicalSize}")
              queueBudget.release(completed.logicalSize)
              completed.submitted?.invoke()
              changed()
            }
            writing = false
            flush()
          }
      }
    try {
      client = device.connectGatt(context, false, callback, BluetoothDevice.TRANSPORT_LE)
      require(client != null)
    } catch (_: Exception) {
      finish(false)
    }
    handler.postDelayed(
      {
        if (epoch == op && stage != "ready") {
          Log.i("aniCe-ble", "setup_timeout stage=$stage epoch=$op")
          finish(false, failureMessage(), retryCandidate = true)
        }
      },
      15000,
    )
  }

  private fun services(g: BluetoothGatt) {
    if (closing || g !== client) return
    if (stage == "connect" || stage == "mtu" || stage == "layoutRefresh")
      setupRecovery.afterPendingOperation()
    stage = "services"
    progress("services", connectionDeadline)
    try {
      require(g.discoverServices())
    } catch (_: Exception) {
      finish(false, failureMessage(), retryCandidate = true)
    }
  }

  private fun readProfile(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
    if (closing || client !== g || stage != "profile") return
    try {
      if (!g.readCharacteristic(characteristic))
        finish(false, "Could not submit the Mac's Bluetooth discovery read.")
    } catch (_: SecurityException) {
      finish(false, "Bluetooth access changed. Allow nearby devices and connect again.")
    }
  }

  private fun rediscoverServices(g: BluetoothGatt) {
    indicate?.let { g.setCharacteristicNotification(it, false) }
    write = null
    indicate = null
    stage = "layoutRefresh"
    progress("services", connectionDeadline)
    Log.i("aniCe-pairing", "stale_layout_rediscovery with cache refresh")
    refreshGatt(g)
    val op = epoch
    handler.postDelayed({ if (epoch == op && stage == "layoutRefresh") services(g) }, 300)
  }

  fun hasCapacity(bytes: Int): Boolean =
    stage == "ready" && !closing && queueBudget.canReserve(bytes)

  fun send(data: ByteArray) {
    enqueue(data, null)
  }

  private fun enqueue(data: ByteArray, submitted: (() -> Unit)?) {
    try {
      require(hasCapacity(data.size) && (trustedSession || budget + data.size <= 32768))
      if (!trustedSession) budget += data.size
      val fragments = GattReassembler.fragments(data, id++, mtu - 3, if (trustedSession) 2 else 1)
      queueBudget.reserve(data.size)
      fragments.forEachIndexed { index, bytes ->
        queue.add(
          PendingFragment(
            bytes,
            if (index == fragments.lastIndex) data.size else 0,
            if (index == fragments.lastIndex) submitted else null,
          )
        )
      }
      flush()
    } catch (error: Exception) {
      Log.i("aniCe-ble", "GATT enqueue failed size=${data.size} mtu=$mtu queued=${queue.size} writing=$writing", error)
      finish(false, reason = (error as? java.io.IOException)?.message, cause = error)
    }
  }

  // Completion means all writes received GATT callbacks, not peer application acceptance.
  suspend fun submit(data: ByteArray) =
    kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Main.immediate) {
      kotlinx.coroutines.suspendCancellableCoroutine<Unit> { continuation ->
        if (!hasCapacity(data.size)) {
          continuation.resumeWith(
            Result.failure(
              io.github.anisharyal09.anice.infrastructure.session.SessionBackpressure()
            )
          )
          return@suspendCancellableCoroutine
        }
        pendingSends.add(continuation)
        enqueue(data) {
          pendingSends.remove(continuation)
          if (continuation.isActive) continuation.resumeWith(Result.success(Unit))
        }
        // A partial sealed record cannot be resumed or resealed after cancellation.
        continuation.invokeOnCancellation {
          handler.post { if (pendingSends.remove(continuation)) {
            Log.i("aniCe-ble", "GATT submission cancelled")
            finish(false)
          } }
        }
      }
    }

  val nextDeadline get() = incoming.nextDeadline

  fun tick() {
    try {
      incoming.tick()
    } catch (_: io.github.anisharyal09.anice.infrastructure.session.SessionException) {
      finish(false)
    }
  }

  private fun flush() {
    if (writing || closing) return
    val f = queue.peekFirst()
    if (f == null) {
      if (closeAfterFlush) disconnect()
      return
    }
    val g = client ?: throw PairingException()
    val c = write ?: throw PairingException()
    if (!highPriorityActive) {
      highPriorityActive = true
      try {
        g.requestConnectionPriority(BluetoothGatt.CONNECTION_PRIORITY_HIGH)
      } catch (_: SecurityException) {}
    }
    handler.removeCallbacks(relaxPriorityRunnable)
    handler.postDelayed(relaxPriorityRunnable, 5_000)
    writing = true
    @Suppress("DEPRECATION")
    val status =
      if (Build.VERSION.SDK_INT >= 33)
        g.writeCharacteristic(c, f.bytes, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)
      else {
        c.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        c.value = f.bytes
        if (g.writeCharacteristic(c)) BluetoothStatusCodes.SUCCESS else null
      }
    requireGattWriteSubmission(status)
    val op = epoch
    handler.postDelayed(
      { if (epoch == op && writing && queue.peekFirst() === f) {
        val reason = "Bluetooth write timed out after 10 seconds."
        finish(false, reason, cause = java.net.SocketTimeoutException(reason))
      } },
      10000,
    )
  }

  fun finishAfterWrites() {
    closeAfterFlush = true
    try {
      flush()
    } catch (error: Exception) {
      finish(false, reason = (error as? java.io.IOException)?.message, cause = error)
    }
  }

  private fun disconnect() {
    closing = true
    val op = epoch
    try {
      client?.disconnect()
    } catch (_: Exception) {
      finish(true)
    }
    handler.postDelayed({ if (epoch == op) finish(true) }, 2000)
  }

  fun cancel() {
    locating = false
    search.clear()
    stopScan()
    if (client != null) {
      queue.clear()
      writing = false
      closeAfterFlush = false
      disconnect()
    } else close()
  }

  private fun closeClient(cause: Exception = io.github.anisharyal09.anice.infrastructure.session.SessionException(
    io.github.anisharyal09.anice.infrastructure.session.SessionFailure.CANCELLED
  )) {
    epoch++
    handler.removeCallbacks(relaxPriorityRunnable)
    highPriorityActive = false
    try {
      if (!closing) client?.disconnect()
    } catch (_: Exception) {}
    try {
      client?.close()
    } catch (_: Exception) {}
    client = null
    write = null
    indicate = null
    queue.clear()
    queueBudget.clear()
    val pending = pendingSends.toList()
    pendingSends.clear()
    pending.forEach {
      if (it.isActive) it.resumeWith(Result.failure(cause))
    }
    writing = false
    closeAfterFlush = false
    stage = "idle"
    incoming = GattReassembler(if (trustedSession) 2 else 1, SystemClock::elapsedRealtime)
  }

  fun close(cause: Exception = io.github.anisharyal09.anice.infrastructure.session.SessionException(
    io.github.anisharyal09.anice.infrastructure.session.SessionFailure.CANCELLED
  )) {
    locating = false
    stopScan()
    search.clear()
    closeClient(cause)
  }

  /**
   * Flushes Android's in-memory GATT service cache for the remote peripheral.
   *
   * Android caches service attribute tables by Bluetooth MAC address without querying the
   * peripheral over the air if a cached entry exists. When a peripheral changes its GATT layout or
   * when compatibility discovery preceded pairing, Android returns a stale cache in a few milliseconds.
   * Invoking the hidden `refresh` method forces Android to perform fresh over-the-air discovery.
   */
  private fun refreshGatt(g: BluetoothGatt): Boolean {
    return try {
      val method = g.javaClass.getMethod("refresh")
      val ok = (method.invoke(g) as? Boolean) ?: false
      Log.i("aniCe-pairing", "gatt_refresh success=$ok")
      ok
    } catch (e: Throwable) {
      Log.w("aniCe-pairing", "gatt_refresh reflection unavailable", e)
      false
    }
  }

  private fun failureMessage(): String =
    if (trustedSession) when (stage) {
      "connect" -> "Could not reach your Mac over Bluetooth."
      "mtu", "services", "layoutRefresh", "profile" -> "Could not discover the Mac’s Bluetooth service."
      "subscribe" -> "Could not subscribe to the Mac’s Bluetooth reply channel."
      "ready" -> "The Bluetooth connection was interrupted."
      else -> "Bluetooth setup was interrupted."
    } else when (stage) {
      "connect" ->
        "Could not connect to your Mac. Keep aniCe's pairing invitation open and try again."
      "mtu",
      "services" ->
        "Could not discover the Mac's pairing service. Start a fresh invitation and try again."
      "subscribe" ->
        "Could not open the Mac's pairing reply channel. Start a fresh invitation and try again."
      "ready" -> "The pairing connection was interrupted. Start again."
      else -> "Bluetooth pairing was interrupted. Start again."
    }

  private fun finish(
    success: Boolean,
    reason: String? = null,
    retryCandidate: Boolean = false,
    recovery: PairingTransportRecovery = PairingTransportRecovery.retry,
    cause: Exception? = null,
  ) {
    val failure =
      if (success) null else PairingTransportFailure(reason ?: failureMessage(), recovery)
    if (
      !trustedSession &&
        !success &&
        locating &&
        (reason == null || retryCandidate) &&
        nextCandidate(failure)
    )
      return
    if (closedCallback) return
    closedCallback = true
    Log.i("aniCe-ble", "retire epoch=$epoch stage=$stage succeeded=$success reason=${failure?.message}")
    if (cause != null) close(cause) else close()
    Log.i("aniCe-pairing", "transport_end succeeded=$success")
    ended(
      success,
      failure,
    )
  }
}

// Pairing keeps the same adapter API and v1 profile.
typealias AndroidPairingTransport = AndroidGattTransport

internal fun requireGattWriteSubmission(status: Int?) {
  // Submission uses BluetoothStatusCodes; completion uses a separate GATT status namespace.
  if (status != BluetoothStatusCodes.SUCCESS) {
    val detail = if (status == null) "legacy API returned false" else "BluetoothStatusCodes $status"
    throw java.io.IOException("Bluetooth write submission rejected ($detail).")
  }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Assembles shared identity, trust and independent transport owners for the Android process.
package io.github.anisharyal09.anice

import android.app.Application
import android.os.SystemClock
import kotlinx.coroutines.launch
import android.os.Build
import io.github.anisharyal09.anice.infrastructure.identity.AndroidIdentityKeys
import io.github.anisharyal09.anice.infrastructure.identity.AndroidIdentityMetadata
import io.github.anisharyal09.anice.infrastructure.identity.IdentityService
import io.github.anisharyal09.anice.features.sms.SmsTrace
import io.github.anisharyal09.anice.features.transfer.TransferController
import io.github.anisharyal09.anice.features.transfer.TransferController.LowLatencyMediaOwner
import io.github.anisharyal09.anice.infrastructure.connections.displayName

class AniCeApplication : Application() {
    internal val updates by lazy { io.github.anisharyal09.anice.update.AndroidUpdateManager(this) }
    val processStartElapsedMillis: Long = SystemClock.elapsedRealtime()
    private var lastStartupMarkMillis = processStartElapsedMillis

    internal fun startupMark(stage: String) {
        val now = SystemClock.elapsedRealtime()
        android.util.Log.i("aniCe-startup", "event=stage stage=$stage duration_ms=${now - lastStartupMarkMillis} total_ms=${now - processStartElapsedMillis}")
        lastStartupMarkMillis = now
    }

    private val appScope = kotlinx.coroutines.CoroutineScope(
        kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Main.immediate
    )
    private var clipboardPruneJob: kotlinx.coroutines.Job? = null
    private val mediaNotification by lazy { io.github.anisharyal09.anice.features.nowplaying.MediaNotification(this,nowPlaying) }
    private var startedActivities = 0
    private var resumedActivities = 0
    private var guestServiceRunning = false
    override fun onCreate() {
        startupMark("application_on_create")
        super.onCreate()
        registerActivityLifecycleCallbacks(object : ActivityLifecycleCallbacks {
            override fun onActivityStarted(activity: android.app.Activity) {
                startedActivities++
                updates.foregroundStarted()
                if (guestLanOwner.isInitialized()) guestLanOwner.value.foregroundChanged(true)
            }
            override fun onActivityStopped(activity: android.app.Activity) {
                startedActivities = maxOf(0, startedActivities - 1)
                updates.foregroundStopped()
                if (guestLanOwner.isInitialized() && startedActivities == 0) guestLanOwner.value.foregroundChanged(false)
            }
            // Transport owners update foreground eligibility inside the activity callbacks.
            override fun onActivityPostStarted(activity: android.app.Activity) { transferNotification.updateOffer() }
            override fun onActivityCreated(activity: android.app.Activity, state: android.os.Bundle?) = Unit
            override fun onActivityResumed(activity: android.app.Activity) { updateResumedActivities(1) }
            override fun onActivityPaused(activity: android.app.Activity) { updateResumedActivities(-1) }
            override fun onActivitySaveInstanceState(activity: android.app.Activity, state: android.os.Bundle) = Unit
            override fun onActivityDestroyed(activity: android.app.Activity) = Unit
        })
        startupMark("application_super")
        transfer.restoreOnLaunch()
        startupMark("transfer_restore_scheduled")
        nowPlaying.presentationChanged={ mediaNotification.update() }
        mediaNotification.update()
        startupMark("media_notification_updated")
        lanSessionController.onUnleasedBackgroundWork = {
            if (transfer.isBusy && (transfer.activeChannel?.descriptor?.transport == "lan" ||
                    transfer.state is io.github.anisharyal09.anice.features.transfer.TransferState.Connecting)) {
                val incomingOffer = transfer.state is io.github.anisharyal09.anice.features.transfer.TransferState.IncomingOffer ||
                    transfer.interruptedOffer is io.github.anisharyal09.anice.features.transfer.TransferState.IncomingOffer
                if (!incomingOffer) transfer.cancelTransfer()
                true
            } else false
        }
        lanSessionController.onDemandFailure = { reason -> transfer.onLanUnavailable(reason) }
        nowPlaying.onNetworkDemand = lanSessionController::updateMediaLease
        transfer.onPickerChanged = {
            updateTransferOwnership()
        }
        transfer.onDemandLanConnection = { lanSessionController.connectPreferred() }
        transfer.canAutomaticallyReceive = {
            (lanOwner.isInitialized() && lanOwner.value.foreground) ||
                (bleOwner.isInitialized() && (bleOwner.value.foreground || bleOwner.value.hasCompanionOwner)) ||
                transfer.backgroundAllowed
        }
        // A paused batch asks the normal automatic policy for one bounded LAN attempt; an explicit
        // Disconnect still wins because requestAutomaticConnection respects it.
        transfer.onLanRequired = { lanSessionController.requestAutomaticConnection() }
        transfer.onChannelChanged = { updateTransferOwnership() }
        transfer.onLeaseChanged = { approved ->
            transferNotification.update()
            if (approved) {
                val backgroundOwner = bleOwner.isInitialized() && bleOwner.value.hasCompanionOwner
                if (transfer.backgroundAllowed || lanSessionController.foreground ||
                    bleOwner.isInitialized() && bleOwner.value.foreground || backgroundOwner) {
                    try {
                        transfer.backgroundAllowed = true
                        androidx.core.content.ContextCompat.startForegroundService(this,
                            android.content.Intent(this, io.github.anisharyal09.anice.features.transfer.TransferService::class.java))
                    } catch (_: IllegalStateException) { transfer.backgroundAllowed = false }
                    catch (_: SecurityException) { transfer.backgroundAllowed = false }
                }
            } else if (!approved) {
                transfer.backgroundAllowed = false
                stopService(android.content.Intent(this, io.github.anisharyal09.anice.features.transfer.TransferService::class.java))
            }
            updateTransferOwnership()
        }
        transfer.onStateChanged = { _ ->
            transferNotification.update()
            updateTransferOwnership()
            if (!transfer.isBusy) {
                lanSessionController.onWorkIdle()
            }
        }
        if(applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE!=0) {
            val timingTag="AniCeMediaTiming"
            if (android.util.Log.isLoggable(timingTag, android.util.Log.DEBUG)) {
                io.github.anisharyal09.anice.infrastructure.session.SessionTiming.sink = {
                    android.util.Log.d(timingTag, it)
                }
            }
            nowPlaying.trace={ event,time ->
                if(android.util.Log.isLoggable(timingTag,android.util.Log.DEBUG)) {
                    android.util.Log.d(timingTag,"$event $time")
                }
            }
            // The relay trace carries counts, kinds and transports only; log.tag.AniCeSms switches it on.
            SmsTrace.sink = { event ->
                if (android.util.Log.isLoggable(SmsTrace.TAG, android.util.Log.DEBUG)) android.util.Log.d(SmsTrace.TAG, event)
            }
        }
    }
    private fun updateResumedActivities(change: Int) {
        val wasForeground = resumedActivities > 0
        resumedActivities = maxOf(0, resumedActivities + change)
        val foreground = resumedActivities > 0
        if (foreground != wasForeground) {
            if (phoneAudioOwner.isInitialized()) phoneAudioOwner.value.foregroundChanged(foreground)
            if (screenMirroringOwner.isInitialized()) screenMirroringOwner.value.foregroundChanged(foreground)
        }
    }

    private fun updateTransferOwnership() {
        val transport = transfer.activeChannel?.descriptor?.transport
        val connecting = transfer.state is io.github.anisharyal09.anice.features.transfer.TransferState.Connecting
        val bleSecured = bleOwner.isInitialized() && bleOwner.value.state ==
            io.github.anisharyal09.anice.infrastructure.connections.ConnectionState.SECURED
        val leases = io.github.anisharyal09.anice.infrastructure.connections.transferLeases(
            activeTransport = transport,
            connecting = connecting,
            backgroundAllowed = transfer.backgroundAllowed,
            selectingFiles = transfer.selectingFiles,
            bleSecured = bleSecured,
            paused = transfer.isPaused,
            busy = transfer.isBusy,
        )
        lanSessionController.updateWorkLease(leases.lanWork, leases.lanPicker)
        if (bleOwner.isInitialized()) bleOwner.value.updateWorkLease(leases.bleWork, leases.blePicker)
    }

    internal fun transferServiceStopped() {
        transfer.backgroundAllowed = false
        lanSessionController.onWorkServiceStopped()
        if (bleOwner.isInitialized()) bleOwner.value.onWorkServiceStopped()
    }

    internal fun updateTransferForegroundNotification() {
        transferNotification.update(force = true)
    }

    private val clipboardOwner = lazy {
        io.github.anisharyal09.anice.features.clipboard.ClipboardController(
            native = io.github.anisharyal09.anice.features.clipboard.AndroidClipboard(this),
            history = io.github.anisharyal09.anice.features.clipboard.ClipboardHistory(io.github.anisharyal09.anice.features.clipboard.ClipboardHistoryFile(java.io.File(noBackupFilesDir, "clipboard/history.json"))),
            preferences = io.github.anisharyal09.anice.features.clipboard.ClipboardPreferences(getSharedPreferences("clipboard_preferences", MODE_PRIVATE))
        ).also { it.onLanRequired = { lanSessionController.requestAutomaticConnection() } }
    }
    val clipboard get() = clipboardOwner.value
    private val smsOwner = lazy {
        val subscriptions = io.github.anisharyal09.anice.features.sms.AndroidSmsSubscriptionSource(this)
        io.github.anisharyal09.anice.features.sms.SmsController(
            store = io.github.anisharyal09.anice.features.sms.AndroidSmsStore(this),
            sender = io.github.anisharyal09.anice.features.sms.AndroidSmsSender(this, subscriptions = subscriptions),
            subscriptions = subscriptions,
            permissions = { name -> androidx.core.content.ContextCompat.checkSelfPermission(this, name) == android.content.pm.PackageManager.PERMISSION_GRANTED }
        ).also { it.onLanRequired = { lanSessionController.requestAutomaticConnection() } }
    }
    val sms get() = smsOwner.value
    private val notificationMirrorOwner = lazy { io.github.anisharyal09.anice.features.notifications.NotificationMirrorController(this) }
    val notificationMirror get() = notificationMirrorOwner.value
    private val phoneInputOwner = lazy { io.github.anisharyal09.anice.features.phoneinput.PhoneInputController() }
    val phoneInput get() = phoneInputOwner.value
    private val listeningOwner = lazy {
        io.github.anisharyal09.anice.features.audiosharing.AudioSharingController(
            preferences = io.github.anisharyal09.anice.features.audiosharing.AudioSharingPreferences(
                getSharedPreferences("private_listening", MODE_PRIVATE))
        ).also { listening ->
            listening.loadLocalFingerprint = {
                kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                    identityService.getOrCreateIdentity().identity.fingerprint
                }
            }
            listening.startupAllowed = { peer ->
                startedActivities > 0 || (bleOwner.isInitialized() && bleOwner.value.hasCompanionOwner &&
                    bleOwner.value.selected?.deviceId == peer.deviceId &&
                    bleOwner.value.selected?.fingerprint == peer.fingerprint)
            }
            listening.startService = { request ->
                androidx.core.content.ContextCompat.startForegroundService(this,
                    android.content.Intent(this,
                        io.github.anisharyal09.anice.features.audiosharing.PrivateListeningService::class.java)
                        .putExtra(io.github.anisharyal09.anice.features.audiosharing.PrivateListeningService.STREAM, request.id)
                        .putExtra(io.github.anisharyal09.anice.features.audiosharing.PrivateListeningService.INSTANCE, request.descriptor.instance))
            }
            listening.stopService = {
                stopService(android.content.Intent(this,
                    io.github.anisharyal09.anice.features.audiosharing.PrivateListeningService::class.java))
            }
            listening.serviceOwnershipChanged = { _, owner, eligible ->
                lanSessionController.updateWorkOwner(owner, eligible)
                if (eligible) {
                    if (!listeningWorkLeases.containsKey(owner)) {
                        listeningWorkLeases[owner] = lanSessionController.acquireWorkLease("audio-sharing", owner)
                    }
                } else {
                    listeningWorkLeases.remove(owner)?.close()
                }
            }
            listening.ownershipChanged = { active ->
                transfer.setLowLatencyMediaActive(LowLatencyMediaOwner.AUDIO_SHARING, active)
                mediaNotification.listeningOwnershipChanged()
            }
            listening.transferReady = ::listeningTransferReady
            listening.transferHealth = transfer::reportListeningHealth
            listening.reverseActive = {
                (phoneAudioOwner.isInitialized() && phoneAudioOwner.value.busy) ||
                    (screenMirroringOwner.isInitialized() && screenMirroringOwner.value.audioBusy)
            }
            listening.onLanRequired = { lanSessionController.requestAutomaticConnection() }
        }
    }
    private val listeningWorkLeases = java.util.IdentityHashMap<Any, AutoCloseable>()
    val audioSharing get() = listeningOwner.value
    private val phoneAudioOwner: Lazy<io.github.anisharyal09.anice.features.audiosharing.PhoneAudioController> = lazy {
        io.github.anisharyal09.anice.features.audiosharing.PhoneAudioController().also { reverse ->
            reverse.foregroundChanged(resumedActivities > 0)
            val probe = io.github.anisharyal09.anice.features.audiosharing.PhoneAudioDiagnostics
            reverse.diagnosticsEnabled = probe.allowed(
                applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0,
                packageName, android.util.Log.isLoggable(probe.TAG, android.util.Log.DEBUG))
            reverse.diagnosticActivity = {
                Triple(startedActivities > 0, resumedActivities > 0,
                    getSystemService(android.os.PowerManager::class.java).isInteractive)
            }
            reverse.diagnosticSink = { report ->
                android.util.Log.d(probe.TAG, probe.PREFIX + org.json.JSONObject(report.fields).toString())
            }
            reverse.forwardActive = {
                listeningOwner.isInitialized() && listeningOwner.value.busy
            }
            reverse.projectionConflict = {
                screenMirroringOwner.isInitialized() &&
                    (screenMirroringOwner.value.busy || screenMirroringOwner.value.consentPending)
            }
            reverse.onLanRequired = { lanSessionController.requestAutomaticConnection() }
            reverse.startService = { request, authorization ->
                val projection = authorization.consume() as? android.content.Intent
                    ?: throw SecurityException("Projection grant was already consumed")
                androidx.core.content.ContextCompat.startForegroundService(this,
                    android.content.Intent(this,
                        io.github.anisharyal09.anice.features.audiosharing.PhoneAudioService::class.java)
                        .putExtra(io.github.anisharyal09.anice.features.audiosharing.PhoneAudioService.STREAM, request.id)
                        .putExtra(io.github.anisharyal09.anice.features.audiosharing.PhoneAudioService.INSTANCE, request.descriptor.instance)
                        .putExtra(io.github.anisharyal09.anice.features.audiosharing.PhoneAudioService.RESULT_CODE, authorization.resultCode)
                        .putExtra(io.github.anisharyal09.anice.features.audiosharing.PhoneAudioService.RESULT_DATA, projection))
            }
            reverse.stopService = {
                stopService(android.content.Intent(this,
                    io.github.anisharyal09.anice.features.audiosharing.PhoneAudioService::class.java))
            }
            reverse.serviceOwnershipChanged = { _, owner, eligible ->
                lanSessionController.updateWorkOwner(owner, eligible)
                if (eligible) {
                    if (!phoneAudioWorkLeases.containsKey(owner)) {
                        phoneAudioWorkLeases[owner] = lanSessionController.acquireWorkLease("phone-audio", owner)
                    }
                } else {
                    phoneAudioWorkLeases.remove(owner)?.close()
                }
            }
        }
    }
    private val phoneAudioWorkLeases = java.util.IdentityHashMap<Any, AutoCloseable>()
    val phoneAudio get() = phoneAudioOwner.value
    private val screenMirroringOwner: Lazy<io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringController> = lazy {
        io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringController().also { mirroring ->
            mirroring.foregroundChanged(resumedActivities > 0)
            mirroring.projectionConflict = {
                phoneAudioOwner.isInitialized() &&
                    (phoneAudioOwner.value.busy || phoneAudioOwner.value.consentPending)
            }
            mirroring.audioConflict = { listeningOwner.isInitialized() && listeningOwner.value.busy }
            mirroring.activeChanged = { active ->
                transfer.setLowLatencyMediaActive(LowLatencyMediaOwner.SCREEN_MIRRORING, active)
            }
            mirroring.onLanRequired = { lanSessionController.requestAutomaticConnection() }
            mirroring.startService = { request, authorization ->
                val projection = authorization.consume() as? android.content.Intent
                    ?: throw SecurityException("Projection grant was already consumed")
                startService(
                    android.content.Intent(
                        this,
                        io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringService::class.java,
                    )
                        .putExtra(io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringService.STREAM, request.id)
                        .putExtra(io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringService.INSTANCE, request.descriptor.instance)
                        .putExtra(io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringService.RESULT_CODE, authorization.resultCode)
                        .putExtra(io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringService.RESULT_DATA, projection),
                )
            }
            mirroring.stopService = {
                stopService(
                    android.content.Intent(
                        this,
                        io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringService::class.java,
                    ),
                )
            }
            mirroring.serviceOwnershipChanged = { _, owner, eligible ->
                lanSessionController.updateWorkOwner(owner, eligible)
                if (eligible) {
                    if (!screenMirroringWorkLeases.containsKey(owner)) {
                        screenMirroringWorkLeases[owner] = lanSessionController.acquireWorkLease("screen-mirroring", owner)
                    }
                } else {
                    screenMirroringWorkLeases.remove(owner)?.close()
                }
            }
        }
    }
    private val screenMirroringWorkLeases = java.util.IdentityHashMap<Any, AutoCloseable>()
    val screenMirroringSettings: io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringSettings by lazy {
        io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringSettings(this) {
            if (screenMirroringOwner.isInitialized()) {
                screenMirroringNotification.updateInvite(screenMirroring.pendingInvite)
            }
            if (remoteScrcpyOwner.isInitialized()) {
                screenMirroringNotification.updateScrcpy(
                    remoteScrcpy.state,
                    remoteScrcpy.peer?.displayName,
                    remoteScrcpy.transport,
                )
            }
        }
    }
    private val screenMirroringNotification: io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringNotification by lazy {
        io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringNotification(this, screenMirroringSettings)
    }
    val screenMirroring get() = screenMirroringOwner.value.also { controller ->
        controller.allowMacInvites = { screenMirroringSettings.allowMacInvites }
        controller.onPendingInviteChanged = { invite -> screenMirroringNotification.updateInvite(invite) }
    }
    private val remoteScrcpyOwner = lazy {
        io.github.anisharyal09.anice.features.screenmirroring.RemoteScrcpyController().also { scrcpy ->
            scrcpy.allowRemoteScrcpy = { screenMirroringSettings.allowRemoteScrcpy }
            scrcpy.onStateChanged = { state, peer, transport ->
                screenMirroringNotification.updateScrcpy(state, peer?.displayName, transport)
            }
        }
    }
    val remoteScrcpy get() = remoteScrcpyOwner.value
    internal val listeningOwned get() = listeningOwner.isInitialized() && listeningOwner.value.active
    internal fun listeningMediaStateChanged() = mediaNotification.update()
    internal fun listeningMediaToken() = mediaNotification.listeningToken()
    internal fun listeningTransferReady() = transfer.lowLatencyBacklogReady
    internal fun listeningConfirmedRoutes(): Set<String> =
        getSharedPreferences("private_listening_routes", MODE_PRIVATE).getStringSet("headphones", emptySet())
            ?.toSet().orEmpty()
    private val dndSyncOwner = lazy { io.github.anisharyal09.anice.features.dndsync.DndSyncController(this) }
    val dndSync get() = dndSyncOwner.value
    private val connectionPauseOwner = lazy {
        io.github.anisharyal09.anice.features.connectionpause.ConnectionPauseController(
            formatTime = { android.text.format.DateFormat.getTimeFormat(this).format(java.util.Date(it)) })
    }
    val connectionPause get() = connectionPauseOwner.value
    val devicePower by lazy { io.github.anisharyal09.anice.features.deskdeck.DevicePowerController(this) }
    val peerNames by lazy { io.github.anisharyal09.anice.infrastructure.connections.PeerNames(this) }
    internal val companionSetup by lazy { io.github.anisharyal09.anice.infrastructure.connections.CompanionSetupLink() }
    val deskDeck by lazy {
        io.github.anisharyal09.anice.features.deskdeck.DeskDeckController(
            shortcutPreferences = getSharedPreferences("desk_deck_shortcuts", MODE_PRIVATE),
            snapshotPreferences = getSharedPreferences("desk_deck", MODE_PRIVATE)
        )
    }
    val findDeviceNotification by lazy { io.github.anisharyal09.anice.features.finddevice.FindDeviceNotification(this) }
    val findDevice by lazy { io.github.anisharyal09.anice.features.finddevice.FindDeviceController(findDeviceNotification) }
    val nowPlaying = io.github.anisharyal09.anice.features.nowplaying.MediaController()
    val transfer = TransferController(this)
    private val transferNotification by lazy {
        io.github.anisharyal09.anice.features.transfer.TransferNotification(this, transfer) {
            (lanOwner.isInitialized() && lanOwner.value.foreground) || (bleOwner.isInitialized() && bleOwner.value.foreground)
        }
    }
    // Notification adapters need the base context attached by Android after Application construction.
    val features by lazy {
        io.github.anisharyal09.anice.infrastructure.connections.FeatureDispatch().also {
            it.applicationActivity = { descriptor, bytes ->
                if (descriptor.transport == "ble") {
                    val pauseNotice = try {
                        io.github.anisharyal09.anice.features.connectionpause.ConnectionPauseMessage.decode(bytes) != null
                    } catch (_: io.github.anisharyal09.anice.features.connectionpause.ConnectionPauseWireException) { false }
                    if (!pauseNotice) lanSessionController.onApplicationActivity(descriptor, bytes)
                }
            }
            it.register(screenMirroring)
            it.register(remoteScrcpy)
            it.register(lanSessionController.rendezvous)
            it.register(companionSetup)
            it.register(peerNames)
            it.register(nowPlaying)
            it.register(phoneAudio)
            it.register(audioSharing)
            it.register(transfer)
            it.register(findDevice)
            it.register(clipboard)
            it.register(sms)
            it.register(notificationMirror)
            it.register(phoneInput)
            it.register(dndSync)
            it.register(connectionPause)
            it.register(devicePower)
            it.register(deskDeck)
        }
    }
    val sessionPeers = io.github.anisharyal09.anice.infrastructure.session.SessionPeerReservation()
    val guestStore = io.github.anisharyal09.anice.infrastructure.pairing.EphemeralPeerStore()
    private val guestTransferOwner: Lazy<TransferController> = lazy {
        TransferController(
            context = this,
            recoveryFile = null,
            allowAutoReceive = false,
            acceptingNewOffers = { !guestLan.draining },
            onAuthenticatedProgress = { guestLan.noteTransferProgress() },
            useCustomDestinationPreferences = false,
            customAutoReceivePreferences = io.github.anisharyal09.anice.features.transfer.TransferAutoReceivePreferences(
                storage = null,
                defaultEnabled = false,
            ),
        )
    }
    val guestTransfer: TransferController get() = guestTransferOwner.value
    private val guestClipboardOwner: Lazy<io.github.anisharyal09.anice.features.clipboard.ClipboardController> = lazy {
        io.github.anisharyal09.anice.features.clipboard.ClipboardController(
            native = io.github.anisharyal09.anice.features.clipboard.AndroidClipboard(this),
            preferences = io.github.anisharyal09.anice.features.clipboard.ClipboardPreferences(storage = null),
            history = io.github.anisharyal09.anice.features.clipboard.ClipboardHistory(),
            allowAutomatic = false,
            allowOpenLink = false,
            acceptingNewSends = { !guestLan.draining },
        )
    }
    val guestClipboard: io.github.anisharyal09.anice.features.clipboard.ClipboardController get() = guestClipboardOwner.value
    val guestFeatures: io.github.anisharyal09.anice.infrastructure.connections.FeatureDispatch by lazy {
        io.github.anisharyal09.anice.infrastructure.connections.FeatureDispatch().also {
            it.register(guestTransfer)
            it.register(guestClipboard)
        }
    }
    private val guestLanOwner: Lazy<io.github.anisharyal09.anice.infrastructure.connections.GuestLanController> = lazy {
        io.github.anisharyal09.anice.infrastructure.connections.GuestLanController(
            context = this,
            identity = identityService,
            ephemeralStore = guestStore,
            dispatch = guestFeatures,
            isConflictingPeer = { peer ->
                val trusted = runCatching {
                    val localFp = identityService.getOrCreateIdentity().identity.fingerprint
                    trustStore.list(localFp).map { it.peer }
                }.getOrDefault(emptyList())
                val primary = (if (bleOwner.isInitialized() && bleOwner.value.state == io.github.anisharyal09.anice.infrastructure.connections.ConnectionState.SECURED) bleOwner.value.selected else null)
                    ?: (if (lanOwner.isInitialized() && lanOwner.value.state == io.github.anisharyal09.anice.infrastructure.connections.ConnectionState.SECURED) lanOwner.value.selected else null)
                io.github.anisharyal09.anice.infrastructure.pairing.EphemeralPeerStore.isConflictingPeer(
                    peer,
                    trustedPeers = trusted,
                    primaryPeer = primary,
                )
            },
            isConflictingFingerprint = { fpHex ->
                val trusted = runCatching {
                    val localFp = identityService.getOrCreateIdentity().identity.fingerprint
                    trustStore.list(localFp).map { it.peer }
                }.getOrDefault(emptyList())
                val primary = (if (bleOwner.isInitialized() && bleOwner.value.state == io.github.anisharyal09.anice.infrastructure.connections.ConnectionState.SECURED) bleOwner.value.selected else null)
                    ?: (if (lanOwner.isInitialized() && lanOwner.value.state == io.github.anisharyal09.anice.infrastructure.connections.ConnectionState.SECURED) lanOwner.value.selected else null)
                trusted.any { it.fingerprint.equals(fpHex, ignoreCase = true) } ||
                    primary?.fingerprint?.equals(fpHex, ignoreCase = true) == true
            },
            isTransferBusy = { guestTransferOwner.isInitialized() && guestTransferOwner.value.isBusy },
            onPeerCommitted = { startGuestSessionService() },
            onStatusChanged = {
                if (guestServiceRunning) {
                    io.github.anisharyal09.anice.app.GuestSessionService.updateNotification(this, guestLan)
                }
            },
            onSessionEnded = {
                stopGuestSessionService()
                if (guestTransferOwner.isInitialized()) guestTransferOwner.value.invalidate()
                if (guestClipboardOwner.isInitialized()) {
                    guestClipboardOwner.value.invalidate()
                    guestClipboardOwner.value.select(null)
                }
            },
        )
    }
    private fun startGuestSessionService() {
        guestServiceRunning = true
        try {
            androidx.core.content.ContextCompat.startForegroundService(
                this,
                android.content.Intent(this, io.github.anisharyal09.anice.app.GuestSessionService::class.java),
            )
        } catch (_: IllegalStateException) {
            guestServiceRunning = false
        } catch (_: SecurityException) {
            guestServiceRunning = false
        }
    }
    private fun stopGuestSessionService() {
        guestServiceRunning = false
        stopService(android.content.Intent(this, io.github.anisharyal09.anice.app.GuestSessionService::class.java))
        io.github.anisharyal09.anice.app.GuestSessionService.cancelNotification(this)
    }
    val guestLan: io.github.anisharyal09.anice.infrastructure.connections.GuestLanController get() = guestLanOwner.value
    private val lanOwner = lazy { io.github.anisharyal09.anice.infrastructure.connections.LanSessionController(this) }
    val lanSessionController get() = lanOwner.value
    // UI and system-bound probe share one transport/operation owner; sessions never enter durable storage.
    private val bleOwner = lazy {
        io.github.anisharyal09.anice.infrastructure.connections.SessionController(this).also { it.companionOwnershipChanged = nowPlaying::companionOwnershipChanged }
    }

    val sessionController get() = bleOwner.value
    private fun invalidateSessions() {
        if (listeningOwner.isInitialized()) {
            android.os.Handler(android.os.Looper.getMainLooper()).post { audioSharing.invalidate() }
        }
        if (phoneAudioOwner.isInitialized()) {
            android.os.Handler(android.os.Looper.getMainLooper()).post { phoneAudio.invalidate() }
        }
        if (screenMirroringOwner.isInitialized()) {
            android.os.Handler(android.os.Looper.getMainLooper()).post { screenMirroring.invalidate() }
        }
        if (remoteScrcpyOwner.isInitialized()) {
            android.os.Handler(android.os.Looper.getMainLooper()).post { remoteScrcpy.invalidate() }
        }
        android.os.Handler(android.os.Looper.getMainLooper()).post { peerNames.invalidate() }
        if (connectionPauseOwner.isInitialized()) {
            android.os.Handler(android.os.Looper.getMainLooper()).post { connectionPause.clear() }
        }
        android.os.Handler(android.os.Looper.getMainLooper()).post { transfer.invalidate() }
        nowPlaying.invalidate()
        if (smsOwner.isInitialized()) {
            android.os.Handler(android.os.Looper.getMainLooper()).post { sms.invalidate() }
        }
        if (notificationMirrorOwner.isInitialized()) notificationMirror.securityInvalidated()
        if (clipboardOwner.isInitialized()) {
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                clipboard.invalidate()
                clipboardPruneJob?.cancel()
                clipboardPruneJob = appScope.launch {
                    val peers = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                        try { trustStore.list(identityService.getOrCreateIdentity().identity.fingerprint).map { it.peer } }
                        catch (_: Exception) { null }
                    }
                    if (peers != null) clipboard.prune(peers, confirmedTrust = true) else clipboard.select(null)
                }
            }
        }
        if (bleOwner.isInitialized()) bleOwner.value.securityInvalidated()
        if (lanOwner.isInitialized()) lanOwner.value.securityInvalidated()
    }

    @Volatile
    private var sharedTrust: io.github.anisharyal09.anice.infrastructure.pairing.PeerTrustStore? =
        null
    var trustStore: io.github.anisharyal09.anice.infrastructure.pairing.PeerTrustStore
        get() =
            synchronized(this) {
                sharedTrust
                    ?: io.github.anisharyal09.anice.infrastructure.pairing
                        .PeerTrustStore(java.io.File(noBackupFilesDir, "trusted_peers.json"))
                        .also { it.onInvalidated = ::invalidateSessions; sharedTrust = it }
            }
        set(value) {
            invalidateSessions()
            synchronized(this) { value.onInvalidated = ::invalidateSessions; sharedTrust = value }
        }

    // Share one service across activity recreation so identity operations stay serialized.
    val identityService by lazy {
        IdentityService(AndroidIdentityMetadata(this), AndroidIdentityKeys(), { Build.MODEL })
            .also {
                it.onRenamed = {
                    android.os.Handler(android.os.Looper.getMainLooper()).post { peerNames.refresh() }
                }
                it.onInvalidated = {
                    if (dndSyncOwner.isInitialized()) android.os.Handler(android.os.Looper.getMainLooper()).post { dndSync.setSendingEnabled(false) }
                    if (guestLanOwner.isInitialized()) android.os.Handler(android.os.Looper.getMainLooper()).post {
                        guestLanOwner.value.endSession("Guest session ended because identity changed.")
                    }
                    invalidateSessions()
                }
            }
    }
}

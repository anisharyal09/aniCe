// SPDX-License-Identifier: GPL-3.0-or-later
// Routes existing device, pairing and diagnostic presentations while preserving native lifecycle ownership.
package io.github.anisharyal09.anice.app

import androidx.compose.foundation.Image
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.background
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.ui.draw.clip
import androidx.compose.ui.Alignment
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import androidx.lifecycle.repeatOnLifecycle
import io.github.anisharyal09.anice.R
import io.github.anisharyal09.anice.ui.theme.AniCeWordmark
import io.github.anisharyal09.anice.features.deviceidentity.DeviceIdentityViewModel
import io.github.anisharyal09.anice.features.discovery.DiscoveryViewModel
import io.github.anisharyal09.anice.features.pairing.PairingViewModel
import io.github.anisharyal09.anice.features.pairing.completedPairingPeer
import io.github.anisharyal09.anice.features.session.SessionViewModel
import io.github.anisharyal09.anice.features.transfer.rememberSendFilesAction
import io.github.anisharyal09.anice.features.backgroundprobe.rememberCompanionSetup
import io.github.anisharyal09.anice.features.backgroundprobe.CompanionSetupEffects
import io.github.anisharyal09.anice.features.backgroundprobe.CompanionSetupStatus

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AppRoot(identity: DeviceIdentityViewModel, discovery: DiscoveryViewModel,
    pairing: PairingViewModel, session: SessionViewModel,
    nearbyDiscovery: io.github.anisharyal09.anice.infrastructure.connections.NearbyDiscoveryViewModel? = null) {
    session.findDevice.incomingAlert?.let { alert ->
        AlertDialog(onDismissRequest = { session.findDevice.dismiss(alert.identifier) },
            title = { Text(androidx.compose.ui.res.stringResource(R.string.find_ringing_title)) },
            text = { Text(androidx.compose.ui.res.stringResource(R.string.find_notification_body, alert.peerName)) },
            confirmButton = {
                FilledTonalButton(
                    onClick = { session.findDevice.dismiss(alert.identifier) },
                    shape = MaterialTheme.shapes.small,
                    colors = io.github.anisharyal09.anice.ui.aniCeProminentButtonColors(),
                ) {
                    Text(androidx.compose.ui.res.stringResource(R.string.find_stop_ringing))
                }
            })
    }
    val context = LocalContext.current
    val app = context.applicationContext as io.github.anisharyal09.anice.AniCeApplication
    val sendFiles = rememberSendFilesAction(session.transfer, key = "primary")
    val sendGuestFiles = rememberSendFilesAction(app.guestTransfer, key = "guest")
    val companionSetup = rememberCompanionSetup()
    CompanionSetupEffects(companionSetup)
    val fontScale = LocalDensity.current.fontScale
    val largeText = fontScale >= 1.5f
    val navigationScroll = rememberScrollState()
    val navigationScrollScope = rememberCoroutineScope()
    val uiPreferences = remember { context.getSharedPreferences("ui_preferences", android.content.Context.MODE_PRIVATE) }
    val navigation = rememberSaveable(saver = AppNavigation.saver) {
        AppNavigation().also {
            it.favouriteFeatures = AppFeature.favouritePreference(uiPreferences.getString("favourite_features", null))
            it.featureOrder = AppFeature.migrateStored(uiPreferences.getString("feature_order", "").orEmpty())
        }
    }
    LaunchedEffect(navigation.favouriteFeatures) {
        uiPreferences.edit().putString("favourite_features", navigation.favouriteFeatures).apply()
    }
    LaunchedEffect(navigation.featureOrder) {
        uiPreferences.edit().putString("feature_order", navigation.featureOrder).apply()
    }
    LaunchedEffect(session.media.openWorkspaceRequest) {
        if(session.media.openWorkspaceRequest) { navigation.openFeature(AppFeature.Playback);session.media.workspaceOpened() }
    }
    LaunchedEffect(session.audioSharing.openWorkspaceRequest) {
        if (session.audioSharing.openWorkspaceRequest) {
            navigation.openFeature(AppFeature.AudioSharing)
            session.audioSharing.workspaceOpened()
        }
    }
    LaunchedEffect(session.screenMirroring.openWorkspaceRequest) {
        if (session.screenMirroring.openWorkspaceRequest) {
            navigation.openFeature(AppFeature.ScreenMirroring)
            session.screenMirroring.workspaceOpened()
        }
    }
    LaunchedEffect(session.transfer.openWorkspaceRequest) {
        if (session.transfer.workspaceOpened()) navigation.openFeature(AppFeature.Files)
    }
    LaunchedEffect(identity.state.snapshot?.identity?.fingerprint) {
        if (identity.state.snapshot != null) pairing.refresh()
    }
    val localName = identity.state.snapshot?.identity?.deviceName
    var pairingIdentityName by remember { mutableStateOf(localName) }
    LaunchedEffect(localName) {
        if (localName != null && pairingIdentityName != null && localName != pairingIdentityName && pairing.busy)
            pairing.cancel()
        pairingIdentityName = localName
    }

    var automaticAfterPairing by rememberSaveable { mutableStateOf(true) }
    val nearbyOwner = io.github.anisharyal09.anice.infrastructure.connections.CompanionProbe.get(LocalContext.current)
    LaunchedEffect(pairing.busy, discovery.state.busy) {
        if (pairing.busy || discovery.state.busy) nearbyOwner.suspend() else nearbyOwner.resumeAfterOperation()
    }
    LaunchedEffect(pairing.phase, pairing.peers, identity.state.snapshot?.identity?.fingerprint) {
        val paired = completedPairingPeer(pairing.phase, pairing.peer,
            identity.state.snapshot?.identity?.fingerprint, pairing.peers)
        if (paired != null) {
            val reconnect = if (pairing.completedWithComparison) pairing.automaticAfterPairing else automaticAfterPairing
            val pairedCandidate = pairing.takePairedCandidate()
            nearbyOwner.savePairingReconnectChoice(paired, reconnect, pairing.peers.map { it.peer })
            session.lan.setAutomaticEnabled(reconnect)
            navigation.paired()
            pairing.cancel()
            if (!discovery.state.busy) nearbyOwner.resumeAfterOperation()
            session.requestAfterPairing(paired, pairedCandidate)
            if (reconnect && nearbyOwner.available) companionSetup.start(paired)
        }
    }
    val snackbars = remember { SnackbarHostState() }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(pairing.peers, pairing.trustedPeersLoaded, pairing.busy, discovery.state.busy, lifecycle) {
        lifecycle.repeatOnLifecycle(androidx.lifecycle.Lifecycle.State.RESUMED) {
            if (!pairing.busy && pairing.phase != "paired" && !discovery.state.busy && pairing.trustedPeersLoaded) {
                val peer = pairing.peers.singleOrNull { it.active && it.peer.platform == "macos" }?.peer
                if (peer != null && nearbyOwner.allowsForegroundReconnect(peer)) session.findTrustedForeground(peer)
            }
        }
    }
    var nearbyRecoveryAttempts by remember { mutableIntStateOf(0) }
    LaunchedEffect(pairing.nearbyTransportFailure, lifecycle) {
        if (pairing.nearbyTransportFailure && nearbyRecoveryAttempts < 2) {
            lifecycle.repeatOnLifecycle(androidx.lifecycle.Lifecycle.State.RESUMED) {
                kotlinx.coroutines.delay(10_000) // Mac's global first-pair admission cooldown remains authoritative.
                if (nearbyRecoveryAttempts < 2 && pairing.nearbyTransportFailure && !pairing.busy && pairing.peers.isEmpty()) {
                    nearbyRecoveryAttempts++
                    pairing.cancel()
                    nearbyDiscovery?.retry()
                }
            }
        }
    }
    val nearbyEligible = pairing.trustedPeersLoaded && pairing.peers.isEmpty() &&
        pairing.recovery != "trustStore" && !pairing.busy && !discovery.state.busy &&
        identity.state.snapshot != null && !identity.state.isWorking &&
        navigation.route == DeviceRoute.Overview &&
        navigation.destination == AppDestination.Home &&
        session.findDevice.incomingAlert == null
    LaunchedEffect(nearbyEligible) { nearbyDiscovery?.eligible(nearbyEligible) }
    DisposableEffect(nearbyDiscovery, nearbyEligible) {
        nearbyDiscovery?.onUnambiguousCandidate = if (nearbyEligible) { id ->
            nearbyDiscovery.claim(id)?.let(pairing::beginNearby)
        } else null
        onDispose { nearbyDiscovery?.onUnambiguousCandidate = null }
    }
    val nearbyPermission = androidx.activity.compose.rememberLauncherForActivityResult(
        androidx.activity.result.contract.ActivityResultContracts.RequestMultiplePermissions()) { result ->
        val activity = context as? android.app.Activity
        val permanent = result.any { (permission, granted) ->
            !granted && activity?.shouldShowRequestPermissionRationale(permission) == false
        }
        nearbyDiscovery?.permissionsReturned(permanent)
    }
    LaunchedEffect(nearbyEligible, nearbyDiscovery, lifecycle) {
        lifecycle.repeatOnLifecycle(androidx.lifecycle.Lifecycle.State.RESUMED) {
            val model = nearbyDiscovery ?: return@repeatOnLifecycle
            if (!nearbyEligible) return@repeatOnLifecycle
            // Let Home explain the request before the native dialog; never launch it while stopped.
            withFrameNanos { }
            val activity = context as? android.app.Activity
            val denied = model.missingPermissions().any {
                activity?.shouldShowRequestPermissionRationale(it) == true
            }
            val missing = model.initialPermissionRequest(previouslyDenied = denied)
            if (missing.isNotEmpty()) nearbyPermission.launch(missing)
        }
    }
    if (nearbyEligible && nearbyDiscovery != null) {
        io.github.anisharyal09.anice.features.pairing.NearbyDiscoveryPrompt(nearbyDiscovery, navigation::pair) { id ->
            nearbyDiscovery.claim(id)?.let(pairing::beginNearby)
        }
    }
    if (!comparisonUsesDeviceSheet(navigation.destination, navigation.route))
        io.github.anisharyal09.anice.features.pairing.ComparisonPrompt(pairing, navigation::pair)
    if (pairing.comparingNearby) BackHandler {
        pairing.declineComparison()
    }
    val pageState = rememberSaveableStateHolder()
    fun back() {
        if (navigation.destination == AppDestination.Features && navigation.featurePanel == AppFeature.Sms &&
            session.sms.selectedThreadId != null) {
            session.sms.select(null)
        } else navigation.back()
    }
    BackHandler(!pairing.comparingNearby &&
        (navigation.destination != AppDestination.Home || navigation.mediaDetails)) { back() }
    Scaffold(containerColor = MaterialTheme.colorScheme.background,
        contentWindowInsets = WindowInsets.safeDrawing,
        topBar = {
            TopAppBar(title = {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Image(painterResource(R.drawable.ic_brand_mark), contentDescription = null,
                        modifier = Modifier.size(22.dp))
                    AniCeWordmark(style = MaterialTheme.typography.titleMedium.copy(fontSize = 17.sp))
                }
            }, navigationIcon = {
                if (showsAppBarBack(navigation.destination, navigation.route,
                        navigation.settingsRoute, navigation.featurePanel)) {
                    IconButton(onClick = { back() }) {
                        Icon(painterResource(R.drawable.ic_back), contentDescription = "Back")
                    }
                }
            }, actions = {
                if (navigation.destination != AppDestination.Guide) {
                    IconButton(onClick = { navigation.openGuide(currentGuideTopic(navigation)) }) {
                        Icon(painterResource(R.drawable.ic_help), contentDescription = "Open Guide",
                            tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
                    }
                }
                if (navigation.destination != AppDestination.About) {
                    IconButton(onClick = { navigation.select(AppDestination.About, pairing.peers.isEmpty()) }) {
                        Icon(painterResource(R.drawable.ic_about), contentDescription = "About aniCe",
                            tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
                    }
                }
            }, expandedHeight = maxOf(48.dp, (24 * LocalDensity.current.fontScale + 16).dp),
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background))
        }, bottomBar = {
            NavigationBar(modifier = Modifier.heightIn(
                min = if (largeText) maxOf(80.dp, (48f + 20f * fontScale).dp) else 80.dp
            )) {
                if (largeText) {
                    Box(Modifier.fillMaxWidth()) {
                        Row(Modifier.fillMaxWidth().padding(end = 48.dp)
                            .horizontalScroll(navigationScroll).selectableGroup()
                            .padding(horizontal = 8.dp, vertical = 8.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            AppDestination.primary.forEach { page ->
                                val selected = navigation.destination == page
                                val destinationView = remember { BringIntoViewRequester() }
                                // Back and deep links can select a destination outside the visible strip.
                                LaunchedEffect(selected, navigationScroll.viewportSize) {
                                    if (selected && navigationScroll.viewportSize > 0) {
                                        destinationView.bringIntoView()
                                    }
                                }
                                val itemColor = if (selected) MaterialTheme.colorScheme.onSecondaryContainer
                                    else MaterialTheme.colorScheme.onSurfaceVariant
                                Row(Modifier.bringIntoViewRequester(destinationView).clip(MaterialTheme.shapes.large)
                                    .background(if (selected) MaterialTheme.colorScheme.secondaryContainer
                                        else androidx.compose.ui.graphics.Color.Transparent)
                                    .selectable(selected = selected,
                                        onClick = { navigation.select(page, pairing.peers.isEmpty()) },
                                        role = Role.Tab)
                                    .heightIn(min = 48.dp)
                                    .padding(horizontal = 12.dp, vertical = 8.dp),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    verticalAlignment = Alignment.CenterVertically) {
                                    Icon(painterResource(page.icon(selected)),
                                        contentDescription = null, modifier = Modifier.size(20.dp), tint = itemColor)
                                    Text(page.label, style = MaterialTheme.typography.labelSmall,
                                        maxLines = 1, softWrap = false, color = itemColor)
                                }
                            }
                        }
                        if (navigationScroll.canScrollForward || navigationScroll.canScrollBackward) {
                            val movingForward = navigationScroll.canScrollForward
                            IconButton(onClick = {
                                navigationScrollScope.launch {
                                    navigationScroll.animateScrollTo(if (movingForward) navigationScroll.maxValue else 0)
                                }
                            }, modifier = Modifier.align(Alignment.CenterEnd)
                                .clip(MaterialTheme.shapes.large)
                                .background(MaterialTheme.colorScheme.surface)) {
                                Icon(painterResource(if (movingForward) R.drawable.ic_chevron_forward else R.drawable.ic_back),
                                    contentDescription = if (movingForward) "More destinations" else "Previous destinations",
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                } else {
                    AppDestination.primary.forEach { page ->
                        NavigationBarItem(selected = navigation.destination == page,
                            onClick = { navigation.select(page, pairing.peers.isEmpty()) },
                            icon = { Icon(painterResource(page.icon(navigation.destination == page)), contentDescription = null) },
                            label = { Text(page.label, style = MaterialTheme.typography.labelSmall, maxLines = 1) })
                    }
                }
            }
        }, snackbarHost = { SnackbarHost(snackbars) }
    ) { innerPadding ->
        // Consume Scaffold insets here so nested sheets and feature content do not apply the same padding twice.
        val content = Modifier.padding(innerPadding).consumeWindowInsets(innerPadding).fillMaxSize()
        Column(content) {
            CompanionSetupStatus(companionSetup)
            if (pairing.nearbyFailure) {
                Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(pairing.status, style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error)
                    if (pairing.nearbyTransportFailure && nearbyRecoveryAttempts < 2)
                        Text("Retrying shortly…", style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Row(Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                        verticalAlignment = Alignment.CenterVertically) {
                        TextButton(onClick = {
                            pairing.cancel()
                            nearbyDiscovery?.retry()
                        }) { Text("Try again") }
                        TextButton(onClick = { pairing.cancel(); navigation.pair() }) { Text("Manual pair") }
                    }
                }
            }
            io.github.anisharyal09.anice.update.UpdateNotice((context.applicationContext as io.github.anisharyal09.anice.AniCeApplication).updates)
            if (pairing.busy && !pairing.comparingNearby && !(navigation.destination == AppDestination.Devices && navigation.route == DeviceRoute.Pairing)) {
                PendingRequestRow(if (pairing.phase == "approval") "Review pairing" else "Pairing in progress", pairing.status, navigation::pair)
            }
            val incoming = session.transfer.state as? io.github.anisharyal09.anice.features.transfer.TransferState.IncomingOffer
            if (incoming != null && navigation.destination != AppDestination.Home &&
                !(navigation.destination == AppDestination.Features && navigation.featurePanel == AppFeature.Files)) {
                val count = incoming.batch.files.size
                PendingRequestRow("Incoming files", "$count ${if (count == 1) "file" else "files"} from ${incoming.batch.peerName}") {
                    navigation.openFeature(AppFeature.Files)
                }
            }
            Box(Modifier.weight(1f)) {
                val destination = navigation.destination
                // Retain the Guide while the activity is recreated, within a single visit.
                if (destination == AppDestination.Guide) {
                    GuideScreen(navigation.guideTopic)
                    return@Box
                }
                // Destination keys retain scroll and local presentation state while another section is shown.
                pageState.SaveableStateProvider(destination.name) {
                    when (destination) {
                        AppDestination.Home, AppDestination.Devices -> pageState.SaveableStateProvider("devices-" + navigation.route.name) {
                            DevicesScreen(pairing, discovery, session, navigation, nearbyOwner, automaticAfterPairing, { automaticAfterPairing=it }, identity = identity,
                                onChooseFiles = sendFiles::chooseFiles,
                                guestLan = app.guestLan,
                                guestTransfer = app.guestTransfer,
                                guestClipboard = app.guestClipboard,
                                onChooseGuestFiles = sendGuestFiles::chooseFiles,
                                nearbySetup = {
                                    if (nearbyEligible && nearbyDiscovery != null)
                                        io.github.anisharyal09.anice.features.pairing.NearbySetupStatus(
                                            nearbyDiscovery,
                                            onAllow = {
                                                val missing = nearbyDiscovery.missingPermissions()
                                                if (missing.isEmpty()) nearbyDiscovery.retry()
                                                else {
                                                    nearbyDiscovery.permissionRequestStarted()
                                                    nearbyPermission.launch(missing)
                                                }
                                            },
                                            onSettings = {
                                                context.startActivity(android.content.Intent(
                                                    android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                                    android.net.Uri.fromParts("package", context.packageName, null)))
                                            },
                                            onRetry = nearbyDiscovery::retry,
                                            onPause = nearbyDiscovery::pause)
                                })
                        }
                        AppDestination.Features -> FeaturesScreen(session, pairing.peers, navigation,
                            trustedPeersLoaded = pairing.trustedPeersLoaded, onChooseFiles = sendFiles::chooseFiles)
                        AppDestination.About, AppDestination.Settings -> SettingsScreen(identity, snackbars, navigation, context, pairing.peers)
                    }
                }
            }
        }
    }
    sendFiles.ReviewDialog(session, pairing.peers)
    sendGuestFiles.ReviewDialog(session = null, peers = emptyList())
}

private fun currentGuideTopic(navigation: AppNavigation): GuideTopic? {
    if (navigation.destination == AppDestination.Features &&
        navigation.featurePanel != null
    ) {
        return when (navigation.featurePanel) {
            AppFeature.PhoneInput -> GuideTopic.ControlMac
            AppFeature.DeskDeck -> GuideTopic.MacDeskDeck
            AppFeature.Files -> GuideTopic.FilesAndEdgeDrop
            AppFeature.Clipboard -> GuideTopic.ClipboardAndQuickSend
            AppFeature.Playback -> GuideTopic.NowPlayingAndAudio
            AppFeature.AudioSharing -> GuideTopic.AudioSharing
            AppFeature.ScreenMirroring -> GuideTopic.ScreenMirroring
            AppFeature.Sms -> GuideTopic.MessagesAndSms
            null -> null
        }
    }
    return when (navigation.destination) {
        AppDestination.Home, AppDestination.Features,
        AppDestination.About, AppDestination.Guide -> null
        AppDestination.Devices -> GuideTopic.PairingAndConnection
        AppDestination.Settings -> when (navigation.settingsRoute) {
            SettingsRoute.About -> null
            SettingsRoute.Identity -> GuideTopic.PairingAndConnection
            SettingsRoute.NotificationApps -> GuideTopic.NotificationsAndCalls
            SettingsRoute.Overview -> when (navigation.settingsSection) {
                "Permissions" -> GuideTopic.Permissions
                "Do Not Disturb" -> GuideTopic.DndSync
                "Clipboard" -> GuideTopic.ClipboardAndQuickSend
                "Messages" -> GuideTopic.MessagesAndSms
                "Notification sync" -> GuideTopic.NotificationsAndCalls
                "File transfer" -> GuideTopic.FilesAndEdgeDrop
                "Connection" -> GuideTopic.PairingAndConnection
                else -> when (navigation.settingsCategory) {
                    "Permissions" -> GuideTopic.Permissions
                    else -> null
                }
            }
        }
    }
}

private fun AppDestination.icon(selected: Boolean): Int = when (this) {
    AppDestination.Home -> if (selected) R.drawable.ic_home else R.drawable.ic_home_outline
    AppDestination.Devices -> if (selected) R.drawable.ic_devices else R.drawable.ic_devices_outline
    AppDestination.Features -> if (selected) R.drawable.ic_features_filled else R.drawable.ic_features
    AppDestination.Settings -> if (selected) R.drawable.ic_settings else R.drawable.ic_settings_outline
    AppDestination.About -> R.drawable.ic_about
    AppDestination.Guide -> R.drawable.ic_help
}

@Composable
internal fun PendingRequestRow(title: String, detail: String, onReview: () -> Unit) {
    Surface(onClick = onReview, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
        shape = androidx.compose.ui.graphics.RectangleShape, color = MaterialTheme.colorScheme.surfaceVariant,
        contentColor = MaterialTheme.colorScheme.onSurface) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, style = MaterialTheme.typography.titleSmall)
                Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Text("Review", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
        }
    }
}

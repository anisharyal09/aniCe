// SPDX-License-Identifier: GPL-3.0-or-later
// Presents device routes through existing pairing, discovery and connection owners.
package io.github.anisharyal09.anice.app

import androidx.compose.material3.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import io.github.anisharyal09.anice.features.transfer.TransferState
import io.github.anisharyal09.anice.features.transfer.TransferView
import io.github.anisharyal09.anice.features.clipboard.ClipboardSendButton
import androidx.compose.ui.res.painterResource
import io.github.anisharyal09.anice.R
import androidx.compose.foundation.layout.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.Alignment
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.anisharyal09.anice.features.discovery.*
import io.github.anisharyal09.anice.features.pairing.*
import io.github.anisharyal09.anice.features.session.*
import io.github.anisharyal09.anice.features.deviceidentity.DeviceIdentityScreen
import io.github.anisharyal09.anice.features.deviceidentity.DeviceIdentityViewModel
import io.github.anisharyal09.anice.infrastructure.connections.CompanionProbe
import io.github.anisharyal09.anice.infrastructure.connections.displayName

@Composable
@OptIn(ExperimentalMaterial3Api::class)
internal fun DevicesScreen(pairing: PairingViewModel, discovery: DiscoveryViewModel, session: SessionViewModel, navigation: AppNavigation, nearbyOwner: CompanionProbe, automaticAfterPairing: Boolean, onAutomatic: (Boolean)->Unit, identity: DeviceIdentityViewModel,
    onChooseFiles: () -> Unit,
    guestLan: io.github.anisharyal09.anice.infrastructure.connections.GuestLanController? = null,
    guestTransfer: io.github.anisharyal09.anice.features.transfer.TransferController? = null,
    guestClipboard: io.github.anisharyal09.anice.features.clipboard.ClipboardController? = null,
    onChooseGuestFiles: () -> Unit = {},
    nearbySetup: @Composable () -> Unit = {}) {
    var showingGuestConnect by rememberSaveable { mutableStateOf(false) }
    var showingSendTargetChooser by rememberSaveable { mutableStateOf(false) }
    when (navigation.route) {
        DeviceRoute.Pairing -> {
            DevicesOverviewContent(pairing, session, navigation, identity, guestLan, guestTransfer, guestClipboard, onChooseGuestFiles) {
                showingGuestConnect = true
            }
            ModalBottomSheet(
                onDismissRequest = {
                    if (pairing.comparingNearby) pairing.declineComparison()
                    navigation.back()
                },
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                dragHandle = null,
            ) {
                PairingScreen(
                    pairing,
                    nearbyOwner.available,
                    automaticAfterPairing,
                    onAutomatic,
                    onDismiss = navigation::back,
                )
            }
        }
        DeviceRoute.Discovery -> DiscoveryScreen(discovery)
        DeviceRoute.Overview -> {
            if (navigation.destination == AppDestination.Home) {
                val transfer = session.transfer
                val incoming = transfer.state is TransferState.IncomingOffer
                val isResult = when (transfer.state) {
                    is TransferState.Completed, is TransferState.Rejected, is TransferState.Failed, is TransferState.Cancelled -> true
                    else -> false
                }
                HomeScreen(pairing.peers.isNotEmpty(), onPair = navigation::pair,
                    nearbySetup = nearbySetup,
                    onConnectGuest = guestLan?.takeIf { it.phase == io.github.anisharyal09.anice.infrastructure.connections.GuestPhase.IDLE }?.let { { showingGuestConnect = true } },
                    guestContent = {
                        if (guestLan != null && guestTransfer != null && guestClipboard != null) {
                            GuestSessionCard(guestLan, guestTransfer, guestClipboard, onChooseGuestFiles, compact = true)
                        }
                    },
                    showRecentHeading = isResult || session.clipboard.recent != null || session.sms.threads?.isNotEmpty() == true,
                    attention = {
                        if (incoming) TransferView(transfer, onChooseFiles,
                            open = { navigation.openFeature(AppFeature.Files) }, overview = true)
                    },
                    quickActions = {
                        if (pairing.peers.isNotEmpty()) {
                            val favourites = AppFeature.favourites(navigation.favouriteFeatures)
                            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                val primarySendReady = transfer.peerConnected && transfer.peerCompatible && !transfer.preparing && !transfer.isBusy
                                val guestSendReady = guestLan != null && guestTransfer != null && guestTransfer.peerConnected && guestTransfer.peerCompatible && !guestTransfer.preparing && !guestTransfer.isBusy && !guestLan.draining
                                OutlinedButton(onClick = {
                                    when {
                                        primarySendReady && guestSendReady -> showingSendTargetChooser = true
                                        primarySendReady -> onChooseFiles()
                                        guestSendReady -> onChooseGuestFiles()
                                    }
                                },
                                    enabled = primarySendReady || guestSendReady,
                                    shape = MaterialTheme.shapes.small,
                                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                                    modifier = Modifier.defaultMinSize(minHeight = 32.dp)) {
                                    Icon(painterResource(R.drawable.ic_file_send), contentDescription = null, modifier = Modifier.size(16.dp))
                                    Spacer(Modifier.width(6.dp))
                                    Text("Send files")
                                }
                                ClipboardSendButton(session.clipboard, compact = true)
                            }
                            if (session.clipboard.status != "Ready to share text" && session.clipboard.status != "Confirm sending sensitive text") {
                                Text(session.clipboard.status, style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            if (favourites.isEmpty()) {
                                TextButton(onClick = { navigation.select(AppDestination.Features, false) },
                                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                                    modifier = Modifier.defaultMinSize(minHeight = 32.dp)) {
                                    Icon(painterResource(R.drawable.ic_features), contentDescription = null, modifier = Modifier.size(18.dp))
                                    Spacer(Modifier.width(6.dp))
                                    Text("Add shortcuts")
                                }
                            } else {
                                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Text("Quick access", style = MaterialTheme.typography.titleSmall)
                                    FlowRow(Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                        favourites.forEach { feature ->
                                            OutlinedButton(onClick = { navigation.openFeature(feature) },
                                                shape = MaterialTheme.shapes.small,
                                                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 2.dp),
                                                 modifier = Modifier.defaultMinSize(minHeight = 32.dp)) {
                                                Text(feature.label)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    },
                    activities = {
                        // Surface active Audio Sharing, built-in Screen Mirroring, and remote scrcpy sessions with inline Stop controls.
                        if (session.audioSharing.active || session.phoneAudio.active) {
                            val reverse = session.phoneAudio.active
                            val statusText = if (reverse) session.phoneAudio.status else session.audioSharing.status
                            HomeLiveActivityRow(
                                iconRes = R.drawable.ic_headphones,
                                title = if (reverse) "Audio Sharing · Phone → Mac" else "Audio Sharing · Mac → Phone",
                                subtitle = statusText,
                                onOpen = { navigation.openFeature(AppFeature.AudioSharing) },
                                onStop = { if (reverse) session.phoneAudio.stop() else session.audioSharing.stop() },
                            )
                        }
                        if (session.screenMirroring.active) {
                            val statusText = session.screenMirroring.peer?.let {
                                "${it.displayName} · ${session.screenMirroring.status}"
                            } ?: session.screenMirroring.status
                            HomeLiveActivityRow(
                                iconRes = R.drawable.ic_laptop,
                                title = "Screen Mirroring",
                                subtitle = statusText,
                                onOpen = { navigation.openFeature(AppFeature.ScreenMirroring) },
                                onStop = { session.screenMirroring.stop() },
                            )
                        }
                        if (session.remoteScrcpy.state == io.github.anisharyal09.anice.features.screenmirroring.RemoteScrcpyState.RUNNING) {
                            val statusText = "${session.remoteScrcpy.peer?.displayName ?: "Mac"} · Running"
                            HomeLiveActivityRow(
                                iconRes = R.drawable.ic_laptop,
                                title = "Screen Mirroring · scrcpy",
                                subtitle = statusText,
                                stopLabel = if (session.remoteScrcpy.busy) "Stopping…" else "Stop",
                                stopEnabled = !session.remoteScrcpy.busy,
                                onOpen = { navigation.openFeature(AppFeature.ScreenMirroring) },
                                onStop = { session.remoteScrcpy.stop() },
                            )
                        }
                        if (session.media.compactVisible || navigation.mediaDetails) {
                            io.github.anisharyal09.anice.features.nowplaying.MediaView(session.media, compact = true,
                                showPlayerSelector = false, compactVolume = true, overview = true,
                                open = { navigation.openFeature(AppFeature.Playback) })
                            if (navigation.mediaDetails) TextButton(onClick = { navigation.mediaDetails = false }) { Text("Done") }
                        }
                        if (!incoming && !isResult && (transfer.state !is TransferState.Idle || transfer.preparing))
                            TransferView(transfer, onChooseFiles,
                                open = { navigation.openFeature(AppFeature.Files) }, overview = true)
                    },
                    recentActivity = {
                        if (isResult) {
                            val (title, detail) = when (val state = transfer.state) {
                                is TransferState.Completed -> {
                                    val noun = if (state.fileCount == 1) "file" else "files"
                                    (if (transfer.receiving) "Files received" else "Files sent") to "${state.fileCount} $noun · Just now"
                                }
                                is TransferState.Rejected -> "Transfer declined" to "The other device declined the transfer."
                                is TransferState.Failed -> "Transfer failed" to state.reason
                                is TransferState.Cancelled -> "Transfer cancelled" to "Cancelled before completion."
                                else -> return@HomeScreen
                            }
                            TextButton(onClick = { navigation.openFeature(AppFeature.Files) },
                                modifier = Modifier.fillMaxWidth().heightIn(min = 64.dp),
                                contentPadding = PaddingValues(vertical = 12.dp, horizontal = 0.dp),
                                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.onSurface)) {
                                Row(Modifier.fillMaxWidth(), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                    Icon(painterResource(R.drawable.ic_file_send), contentDescription = null,
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(22.dp))
                                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                        Text(title, style = MaterialTheme.typography.bodyMedium)
                                        Text(detail, style = MaterialTheme.typography.bodySmall, maxLines = 1,
                                            overflow = TextOverflow.Ellipsis, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    }
                                    Icon(painterResource(R.drawable.ic_chevron_forward), contentDescription = null,
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
                                }
                            }
                            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                        }
                        io.github.anisharyal09.anice.features.clipboard.ClipboardActivityView(session.clipboard, compact = true,
                            open = { navigation.openFeature(AppFeature.Clipboard) })
                        session.sms.threads?.maxByOrNull { it.dateMillis }?.let { thread ->
                            TextButton(onClick = { navigation.openFeature(AppFeature.Sms) },
                                modifier = Modifier.fillMaxWidth().heightIn(min = 64.dp),
                                contentPadding = PaddingValues(vertical = 12.dp, horizontal = 0.dp),
                                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.onSurface)) {
                                Row(Modifier.fillMaxWidth(), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                    Icon(painterResource(R.drawable.ic_sms), contentDescription = null,
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(22.dp))
                                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                        Text("Messages", style = MaterialTheme.typography.bodyMedium)
                                        val whenText = java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT)
                                            .format(java.util.Date(thread.dateMillis))
                                        Text("${thread.address} · $whenText", style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    }
                                    Icon(painterResource(R.drawable.ic_chevron_forward), contentDescription = null,
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
                                }
                            }
                            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                        }
                    }, sessions = {
                        SessionPanel(session, pairing.peers, overview = true, compact = true, onOpenDevice = navigation::openDevice,
                            onDiscoveryCheck = { navigation.destination = AppDestination.Devices; navigation.route = DeviceRoute.Discovery },
                            focusedPeer = navigation.focusedPeer, onFocusConsumed = { navigation.focusedPeer = null })
                    })
            } else DevicesOverviewContent(pairing, session, navigation, identity, guestLan, guestTransfer, guestClipboard, onChooseGuestFiles) {
                showingGuestConnect = true
            }
        }
    }
    if (showingGuestConnect && guestLan != null) {
        GuestConnectSheet(guestLan) { showingGuestConnect = false }
    }
    if (showingSendTargetChooser && guestLan != null) {
        val primaryName = session.transfer.activeChannel?.descriptor?.peer?.displayName ?: "Primary"
        val guestName = guestLan.authenticatedPeer?.displayName ?: "Guest"
        SendTargetChooserDialog(
            actionTitle = "Send files",
            primaryName = primaryName,
            guestName = guestName,
            onPrimary = {
                showingSendTargetChooser = false
                onChooseFiles()
            },
            onGuest = {
                showingSendTargetChooser = false
                onChooseGuestFiles()
            },
            onDismiss = { showingSendTargetChooser = false },
        )
    }
}

@Composable
@OptIn(ExperimentalMaterial3Api::class)
private fun DevicesOverviewContent(
    pairing: PairingViewModel,
    session: SessionViewModel,
    navigation: AppNavigation,
    identity: DeviceIdentityViewModel,
    guestLan: io.github.anisharyal09.anice.infrastructure.connections.GuestLanController? = null,
    guestTransfer: io.github.anisharyal09.anice.features.transfer.TransferController? = null,
    guestClipboard: io.github.anisharyal09.anice.features.clipboard.ClipboardController? = null,
    onChooseGuestFiles: () -> Unit = {},
    onConnectGuest: () -> Unit = {},
) {
    var showingIdentity by rememberSaveable { mutableStateOf(false) }
    var editingName by rememberSaveable { mutableStateOf(false) }
    var nicknamePeer by remember { mutableStateOf<io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity?>(null) }
    val localName = identity.state.snapshot?.identity?.deviceName
    Column(Modifier.fillMaxSize()) {
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 16.dp)) {
            Text("Devices", style = MaterialTheme.typography.titleLarge)
            Spacer(Modifier.height(4.dp))
            Text("Connection and trust.", style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.height(12.dp))
            if (pairing.peers.isEmpty()) Text("No devices paired yet", style = MaterialTheme.typography.bodySmall)
            SessionPanel(
                session,
                pairing.peers,
                onDiscoveryCheck = { navigation.route = DeviceRoute.Discovery },
                flatDeviceLayout = true,
                onRenamePeer = { nicknamePeer = it },
                focusedPeer = navigation.focusedPeer,
                onFocusConsumed = { navigation.focusedPeer = null },
            )
            Spacer(Modifier.height(8.dp))
            if (pairing.peers.isNotEmpty() || pairing.recovery == "trustStore") {
                TrustedDevicesSection(pairing)
            }
            if (guestLan != null && guestTransfer != null && guestClipboard != null) {
                GuestSessionCard(guestLan, guestTransfer, guestClipboard, onChooseGuestFiles)
            }
            Row(
                Modifier.fillMaxWidth().heightIn(min = 56.dp)
                    .combinedClickable(role = Role.Button, onClickLabel = "Open this device details",
                        onClick = { showingIdentity = true }, onLongClickLabel = "Edit this phone's name",
                        onLongClick = { editingName = true })
                    .padding(vertical = 10.dp),
                verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
            ) {
                Icon(painterResource(R.drawable.ic_phone), contentDescription = null, modifier = Modifier.size(20.dp))
                Spacer(Modifier.width(10.dp))
                val secondary = MaterialTheme.colorScheme.onSurfaceVariant
                Text(buildAnnotatedString {
                    append("This device")
                    if (localName != null) withStyle(SpanStyle(color = secondary)) { append(" · $localName") }
                }, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                Icon(painterResource(R.drawable.ic_chevron_forward), contentDescription = null, modifier = Modifier.size(18.dp))
            }
            HorizontalDivider()
            Row(
                Modifier.fillMaxWidth().heightIn(min = 56.dp)
                    .clickable(role = Role.Button, onClickLabel = "Add device", onClick = navigation::pair)
                    .padding(vertical = 10.dp),
                verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
            ) {
                Text("+", style = MaterialTheme.typography.titleMedium, modifier = Modifier.width(20.dp))
                Spacer(Modifier.width(10.dp))
                Text("Add device", Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                Icon(painterResource(R.drawable.ic_chevron_forward), contentDescription = null, modifier = Modifier.size(18.dp))
            }
            HorizontalDivider()
            if (guestLan != null && guestLan.phase == io.github.anisharyal09.anice.infrastructure.connections.GuestPhase.IDLE) {
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 56.dp)
                        .clickable(role = Role.Button, onClickLabel = "Connect temporary Mac", onClick = onConnectGuest)
                        .padding(vertical = 10.dp),
                    verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
                ) {
                    Icon(painterResource(R.drawable.ic_wifi), contentDescription = null, modifier = Modifier.size(20.dp))
                    Spacer(Modifier.width(10.dp))
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text("Connect temporary Mac", style = MaterialTheme.typography.bodyMedium)
                        Text(
                            "Files & clipboard · LAN-only · In memory",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Icon(painterResource(R.drawable.ic_chevron_forward), contentDescription = null, modifier = Modifier.size(18.dp))
                }
                HorizontalDivider()
            }
        }
    }
    if (showingIdentity) LocalIdentitySheet(identity) { showingIdentity = false }
    if (editingName && localName != null)
        io.github.anisharyal09.anice.features.deviceidentity.DeviceNameDialog(localName,
            identity.state.isWorking, identity.state.renameFailure, { editingName = false }, identity::rename)
    nicknamePeer?.let { peer ->
        io.github.anisharyal09.anice.features.deviceidentity.DeviceNameDialog(
            initialName = pairing.nickname(peer)?.name.orEmpty(),
            busy = pairing.savingNickname, failure = pairing.nicknameFailure,
            onDismiss = { nicknamePeer = null }, onSave = {},
            title = "Name on this phone", helper = "Private to this phone. Device name: ${pairing.deviceName(peer)}",
            initialUseNickname = pairing.nickname(peer)?.enabled ?: false,
            onSaveNickname = { name, enabled -> pairing.saveNickname(peer, name, enabled) })
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun LocalIdentitySheet(identity: DeviceIdentityViewModel, onDismiss: () -> Unit) {
    // Sheet feedback must remain above the modal rather than behind it in the app scaffold.
    val sheetSnackbars = remember { SnackbarHostState() }
    val windowHeight = LocalWindowInfo.current.containerSize.height
    val maxBodyHeight = with(LocalDensity.current) { windowHeight.toDp() * 0.7f }
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Row(Modifier.fillMaxWidth().padding(start = 24.dp, end = 16.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Text("This phone", Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
            TextButton(onClick = onDismiss, modifier = Modifier.heightIn(min = 48.dp)) { Text("Done") }
        }
        Box(Modifier.fillMaxWidth().heightIn(max = maxBodyHeight)) {
            DeviceIdentityScreen(identity.state, sheetSnackbars, identity::retry, identity::reset,
                onRename = identity::rename)
            SnackbarHost(sheetSnackbars, Modifier.align(Alignment.BottomCenter))
        }
    }
}

@Composable
private fun HomeLiveActivityRow(
    iconRes: Int,
    title: String,
    subtitle: String,
    stopLabel: String = "Stop",
    stopEnabled: Boolean = true,
    onOpen: () -> Unit,
    onStop: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 4.dp),
        verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(
            Modifier.weight(1f).heightIn(min = 48.dp).clickable(onClick = onOpen),
            verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Icon(
                painterResource(iconRes),
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(20.dp),
            )
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, style = MaterialTheme.typography.titleSmall)
                Text(
                    subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        io.github.anisharyal09.anice.ui.AniCeActionButton(onClick = onStop, enabled = stopEnabled) {
            Text(stopLabel)
        }
    }
}

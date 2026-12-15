// SPDX-License-Identifier: GPL-3.0-or-later
// Presents feature destinations and favourites using application-owned feature state.
package io.github.anisharyal09.anice.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import io.github.anisharyal09.anice.R
import io.github.anisharyal09.anice.features.audiosharing.AudioSharingView
import io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringView
import io.github.anisharyal09.anice.infrastructure.connections.CompanionProbe
import io.github.anisharyal09.anice.infrastructure.connections.ConnectionState
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.pairing.PeerTrustRecord

@Composable
fun FeaturesScreen(
    session: io.github.anisharyal09.anice.features.session.SessionViewModel,
    peers: List<PeerTrustRecord>,
    navigation: AppNavigation,
    onChooseFiles: () -> Unit,
    favouritesOnly: Boolean = false,
    trustedPeersLoaded: Boolean = false,
) {
    val panel = navigation.featurePanel
    if (!favouritesOnly && panel == AppFeature.Sms) {
        Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(panel.label, style = MaterialTheme.typography.titleMedium)
            io.github.anisharyal09.anice.features.sms.SmsView(session.sms, peers, Modifier.weight(1f))
        }
    } else if (!favouritesOnly && (panel == AppFeature.Playback || panel == AppFeature.Files || panel == AppFeature.Clipboard)) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Text(panel.label, style = MaterialTheme.typography.titleMedium)
            if (panel == AppFeature.Playback) io.github.anisharyal09.anice.features.nowplaying.MediaView(session.media)
            else if (panel == AppFeature.Clipboard) io.github.anisharyal09.anice.features.clipboard.ClipboardView(
                session.clipboard, peers, openSettings = { navigation.openSettings("Clipboard") })
            else io.github.anisharyal09.anice.features.transfer.TransferView(
                session.transfer, onChooseFiles, peers = peers)
        }
    } else if (!favouritesOnly && panel == AppFeature.ScreenMirroring) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(panel.label, style = MaterialTheme.typography.titleMedium)
            ScreenMirroringView(session.screenMirroring, remoteScrcpy = session.remoteScrcpy) {
                navigation.select(AppDestination.Devices, unpaired = peers.none { it.active && it.peer.platform == "macos" })
            }
        }
    } else if (!favouritesOnly && panel == AppFeature.AudioSharing) {
        val trustedMacs = peers.filter { it.active && it.peer.platform == "macos" }.map { it.peer }
        val target = session.selected ?: session.lan.selected
        val targetMac = trustedMacs.firstOrNull {
            target != null && it.deviceId == target.deviceId && it.publicKey == target.publicKey
        } ?: trustedMacs.singleOrNull()
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(stringResource(R.string.listening_title), style = MaterialTheme.typography.titleMedium)
            AudioSharingView(
                session.audioSharing,
                session.phoneAudio,
                lan = session.lan,
                pauseStatus = if (CompanionProbe.connectionPauseActive) stringResource(R.string.listening_lan_paused)
                    else targetMac?.let(session.connectionPause::status),
                connectLan = targetMac?.let { mac ->
                    {
                        if (!CompanionProbe.connectionPauseActive && session.connectionPause.status(mac) == null) {
                            session.lan.connectAlongside(mac)
                        }
                    }
                },
                openDevices = { navigation.select(AppDestination.Devices, unpaired = trustedMacs.isEmpty()) },
            )
        }
    } else if (!favouritesOnly && panel == AppFeature.PhoneInput) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(panel.label, style = MaterialTheme.typography.titleMedium)
            io.github.anisharyal09.anice.features.phoneinput.PhoneInputView(
                session.phoneInput,
                session,
                peers,
                onOpenDevice = { peer: DeviceIdentity? ->
                    if (peer == null) navigation.select(
                        AppDestination.Devices,
                        unpaired = peers.none { it.peer.platform == "macos" },
                    )
                    else navigation.openDevice(peer.deviceId)
                },
            )
        }
    } else if (!favouritesOnly && panel == AppFeature.DeskDeck) {
        val activeDeskDeckMac = session.deskDeck.peer ?: session.selected
        val controlMacReady = activeDeskDeckMac != null &&
            session.selected == activeDeskDeckMac &&
            session.state == ConnectionState.SECURED &&
            activeDeskDeckMac.platform == "macos" &&
            session.phoneInput.connected(activeDeskDeckMac) &&
            session.phoneInput.compatible(activeDeskDeckMac) &&
            session.phoneInput.supportsPointer(activeDeskDeckMac)
        Column(Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(panel.label, style = MaterialTheme.typography.titleMedium)
            io.github.anisharyal09.anice.features.deskdeck.DeskDeckView(
                session.deskDeck,
                session.devicePower,
                session.findDevice,
                peers.filter { it.peer.platform == "macos" },
                trustedPeersLoaded,
                onConnect = session::connect,
                onPairMac = { navigation.select(AppDestination.Devices, unpaired = peers.none { it.peer.platform == "macos" }) },
                modifier = Modifier.weight(1f),
                canControlMac = controlMacReady,
                phoneInput = session.phoneInput,
                controlMacPeer = if (controlMacReady) activeDeskDeckMac else null,
            )
        }
    } else {
        val features = if (favouritesOnly) AppFeature.favourites(navigation.favouriteFeatures)
            else AppFeature.ordered(navigation.featureOrder)
        LazyColumn(contentPadding = PaddingValues(horizontal = 16.dp, vertical = 16.dp)) {
            item {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(if (favouritesOnly) "Favourites" else "Features", style = MaterialTheme.typography.titleMedium)
                    Text(if (favouritesOnly) "Your selected shortcuts. Long-press a row to change its order." else "Open a feature, star it for quick access, or long-press to reorder.",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (favouritesOnly && features.isEmpty()) Column(Modifier.padding(top = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("No favourites yet", style = MaterialTheme.typography.titleSmall)
                        Text("Choose the features you want to keep close.", style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                        TextButton(onClick = { navigation.select(AppDestination.Features, peers.isEmpty()) },
                            contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp), modifier = Modifier.heightIn(min = 48.dp)) {
                            Text("Choose favourites")
                        }
                    }
                }
                Spacer(Modifier.height(12.dp))
            }
            itemsIndexed(features, key = { _, feature -> feature.name }) { index, feature ->
                FeatureEntry(feature, AppFeature.favourites(navigation.favouriteFeatures).contains(feature),
                    status = featureStatus(feature, session, peers),
                    onFavourite = { navigation.favouriteFeatures = feature.toggled(navigation.favouriteFeatures) },
                    onClick = { navigation.openFeature(feature) },
                    onMove = { offset ->
                        if (favouritesOnly) navigation.favouriteFeatures = AppFeature.moved(feature, features, offset)
                        else navigation.featureOrder = AppFeature.moved(feature, features, offset)
                    },
                    canMoveUp = index > 0,
                    canMoveDown = index < features.lastIndex)
            }
            if (!favouritesOnly) {
                item(key = "more-built-in") {
                    Box(
                        Modifier.fillMaxWidth().padding(top = 16.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Row(
                            Modifier
                                .heightIn(min = 48.dp)
                                .clickable(role = Role.Button, onClickLabel = "Open Guide") {
                                    navigation.openGuide(null)
                                }
                                .padding(horizontal = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text(
                                text = buildAnnotatedString {
                                    append("More in ")
                                    withStyle(SpanStyle(color = MaterialTheme.colorScheme.primary)) {
                                        append("aniCe")
                                    }
                                    withStyle(SpanStyle(color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.6f))) {
                                        append(" · ")
                                    }
                                    withStyle(SpanStyle(fontWeight = FontWeight.Medium)) {
                                        append("Guide")
                                    }
                                },
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Icon(
                                painter = painterResource(R.drawable.ic_chevron_forward),
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.6f),
                                modifier = Modifier.size(12.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
internal fun FeatureEntry(
    feature: AppFeature, favourite: Boolean, status: String,
    onFavourite: () -> Unit, onClick: () -> Unit, onMove: (Int) -> Unit,
    canMoveUp: Boolean, canMoveDown: Boolean,
) {
    var actionsExpanded by remember(feature) { mutableStateOf(false) }
    val maturity = if (feature == AppFeature.AudioSharing) stringResource(R.string.listening_experimental) else null
    val icon = when (feature) { AppFeature.Playback -> R.drawable.ic_media_play; AppFeature.Files -> R.drawable.ic_file_send; AppFeature.Clipboard -> R.drawable.ic_clipboard; AppFeature.DeskDeck, AppFeature.ScreenMirroring -> R.drawable.ic_laptop; AppFeature.PhoneInput -> R.drawable.ic_keyboard; AppFeature.Sms -> R.drawable.ic_sms; AppFeature.AudioSharing -> R.drawable.ic_headphones }
    Box(Modifier.fillMaxWidth()) {
        Column(Modifier.fillMaxWidth()) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 72.dp)
                    .combinedClickable(
                        role = Role.Button,
                        onClickLabel = "Open ${feature.label}",
                        onLongClickLabel = "More actions for ${feature.label}",
                        onLongClick = { actionsExpanded = true },
                        onClick = onClick
                    )
                    .then(if (maturity == null) Modifier else Modifier.semantics { stateDescription = maturity })
                    .padding(vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(painterResource(icon), contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(20.dp))
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(feature.label, style = MaterialTheme.typography.bodyMedium)
                    if (maturity != null) {
                        Text(maturity, style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Text(status, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                }
                // The star owns its click independently of the enclosing row’s open action.
                IconButton(onClick = onFavourite, modifier = Modifier.semantics {
                    contentDescription = (if (favourite) "Remove " else "Add ") + feature.label + (if (favourite) " from favourites" else " to favourites")
                }) {
                    Icon(painterResource(if (favourite) R.drawable.ic_star_filled else R.drawable.ic_star), contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
                }
                Icon(painterResource(R.drawable.ic_chevron_forward), contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(16.dp))
            }
            HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
        }
        DropdownMenu(expanded = actionsExpanded, onDismissRequest = { actionsExpanded = false }) {
            if (canMoveUp) DropdownMenuItem(text = { Text("Move up") }, onClick = { actionsExpanded = false; onMove(-1) })
            if (canMoveDown) DropdownMenuItem(text = { Text("Move down") }, onClick = { actionsExpanded = false; onMove(1) })
            HorizontalDivider()
            DropdownMenuItem(
                text = { Text(if (favourite) "Remove from Favourites" else "Add to Favourites") },
                onClick = { actionsExpanded = false; onFavourite() }
            )
        }
    }
}

private fun featureStatus(feature: AppFeature, session: io.github.anisharyal09.anice.features.session.SessionViewModel,
    peers: List<PeerTrustRecord>): String {
    val connectedMac = session.selected?.takeIf {
        session.state == ConnectionState.SECURED && it.platform == "macos" && session.phoneInput.connected(it)
    }
    return when (feature) {
    AppFeature.ScreenMirroring -> if (session.screenMirroring.busy || session.screenMirroring.pendingInvite != null) {
        session.screenMirroring.status
    } else "View this phone’s screen on your Mac"
    AppFeature.AudioSharing -> when {
        session.phoneAudio.busy -> session.phoneAudio.status
        session.audioSharing.busy -> session.audioSharing.status
        else -> "Audio between your Mac and phone"
    }
    AppFeature.Playback -> session.media.playback?.let { current ->
        if (current.source.isEmpty()) "No active playback" else
            (if (current.state == 1L) "Playing" else "Paused") + current.title.takeIf(String::isNotEmpty)?.let { " · $it" }.orEmpty()
    } ?: "No active playback"
    AppFeature.DeskDeck -> "Mac meters and quick controls"
    AppFeature.Files -> when (val state = session.transfer.state) {
        is io.github.anisharyal09.anice.features.transfer.TransferState.Connecting -> "Connecting"
        is io.github.anisharyal09.anice.features.transfer.TransferState.WaitingForPeerApproval -> "Waiting for approval"
        is io.github.anisharyal09.anice.features.transfer.TransferState.IncomingOffer -> "${state.batch.files.size} incoming files"
        is io.github.anisharyal09.anice.features.transfer.TransferState.Transferring -> "${if (session.transfer.receiving) "Receiving" else "Sending"} · ${state.fileName}"
        is io.github.anisharyal09.anice.features.transfer.TransferState.Paused -> "Transfer paused"
        is io.github.anisharyal09.anice.features.transfer.TransferState.Completed -> "${state.fileCount} files ${if (session.transfer.receiving) "received" else "sent"}"
        is io.github.anisharyal09.anice.features.transfer.TransferState.Rejected -> "Transfer declined"
        is io.github.anisharyal09.anice.features.transfer.TransferState.Failed -> "Transfer failed"
        io.github.anisharyal09.anice.features.transfer.TransferState.Cancelled -> "Transfer cancelled"
        io.github.anisharyal09.anice.features.transfer.TransferState.Idle -> if (session.transfer.peerConnected) "Ready to send" else "Device offline"
    }
    AppFeature.Clipboard -> if (session.clipboard.selected == null) "Pair a device to share" else
        "${if (session.clipboard.automatic) "Automatic sharing" else "Manual sharing"} · History ${if (session.clipboard.history.enabled) "on" else "off"}"
    AppFeature.Sms -> when {
        !(session.sms.permissionsState.receive && session.sms.permissionsState.read && session.sms.permissionsState.send) -> "SMS access needed"
        peers.any { session.sms.reachable(it.peer) } -> "SMS sharing with your Mac"
        peers.isEmpty() -> "Pair a Mac to relay messages"
        else -> "Connect your Mac"
    }
    AppFeature.PhoneInput -> when {
        session.phoneInput.active -> "Controlling Mac"
        session.phoneInput.state == io.github.anisharyal09.anice.features.phoneinput.PhoneInputState.STARTING -> "Connecting to Mac"
        connectedMac != null && session.phoneInput.compatible(connectedMac) -> "Connected to Mac"
        connectedMac != null -> "Update Mac app"
        peers.any { it.peer.platform == "macos" } -> "Connect a Mac"
        else -> "Pair a Mac"
    }
    }
}

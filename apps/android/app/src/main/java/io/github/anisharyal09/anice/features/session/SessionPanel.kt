// SPDX-License-Identifier: GPL-3.0-or-later
// Presents device-scoped actions and explicit transport details using the existing session owners.
package io.github.anisharyal09.anice.features.session
import io.github.anisharyal09.anice.infrastructure.connections.displayName

import io.github.anisharyal09.anice.ui.AutomaticConnectionToggle
import io.github.anisharyal09.anice.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import io.github.anisharyal09.anice.features.backgroundprobe.hasConnectionSetup
import io.github.anisharyal09.anice.features.backgroundprobe.rememberCompanionSetup
import io.github.anisharyal09.anice.features.backgroundprobe.CompanionSetupCopy
import androidx.compose.ui.res.painterResource
import android.content.pm.ApplicationInfo
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.sp
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import io.github.anisharyal09.anice.infrastructure.connections.BluetoothSetupProblem
import io.github.anisharyal09.anice.infrastructure.connections.CompanionProbe
import io.github.anisharyal09.anice.infrastructure.pairing.PeerTrustRecord

@Composable
fun SessionPanel(model: SessionViewModel, peers: List<PeerTrustRecord>, onDiscoveryCheck: () -> Unit, compact: Boolean = false, overview: Boolean = false, flatDeviceLayout: Boolean = false, onOpenDevice: (String) -> Unit = {}, focusedPeer: String? = null, onFocusConsumed: () -> Unit = {},
    onRenamePeer: ((io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity) -> Unit)? = null) {
    val context = LocalContext.current
    val companionSetup = rememberCompanionSetup()
    val scope = rememberCoroutineScope()
    var automaticChanging by remember { mutableStateOf(false) }
    var automaticNotice by remember { mutableStateOf<Pair<String, String>?>(null) }
    var expandedPauseMenu by remember { mutableStateOf<String?>(null) }
    var customPausePeer by remember { mutableStateOf<PeerTrustRecord?>(null) }
    var customPauseHours by rememberSaveable { mutableStateOf("1") }
    var customPauseMinutes by rememberSaveable { mutableStateOf("0") }
    val nearby = CompanionProbe.get(context)
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var bluetoothProblem by remember(model) { mutableStateOf(model.bluetoothSetupProblem()) }
    DisposableEffect(lifecycle, model) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) bluetoothProblem = model.bluetoothSetupProblem()
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(model.bluetoothRadioRevision, model.state, model.status) { bluetoothProblem = model.bluetoothSetupProblem() }
    val permissions = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        bluetoothProblem = model.bluetoothSetupProblem()
        model.permissionReturned()
    }
    val lan = model.lan
    var details by rememberSaveable { mutableStateOf<String?>(null) }
    var diagnostics by rememberSaveable { mutableStateOf(false) }
    var showEvents by rememberSaveable { mutableStateOf(false) }
    val active = model.state in listOf(ConnectionState.CONNECTING, ConnectionState.SECURED) ||
        lan.state in listOf(ConnectionState.CONNECTING, ConnectionState.SECURED)
    fun connect(record: PeerTrustRecord) {
        model.connectDevice(record.peer)
        val missing = model.missingPermissions()
        if (missing.isNotEmpty()) permissions.launch(missing)
    }
    fun connectBluetooth(record: PeerTrustRecord) {
        model.request(record.peer)
        val missing = model.missingPermissions()
        if (missing.isNotEmpty()) permissions.launch(missing)
    }
    // A revoked entry must not remain actionable through expanded details.
    val detailRecord = peers.singleOrNull { it.peer.deviceId + ":" + it.peer.fingerprint == details }
    BackHandler(enabled = !compact && details != null) { details = null }
    LaunchedEffect(focusedPeer) {
        if (focusedPeer != null) {
            details = null
            diagnostics = false
            showEvents = false
            onFocusConsumed()
        }
    }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(if (flatDeviceLayout) 0.dp else 12.dp)) {
        val primary = primaryPeers(peers) { record ->
            (model.state == ConnectionState.SECURED && model.selected?.deviceId == record.peer.deviceId && model.selected?.fingerprint == record.peer.fingerprint) ||
                (lan.state == ConnectionState.SECURED && lan.selected?.deviceId == record.peer.deviceId && lan.selected?.fingerprint == record.peer.fingerprint)
        }
        val visiblePeers = if (overview) primary.take(1) else primary
        visiblePeers.forEachIndexed { index, record ->
            key(record.peer.deviceId, record.peer.fingerprint) {
                val bleSelected = model.selected?.deviceId == record.peer.deviceId &&
                    model.selected?.fingerprint == record.peer.fingerprint
                val lanSelected = lan.selected?.deviceId == record.peer.deviceId &&
                    lan.selected?.fingerprint == record.peer.fingerprint
                val bleState = if (bleSelected) model.state else ConnectionState.DISCONNECTED
                val lanState = if (lanSelected) lan.state else ConnectionState.DISCONNECTED
                val canUsePeer = canConnectToPeer(model.state, lan.state, bleSelected, lanSelected)
                val waiting = nearby.waiting && nearby.peerId == record.peer.deviceId &&
                    nearby.fingerprint == record.peer.fingerprint && canUsePeer
                val automaticConfigured = nearby.automaticEnabled && nearby.peerId == record.peer.deviceId &&
                    nearby.fingerprint == record.peer.fingerprint
                val pauseStatus = nearby.pauseStatus.takeIf { automaticConfigured }
                val peerPauseStatus = model.connectionPause.status(record.peer)
                val checkingLan = lanSelected && lan.verifyingConnection
                val summary = connectionSummary(bleState, lanState, waiting,
                    paused = pauseStatus != null || peerPauseStatus != null, checkingLan = checkingLan)
                val summaryText = if (compact) {
                    automaticNotice?.takeIf { it.first == record.peer.deviceId }?.second
                        ?: pauseStatus ?: peerPauseStatus ?: summary.text
                } else pauseStatus ?: peerPauseStatus ?: summary.text
                val setupProblem = bluetoothProblem.takeIf { canUsePeer &&
                    (bleState == ConnectionState.FAILED || bleState == ConnectionState.DISCONNECTED) }
                val bluetoothFeedback = setupProblem?.let {
                    when (it) {
                        BluetoothSetupProblem.PERMISSION -> "Allow ${if (android.os.Build.VERSION.SDK_INT >= 31) "Nearby devices" else "Location"} access to use Bluetooth."
                        BluetoothSetupProblem.BLUETOOTH_OFF -> "Bluetooth is off on this phone."
                        BluetoothSetupProblem.LOCATION_OFF -> "Turn on location services to find your Mac over Bluetooth."
                        BluetoothSetupProblem.UNAVAILABLE -> "Bluetooth is unavailable on this phone."
                    }
                }
                val feedback = buildList {
                    if (checkingLan) add("Local network: Checking connection…")
                    if (bleSelected && bleState != ConnectionState.SECURED && model.status.isNotBlank())
                        add("Bluetooth: ${model.status}")
                    if (lanSelected && lanState != ConnectionState.SECURED && lan.status.isNotBlank())
                        add("Local network: ${lan.status}")
                    automaticNotice?.takeIf { it.first == record.peer.deviceId }?.let { add(it.second) }
                    if (waiting && !bleSelected && nearby.status != "Waiting nearby.") add(nearby.status)
                    if (!canUsePeer) add("Disconnect your current Mac to connect to this one.")
                    if (!active && !waiting && pauseStatus == null && peerPauseStatus == null && isEmpty()) add("Tap Connect on both devices.")
                }.joinToString("\n")
                val connectionOptions: (@Composable () -> Unit)? = if (nearby.available && automaticConfigured) {
                    {
                        ConnectionPauseMenu(
                            peerName = record.peer.displayName,
                            paused = nearby.connectionPaused,
                            enabled = !automaticChanging,
                            expanded = expandedPauseMenu == record.peer.deviceId,
                            onOpen = { expandedPauseMenu = record.peer.deviceId },
                            onDismiss = { expandedPauseMenu = null },
                            onPause = { duration ->
                                expandedPauseMenu = null
                                nearby.pauseFor(duration)
                            },
                            onCustomPause = {
                                expandedPauseMenu = null
                                customPausePeer = record
                            },
                            onResume = {
                                expandedPauseMenu = null
                                automaticNotice = null
                                automaticChanging = true
                                scope.launch {
                                    try { nearby.resumeNow() }
                                    catch (error: CancellationException) { throw error }
                                    catch (_: Exception) {
                                        automaticNotice = record.peer.deviceId to "Couldn't resume auto connect. Try enabling it again."
                                    } finally { automaticChanging = false }
                                }
                            }
                        )
                    }
                } else null
                Column(Modifier.fillMaxWidth().padding(vertical = if (compact || flatDeviceLayout) 0.dp else 8.dp), verticalArrangement = Arrangement.spacedBy(if (compact) 12.dp else if (flatDeviceLayout) 4.dp else 8.dp)) {
                DeviceSessionCard(record.peer.displayName, summary.state,
                    if (compact) when {
                        summary.state == ConnectionState.SECURED -> ""
                        bleState == ConnectionState.FAILED && bleSelected -> bluetoothFeedback ?: model.status
                        lanState == ConnectionState.FAILED && lanSelected -> lan.status
                        else -> bluetoothFeedback.orEmpty()
                    } else feedback, canUsePeer, { connect(record) }, model::disconnect,
                    onConnectionDetails = { if (compact) onOpenDevice(record.peer.deviceId) else { diagnostics = false; showEvents = false; details = if (details == record.peer.deviceId + ":" + record.peer.fingerprint) null else record.peer.deviceId + ":" + record.peer.fingerprint } },
                    summary = summaryText, action = summary.action,
                        detailsExpanded = detailRecord?.peer?.deviceId == record.peer.deviceId, compact = compact,
                        showDetailsAction = false,
                        onCancel = model::cancelConnect,
                        bluetoothConnected = bleState == ConnectionState.SECURED,
                        localNetworkConnected = lanState == ConnectionState.SECURED && !checkingLan,
                        powerSummary = if (summary.state == ConnectionState.SECURED)
                            model.devicePower.macShortSummary(record.peer) else null,
                        connectionOptions = connectionOptions,
                        onRename = onRenamePeer?.let { rename -> { rename(record.peer) } })
                if (!compact) {
                val groupOutline = MaterialTheme.colorScheme.outlineVariant
                Column(Modifier.fillMaxWidth()
                    .drawWithContent {
                        drawContent()
                        if (flatDeviceLayout) {
                            val radius = 9.dp.toPx()
                            // Extend only the curved ends beyond the shared label gutter, as on Mac.
                            val edge = 8.dp.toPx()
                            val origin = androidx.compose.ui.geometry.Offset(-edge, 0f)
                            val bounds = androidx.compose.ui.geometry.Size(size.width + edge * 2, size.height)
                            clipRect(left = -edge, right = size.width + edge, bottom = radius) {
                                drawRoundRect(groupOutline, topLeft = origin, size = bounds, cornerRadius = CornerRadius(radius), style = Stroke(1.5.dp.toPx()))
                            }
                            clipRect(left = -edge, right = size.width + edge, top = size.height - radius) {
                                drawRoundRect(groupOutline, topLeft = origin, size = bounds, cornerRadius = CornerRadius(radius), style = Stroke(1.5.dp.toPx()))
                            }
                        }
                    }
                    .then(if (flatDeviceLayout) Modifier else Modifier.border(1.dp, MaterialTheme.colorScheme.outlineVariant, MaterialTheme.shapes.small))
                    .padding(horizontal = if (flatDeviceLayout) 0.dp else 12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                if (!compact && nearby.available) {
                    val enabled = nearby.armed && nearby.peerId == record.peer.deviceId &&
                        nearby.fingerprint == record.peer.fingerprint
                    AutomaticConnectionToggle(checked = enabled,
                        enabled = canUsePeer && !automaticChanging && companionSetup.canStart,
                        label = "Auto connect", description = pauseStatus ?: CompanionSetupCopy.explanation, compact = flatDeviceLayout,
                        onCheckedChange = { checked ->
                            automaticNotice = null
                            if (!checked) {
                                if (hasConnectionSetup(record.peer, nearby.peerId, nearby.fingerprint)) nearby.disable()
                            } else companionSetup.start(record.peer)
                        })
                }
                if (!compact) {
                    HorizontalDivider()
                    TransportDetails("Bluetooth", bleState, bluetoothFeedback ?: if (bleSelected) model.status else "",
                        canConnect = canUsePeer,
                        onConnect = { connectBluetooth(record) }, onDisconnect = model::disconnectBluetooth,
                        onCancel = model::cancelBluetoothAttempt)
                    val settingsAction = when (setupProblem) {
                        BluetoothSetupProblem.PERMISSION -> "Open app settings" to Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
                        BluetoothSetupProblem.BLUETOOTH_OFF -> "Bluetooth settings" to Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
                        BluetoothSetupProblem.LOCATION_OFF -> "Location settings" to Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)
                        else -> null
                    }
                    if (settingsAction != null) TextButton(
                        onClick = { context.startActivity(settingsAction.second) },
                        modifier = Modifier.heightIn(min = 48.dp),
                    ) { Text(settingsAction.first) }
                    if (flatDeviceLayout) HorizontalDivider()
                    TransportDetails("Local network", lanState, if (lanSelected) lan.status else "",
                        canConnect = canUsePeer,
                        onConnect = { lan.connect(record.peer) }, onDisconnect = lan::disconnect, verifying = checkingLan,
                        onCancel = lan::cancelAttempt)
                    if (flatDeviceLayout) HorizontalDivider()
                }
                if (!compact) {
                    val detailsExpanded = detailRecord?.peer?.deviceId == record.peer.deviceId
                    TextButton(onClick = { diagnostics = false; showEvents = false; details = if (detailsExpanded) null else record.peer.deviceId + ":" + record.peer.fingerprint },
                        contentPadding = PaddingValues(horizontal = 0.dp, vertical = 4.dp),
                        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).semantics { stateDescription = if (detailsExpanded) "Expanded" else "Collapsed" }) {
                        Text("▶", style = MaterialTheme.typography.bodyMedium.copy(fontSize = 14.sp, fontWeight = FontWeight.Bold),
                            modifier = Modifier.clearAndSetSemantics { }
                                .graphicsLayer(rotationZ = when {
                                detailsExpanded -> 90f
                                LocalLayoutDirection.current == LayoutDirection.Rtl -> 180f
                                else -> 0f
                            }))
                        Spacer(Modifier.width(8.dp))
                        Text("Security and diagnostics", Modifier.weight(1f))
                    }
                }
                if (!compact && detailRecord?.peer?.deviceId == record.peer.deviceId) {
                    Column(Modifier.fillMaxWidth()
                        .then(if (flatDeviceLayout) Modifier.padding(vertical = 8.dp) else Modifier.background(MaterialTheme.colorScheme.surface, MaterialTheme.shapes.medium).padding(16.dp)),
                        verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (!flatDeviceLayout) {
                            Row(Modifier.fillMaxWidth(), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                                Text("Connection details", Modifier.weight(1f), style = MaterialTheme.typography.titleSmall)
                                IconButton(onClick = { details = null }) {
                                    Icon(painterResource(R.drawable.ic_close), contentDescription = "Close connection details",
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
                                }
                            }
                        }
                        androidx.compose.foundation.text.selection.SelectionContainer {
                            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Text("Security fingerprint", style = MaterialTheme.typography.labelMedium)
                                Text(record.peer.fingerprint, style = MaterialTheme.typography.bodySmall)
                            }
                        }
                        HorizontalDivider()
                        TextButton(shape = MaterialTheme.shapes.small, contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp), onClick = { diagnostics = !diagnostics; showEvents = false }, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                            .semantics { stateDescription = if (diagnostics) "Expanded" else "Collapsed" }) {
                            Text(if (diagnostics) "Hide diagnostics" else "Diagnostics", modifier = Modifier.fillMaxWidth())
                        }
                        if (diagnostics) {
                            Text("Idle local network follows the background timeout in Settings. Approved active work keeps it connected.",
                                style = MaterialTheme.typography.bodySmall)
                            if (nearby.available && hasConnectionSetup(record.peer, nearby.peerId, nearby.fingerprint)) {
                                TextButton(shape = MaterialTheme.shapes.small, contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp), onClick = {
                                    nearby.stop("Auto-connect setup cleared.", preserveForegroundSession = true)
                                }, enabled = companionSetup.canStart) { Text("Reset auto connect") }
                            }
                            if (hasConnectionSetup(record.peer, nearby.peerId, nearby.fingerprint) &&
                                context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
                                TextButton(shape = MaterialTheme.shapes.small,
                                    contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp),
                                    onClick = { showEvents = !showEvents },
                                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).semantics {
                                        stateDescription = if (showEvents) "Expanded" else "Collapsed"
                                    }) {
                                    Text(if (showEvents) "Hide automatic connection events" else "Automatic connection events",
                                        modifier = Modifier.fillMaxWidth())
                                }
                                if (showEvents) Text(nearby.events.ifBlank { "No events yet." }, style = MaterialTheme.typography.bodySmall)
                            }
                            Text("A check appears as received on the other device. The sender confirms when its reply arrives.",
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text("Bluetooth checks received: ${if (bleSelected) model.receivedChecks else 0}")
                            if (bleSelected && model.status.contains("check", ignoreCase = true))
                                Text(model.status, style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                            if (bleState == ConnectionState.SECURED)
                                TextButton(shape = MaterialTheme.shapes.small, contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp), onClick = model::checkConnection, modifier = Modifier.heightIn(min = 48.dp)) {
                                    Text("Send Bluetooth check")
                                }
                            else Text("Connect over Bluetooth to send a check.", style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text("Local-network checks received: ${if (lanSelected) lan.receivedChecks else 0}")
                            if (lanSelected && lan.status.contains("check", ignoreCase = true))
                                Text(lan.status, style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                            if (lanState == ConnectionState.SECURED)
                                TextButton(shape = MaterialTheme.shapes.small, contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp), onClick = lan::checkConnection, modifier = Modifier.heightIn(min = 48.dp)) {
                                    Text("Send local-network check")
                                }
                            else Text("Connect over the local network to send a check.", style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text("Starting a scan closes Bluetooth connections. Opening the page keeps both connections. Local network stays connected during scanning.",
                                style = MaterialTheme.typography.bodySmall)
                            TextButton(shape = MaterialTheme.shapes.small, contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp), onClick = { details = null; onDiscoveryCheck() },
                                modifier = Modifier.heightIn(min = 48.dp)) { Text("Check nearby discovery") }
                        }
                    }
                }
                }
                }
                }
            }
            if (index < visiblePeers.lastIndex) HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
        }
    }
    customPausePeer?.let { record ->
        val hours = customPauseHours.toLongOrNull() ?: 0L
        val minutes = customPauseMinutes.toLongOrNull() ?: 0L
        val durationMillis = (hours * 60L + minutes) * 60_000L
        AlertDialog(
            onDismissRequest = { customPausePeer = null },
            title = { Text("Pause connection") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text("Choose when aniCe should reconnect to ${record.peer.displayName}.")
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        OutlinedTextField(
                            value = customPauseHours,
                            onValueChange = { customPauseHours = it.filter(Char::isDigit).take(3) },
                            label = { Text("Hours") },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                            singleLine = true,
                            modifier = Modifier.weight(1f)
                        )
                        OutlinedTextField(
                            value = customPauseMinutes,
                            onValueChange = { customPauseMinutes = it.filter(Char::isDigit).take(2) },
                            label = { Text("Minutes") },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                            singleLine = true,
                            modifier = Modifier.weight(1f)
                        )
                    }
                    Text("Choose from 1 minute to 30 days.", style = MaterialTheme.typography.bodySmall)
                }
            },
            confirmButton = {
                TextButton(
                    enabled = durationMillis in 60_000L..2_592_000_000L,
                    onClick = {
                        nearby.pauseFor(durationMillis)
                        customPausePeer = null
                    }
                ) { Text("Pause") }
            },
            dismissButton = { TextButton(onClick = { customPausePeer = null }) { Text("Cancel") } }
        )
    }
}

@Composable
private fun TransportDetails(name: String, state: ConnectionState, status: String, canConnect: Boolean,
    onConnect: () -> Unit, onDisconnect: () -> Unit, onCancel: () -> Unit, verifying: Boolean = false) {
    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
        Icon(painterResource(if (name == "Bluetooth") R.drawable.ic_bluetooth else R.drawable.ic_wifi), contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(end = 12.dp).size(24.dp))
        Text(name, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
        Text(if (verifying) "Checking connection…" else stateLabel(state), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(end = 10.dp))
        val active = state == ConnectionState.CONNECTING || state == ConnectionState.SECURED
        OutlinedButton(shape = MaterialTheme.shapes.small,
            colors = ButtonDefaults.outlinedButtonColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
            onClick = when (state) {
                ConnectionState.CONNECTING -> onCancel
                ConnectionState.SECURED -> onDisconnect
                else -> onConnect
            },
            enabled = active || canConnect, modifier = Modifier.defaultMinSize(minHeight = 32.dp)
                .semantics { contentDescription = "${when (state) {
                    ConnectionState.CONNECTING -> "Cancel"
                    ConnectionState.SECURED -> "Disconnect"
                    ConnectionState.FAILED -> "Retry"
                    else -> "Connect"
                }} $name" }) {
            Text(when (state) {
                ConnectionState.CONNECTING -> "Cancel"
                ConnectionState.SECURED -> "Disconnect"
                ConnectionState.FAILED -> "Retry"
                else -> "Connect"
            })
        }
    }
    if (status.isNotBlank() && (state != ConnectionState.SECURED || !status.startsWith("Secured")))
        Text(status, style = MaterialTheme.typography.bodySmall,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })

}

@Composable
private fun ConnectionPauseMenu(
    peerName: String,
    paused: Boolean,
    enabled: Boolean,
    expanded: Boolean,
    onOpen: () -> Unit,
    onDismiss: () -> Unit,
    onPause: (Long?) -> Unit,
    onCustomPause: () -> Unit,
    onResume: () -> Unit,
) {
    Box {
        OutlinedButton(
            onClick = if (paused) onResume else onOpen,
            enabled = enabled,
            shape = MaterialTheme.shapes.small,
            colors = ButtonDefaults.outlinedButtonColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp),
            modifier = Modifier.defaultMinSize(minHeight = 32.dp).semantics {
                contentDescription = "${if (paused) "Resume" else "Pause"} automatic connection to $peerName"
            },
        ) {
            Icon(painterResource(if (paused) R.drawable.ic_play_circle else R.drawable.ic_pause_circle),
                contentDescription = null, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(6.dp))
            Text(if (paused) "Resume" else "Pause", style = MaterialTheme.typography.labelMedium)
        }
        DropdownMenu(expanded = !paused && expanded, onDismissRequest = onDismiss) {
            DropdownMenuItem(text = { Text("1 hour") }, onClick = { onPause(3_600_000L) })
            DropdownMenuItem(text = { Text("3 hours") }, onClick = { onPause(10_800_000L) })
            DropdownMenuItem(text = { Text("6 hours") }, onClick = { onPause(21_600_000L) })
            HorizontalDivider()
            DropdownMenuItem(text = { Text("Until I resume") }, onClick = { onPause(null) })
            HorizontalDivider()
            DropdownMenuItem(text = { Text("Custom…") }, onClick = onCustomPause)
        }
    }
}

@Composable
fun DeviceSessionCard(name: String, state: ConnectionState, status: String,
    canConnect: Boolean, onConnect: () -> Unit, onDisconnect: () -> Unit,
    onConnectionDetails: () -> Unit,
    summary: String = stateLabel(state),
    action: String = connectionSummary(state, ConnectionState.DISCONNECTED).action,
    detailsExpanded: Boolean = false, compact: Boolean = false, showDetailsAction: Boolean = true, showConnectionAction: Boolean = true,
    onCancel: () -> Unit = onDisconnect,
    bluetoothConnected: Boolean = false, localNetworkConnected: Boolean = false,
    powerSummary: String? = null,
    connectionOptions: (@Composable () -> Unit)? = null,
    onRename: (() -> Unit)? = null) {
    val statusColor = when (state) {
        ConnectionState.SECURED -> MaterialTheme.colorScheme.onSurfaceVariant
        ConnectionState.FAILED -> MaterialTheme.colorScheme.error
        else -> MaterialTheme.colorScheme.onSurfaceVariant
    }
    if (compact) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(painterResource(R.drawable.ic_laptop), contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(24.dp))
            Column(Modifier.weight(1f).combinedClickable(role = androidx.compose.ui.semantics.Role.Button,
                onClickLabel = "Open devices for $name", onClick = onConnectionDetails,
                onLongClickLabel = "Edit private name for $name", onLongClick = onRename)
                .heightIn(min = 48.dp), verticalArrangement = Arrangement.Center) {
                Text(name, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.titleSmall)
                ConnectionStatusLine(state, summary, bluetoothConnected, localNetworkConnected, statusColor, powerSummary)
            }
            connectionOptions?.invoke()
            Icon(painterResource(R.drawable.ic_chevron_forward), contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(16.dp))
            if (showConnectionAction && action != "Disconnect") {
                OutlinedButton(onClick = when (action) {
                    "Cancel" -> onCancel
                    else -> onConnect
                },
                    enabled = action == "Cancel" || canConnect,
                    shape = MaterialTheme.shapes.small, contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
                    modifier = Modifier.defaultMinSize(minHeight = 32.dp)) { Text(action) }
            }
        }
        if (status.isNotBlank()) Text(status,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            style = MaterialTheme.typography.bodySmall, color = statusColor)
        return
    }
    Column(Modifier.fillMaxWidth().padding(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Icon(painterResource(R.drawable.ic_laptop), contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(24.dp))
            Column(Modifier.weight(1f).combinedClickable(role = androidx.compose.ui.semantics.Role.Button,
                onClickLabel = "Device details for $name", onClick = onConnectionDetails,
                onLongClickLabel = "Edit private name for $name", onLongClick = onRename)
                .heightIn(min = 48.dp), verticalArrangement = Arrangement.spacedBy(4.dp, androidx.compose.ui.Alignment.CenterVertically)) {
                Text(name, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Medium)
                ConnectionStatusLine(state, summary, bluetoothConnected, localNetworkConnected, statusColor, powerSummary)
            }
            connectionOptions?.invoke()
            if (showConnectionAction && action != "Disconnect") OutlinedButton(shape = MaterialTheme.shapes.small,
                colors = ButtonDefaults.outlinedButtonColors(containerColor = MaterialTheme.colorScheme.surfaceVariant), contentPadding = PaddingValues(horizontal = 14.dp, vertical = 2.dp),
                onClick = when (action) {
                    "Cancel" -> onCancel
                    else -> onConnect
                },
                enabled = action == "Cancel" || canConnect,
                modifier = Modifier.defaultMinSize(minHeight = 32.dp)) { Text(action) }
        }
        if (status.isNotBlank()) Text(status,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (state == ConnectionState.CONNECTING) LinearProgressIndicator(Modifier.fillMaxWidth())
        val expandedAngle = if (LocalLayoutDirection.current == LayoutDirection.Ltr) -90f else 90f
        if (showDetailsAction) TextButton(onClick = onConnectionDetails, shape = MaterialTheme.shapes.small,
            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp),
            modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                .semantics { stateDescription = if (detailsExpanded) "Expanded" else "Collapsed" }) {
            Text("Connection details", Modifier.weight(1f))
            Icon(painterResource(R.drawable.ic_back), contentDescription = null,
                modifier = Modifier.size(18.dp).graphicsLayer(rotationZ = if (detailsExpanded) expandedAngle else 180f))
        }
    }
}

@Composable
private fun ConnectionStatusLine(
    state: ConnectionState,
    summary: String,
    bluetoothConnected: Boolean,
    localNetworkConnected: Boolean,
    color: androidx.compose.ui.graphics.Color,
    powerSummary: String? = null,
) {
    Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        val label = if (state == ConnectionState.SECURED) {
            if (summary.startsWith("Paused")) summary else "Connected"
        } else summary
        Text(label, modifier = Modifier.weight(1f, fill = false), style = MaterialTheme.typography.bodySmall, color = color,
            maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
        if (bluetoothConnected) Icon(painterResource(R.drawable.ic_bluetooth), contentDescription = "Bluetooth connected",
            tint = color, modifier = Modifier.size(13.dp))
        if (localNetworkConnected) Icon(painterResource(R.drawable.ic_wifi), contentDescription = "Local network connected",
            tint = color, modifier = Modifier.size(13.dp))
        if (!powerSummary.isNullOrBlank()) {
            Text("·", style = MaterialTheme.typography.bodySmall, color = color.copy(alpha = 0.6f))
            Text(powerSummary, style = MaterialTheme.typography.bodySmall, color = color.copy(alpha = 0.85f),
                maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
        }
    }
}

private fun stateLabel(state: ConnectionState): String = when (state) {
    ConnectionState.DISCONNECTED -> "Disconnected"
    ConnectionState.CONNECTING -> "Connecting"
    ConnectionState.SECURED -> "Connected"
    ConnectionState.FAILED -> "Connection failed"
}

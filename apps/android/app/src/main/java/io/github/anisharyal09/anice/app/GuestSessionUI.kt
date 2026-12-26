// SPDX-License-Identifier: GPL-3.0-or-later
// Presents temporary guest session setup, active guest controls, and dual-target send selection.
package io.github.anisharyal09.anice.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import io.github.anisharyal09.anice.R
import io.github.anisharyal09.anice.features.clipboard.ClipboardActivityView
import io.github.anisharyal09.anice.features.clipboard.ClipboardController
import io.github.anisharyal09.anice.features.pairing.PairingCamera
import io.github.anisharyal09.anice.features.transfer.TransferController
import io.github.anisharyal09.anice.features.transfer.TransferState
import io.github.anisharyal09.anice.features.transfer.TransferView
import io.github.anisharyal09.anice.infrastructure.connections.ConnectionState
import io.github.anisharyal09.anice.infrastructure.connections.GuestLanController
import io.github.anisharyal09.anice.infrastructure.connections.GuestPhase
import io.github.anisharyal09.anice.infrastructure.connections.GuestPinHost
import io.github.anisharyal09.anice.infrastructure.connections.displayName

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun GuestConnectSheet(
    guestLan: GuestLanController,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    var usePin by rememberSaveable { mutableStateOf(false) }
    var scanning by rememberSaveable { mutableStateOf(false) }
    var showUriInput by rememberSaveable { mutableStateOf(false) }
    var cameraError by rememberSaveable { mutableStateOf<String?>(null) }
    var cameraDenied by rememberSaveable { mutableStateOf(false) }
    var manualQr by rememberSaveable { mutableStateOf("") }
    var pinInput by rememberSaveable { mutableStateOf("") }
    var selectedHost by remember { mutableStateOf<GuestPinHost?>(null) }

    val cameraPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) {
            cameraError = null
            cameraDenied = false
            scanning = true
        } else {
            cameraDenied = true
            cameraError = "Camera permission is needed to scan QR codes, or switch to Six-digit code."
        }
    }

    LaunchedEffect(usePin) {
        if (usePin && guestLan.pinCandidates.isEmpty() && guestLan.phase == GuestPhase.IDLE) {
            guestLan.discoverPinHosts()
        }
    }
    LaunchedEffect(guestLan.pinCandidates) {
        val current = selectedHost
        if (current == null || guestLan.pinCandidates.none { it.serviceName == current.serviceName && it.port == current.port }) {
            selectedHost = guestLan.pinCandidates.firstOrNull()
        } else {
            selectedHost = guestLan.pinCandidates.firstOrNull { it.serviceName == current.serviceName && it.port == current.port }
        }
    }
    LaunchedEffect(guestLan.phase) {
        if (guestLan.phase == GuestPhase.CONNECTED) {
            onDismiss()
        }
    }

    fun closeSheet() {
        if (guestLan.phase == GuestPhase.DISCOVERING || guestLan.phase == GuestPhase.AUTHENTICATING || guestLan.phase == GuestPhase.AWAITING_APPROVAL) {
            guestLan.endSession("Guest setup cancelled.")
        }
        onDismiss()
    }

    ModalBottomSheet(
        onDismissRequest = ::closeSheet,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        dragHandle = null,
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .heightIn(max = 680.dp)
                .verticalScroll(rememberScrollState())
                .padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("Temporary Mac", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                IconButton(onClick = ::closeSheet) {
                    Icon(painterResource(R.drawable.ic_close), contentDescription = "Close temporary setup")
                }
            }

            Text(
                "LAN-only · File Transfer and manual Clipboard · In memory only",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )

            val approval = guestLan.pendingApproval
            if (guestLan.phase == GuestPhase.AWAITING_APPROVAL && approval != null) {
                val (peer, ttlMinutes) = approval
                val durationLabel = if (ttlMinutes == 0) "Until ended" else "$ttlMinutes min"
                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Icon(
                            painterResource(R.drawable.ic_laptop),
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.size(24.dp),
                        )
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(peer.displayName, style = MaterialTheme.typography.titleMedium)
                            Text(
                                "Temporary · $durationLabel",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                    SelectionContainer {
                        Text(
                            "Fingerprint: ${peer.fingerprint.chunked(4).joinToString(" ")}",
                            style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        OutlinedButton(
                            onClick = { guestLan.approvePending() },
                            enabled = !guestLan.localApproved,
                            shape = MaterialTheme.shapes.small,
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                            colors = ButtonDefaults.outlinedButtonColors(
                                containerColor = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.35f),
                                contentColor = MaterialTheme.colorScheme.onSurface,
                            ),
                            modifier = Modifier.defaultMinSize(minHeight = 40.dp),
                        ) {
                            Text(if (guestLan.localApproved) "Approved" else "Approve")
                        }
                        OutlinedButton(
                            onClick = { guestLan.declinePending() },
                            shape = MaterialTheme.shapes.small,
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                            modifier = Modifier.defaultMinSize(minHeight = 40.dp),
                        ) {
                            Text("Decline")
                        }
                    }
                    if (guestLan.localApproved) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                            Text(
                                "Waiting for Mac…",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
            } else if (guestLan.phase == GuestPhase.AUTHENTICATING || guestLan.phase == GuestPhase.RECONNECTING) {
                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    LinearProgressIndicator(Modifier.fillMaxWidth())
                    Text(
                        if (guestLan.phase == GuestPhase.RECONNECTING) "Connecting encrypted LAN session…" else guestLan.status,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    OutlinedButton(
                        onClick = { guestLan.endSession("Guest setup cancelled.") },
                        shape = MaterialTheme.shapes.small,
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                        modifier = Modifier.defaultMinSize(minHeight = 40.dp),
                    ) {
                        Text("Cancel")
                    }
                }
            } else {
                Surface(shape = MaterialTheme.shapes.medium, color = MaterialTheme.colorScheme.surfaceVariant) {
                    Row(Modifier.fillMaxWidth().padding(4.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        listOf(false to "QR code", true to "Six-digit code").forEach { (codeMode, label) ->
                            val selected = usePin == codeMode
                            Box(
                                Modifier
                                    .weight(1f)
                                    .clip(MaterialTheme.shapes.small)
                                    .background(if (selected) MaterialTheme.colorScheme.surface else Color.Transparent)
                                    .then(
                                        if (selected) Modifier.border(1.dp, MaterialTheme.colorScheme.outlineVariant, MaterialTheme.shapes.small)
                                        else Modifier
                                    )
                                    .selectable(selected = selected, role = Role.Tab) { usePin = codeMode }
                                    .heightIn(min = 48.dp)
                                    .padding(horizontal = 8.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    label,
                                    color = if (selected) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }
                Text(
                    if (usePin) "Enter the six-digit code shown on your Mac."
                    else "Scan the temporary QR code shown on your Mac.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )

                if (!usePin) {
                    if (scanning) {
                        PairingCamera(
                            onCode = { code ->
                                scanning = false
                                guestLan.joinWithQR(code)
                            },
                            onUnavailable = {
                                scanning = false
                                cameraError = "Camera unavailable. Switch to Six-digit code to connect."
                            },
                        )
                        TextButton(
                            onClick = { scanning = false },
                            shape = MaterialTheme.shapes.small,
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) { Text("Cancel camera") }
                    } else if (!showUriInput) {
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            TextButton(
                                onClick = { showUriInput = true },
                                contentPadding = PaddingValues(horizontal = 4.dp, vertical = 4.dp),
                                modifier = Modifier.heightIn(min = 48.dp),
                            ) { Text("Paste QR link instead") }
                            OutlinedButton(
                                onClick = {
                                    val granted = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
                                    if (granted) scanning = true else cameraPermission.launch(Manifest.permission.CAMERA)
                                },
                                shape = MaterialTheme.shapes.small,
                                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                                colors = ButtonDefaults.outlinedButtonColors(
                                    containerColor = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.35f),
                                    contentColor = MaterialTheme.colorScheme.onSurface,
                                ),
                                modifier = Modifier.defaultMinSize(minHeight = 40.dp),
                            ) { Text("Scan QR code") }
                        }
                    } else {
                        OutlinedTextField(
                            value = manualQr,
                            onValueChange = { manualQr = it },
                            label = { Text("Guest QR link") },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            TextButton(
                                onClick = { showUriInput = false },
                                modifier = Modifier.heightIn(min = 48.dp),
                            ) { Text("Cancel") }
                            OutlinedButton(
                                onClick = { guestLan.joinWithQR(manualQr) },
                                enabled = manualQr.isNotBlank(),
                                shape = MaterialTheme.shapes.small,
                                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                                colors = ButtonDefaults.outlinedButtonColors(
                                    containerColor = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.35f),
                                    contentColor = MaterialTheme.colorScheme.onSurface,
                                ),
                                modifier = Modifier.defaultMinSize(minHeight = 40.dp),
                            ) { Text("Connect") }
                        }
                    }
                    cameraError?.let {
                        Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                    }
                    if (cameraDenied && ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
                        TextButton(
                            onClick = {
                                context.startActivity(
                                    Intent(
                                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                        Uri.fromParts("package", context.packageName, null),
                                    ),
                                )
                            },
                            shape = MaterialTheme.shapes.small,
                            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp),
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) { Text("Camera permission settings") }
                    }
                } else {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text("Nearby Macs", Modifier.weight(1f), style = MaterialTheme.typography.labelMedium)
                        TextButton(
                            onClick = { guestLan.discoverPinHosts() },
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) { Text("Refresh") }
                    }
                    if (guestLan.phase == GuestPhase.DISCOVERING) {
                        LinearProgressIndicator(Modifier.fillMaxWidth())
                    }
                    if (guestLan.pinCandidates.isEmpty()) {
                        Text(
                            "No temporary Mac invitations found on this network yet.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    } else {
                        guestLan.pinCandidates.forEach { host ->
                            val selected = selectedHost?.serviceName == host.serviceName && selectedHost?.port == host.port
                            Row(
                                Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 48.dp)
                                    .clickable { selectedHost = host },
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                RadioButton(selected = selected, onClick = { selectedHost = host })
                                Icon(
                                    painterResource(R.drawable.ic_laptop),
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.size(18.dp),
                                )
                                Text(host.serviceName, style = MaterialTheme.typography.bodyMedium)
                            }
                        }
                    }

                    val codeInteraction = remember { MutableInteractionSource() }
                    val codeFocused by codeInteraction.collectIsFocusedAsState()
                    BasicTextField(
                        value = pinInput,
                        onValueChange = { pinInput = it.filter(Char::isDigit).take(6) },
                        singleLine = true,
                        textStyle = MaterialTheme.typography.headlineSmall.copy(
                            fontFamily = FontFamily.Monospace,
                            letterSpacing = 2.sp,
                            textAlign = TextAlign.Center,
                            color = MaterialTheme.colorScheme.onSurface,
                        ),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                        interactionSource = codeInteraction,
                        cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(48.dp)
                            .border(
                                width = if (codeFocused) 2.dp else 1.dp,
                                color = if (codeFocused) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outlineVariant,
                                shape = MaterialTheme.shapes.small,
                            )
                            .semantics { contentDescription = "Six-digit temporary pairing code" },
                        decorationBox = { innerTextField ->
                            Box(
                                Modifier.fillMaxSize().padding(horizontal = 12.dp, vertical = 4.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                if (pinInput.isEmpty()) {
                                    Text(
                                        "090909",
                                        modifier = Modifier.fillMaxWidth(),
                                        textAlign = TextAlign.Center,
                                        style = MaterialTheme.typography.headlineSmall.copy(
                                            fontFamily = FontFamily.Monospace,
                                            letterSpacing = 2.sp,
                                        ),
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                                innerTextField()
                            }
                        },
                    )

                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        TextButton(
                            onClick = ::closeSheet,
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) { Text("Cancel") }
                        OutlinedButton(
                            onClick = { selectedHost?.let { guestLan.joinWithPin(it, pinInput) } },
                            enabled = selectedHost != null && pinInput.length == 6,
                            shape = MaterialTheme.shapes.small,
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                            colors = ButtonDefaults.outlinedButtonColors(
                                containerColor = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.35f),
                                contentColor = MaterialTheme.colorScheme.onSurface,
                            ),
                            modifier = Modifier.defaultMinSize(minHeight = 40.dp),
                        ) { Text("Connect") }
                    }
                }

                Text(
                    guestLan.status,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
internal fun GuestSessionCard(
    guestLan: GuestLanController,
    guestTransfer: TransferController,
    guestClipboard: ClipboardController,
    onChooseGuestFiles: () -> Unit,
    compact: Boolean = false,
) {
    if (guestLan.phase == GuestPhase.IDLE) return

    var showingTextDialog by remember { mutableStateOf(false) }
    var draftText by remember { mutableStateOf("") }

    val peerName = guestLan.authenticatedPeer?.displayName ?: guestLan.pendingApproval?.first?.displayName ?: "Guest Mac"
    val ttl = guestLan.ephemeralStore.current?.ttlMinutes
    val timeLabel = when {
        guestLan.draining -> "Draining"
        ttl == 0 -> "Until ended"
        guestLan.remainingSeconds != null -> "${maxOf(1, (guestLan.remainingSeconds!! + 59) / 60)}m left"
        else -> "Temporary"
    }
    val stateLabel = when {
        guestLan.draining -> "Expiring"
        guestLan.state == ConnectionState.SECURED -> "Connected"
        guestLan.state == ConnectionState.CONNECTING -> "Connecting"
        guestLan.phase == GuestPhase.RECONNECTING -> "Reconnecting"
        else -> "Disconnected"
    }
    val sendFilesReady = guestTransfer.peerConnected && guestTransfer.peerCompatible &&
        !guestTransfer.preparing && !guestTransfer.isBusy && !guestLan.draining
    val statusColor = MaterialTheme.colorScheme.onSurfaceVariant

    Column(
        Modifier.fillMaxWidth().padding(vertical = if (compact) 0.dp else 8.dp),
        verticalArrangement = Arrangement.spacedBy(if (compact) 6.dp else 8.dp),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 12.dp),
        ) {
            Icon(
                painterResource(R.drawable.ic_laptop),
                contentDescription = null,
                tint = statusColor,
                modifier = Modifier.size(24.dp),
            )
            Column(
                Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically),
            ) {
                Text(
                    peerName,
                    Modifier.semantics { heading() },
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = if (compact) null else FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        stateLabel,
                        style = MaterialTheme.typography.bodySmall,
                        color = statusColor,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (guestLan.state == ConnectionState.SECURED) {
                        Icon(
                            painterResource(R.drawable.ic_wifi),
                            contentDescription = "Local network connected",
                            tint = statusColor,
                            modifier = Modifier.size(13.dp),
                        )
                    }
                    Text(
                        "·",
                        style = MaterialTheme.typography.bodySmall,
                        color = statusColor.copy(alpha = 0.6f),
                    )
                    Text(
                        "Temporary · $timeLabel",
                        style = MaterialTheme.typography.bodySmall,
                        color = statusColor.copy(alpha = 0.85f),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            OutlinedButton(
                onClick = { guestLan.endSession("Ended by user.") },
                shape = MaterialTheme.shapes.small,
                contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
                modifier = Modifier.defaultMinSize(minHeight = 32.dp),
            ) { Text("Disconnect") }
        }

        if (guestLan.state == ConnectionState.SECURED || guestLan.draining) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                OutlinedButton(
                    onClick = onChooseGuestFiles,
                    enabled = sendFilesReady,
                    shape = MaterialTheme.shapes.small,
                    contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
                    modifier = Modifier.defaultMinSize(minHeight = 32.dp),
                ) {
                    Icon(painterResource(R.drawable.ic_file_send), contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Send files")
                }

                OutlinedButton(
                    onClick = {
                        draftText = ""
                        showingTextDialog = true
                    },
                    enabled = !guestLan.draining,
                    shape = MaterialTheme.shapes.small,
                    contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
                    modifier = Modifier.defaultMinSize(minHeight = 32.dp),
                ) {
                    Icon(painterResource(R.drawable.ic_clipboard), contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Send text")
                }
            }
        } else {
            Text(
                guestLan.status,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }

        if (guestTransfer.state !is TransferState.Idle || guestTransfer.preparing) {
            TransferView(guestTransfer, onChooseGuestFiles, overview = true)
        }

        if (guestClipboard.recent != null) {
            ClipboardActivityView(guestClipboard, compact = true, open = {})
        }
        if (guestClipboard.status !in listOf("Ready to share text", "Clipboard received", "Clipboard delivered")) {
            Text(
                guestClipboard.status,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }

        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
    }

    if (showingTextDialog) {
        AlertDialog(
            onDismissRequest = { showingTextDialog = false },
            title = { Text("Send text to $peerName") },
            text = {
                OutlinedTextField(
                    value = draftText,
                    onValueChange = { draftText = it },
                    label = { Text("Text or link") },
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        val value = draftText.trim()
                        if (value.isNotEmpty()) guestClipboard.send(pasted = value)
                        showingTextDialog = false
                    },
                    enabled = draftText.isNotBlank(),
                    modifier = Modifier.heightIn(min = 48.dp),
                ) { Text("Send") }
            },
            dismissButton = {
                TextButton(
                    onClick = { showingTextDialog = false },
                    modifier = Modifier.heightIn(min = 48.dp),
                ) { Text("Cancel") }
            },
        )
    }
}

@Composable
internal fun SendTargetChooserDialog(
    actionTitle: String,
    primaryName: String,
    guestName: String,
    onPrimary: () -> Unit,
    onGuest: () -> Unit,
    onDismiss: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("$actionTitle to which Mac?") },
        text = { Text("Both $primaryName (Primary) and $guestName (Temporary) are connected.") },
        confirmButton = {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                TextButton(onClick = onPrimary, modifier = Modifier.heightIn(min = 48.dp)) {
                    Text("$primaryName (Primary)")
                }
                TextButton(onClick = onGuest, modifier = Modifier.heightIn(min = 48.dp)) {
                    Text("$guestName (Temporary)")
                }
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, modifier = Modifier.heightIn(min = 48.dp)) {
                Text("Cancel")
            }
        },
    )
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Presents temporary guest session setup, active guest controls, and dual-target send selection.
package io.github.anisharyal09.anice.app

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import io.github.anisharyal09.anice.features.clipboard.ClipboardActivityView
import io.github.anisharyal09.anice.features.clipboard.ClipboardController
import io.github.anisharyal09.anice.features.pairing.PairingCamera
import io.github.anisharyal09.anice.features.transfer.TransferController
import io.github.anisharyal09.anice.features.transfer.TransferState
import io.github.anisharyal09.anice.features.transfer.TransferView
import io.github.anisharyal09.anice.infrastructure.connections.ConnectionState
import io.github.anisharyal09.anice.infrastructure.connections.GuestLanController
import io.github.anisharyal09.anice.infrastructure.connections.GuestPhase
import io.github.anisharyal09.anice.infrastructure.connections.displayName
import io.github.anisharyal09.anice.infrastructure.lan.LanEndpoint
import io.github.anisharyal09.anice.ui.AniCeActionButton
import io.github.anisharyal09.anice.ui.AniCeSegmentedControl

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun GuestConnectSheet(
    guestLan: GuestLanController,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    var usePin by rememberSaveable { mutableStateOf(false) }
    var scanning by rememberSaveable { mutableStateOf(false) }
    var cameraError by rememberSaveable { mutableStateOf<String?>(null) }
    var manualQr by rememberSaveable { mutableStateOf("") }
    var pinInput by rememberSaveable { mutableStateOf("") }
    var selectedEndpoint by remember { mutableStateOf<LanEndpoint?>(null) }

    val cameraPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) {
            cameraError = null
            scanning = true
        } else {
            cameraError = "Camera permission is needed to scan QR codes, or paste the guest QR link below."
        }
    }

    LaunchedEffect(usePin) {
        if (usePin && guestLan.phase == GuestPhase.IDLE) {
            guestLan.discoverPinHosts()
        }
    }
    LaunchedEffect(guestLan.pinCandidates) {
        if (selectedEndpoint == null || guestLan.pinCandidates.none { it.serviceName == selectedEndpoint?.serviceName }) {
            selectedEndpoint = guestLan.pinCandidates.firstOrNull()
        }
    }
    LaunchedEffect(guestLan.phase) {
        if (guestLan.phase == GuestPhase.CONNECTED) {
            onDismiss()
        }
    }

    ModalBottomSheet(
        onDismissRequest = {
            if (guestLan.phase == GuestPhase.DISCOVERING || guestLan.phase == GuestPhase.AUTHENTICATING || guestLan.phase == GuestPhase.AWAITING_APPROVAL) {
                guestLan.endSession("Guest setup cancelled.")
            }
            onDismiss()
        },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("Connect temporary Mac", Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
                TextButton(
                    onClick = {
                        if (guestLan.phase == GuestPhase.DISCOVERING || guestLan.phase == GuestPhase.AUTHENTICATING || guestLan.phase == GuestPhase.AWAITING_APPROVAL) {
                            guestLan.endSession("Guest setup cancelled.")
                        }
                        onDismiss()
                    },
                    modifier = Modifier.heightIn(min = 48.dp),
                ) { Text("Close") }
            }

            Text(
                "Guest sessions are LAN-only and limited to File Transfer and manual Clipboard sharing. Trust stays in memory only.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )

            val approval = guestLan.pendingApproval
            if (guestLan.phase == GuestPhase.AWAITING_APPROVAL && approval != null) {
                val (peer, ttlMinutes) = approval
                val durationLabel = if (ttlMinutes == 0) "Until ended" else "$ttlMinutes min"
                Surface(
                    shape = MaterialTheme.shapes.medium,
                    color = MaterialTheme.colorScheme.surfaceContainer,
                ) {
                    Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("Approve temporary Mac?", style = MaterialTheme.typography.titleSmall)
                        Text("${peer.displayName} · $durationLabel", style = MaterialTheme.typography.bodyMedium)
                        Text(
                            "Fingerprint: ${peer.fingerprint.take(16)}…",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            AniCeActionButton(onClick = { guestLan.approvePending() }, prominent = true) {
                                Text("Approve")
                            }
                            AniCeActionButton(onClick = { guestLan.declinePending() }) {
                                Text("Decline")
                            }
                        }
                    }
                }
            } else {
                AniCeSegmentedControl(
                    options = listOf(false to "QR code", true to "6-digit PIN"),
                    selected = usePin,
                    onSelected = { usePin = it },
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
                                cameraError = "Camera unavailable. Paste the guest QR link below."
                            },
                        )
                        AniCeActionButton(onClick = { scanning = false }) { Text("Stop camera") }
                    } else {
                        AniCeActionButton(
                            onClick = {
                                val granted = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
                                if (granted) scanning = true else cameraPermission.launch(Manifest.permission.CAMERA)
                            },
                            prominent = true,
                        ) { Text("Scan guest QR") }
                    }
                    cameraError?.let {
                        Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                    }
                    OutlinedTextField(
                        value = manualQr,
                        onValueChange = { manualQr = it },
                        label = { Text("Or paste guest QR URI") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    AniCeActionButton(
                        onClick = { guestLan.joinWithQR(manualQr) },
                        enabled = manualQr.isNotBlank(),
                    ) { Text("Join with URI") }
                } else {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text("Nearby guest Macs", Modifier.weight(1f), style = MaterialTheme.typography.labelMedium)
                        TextButton(
                            onClick = { guestLan.discoverPinHosts() },
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) { Text("Refresh") }
                    }
                    if (guestLan.pinCandidates.isEmpty()) {
                        Text(
                            "No temporary Mac invitations found on this network yet.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    } else {
                        guestLan.pinCandidates.forEach { endpoint ->
                            val selected = selectedEndpoint?.serviceName == endpoint.serviceName
                            Row(
                                Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 48.dp)
                                    .clickable { selectedEndpoint = endpoint },
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                RadioButton(selected = selected, onClick = { selectedEndpoint = endpoint })
                                Text(endpoint.serviceName ?: endpoint.address.hostAddress ?: "Mac", style = MaterialTheme.typography.bodyMedium)
                            }
                        }
                    }
                    OutlinedTextField(
                        value = pinInput,
                        onValueChange = { pinInput = it.filter(Char::isDigit).take(6) },
                        label = { Text("6-digit PIN") },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    AniCeActionButton(
                        onClick = {
                            selectedEndpoint?.let { guestLan.joinWithPin(it, pinInput) }
                        },
                        enabled = selectedEndpoint != null && pinInput.length == 6,
                        prominent = true,
                    ) { Text("Connect with PIN") }
                }
            }

            Text(
                guestLan.status,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(12.dp))
        }
    }
}

@Composable
internal fun GuestSessionCard(
    guestLan: GuestLanController,
    guestTransfer: TransferController,
    guestClipboard: ClipboardController,
    onChooseGuestFiles: () -> Unit,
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

    Surface(
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surfaceContainer,
    ) {
        Column(
            Modifier.fillMaxWidth().padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "$peerName · Temporary · $timeLabel",
                    Modifier.weight(1f),
                    style = MaterialTheme.typography.titleSmall,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    guestLan.state.name.lowercase().replaceFirstChar { it.uppercase() },
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            if (guestLan.state == ConnectionState.SECURED || guestLan.draining) {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    AniCeActionButton(
                        onClick = onChooseGuestFiles,
                        enabled = guestTransfer.peerConnected && guestTransfer.peerCompatible && !guestTransfer.preparing && !guestTransfer.isBusy && !guestLan.draining,
                    ) { Text("Send files") }

                    AniCeActionButton(
                        onClick = {
                            draftText = ""
                            showingTextDialog = true
                        },
                        enabled = !guestLan.draining,
                    ) { Text("Send text") }

                    AniCeActionButton(onClick = { guestLan.endSession("Ended by user.") }) {
                        Text("Disconnect")
                    }
                }
            } else {
                Text(guestLan.status, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (guestLan.phase == GuestPhase.RECONNECTING) {
                        AniCeActionButton(onClick = { guestLan.reconnect() }, prominent = true) {
                            Text("Reconnect")
                        }
                    }
                    AniCeActionButton(onClick = { guestLan.endSession("Ended by user.") }) {
                        Text("Disconnect")
                    }
                }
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
        }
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
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextButton(onClick = onPrimary, modifier = Modifier.heightIn(min = 48.dp)) {
                        Text("$primaryName (Primary)")
                    }
                    TextButton(onClick = onGuest, modifier = Modifier.heightIn(min = 48.dp)) {
                        Text("$guestName (Temporary)")
                    }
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

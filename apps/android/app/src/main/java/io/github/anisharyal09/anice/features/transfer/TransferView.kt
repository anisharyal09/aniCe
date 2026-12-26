// SPDX-License-Identifier: GPL-3.0-or-later
// Presents local file transfer controls, incoming batch approval and progress in the Android feature workspace.
package io.github.anisharyal09.anice.features.transfer
import io.github.anisharyal09.anice.infrastructure.connections.displayName

import android.text.format.Formatter
import android.content.ContentResolver
import android.content.ActivityNotFoundException
import android.provider.OpenableColumns
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.res.painterResource
import io.github.anisharyal09.anice.R
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStoreOwner
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import io.github.anisharyal09.anice.features.session.ConnectionState
import io.github.anisharyal09.anice.features.session.SessionViewModel
import io.github.anisharyal09.anice.features.session.canConnectToPeer
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.pairing.PeerTrustRecord
import io.github.anisharyal09.anice.ui.ExpandableHelpNote

internal data class TransferReviewFile(val uri: Uri, val name: String, val size: Long?)

@Stable
internal class TransferSendReview(private val controller: TransferController) : ViewModel() {
    private var files by mutableStateOf<List<TransferReviewFile>>(emptyList())
        private set
    internal var resolving by mutableStateOf(false)
        private set
    internal var tooManyFiles by mutableStateOf(false)
        private set
    private var visible by mutableStateOf(false)
        private set
    private var reviewedPeer by mutableStateOf<DeviceIdentity?>(null)
        private set
    private var launchPicker: (() -> Unit)? = null
    private var picking = false
    private var metadata: Job? = null
    private var selectionRevision = 0L

    private fun currentPeer(): DeviceIdentity? = controller.activeChannel?.descriptor?.peer

    private fun sameRecipient(target: DeviceIdentity?, peer: DeviceIdentity?): Boolean =
        target != null && peer != null && target.deviceId == peer.deviceId &&
            target.fingerprint == peer.fingerprint && target.publicKey == peer.publicKey

    fun installPicker(action: (() -> Unit)?) { launchPicker = action }

    fun chooseFiles() = beginSelection(currentPeer())

    private fun beginSelection(peer: DeviceIdentity?) {
        val picker = launchPicker ?: return
        if (picking || peer == null) return
        dismiss()
        reviewedPeer = peer
        picking = true
        // The selected peer stays bound to the review across the native picker and activity recreation.
        controller.beginPicker()
        picker()
    }

    fun pickerUnavailable() {
        picking = false
        controller.endPicker()
        dismiss()
    }

    internal fun selectionReturned(fileCount: Int): Long? {
        if (!picking) return null
        picking = false
        controller.endPickerAfterReturn()
        if (fileCount == 0) { dismiss(); return null }
        selectionRevision++
        visible = true
        tooManyFiles = fileCount > 128
        resolving = !tooManyFiles
        return selectionRevision.takeUnless { tooManyFiles }
    }

    fun readSelection(uris: List<Uri>, resolver: ContentResolver) {
        val revision = selectionReturned(uris.size) ?: return
        metadata = viewModelScope.launch {
            val selection = withContext(Dispatchers.IO) {
                uris.map { uri -> ensureActive(); reviewFile(resolver, uri) }
            }
            resolved(selection, revision)
        }
    }

    internal fun resolved(selection: List<TransferReviewFile>, revision: Long) {
        // Ignore metadata returned for a dismissed or replaced picker selection.
        if (revision != selectionRevision || !visible || !resolving) return
        files = selection
        resolving = false
    }

    private fun retargetToCurrentPeer() { reviewedPeer = currentPeer() }

    private fun sendReviewedFiles() {
        val target = reviewedPeer ?: return
        if (!sameRecipient(target, currentPeer())) return
        if (controller.isBusy || !controller.peerConnected || !controller.peerCompatible || files.size !in 1..128) return
        controller.sendUris(files.map { it.uri }, target.deviceId, target.fingerprint)
        dismiss()
    }

    fun dismiss() {
        selectionRevision++
        metadata?.cancel()
        metadata = null
        files = emptyList()
        resolving = false
        tooManyFiles = false
        visible = false
        reviewedPeer = null
    }

    override fun onCleared() {
        if (picking) controller.endPicker()
    }

    @Composable
    fun ReviewDialog(session: SessionViewModel?, peers: List<PeerTrustRecord>) {
        val permissions = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            session?.permissionReturned()
        }
        if (!visible) return
        val activePeer = currentPeer()
        val target = reviewedPeer
        val matches = sameRecipient(target, activePeer)
        val trusted = peers.any { it.active && sameRecipient(target, it.peer) }
        val identityReady = controller.peerConnected && controller.peerCompatible && activePeer != null
        val bleSelected = sameRecipient(target, session?.selected)
        val lanSelected = sameRecipient(target, session?.lan?.selected)
        val bleState = session?.state ?: ConnectionState.DISCONNECTED
        val lanState = session?.lan?.state ?: ConnectionState.DISCONNECTED
        val routeAvailable = canConnectToPeer(bleState, lanState, bleSelected, lanSelected)
        val connecting = (bleSelected && bleState == ConnectionState.CONNECTING) ||
            (lanSelected && lanState == ConnectionState.CONNECTING)
        val failure = when {
            bleSelected && bleState == ConnectionState.FAILED -> session?.status
            lanSelected && lanState == ConnectionState.FAILED -> session?.lan?.status
            else -> null
        }?.takeIf { it.isNotBlank() }
        val canReconnect = trusted && routeAvailable && !connecting
        val totalSize = remember(files) {
            runCatching {
                files.fold<TransferReviewFile, Long?>(0L) { total, file ->
                    if (total != null && file.size != null) Math.addExact(total, file.size) else null
                }
            }.getOrNull()
        }
        AlertDialog(
            onDismissRequest = ::dismiss,
            properties = DialogProperties(usePlatformDefaultWidth = true),
            title = { Text("Review files") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(target?.let { "To ${it.displayName}" } ?: "No connected device was selected.")
                    if (files.isNotEmpty()) {
                        Text(
                            "${files.size} file${if (files.size == 1) "" else "s"}" +
                                (totalSize?.let { " · ${Formatter.formatFileSize(LocalContext.current, it)}" } ?: ""),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        files.take(5).forEach { file ->
                            Text(file.name, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        if (files.size > 5) Text("+ ${files.size - 5} more", style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    if (resolving) LinearProgressIndicator(Modifier.fillMaxWidth())
                    val feedback = when {
                        tooManyFiles -> "Choose no more than 128 files."
                        resolving -> null
                        controller.isBusy -> "A transfer is already in progress. Wait for it to finish."
                        !controller.peerConnected -> when {
                            target == null -> "Connect to your Mac before choosing files."
                            session == null -> "Reconnect to the temporary Mac before sending."
                            !trusted -> "This Mac is no longer trusted. Pair it again to send files."
                            !routeAvailable -> "Disconnect your current Mac before reconnecting to this one."
                            connecting -> "Reconnecting to ${target.displayName}…"
                            else -> failure ?: "Reconnect to the reviewed device before sending."
                        }
                        !identityReady -> "File transfer is not ready on the current connection."
                        !matches -> "The connection changed. Review the current device before sending."
                        else -> null
                    }
                    feedback?.let { Text(it, style = MaterialTheme.typography.bodySmall,
                        color = if (tooManyFiles || it == failure) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant) }
                }
            },
            confirmButton = {
                when {
                    tooManyFiles -> TransferActionButton(onClick = { beginSelection(target) }, prominent = true) { Text("Choose fewer files") }
                    resolving || files.isEmpty() || controller.isBusy -> Unit
                    !controller.peerConnected && canReconnect && session != null && target != null ->
                        TransferActionButton(
                            onClick = {
                                if (!controller.peerConnected) {
                                    session.connectDevice(target)
                                    val missing = session.missingPermissions()
                                    if (missing.isNotEmpty()) permissions.launch(missing)
                                }
                            },
                            prominent = true,
                        ) { Text("Reconnect") }
                    !identityReady -> Unit
                    !matches -> TransferActionButton(onClick = ::retargetToCurrentPeer, prominent = true) { Text("Review current device") }
                    else -> TransferActionButton(onClick = ::sendReviewedFiles, prominent = true) { Text("Send files") }
                }
            },
            dismissButton = { TextButton(onClick = ::dismiss) { Text("Cancel") } }
        )
    }
}

@Composable
private fun TransferOfferFileList(batch: TransferBatch) {
    var expanded by remember(batch.id) { mutableStateOf(false) }
    val ordered = remember(batch.id, batch.files) {
        batch.files.filter { requiresManualTransferConfirmation(it.name) } +
            batch.files.filterNot { requiresManualTransferConfirmation(it.name) }
    }
    val visible = if (expanded) ordered else ordered.take(4)
    Column(
        Modifier
            .fillMaxWidth()
            .background(
                MaterialTheme.colorScheme.surface,
                shape = MaterialTheme.shapes.extraSmall
            )
            .padding(8.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Column(
            modifier = if (expanded && ordered.size > 6) {
                Modifier.fillMaxWidth().heightIn(max = 180.dp).verticalScroll(rememberScrollState())
            } else {
                Modifier.fillMaxWidth()
            },
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            visible.forEach { f ->
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        f.name,
                        style = MaterialTheme.typography.bodySmall,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    if (requiresManualTransferConfirmation(f.name)) {
                        Spacer(Modifier.width(6.dp))
                        Text(
                            "Review",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.error,
                        )
                    }
                }
            }
        }
        if (ordered.size > 4) {
            TextButton(
                onClick = { expanded = !expanded },
                contentPadding = PaddingValues(horizontal = 4.dp, vertical = 0.dp),
                modifier = Modifier.heightIn(min = 32.dp),
            ) {
                Text(
                    if (expanded) "Show fewer" else "Show all ${ordered.size} files",
                    style = MaterialTheme.typography.labelSmall,
                )
            }
        }
    }
}

@Composable
internal fun rememberSendFilesAction(
    controller: TransferController,
    key: String = "primary",
): TransferSendReview {
    val context = LocalContext.current
    val activity = requireNotNull(LocalActivity.current) as ViewModelStoreOwner
    val review = remember(activity, controller, key) {
        val factory = viewModelFactory { initializer { TransferSendReview(controller) } }
        ViewModelProvider(activity, factory)[key, TransferSendReview::class.java]
    }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        review.readSelection(uris, context.applicationContext.contentResolver)
    }
    DisposableEffect(context, review, launcher) {
        review.installPicker {
            try {
                launcher.launch(arrayOf("*/*"))
            } catch (_: ActivityNotFoundException) {
                review.pickerUnavailable()
                Toast.makeText(context, "No file picker is available.", Toast.LENGTH_SHORT).show()
            }
        }
        onDispose { review.installPicker(null) }
    }
    return review
}

private fun reviewFile(resolver: ContentResolver, uri: Uri): TransferReviewFile {
    var name = uri.lastPathSegment ?: "File"
    var size: Long? = null
    try {
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (nameIndex >= 0) name = cursor.getString(nameIndex)?.takeIf(String::isNotEmpty) ?: name
                if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) size = cursor.getLong(sizeIndex).takeIf { it >= 0 }
            }
        }
    } catch (_: RuntimeException) {
        // Metadata is optional; transfer preparation still validates file access before sending.
    }
    return TransferReviewFile(uri, name, size)
}

internal object TransferApprovalInfo {
    const val title = "Files that need approval"
    const val summary = "If any file has one of these extensions, the recipient must approve the whole batch, even with auto-receive on."
    val details = MANUAL_CONFIRMATION_EXTENSIONS.sorted().joinToString(", ") { ".$it" } +
        "\n\naniCe checks filenames only. It doesn’t inspect file contents or look inside archives."
}

@Composable
fun TransferView(
    controller: TransferController,
    onChooseFiles: () -> Unit,
    peers: List<PeerTrustRecord> = emptyList(),
    open: (() -> Unit)? = null,
    overview: Boolean = false,
) {
    val context = LocalContext.current

    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    var notificationsAllowed by remember(context) { mutableStateOf(transferNotificationsAllowed(context)) }
    var notificationRefused by rememberSaveable { mutableStateOf(false) }
    val notificationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        notificationRefused = !granted
        notificationsAllowed = transferNotificationsAllowed(context)
    }
    DisposableEffect(lifecycle, context) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_RESUME) {
                notificationsAllowed = transferNotificationsAllowed(context)
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RectangleShape,
        color = Color.Transparent
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = if (overview) 0.dp else 4.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (overview) {
                Row(
                    Modifier.fillMaxWidth().then(if (open != null) Modifier.clickable(onClickLabel = "Open file transfer", onClick = open).heightIn(min = 48.dp) else Modifier),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("File transfer", style = MaterialTheme.typography.titleSmall)
                    if (open != null) {
                        Spacer(Modifier.width(6.dp))
                        Icon(painterResource(R.drawable.ic_chevron_forward), contentDescription = null, modifier = Modifier.size(18.dp))
                    }
                }
            }
            if (controller.isBusy && controller.usingBluetooth && controller.state !is TransferState.IncomingOffer) {
                TransferRouteNotice(controller)
            }

            if (!overview && android.os.Build.VERSION.SDK_INT >= 33 && !notificationsAllowed) {
                TextButton(
                    onClick = {
                        if (notificationRefused) {
                            context.startActivity(
                                android.content.Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                    .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, context.packageName)
                            )
                        } else {
                            notificationPermission.launch(android.Manifest.permission.POST_NOTIFICATIONS)
                        }
                    },
                    contentPadding = PaddingValues(horizontal = 0.dp, vertical = 2.dp),
                    modifier = Modifier.defaultMinSize(minHeight = 32.dp)
                ) {
                    Text(if (notificationRefused) "Notification settings" else "Show transfer notifications")
                }
            }
            if (controller.preparing) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Preparing files…", style = MaterialTheme.typography.bodySmall)
                    TransferActionButton(
                        onClick = { controller.cancelTransfer() },
                    ) { Text("Cancel") }
                }
            }
            when (val current = controller.state) {
                is TransferState.Idle -> {
                    controller.activeChannel?.let { channel ->
                        Text(
                            if (channel.descriptor.transport == "lan") "Using local network" else "Using Bluetooth",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    if (!controller.peerConnected) {
                        Text(
                            "Connect your Mac to send files.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    } else if (!controller.peerCompatible) {
                        Text(
                            "File transfer is unavailable on this device.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    if (overview) {
                        TransferActionButton(
                            enabled = controller.peerConnected && controller.peerCompatible && !controller.preparing && controller.state is TransferState.Idle,
                            onClick = onChooseFiles,
                        ) {
                            Icon(painterResource(R.drawable.ic_file_send), contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp))
                            Text("Send files…")
                        }
                    } else {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                Text("Send files", style = MaterialTheme.typography.titleSmall)
                                Text(
                                    if (controller.peerConnected) "To ${controller.activeChannel?.descriptor?.peer?.displayName ?: "your Mac"}"
                                    else "Connect your Mac to send files.",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            TransferActionButton(
                                enabled = controller.peerConnected && controller.peerCompatible && !controller.preparing && controller.state is TransferState.Idle,
                                onClick = onChooseFiles,
                            ) {
                                Text("Choose files")
                            }
                        }
                        if (controller.peerConnected) {
                            Text(
                                "Tip: Share files directly to Mac from Gallery or Files without opening aniCe.",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }

                    }
                }
                is TransferState.Connecting -> {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(20.dp),
                            strokeWidth = 2.dp
                        )
                        Text(
                            if (controller.awaitingLan) "Connecting to ${current.peerName} over local network…"
                            else "Checking file-transfer support on ${current.peerName}…",
                            style = MaterialTheme.typography.bodyMedium
                        )
                    }
                    Text(
                        if (controller.awaitingLan) "Files will send automatically once connected."
                        else "Files will send once this device confirms support.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    TransferActionButton(
                        onClick = { controller.cancelTransfer(local = true) },
                    ) {
                        Text("Cancel")
                    }
                }
                is TransferState.WaitingForPeerApproval -> {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(20.dp),
                            strokeWidth = 2.dp
                        )
                        Text(
                            "Waiting for ${current.batch.peerName} to accept…",
                            style = MaterialTheme.typography.bodyMedium
                        )
                    }
                    Text(
                        "${current.batch.files.size} file${if (current.batch.files.size == 1) "" else "s"} · ${Formatter.formatFileSize(context, current.batch.totalBytes)}",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    TransferActionButton(
                        onClick = { controller.cancelTransfer(local = true) },
                    ) {
                        Text("Cancel")
                    }
                }
                is TransferState.IncomingOffer -> {
                    val destination = rememberReceiveDestinationSummary(controller)
                    Text(
                        "Incoming files from ${current.batch.peerName}",
                        style = MaterialTheme.typography.bodyMedium
                    )
                    Text(
                        if (current.batch.requiresManualConfirmation())
                            "Includes executable, installer, script, or configuration files — review before accepting."
                        else
                            "Review the file list and save location before accepting.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Text(
                        "${current.batch.files.size} file${if (current.batch.files.size == 1) "" else "s"} · ${Formatter.formatFileSize(context, current.batch.totalBytes)}",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    TransferOfferFileList(current.batch)
                    Text(
                        "Save to $destination.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        TransferActionButton(
                            onClick = controller::acceptIncomingOffer,
                            enabled = !controller.destinationPreparing,
                            prominent = true,
                            modifier = Modifier.weight(1f)
                        ) {
                            if (controller.destinationPreparing) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(18.dp),
                                    color = MaterialTheme.colorScheme.onPrimary,
                                    strokeWidth = 2.dp
                                )
                            } else {
                                Icon(painterResource(R.drawable.ic_check), contentDescription = null, modifier = Modifier.size(18.dp))
                            }
                            Spacer(Modifier.width(8.dp))
                            Text(if (controller.destinationPreparing) "Preparing…" else "Accept")
                        }
                        TransferActionButton(
                            onClick = { controller.rejectIncomingOffer(reason = 0L) },
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(painterResource(R.drawable.ic_close), contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp))
                            Text("Decline")
                        }
                    }
                    if (overview) {
                        controller.destinationMessage?.let { message ->
                            Text(
                                message,
                                style = MaterialTheme.typography.bodySmall,
                                color = if (message.startsWith("Cannot") || message.contains("expired") || message.contains("unavailable"))
                                    MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
                is TransferState.Transferring -> {
                    val activity = if (controller.receiving) "Receiving" else "Sending"
                    val target = if (controller.receiving) "from" else "to"
                    // A received file is hashed and published after its final chunk, so the bar sits at
                    // 100% with no rate while nothing is being transferred. Say so instead of stalling.
                    val saving = controller.finalizing && current.fileBytes >= current.fileSize
                    val hasTotal = current.batch.totalBytes > 0
                    val fraction = if (hasTotal)
                        (current.totalBytes.toFloat() / current.batch.totalBytes.toFloat()).coerceIn(0f, 1f)
                    else 0f
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            "$activity ${current.fileName} $target ${current.batch.peerName}",
                            style = MaterialTheme.typography.bodyMedium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false)
                        )
                        Text(
                            "${current.fileIndex} of ${current.batch.files.size}",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    controller.activeChannel?.let { channel ->
                        Text(
                            if (channel.descriptor.transport == "lan") "Using local network" else "Using Bluetooth",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    when {
                        saving -> LinearProgressIndicator(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(6.dp)
                                .semantics { contentDescription = "Verifying and saving ${current.fileName}" }
                        )
                        // An empty batch has no proportion to report; an invented 0% would read as a stall.
                        !hasTotal -> LinearProgressIndicator(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(6.dp)
                                .semantics { contentDescription = "$activity ${current.fileName}" }
                        )
                        else -> LinearProgressIndicator(
                            progress = { fraction },
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(6.dp)
                                .semantics { contentDescription = "$activity ${current.fileName}, ${(fraction * 100).toInt()} percent" }
                        )
                    }
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            if (hasTotal)
                                "${Formatter.formatFileSize(context, current.totalBytes)} of ${Formatter.formatFileSize(context, current.batch.totalBytes)}"
                            else "${Formatter.formatFileSize(context, current.totalBytes)} transferred",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        // No rate is not a rate of zero: the rolling window reports nothing until it has
                        // two observations and decays on a stall. Hold the cell and mark it unavailable.
                        Text(
                            if (current.speedBps > 0) "${Formatter.formatFileSize(context, current.speedBps.toLong())}/s" else "—",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    TransferActionButton(
                        onClick = { controller.cancelTransfer(local = true) },
                    ) {
                        Text("Cancel")
                    }
                }
                is TransferState.Paused -> {
                    val activity = if (controller.receiving) "Receiving" else "Sending"
                    val target = if (controller.receiving) "from" else "to"
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            "$activity ${current.fileName} $target ${current.batch.peerName}",
                            style = MaterialTheme.typography.bodyMedium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false)
                        )
                        Text(
                            "${current.fileIndex} of ${current.batch.files.size}",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    Text(
                        "Paused: ${current.reason}. Progress is kept.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    val hasTotal = current.batch.totalBytes > 0
                    val fraction = if (hasTotal)
                        (current.totalBytes.toFloat() / current.batch.totalBytes.toFloat()).coerceIn(0f, 1f)
                    else 0f
                    if (hasTotal) {
                        LinearProgressIndicator(
                            progress = { fraction },
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(6.dp)
                                .semantics { contentDescription = "$activity ${current.fileName} paused, ${(fraction * 100).toInt()} percent" }
                        )
                    } else {
                        LinearProgressIndicator(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(6.dp)
                                .semantics { contentDescription = "$activity ${current.fileName} paused" }
                        )
                    }
                    FlowRow(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Text(
                            if (hasTotal)
                                "${Formatter.formatFileSize(context, current.totalBytes)} of ${Formatter.formatFileSize(context, current.batch.totalBytes)}"
                            else "${Formatter.formatFileSize(context, current.totalBytes)} transferred",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        Text(
                            when {
                                current.canResumeOverBle -> "Waiting, or continue over Bluetooth"
                                controller.receiving -> "Waiting for the connection"
                                else -> "Will resume automatically"
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        if (current.canResumeOverBle) {
                            TransferActionButton(
                                onClick = { controller.resumeOverBluetooth() },
                                prominent = true,
                            ) {
                                Text("Continue over Bluetooth")
                            }
                        }
                        TransferActionButton(
                            onClick = { controller.cancelTransfer(local = true) },
                        ) {
                            Text("Cancel transfer")
                        }
                    }
                }
                is TransferState.Completed -> {
                    val destination = rememberReceiveDestinationSummary(controller)
                    val files = "${current.fileCount} file${if (current.fileCount == 1) "" else "s"} (${Formatter.formatFileSize(context, current.totalBytes)})"
                    Text(
                        if (controller.receiving) "Files received" else "Files sent",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.primary
                    )
                    Text(
                        if (controller.receiving) "$files saved to $destination."
                        else "$files sent to your Mac.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    TransferResultActions(controller, onChooseFiles, dismissLabel = "Done")
                }
                is TransferState.Rejected -> {
                    Text(
                        "Transfer declined by your Mac.",
                        style = MaterialTheme.typography.bodyMedium
                    )
                    TransferResultActions(controller, onChooseFiles)
                }
                is TransferState.Failed -> {
                    Text(
                        "Transfer failed: ${current.reason}",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.error
                    )
                    TransferResultActions(controller, onChooseFiles)
                }
                is TransferState.Cancelled -> {
                    Text(
                        "Transfer cancelled.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    TransferResultActions(controller, onChooseFiles)
                }
            }
            if (!overview) {
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                var approvalInfoExpanded by rememberSaveable { mutableStateOf(false) }
                ExpandableHelpNote(
                    title = TransferApprovalInfo.title,
                    summary = "When the recipient must review a transfer.",
                    body = TransferApprovalInfo.summary + "\n\n" + TransferApprovalInfo.details,
                    iconRes = R.drawable.ic_about,
                    expanded = approvalInfoExpanded,
                    highlighted = false,
                    onToggle = { approvalInfoExpanded = !approvalInfoExpanded },
                )
                TransferAutoReceiveSettings(
                    controller.autoReceivePreferences,
                    peers,
                    compact = true,
                    modifier = Modifier.padding(top = 2.dp),
                )
                TransferReceiveDestinationSettings(controller)
                controller.destinationMessage?.let { message ->
                    Text(message, style = MaterialTheme.typography.bodySmall,
                        color = if (message.startsWith("Cannot") || message.contains("expired") || message.contains("unavailable"))
                            MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
                }
                if (controller.destinationPreparing && controller.destinationMessage == null) {
                    Text("Preparing receive folder…", style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

@Composable
private fun TransferResultActions(controller: TransferController, onChooseFiles: () -> Unit, dismissLabel: String = "Dismiss") {
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        TransferActionButton(
            onClick = onChooseFiles,
            enabled = controller.peerConnected && controller.peerCompatible && !controller.preparing && !controller.isBusy,
        ) {
            Icon(painterResource(R.drawable.ic_file_send), contentDescription = null, modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(8.dp))
            Text("Send files…")
        }
        TransferActionButton(onClick = controller::dismiss) { Text(dismissLabel) }
    }
}

@Composable
internal fun TransferRouteNotice(controller: TransferController) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(controller.routeNotice ?: "Using Bluetooth, which is slower. Connect LAN for faster transfer.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        TransferActionButton(onClick = controller::connectLanForTransfer) {
            Text("Connect LAN for speed")
        }
    }
}

internal fun transferNotificationsAllowed(context: android.content.Context): Boolean =
    android.os.Build.VERSION.SDK_INT < 33 ||
        androidx.core.app.NotificationManagerCompat.from(context).areNotificationsEnabled()

@Composable
internal fun TransferNotificationPermissionSettings(
    allowed: Boolean,
    showGranted: Boolean,
    onPermissionsChanged: () -> Unit = {},
) {
    if (android.os.Build.VERSION.SDK_INT < 33) return
    val context = LocalContext.current
    val changed by rememberUpdatedState(onPermissionsChanged)
    var refused by rememberSaveable { mutableStateOf(false) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        refused = !granted
        changed()
    }
    io.github.anisharyal09.anice.ui.PermissionStatusRow(
        "Transfer notifications",
        allowed,
        "Show active transfer progress and background received-file alerts.",
        showGranted,
    ) {
        OutlinedButton(
            onClick = {
                if (refused) {
                    context.startActivity(
                        android.content.Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, context.packageName)
                    )
                } else {
                    permission.launch(android.Manifest.permission.POST_NOTIFICATIONS)
                }
            },
            shape = MaterialTheme.shapes.small,
            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
            modifier = Modifier.defaultMinSize(minHeight = 32.dp),
        ) { Text(if (refused) "Notification settings" else "Allow transfer notifications") }
    }
}

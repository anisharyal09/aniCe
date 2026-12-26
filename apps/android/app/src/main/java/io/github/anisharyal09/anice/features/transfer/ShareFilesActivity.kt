// SPDX-License-Identifier: GPL-3.0-or-later
// Keeps launch-scoped file access alive while the existing sender owns the shared batch.
package io.github.anisharyal09.anice.features.transfer

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.text.format.Formatter
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextOverflow
import io.github.anisharyal09.anice.AniCeApplication
import io.github.anisharyal09.anice.MainActivity
import io.github.anisharyal09.anice.R
import io.github.anisharyal09.anice.infrastructure.connections.displayName
import io.github.anisharyal09.anice.ui.theme.AniCeTheme
import java.util.UUID

internal fun isFileShare(intent: Intent): Boolean = try {
    when (intent.action) {
        Intent.ACTION_SEND_MULTIPLE -> true
        Intent.ACTION_SEND -> {
            // A plain-text share can carry a preview URI without attaching a file.
            val hasPlainText = intent.type == "text/plain" && intent.hasExtra(Intent.EXTRA_TEXT)
            intent.hasExtra(Intent.EXTRA_STREAM) || (!hasPlainText && intent.clipData?.let { clip ->
                (0 until minOf(clip.itemCount, 129)).any { clip.getItemAt(it).uri != null }
            } == true)
        }
        else -> false
    }
} catch (_: RuntimeException) { false }

internal fun fileShareIntent(context: Context, source: Intent): Intent =
    Intent(context, ShareFilesActivity::class.java).setAction(source.action).apply {
        // The workspace's singleTask launch must leave the activity holding the URI grants intact.
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
        sharedFileUris(source)?.let { files ->
            clipData = ClipData.newRawUri("Shared files", files.first()).apply {
                files.drop(1).forEach { addItem(ClipData.Item(it)) }
            }
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                (source.flags and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION))
        }
    }

internal fun sharedFileUris(intent: Intent): List<Uri>? {
    return try {
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return null
        @Suppress("DEPRECATION")
        val streams = if (action == Intent.ACTION_SEND_MULTIPLE)
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
        else intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let(::listOf)
        val uris = streams ?: intent.clipData?.let { clip ->
            if (clip.itemCount !in 1..128) return null
            (0 until clip.itemCount).map { clip.getItemAt(it).uri ?: return null }
        }
        uris?.takeIf { it.size in 1..128 && it.all { uri -> uri.scheme == "content" && !uri.authority.isNullOrBlank() } }
    } catch (_: RuntimeException) { null }
}

private class FileShareState : ViewModel() {
    var initialized = false
    var attempted = false
    var urls: List<Uri>? = null
    var message by mutableStateOf<String?>(null)
    var peerName by mutableStateOf("")
    private var batch by mutableStateOf<String?>(null)
    val started: Boolean get() = batch != null

    fun isActive(owner: TransferController): Boolean =
        owner.isBusy && matches(owner.currentBatch?.id ?: owner.pendingOutgoingBatchId)
    fun send(owner: TransferController) {
        if (started) return
        val files = urls ?: return
        if (owner.isBusy) { message = "A transfer is already in progress. Try again when it finishes."; return }
        val peer = owner.activeChannel?.descriptor?.peer
        if (!owner.peerConnected || !owner.peerCompatible || peer?.platform != "macos") {
            message = "Connect your Mac in aniCe. Use Back to return here, then tap Retry."; return
        }
        peerName = peer.displayName
        val id = UUID.randomUUID().toString()
        batch = id
        message = null
        owner.sendUrisFlow(files, peer.deviceId, peer.fingerprint, batchId = id)
    }
    fun matches(batchId: String?): Boolean = batch != null && batch == batchId
    fun cancel(owner: TransferController) { if (isActive(owner)) owner.cancelTransfer() }
}

class ShareFilesActivity : ComponentActivity() {
    private val app get() = application as AniCeApplication
    private lateinit var share: FileShareState
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        share = ViewModelProvider(this, viewModelFactory { initializer { FileShareState() } })[FileShareState::class.java]
        if (!share.initialized) {
            share.initialized = true
            // Process recreation must not replay a send whose receiver outcome is unknown.
            share.urls = if (savedInstanceState == null) sharedFileUris(intent) else null
            if (share.urls == null) share.message = if (savedInstanceState == null)
                "Share 1–128 readable files. No files were sent." else "Share interrupted. Check aniCe before sharing these files again."
        }
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (share.isActive(app.transfer)) moveTaskToBack(true) else finish()
            }
        })
        val primaryReady = app.transfer.peerConnected && app.transfer.peerCompatible
        val guestReady = app.guestTransfer.peerConnected && app.guestTransfer.peerCompatible && !app.guestLan.draining
        setContent { AniCeTheme {
            var targetOwner by remember { mutableStateOf<TransferController?>(null) }
            val owner = targetOwner ?: if (!primaryReady && guestReady) app.guestTransfer else app.transfer
            val needsChoice = targetOwner == null && primaryReady && guestReady && !share.started
            LaunchedEffect(needsChoice, owner) {
                if (!needsChoice && !share.attempted) {
                    share.attempted = true
                    share.send(owner)
                }
            }
            val active = share.isActive(owner)
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = MaterialTheme.shapes.large,
                color = MaterialTheme.colorScheme.surface,
                tonalElevation = 1.dp,
            ) {
                Column(
                    Modifier.fillMaxWidth().navigationBarsPadding().verticalScroll(rememberScrollState()).padding(20.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                        Icon(painterResource(R.drawable.ic_file_send), contentDescription = null, modifier = Modifier.size(24.dp))
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text("Send files to Mac", style = MaterialTheme.typography.titleMedium)
                            if (share.peerName.isNotBlank()) {
                                Text("To ${share.peerName}", style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                    HorizontalDivider()
                    when {
                        needsChoice -> {
                            val primaryName = app.transfer.activeChannel?.descriptor?.peer?.displayName ?: "Primary"
                            val guestName = app.guestTransfer.activeChannel?.descriptor?.peer?.displayName ?: "Guest"
                            Text("Choose a connected Mac to receive these files.", style = MaterialTheme.typography.bodyMedium)
                            TransferActionButton(onClick = { targetOwner = app.transfer; share.attempted = false }, prominent = true) {
                                Text("$primaryName (Primary)")
                            }
                            TransferActionButton(onClick = { targetOwner = app.guestTransfer; share.attempted = false }) {
                                Text("$guestName (Temporary)")
                            }
                            TransferActionButton(onClick = { finish() }) { Text("Cancel") }
                        }
                        active -> ShareTransferProgress(owner) {
                            if (share.isActive(owner)) owner.resumeOverBluetooth()
                        }
                        !share.started -> {
                            Text(share.message ?: "Preparing share…", style = MaterialTheme.typography.bodyMedium)
                            if (share.urls != null) {
                                TransferActionButton(onClick = { share.send(owner) }, prominent = true) {
                                    Text("Retry")
                                }
                            }
                            TransferActionButton(
                                onClick = {
                                    startActivity(Intent(this@ShareFilesActivity, MainActivity::class.java))
                                },
                            ) { Text("Open aniCe") }
                            TransferActionButton(onClick = { finish() }) { Text("Close") }
                        }
                        else -> ShareTransferResult(share, owner)
                    }
                    if (active) {
                        HorizontalDivider()
                        TransferActionButton(onClick = { moveTaskToBack(true) }, prominent = true) {
                            Text("Continue in background")
                        }
                        TransferActionButton(
                            onClick = { share.cancel(owner); finish() },
                        ) { Text("Cancel transfer") }
                    } else if (share.started) {
                        TransferActionButton(onClick = { finish() }) {
                            Text("Done")
                        }
                    }
                }
            }
        } }
    }
    override fun onStart() {
        super.onStart()
        app.sessionController.foreground(this); app.lanSessionController.foreground(this)
        app.transfer.applicationForegrounded()
    }
    override fun onStop() {
        super.onStop()
        app.sessionController.background(this, isChangingConfigurations)
        app.lanSessionController.background(this, isChangingConfigurations)
        if (!isChangingConfigurations) app.transfer.applicationBackgrounded()
    }
}

@Composable
private fun ShareTransferProgress(controller: TransferController, resumeOverBluetooth: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    if (controller.usingBluetooth && controller.state !is TransferState.IncomingOffer) TransferRouteNotice(controller)
    when (val state = controller.state) {
        is TransferState.Transferring -> {
            val total = state.batch.totalBytes
            val fraction = if (total > 0) (state.totalBytes.toFloat() / total).coerceIn(0f, 1f) else 0f
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    if (controller.receiving) "Receiving from ${state.batch.peerName}" else "Sending to ${state.batch.peerName}",
                    style = MaterialTheme.typography.titleSmall,
                )
                if (total > 0) LinearProgressIndicator(progress = { fraction }, modifier = Modifier.fillMaxWidth())
                else LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                Text(
                    "${Formatter.formatFileSize(context, state.totalBytes)} of ${Formatter.formatFileSize(context, total)} · File ${state.fileIndex} of ${state.batch.files.size}",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(state.fileName, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        is TransferState.Paused -> {
            val total = state.batch.totalBytes
            val fraction = if (total > 0) (state.totalBytes.toFloat() / total).coerceIn(0f, 1f) else 0f
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Transfer paused", style = MaterialTheme.typography.titleSmall)
                if (total > 0) LinearProgressIndicator(progress = { fraction }, modifier = Modifier.fillMaxWidth())
                Text("${Formatter.formatFileSize(context, state.totalBytes)} of ${Formatter.formatFileSize(context, total)} · ${state.reason}",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (state.canResumeOverBle) {
                    TransferActionButton(onClick = resumeOverBluetooth, prominent = true) {
                        Text("Continue over Bluetooth")
                    }
                }
            }
        }
        is TransferState.WaitingForPeerApproval -> {
            Text("Waiting for ${state.batch.peerName} to accept the files…", style = MaterialTheme.typography.bodyMedium)
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
        }
        is TransferState.Connecting -> {
            Text(if (controller.awaitingLan) "Connecting to ${state.peerName} over local network…"
                else "Checking file-transfer support on ${state.peerName}…", style = MaterialTheme.typography.bodyMedium)
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
        }
        else -> {
            Text(if (controller.preparing) "Preparing files…" else "Starting transfer…", style = MaterialTheme.typography.bodyMedium)
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
        }
    }
}

@Composable
private fun ShareTransferResult(share: FileShareState, controller: TransferController) {
    val ended = "Transfer ended. Check aniCe for the result."
    when (val state = controller.state) {
        is TransferState.Completed -> Text(
            if (share.matches(state.batchId)) "Files sent to ${share.peerName}." else ended,
            style = MaterialTheme.typography.bodyMedium,
        )
        is TransferState.Rejected -> Text(
            if (share.matches(state.batchId)) "The Mac declined the files." else ended,
            style = MaterialTheme.typography.bodyMedium,
        )
        is TransferState.Failed -> if (share.matches(controller.lastOutgoingResultId)) {
            Text(state.reason, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.error)
        } else Text(ended, style = MaterialTheme.typography.bodyMedium)
        TransferState.Cancelled -> Text(
            if (share.matches(controller.lastOutgoingResultId)) "Transfer cancelled." else ended,
            style = MaterialTheme.typography.bodyMedium,
        )
        else -> Text(ended, style = MaterialTheme.typography.bodyMedium)
    }
}

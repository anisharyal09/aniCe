// SPDX-License-Identifier: GPL-3.0-or-later
// Shares passed text or one explicitly focused clipboard sample through existing secured delivery.
package io.github.anisharyal09.anice.features.clipboard
import io.github.anisharyal09.anice.infrastructure.connections.displayName

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import io.github.anisharyal09.anice.AniCeApplication
import io.github.anisharyal09.anice.MainActivity
import io.github.anisharyal09.anice.R
import io.github.anisharyal09.anice.features.transfer.fileShareIntent
import io.github.anisharyal09.anice.features.transfer.isFileShare
import io.github.anisharyal09.anice.ui.theme.AniCeTheme

internal fun clipboardActionText(action: String?, type: String?, value: CharSequence?): String? {
    if (type != "text/plain" || action !in setOf(Intent.ACTION_PROCESS_TEXT, Intent.ACTION_SEND) || value == null || value.length > 65536) return null
    return value.toString().takeIf(::validHistoryText)
}

internal class SelectionSendState(
    private val primaryOwner: ClipboardController,
    private val guestOwner: ClipboardController? = null,
) : ViewModel() {
    private var initialized = false
    var activeOwner: ClipboardController by mutableStateOf(primaryOwner); private set
    var sampled by mutableStateOf(false); private set
    var clipboardMode by mutableStateOf(false); private set
    var sharedLink by mutableStateOf<String?>(null); private set
    var pendingText by mutableStateOf<String?>(null); private set
    var openingLink by mutableStateOf(false); private set
    val hasDualTargets: Boolean get() = guestOwner != null
    val primaryName: String get() = primaryOwner.sharePeer?.displayName ?: "Primary"
    val guestName: String get() = guestOwner?.sharePeer?.displayName ?: "Temporary"
    val canOpenLink: Boolean get() = primaryOwner.sharePeer?.let(primaryOwner::supportsOpenLink) == true
    var sample by mutableStateOf<ClipboardSample?>(null); private set
    var confirming by mutableStateOf(false); private set
    var operation by mutableStateOf<ClipboardSendOperation?>(null); private set
    fun start(text: String?) {
        if (!initialized) {
            initialized = true
            when {
                clipboardLink(text) != null -> sharedLink = text
                guestOwner != null && text != null -> pendingText = text
                else -> operation = activeOwner.sendSelection(text)
            }
        }
    }
    fun choosePendingTarget(useGuest: Boolean) {
        val text = pendingText ?: return
        pendingText = null
        activeOwner = if (useGuest && guestOwner != null) guestOwner else primaryOwner
        operation = activeOwner.sendSelection(text)
    }
    fun chooseOpenLink() {
        val link = sharedLink ?: return
        activeOwner = primaryOwner
        sharedLink = null; openingLink = true; operation = primaryOwner.openLink(link)
    }
    fun chooseClipboardSend(useGuest: Boolean = false) {
        val text = sharedLink ?: return
        sharedLink = null
        activeOwner = if (useGuest && guestOwner != null) guestOwner else primaryOwner
        operation = activeOwner.sendSelection(text)
    }
    fun openClipboard() { if (!initialized) { initialized = true; clipboardMode = true } }
    fun abandon() {
        if (initialized) return
        initialized = true
        // A new process cannot establish whether the previous receiver already applied the item.
        operation = ClipboardSendOperation().also { it.completion.complete(ClipboardSendResult.UNCONFIRMED) }
    }
    fun focused() {
        if (clipboardMode && !sampled && operation == null) { sampled = true; sample = activeOwner.captureManual() }
    }
    fun send(useGuest: Boolean = false) {
        if (sample == null || operation != null) return
        activeOwner = if (useGuest && guestOwner != null) guestOwner else primaryOwner
        if (sample!!.sensitive) confirming = true else submit()
    }
    fun confirm() { if (confirming) { confirming = false; submit() } }
    fun dismissConfirmation() { confirming = false }
    private fun submit() {
        // Pass the captured sample intact: dropping its marker would allow sensitive text into history.
        val captured = sample ?: return
        operation = activeOwner.sendCaptured(captured); sample = null
    }
    fun cancel() { confirming = false; sample = null; sharedLink = null; pendingText = null; operation?.let(activeOwner::cancelSelection) }
    override fun onCleared() { cancel() }
}
open class SendToMacActivity : ComponentActivity() {
    private lateinit var state: SelectionSendState
    private val app get() = application as AniCeApplication
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val fromTile = this is ClipboardTileActivity
        if (!fromTile && isFileShare(intent)) {
            try { startActivity(fileShareIntent(this, intent)) }
            catch (_: SecurityException) { Toast.makeText(this, "Could not access the shared files. Share them again from their app.", Toast.LENGTH_LONG).show() }
            finish()
            return
        }
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        val primaryReady = app.clipboard.sharePeer != null
        val guestReady = app.guestClipboard.sharePeer != null && !app.guestLan.draining
        val factory = viewModelFactory {
            initializer {
                when {
                    primaryReady && guestReady -> SelectionSendState(app.clipboard, app.guestClipboard)
                    guestReady -> SelectionSendState(app.guestClipboard, null)
                    else -> SelectionSendState(app.clipboard, null)
                }
            }
        }
        state = ViewModelProvider(this, factory)[SelectionSendState::class.java]
        // Configuration changes retain the ViewModel; process loss never restores text or replays a send.
        when {
            savedInstanceState != null -> state.abandon()
            fromTile -> state.openClipboard()
            else -> {
                val text = try {
                    val extra = when (intent.action) {
                        Intent.ACTION_PROCESS_TEXT -> Intent.EXTRA_PROCESS_TEXT
                        Intent.ACTION_SEND -> Intent.EXTRA_TEXT
                        else -> null
                    }
                    clipboardActionText(intent.action, intent.type, extra?.let(intent::getCharSequenceExtra))
                } catch (_: android.os.BadParcelableException) { null }
                  catch (_: ClassCastException) { null }
                state.start(text)
            }
        }
        intent.replaceExtras(null as Bundle?); intent.clipData = null
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() { state.cancel(); finish() }
        })
        setContent { AniCeTheme {
            var result by remember { mutableStateOf<ClipboardSendResult?>(null) }
            val operation = state.operation
            LaunchedEffect(operation) {
                result = operation?.result()
                if (result == ClipboardSendResult.APPLIED) {
                    Toast.makeText(this@SendToMacActivity, if (state.openingLink) "Opened in Mac" else "Sent to Mac", Toast.LENGTH_SHORT).show(); finish()
                }
            }
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = MaterialTheme.shapes.large,
                color = MaterialTheme.colorScheme.surface,
                tonalElevation = 1.dp,
            ) { Column(
                Modifier.fillMaxWidth().navigationBarsPadding().verticalScroll(rememberScrollState()).padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text(if (state.openingLink) "Open Link in Mac" else "Send to Mac", style = MaterialTheme.typography.titleLarge)
                if (state.pendingText != null && operation == null) {
                    Text("Choose a connected Mac to receive this text.")
                    FilledTonalButton(
                        onClick = { state.choosePendingTarget(false) },
                        shape = MaterialTheme.shapes.small,
                        colors = io.github.anisharyal09.anice.ui.aniCeProminentButtonColors(),
                    ) {
                        Text("${state.primaryName} (Primary)")
                    }
                    OutlinedButton(
                        onClick = { state.choosePendingTarget(true) },
                        shape = MaterialTheme.shapes.small,
                    ) {
                        Text("${state.guestName} (Temporary)")
                    }
                } else if (state.sharedLink != null && operation == null) {
                    val activeOwner = state.activeOwner
                    Text("Open this link in your Mac’s default browser, or send it to the Mac clipboard.")
                    if (!state.hasDualTargets) {
                        Text(activeOwner.sharePeer?.displayName?.let { "To $it" } ?: "Connect your Mac first")
                    }
                    FilledTonalButton(
                        onClick = state::chooseOpenLink,
                        enabled = state.canOpenLink,
                        shape = MaterialTheme.shapes.small,
                        colors = io.github.anisharyal09.anice.ui.aniCeProminentButtonColors(),
                    ) {
                        Text(if (state.hasDualTargets) "Open in Mac (${state.primaryName})" else "Open in Mac")
                    }
                    if (state.hasDualTargets) {
                        OutlinedButton(
                            onClick = { state.chooseClipboardSend(false) },
                            shape = MaterialTheme.shapes.small,
                        ) {
                            Text("Send as clipboard · ${state.primaryName}")
                        }
                        OutlinedButton(
                            onClick = { state.chooseClipboardSend(true) },
                            shape = MaterialTheme.shapes.small,
                        ) {
                            Text("Send as clipboard · ${state.guestName} (Temporary)")
                        }
                    } else {
                        OutlinedButton(
                            onClick = { state.chooseClipboardSend(false) },
                            enabled = activeOwner.sharePeer != null,
                            shape = MaterialTheme.shapes.small,
                        ) { Text("Send as clipboard") }
                    }
                    if (!state.canOpenLink) Text("Connect to a Mac with Open Link support to enable this option.")
                } else if (state.clipboardMode && operation == null) {
                    val captured = state.sample
                    if (!state.sampled) Text("Waiting for clipboard access…")
                    else if (captured == null) Text("Copy plain text, then open this tile again.")
                    else {
                        val activeOwner = state.activeOwner
                        Text("${captured.text.toByteArray(Charsets.UTF_8).size} bytes · ${if (captured.sensitive) "Sensitive text" else "Plain text"}")
                        if (state.hasDualTargets) {
                            FilledTonalButton(
                                onClick = { state.send(false) },
                                shape = MaterialTheme.shapes.small,
                                colors = io.github.anisharyal09.anice.ui.aniCeProminentButtonColors(),
                            ) {
                                Icon(painterResource(R.drawable.ic_clipboard), contentDescription = null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(8.dp))
                                Text("Send to ${state.primaryName} (Primary)")
                            }
                            OutlinedButton(
                                onClick = { state.send(true) },
                                shape = MaterialTheme.shapes.small,
                            ) {
                                Icon(painterResource(R.drawable.ic_clipboard), contentDescription = null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(8.dp))
                                Text("Send to ${state.guestName} (Temporary)")
                            }
                        } else {
                            Text(activeOwner.sharePeer?.displayName?.let { "To $it" } ?: "Connect your Mac first")
                            OutlinedButton(onClick = { state.send(false) }, enabled = activeOwner.sharePeer != null,
                                shape = MaterialTheme.shapes.small) {
                                Icon(painterResource(R.drawable.ic_clipboard), contentDescription = null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(8.dp))
                                Text("Send to Mac")
                            }
                        }
                    }
                } else when (result) {
                    null -> {
                        val peerLabel = state.activeOwner.sharePeer?.displayName ?: "Mac"
                        Text(if (state.openingLink) "Opening on $peerLabel…" else "Sending to $peerLabel…")
                        LinearProgressIndicator(Modifier.fillMaxWidth())
                    }
                    ClipboardSendResult.APPLIED -> Text(if (state.openingLink) "Opened in Mac" else "Sent to Mac")
                    ClipboardSendResult.UNAVAILABLE -> Text("Connect your Mac in aniCe, then try again.")
                    ClipboardSendResult.BUSY -> Text("Another send is in progress")
                    ClipboardSendResult.INVALID -> Text("Choose plain text up to 64 KiB")
                    ClipboardSendResult.CANCELLED -> Text(if (state.openingLink) "Open request cancelled." else "Send cancelled. Text already delivered cannot be recalled.")
                    ClipboardSendResult.REJECTED -> Text(if (state.openingLink) "The Mac could not open this link." else "The Mac could not apply this clipboard item")
                    ClipboardSendResult.UNCONFIRMED -> Text(if (state.openingLink) "Open request unconfirmed" else "Delivery unconfirmed")
                }
                if (result == ClipboardSendResult.UNAVAILABLE || state.clipboardMode && operation == null || state.sharedLink != null && !state.canOpenLink) {
                    TextButton(onClick = { state.cancel(); startActivity(Intent(this@SendToMacActivity, MainActivity::class.java)); finish() }) { Text("Open aniCe") }
                }
                TextButton(onClick = { state.cancel(); finish() }) { Text(if (operation != null && result == null) "Cancel" else "Close") }
            } }
            if (state.confirming) AlertDialog(onDismissRequest = state::dismissConfirmation,
                title = { Text("Send sensitive text?") }, text = { Text("Send this sensitive-marked clipboard item to your connected Mac?") },
                confirmButton = { TextButton(onClick = state::confirm) { Text("Send") } },
                dismissButton = { TextButton(onClick = state::dismissConfirmation) { Text("Cancel") } })
        } }
    }
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        // Share/selection never reads the clipboard; only the tile's explicit mode receives read focus.
        if (::state.isInitialized && state.clipboardMode) {
            state.activeOwner.focus(hasFocus, this, observe = false)
            if (hasFocus) state.focused()
        }
    }
    override fun onStart() { super.onStart(); app.sessionController.foreground(this); app.lanSessionController.foreground(this) }
    override fun onStop() {
        super.onStop()
        app.clipboard.focus(false, this, observe = false)
        app.guestClipboard.focus(false, this, observe = false)
        if (!isChangingConfigurations && ::state.isInitialized) state.cancel()
        app.sessionController.background(this, isChangingConfigurations)
        app.lanSessionController.background(this, isChangingConfigurations)
    }
}

class ClipboardTileActivity : SendToMacActivity() {
    companion object {
        internal fun clipboardIntent(context: Context): Intent = Intent(context, ClipboardTileActivity::class.java)
            .setAction("io.github.anisharyal09.anice.action.SEND_CLIPBOARD")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
    }
}

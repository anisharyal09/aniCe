// SPDX-License-Identifier: GPL-3.0-or-later
// Presents SMS permission state, provider conversations, live relay and local compose.
package io.github.anisharyal09.anice.features.sms
import io.github.anisharyal09.anice.infrastructure.connections.displayName

import android.Manifest
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.shape.RoundedCornerShape
import io.github.anisharyal09.anice.R
import io.github.anisharyal09.anice.infrastructure.pairing.PeerTrustRecord
import io.github.anisharyal09.anice.ui.theme.warning
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.launch

@Composable
fun SmsView(owner: SmsController, peers: List<PeerTrustRecord>, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_RESUME) owner.refreshPermissions()
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    var refused by rememberSaveable { mutableStateOf(false) }
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { results ->
        owner.refreshPermissions()
        refused = results.any { (permission, granted) ->
            !granted && context.findActivity()?.shouldShowRequestPermissionRationale(permission) != true
        }
    }
    val state = owner.permissionsState
    LaunchedEffect(Unit) { owner.refreshPermissions() }
    LaunchedEffect(state.read) { if (state.read && owner.threads == null) owner.loadThreads() }
    val peerCredentials = peers.map { it.peer.deviceId + ":" + it.peer.fingerprint }
    LaunchedEffect(peerCredentials) { owner.retainDrafts(peerCredentials.toSet()) }
    var showRelayInfo by rememberSaveable { mutableStateOf(false) }
    Column(modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        val relay = peers.firstOrNull { owner.reachable(it.peer) }
        if (peers.isEmpty()) {
            Text("Pair a Mac to relay messages.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        val missing = buildList {
            if (!state.receive) add(Manifest.permission.RECEIVE_SMS)
            if (!state.read) add(Manifest.permission.READ_SMS)
            if (!state.send) add(Manifest.permission.SEND_SMS)
        }
        if (missing.isNotEmpty()) {
            Surface(color = MaterialTheme.colorScheme.surfaceContainerLow, shape = MaterialTheme.shapes.small) {
                Column(Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("SMS permissions", style = MaterialTheme.typography.titleSmall)
                    Text("Needed to ${missingLabels(state)}.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    OutlinedButton(onClick = { refused = false; request.launch(missing.toTypedArray()) },
                        shape = MaterialTheme.shapes.small,
                        colors = ButtonDefaults.outlinedButtonColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                        contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
                        modifier = Modifier.defaultMinSize(minHeight = 32.dp)) { Text("Allow SMS access") }
                    if (refused) {
                        Text("Android may also restrict SMS access for apps installed outside a store. Open App info, choose Allow restricted settings, then grant permission.",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        TextButton(shape = MaterialTheme.shapes.small, contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp), onClick = {
                            context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)))
                        }) { Text("Open app settings") }
                    }
                }
            }
        }

        val threadId = owner.selectedThreadId
        val dateFormat = remember(java.util.Locale.getDefault()) {
            java.text.DateFormat.getDateTimeInstance(java.text.DateFormat.SHORT, java.text.DateFormat.SHORT)
        }
        val dayFormat = remember(java.util.Locale.getDefault()) {
            java.text.DateFormat.getDateInstance(java.text.DateFormat.MEDIUM)
        }
        if (threadId == null) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("Conversations", Modifier.weight(1f), style = MaterialTheme.typography.titleSmall)
                val hasRelayInfo = relay != null || (owner.relayedLive + owner.waitingLive + owner.failedLive > 0) ||
                    (owner.status.isNotEmpty() && owner.status !in setOf("Ready", "Message sent"))
                if (hasRelayInfo) {
                    IconButton(onClick = { showRelayInfo = !showRelayInfo }, modifier = Modifier.size(28.dp)) {
                        Icon(painterResource(R.drawable.ic_about), contentDescription = "Relay info",
                            tint = if (showRelayInfo) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.size(16.dp))
                    }
                }
            }
            if (showRelayInfo) {
                Surface(color = MaterialTheme.colorScheme.surfaceContainerLow, shape = MaterialTheme.shapes.small) {
                    Column(Modifier.fillMaxWidth().padding(10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        if (relay != null) Text("Sharing with ${relay.peer.displayName}", style = MaterialTheme.typography.bodySmall)
                        if (owner.status.isNotEmpty() && owner.status !in setOf("Ready", "Message sent")) {
                            Text(owner.status, style = MaterialTheme.typography.bodySmall,
                                color = if ("rejected" in owner.status.lowercase() || "not confirmed" in owner.status.lowercase()) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (owner.relayedLive + owner.waitingLive + owner.failedLive > 0) {
                            Text("${owner.relayedLive} relayed · ${owner.waitingLive} waiting · ${owner.failedLive} not relayed",
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (owner.skippedRows > 0) {
                            Text("${owner.skippedRows} rows could not be read", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            when {
                owner.threads == null -> if (owner.loading) CircularProgressIndicator(Modifier.size(20.dp)) else Text("Conversations are unavailable", style = MaterialTheme.typography.bodyMedium)
                owner.threads!!.isEmpty() -> Text("No conversations on this device", style = MaterialTheme.typography.bodyMedium)
                else -> {
                    LazyColumn(Modifier.weight(1f).fillMaxWidth()) {
                        items(owner.threads!!, key = { it.threadId }) { record ->
                            Row(
                                Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = "Open conversation") { owner.select(record.threadId) }
                                    .padding(horizontal = 4.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                    Text(record.address, style = MaterialTheme.typography.titleSmall)
                                    if (record.snippet.isNotEmpty()) Text(record.snippet, style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                }
                                Spacer(Modifier.width(10.dp))
                                Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Text(dateFormat.format(java.util.Date(record.dateMillis)), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    val unread = owner.effectiveUnread(record)
                                    if (unread > 0) {
                                        Surface(
                                            shape = RoundedCornerShape(10.dp),
                                            color = MaterialTheme.colorScheme.primaryContainer
                                        ) {
                                            Text(
                                                "$unread unread",
                                                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                                                style = MaterialTheme.typography.labelSmall,
                                                color = MaterialTheme.colorScheme.onPrimaryContainer
                                            )
                                        }
                                    }
                                }
                            }
                            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
                        }
                        if (owner.threadsMore) item {
                            if (owner.loading) Text("Loading more conversations…", style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(vertical = 8.dp))
                            else TextButton(onClick = owner::loadMoreThreads) { Text("Load more conversations") }
                        }
                    }
                }
            }
        } else {
            val record = owner.threads?.firstOrNull { it.threadId == threadId }
            val address = record?.address ?: threadId.removePrefix("addr:")
            val draftKey = "local|$threadId"
            val draft = owner.draft(draftKey)
            val sending = owner.sendingDraft(draftKey)
            val bytes = draft.toByteArray(Charsets.UTF_8).size
            val simChoice = owner.draftSubscription(draftKey)
            fun submitDraft() {
                if (sending || draft.isBlank() || bytes > SmsWireMessage.MAX_BODY_BYTES || !state.send) return
                owner.send(address, draft, simChoice, draftKey)
            }

            Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = { owner.select(null) }, contentPadding = PaddingValues(horizontal = 6.dp, vertical = 2.dp),
                    modifier = Modifier.defaultMinSize(minHeight = 32.dp)) {
                    Icon(painterResource(R.drawable.ic_back), contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("Conversations", style = MaterialTheme.typography.labelMedium)
                }
                Spacer(Modifier.width(6.dp))
                Text(address, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f))
                TextButton(onClick = owner::loadConversation, enabled = !owner.loading,
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp), modifier = Modifier.defaultMinSize(minHeight = 32.dp)) {
                    Text("Refresh", style = MaterialTheme.typography.labelMedium)
                }
            }
            val multiSim = remember(draftKey) { owner.modemCount() >= 2 }
            val simListing = remember(draftKey) { mutableStateOf<SmsSubscriptionListing?>(null) }
            var simMenu by remember(draftKey) { mutableStateOf(false) }
            var simAnswered by remember(draftKey) { mutableStateOf(false) }
            val simEntries = simListing.value?.entries.orEmpty()
            val simChoiceLabel = simEntries.firstOrNull { it.subscriptionId == simChoice }?.let { simLabel(it, simEntries) }
            val simScope = rememberCoroutineScope()
            val phoneState = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
                simAnswered = true
                if (granted) simScope.launch { simListing.value = owner.listSubscriptions() }
                else simListing.value = SmsSubscriptionListing(1, emptyList())
            }
            LaunchedEffect(draftKey, lifecycle) {
                lifecycle.repeatOnLifecycle(androidx.lifecycle.Lifecycle.State.RESUMED) {
                    if (multiSim || simChoice != 0) simListing.value = owner.listSubscriptions()
                    kotlinx.coroutines.awaitCancellation()
                }
            }
            val conversationList = rememberLazyListState()
            val conversationRows = owner.conversation.asReversed()
            val hasMultipleSims = remember(simEntries) { simEntries.map { it.subscriptionId }.distinct().size >= 2 }
            LaunchedEffect(threadId, conversationRows.lastOrNull()?.messageId) {
                if (conversationRows.isNotEmpty()) conversationList.scrollToItem(conversationRows.size + if (owner.conversationMore) 0 else -1)
            }
            LazyColumn(Modifier.weight(1f).fillMaxWidth(), state = conversationList, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (owner.conversationMore) item(key = "older") {
                    TextButton(onClick = owner::loadConversation, enabled = !owner.loading) { Text("Show older messages") }
                }
                if (conversationRows.isEmpty()) item(key = "empty") {
                    Row(Modifier.padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (owner.loading) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                        Text(if (owner.loading) "Loading messages…" else "No messages on this device",
                            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                items(conversationRows.size, key = { idx -> conversationRows[idx].messageId }) { index ->
                    val message = conversationRows[index]
                    val showDayHeader = index == 0 || !sameCalendarDay(conversationRows[index - 1].dateMillis, message.dateMillis)
                    val sim = if ((message.direction == 1L || message.subscriptionId != 0) && hasMultipleSims)
                        " · " + simName(message.subscriptionId, simEntries) else ""
                    val unreadSuffix = if (owner.isMessageUnread(threadId, message)) " · Unread" else ""
                    val stateLabel = (if (message.direction == 1L) if (message.pending) "Sending" else "Sent" else "Received") +
                        " · " + dateFormat.format(java.util.Date(message.dateMillis)) + sim + unreadSuffix
                    val outgoing = message.direction == 1L
                    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        if (showDayHeader) {
                            Box(Modifier.fillMaxWidth().padding(top = 4.dp, bottom = 2.dp), contentAlignment = Alignment.Center) {
                                Text(
                                    dayFormat.format(java.util.Date(message.dateMillis)),
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = if (outgoing) Arrangement.End else Arrangement.Start) {
                            Surface(
                                modifier = Modifier.fillMaxWidth(0.85f),
                                shape = RoundedCornerShape(
                                    topStart = 14.dp, topEnd = 14.dp,
                                    bottomStart = if (outgoing) 14.dp else 3.dp,
                                    bottomEnd = if (outgoing) 3.dp else 14.dp
                                ),
                                color = if (outgoing) MaterialTheme.colorScheme.surfaceContainerHigh else MaterialTheme.colorScheme.surfaceContainerLow
                            ) {
                                Column(Modifier.padding(horizontal = 12.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                    Text(message.text, style = MaterialTheme.typography.bodyMedium)
                                    Text(stateLabel, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                            }
                        }
                    }
                }
            }
            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                owner.draftSendError(draftKey)?.let { error ->
                    Text(error, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                }
                OutlinedTextField(value = draft, onValueChange = { owner.saveDraft(draftKey, it) },
                    label = { Text("SMS message") }, modifier = Modifier.fillMaxWidth(), enabled = !sending,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                    keyboardActions = KeyboardActions(onSend = { submitDraft() }), maxLines = 4)
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text("$bytes / ${SmsWireMessage.MAX_BODY_BYTES} bytes", style = MaterialTheme.typography.bodySmall,
                        color = if (bytes > SmsWireMessage.MAX_BODY_BYTES) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f))
                    if (state.send && (simEntries.size >= 2 || simChoice != 0 ||
                            (multiSim && simListing.value?.result == 1L && !simAnswered))) {
                        Box {
                            TextButton(onClick = {
                                if (simEntries.size >= 2 || simChoice != 0) simMenu = true
                                else phoneState.launch(Manifest.permission.READ_PHONE_STATE)
                            }, contentPadding = PaddingValues(horizontal = 8.dp), modifier = Modifier.defaultMinSize(minHeight = 36.dp)) {
                                Text(if (simEntries.size >= 2 || simChoice != 0) "SIM: " +
                                    (if (simChoice == 0) "Default" else simChoiceLabel ?:
                                        if (simListing.value == null) "Checking…" else "Unavailable") else "Choose SIM…",
                                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                            DropdownMenu(expanded = simMenu, onDismissRequest = { simMenu = false }) {
                                DropdownMenuItem(text = { Text("Phone default") }, onClick = { owner.chooseDraftSubscription(draftKey, 0); simMenu = false })
                                simEntries.forEach { entry ->
                                    DropdownMenuItem(text = { Text(if (entry.isDefault) simLabel(entry, simEntries) + " (default)" else simLabel(entry, simEntries)) },
                                        onClick = { owner.chooseDraftSubscription(draftKey, entry.subscriptionId); simMenu = false })
                                }
                            }
                        }
                    }
                    FilledTonalButton(onClick = ::submitDraft,
                        enabled = !sending && draft.isNotBlank() && bytes <= SmsWireMessage.MAX_BODY_BYTES && state.send,
                        shape = MaterialTheme.shapes.small,
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                        modifier = Modifier.defaultMinSize(minHeight = 36.dp)) {
                        if (sending) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                        else Icon(painterResource(R.drawable.ic_send), contentDescription = "Send SMS", modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(4.dp))
                        Text(if (sending) "Sending…" else "Send", style = MaterialTheme.typography.labelMedium, maxLines = 1, softWrap = false)
                    }
                }
                if (draft.length > 1000) Text("Long messages may be rejected; Unicode text reaches the limit sooner.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.warning)
            }
        }
    }
}

@Composable
internal fun SmsSimPermissionRow(
    allowed: Boolean,
    showGranted: Boolean,
    request: () -> Unit,
    openSettings: () -> Unit,
    refused: Boolean = false,
) {
    io.github.anisharyal09.anice.ui.PermissionStatusRow(
        "SIM selection", allowed, "Phone state access: choose an active SIM for SMS replies.", showGranted,
    ) {
        OutlinedButton(
            onClick = if (refused) openSettings else request,
            shape = MaterialTheme.shapes.small,
            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
            modifier = Modifier.defaultMinSize(minHeight = 32.dp),
        ) { Text(if (refused) "Open app settings" else "Allow SIM selection") }
    }
}

@Composable
fun SmsSimPermissionSettings(
    allowed: Boolean,
    showGranted: Boolean,
    onPermissionsChanged: () -> Unit = {},
) {
    val context = LocalContext.current
    val changed by rememberUpdatedState(onPermissionsChanged)
    fun currentlyAllowed(): Boolean = androidx.core.content.ContextCompat.checkSelfPermission(
        context, Manifest.permission.READ_PHONE_STATE,
    ) == android.content.pm.PackageManager.PERMISSION_GRANTED
    var refused by rememberSaveable { mutableStateOf(false) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { value ->
        refused = !value && context.findActivity()?.shouldShowRequestPermissionRationale(
            Manifest.permission.READ_PHONE_STATE,
        ) != true
        changed()
    }
    SmsSimPermissionRow(
        allowed = allowed, showGranted = showGranted, refused = refused,
        request = {
            if (currentlyAllowed()) changed()
            else launcher.launch(Manifest.permission.READ_PHONE_STATE)
        },
        openSettings = {
            context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", context.packageName, null)))
        },
    )
}

@Composable
fun SmsSettings(owner: SmsController) {
    val context = LocalContext.current
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, owner) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_RESUME) owner.refreshPermissions()
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    var refused by rememberSaveable { mutableStateOf(false) }
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { results ->
        owner.refreshPermissions()
        refused = results.any { (permission, granted) ->
            !granted && context.findActivity()?.shouldShowRequestPermissionRationale(permission) != true
        }
    }
    LaunchedEffect(Unit) { owner.refreshPermissions() }
    val state = owner.permissionsState
    val missing = buildList {
        if (!state.receive) add(Manifest.permission.RECEIVE_SMS)
        if (!state.read) add(Manifest.permission.READ_SMS)
        if (!state.send) add(Manifest.permission.SEND_SMS)
    }
    if (missing.isEmpty()) return
    Column(Modifier.padding(vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("Needed to ${missingLabels(state)}.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        OutlinedButton(onClick = { refused = false; request.launch(missing.toTypedArray()) },
            shape = MaterialTheme.shapes.small,
            colors = ButtonDefaults.outlinedButtonColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
            modifier = Modifier.defaultMinSize(minHeight = 32.dp)) { Text("Allow SMS access") }
        if (refused) {
            Text("Android may restrict SMS access for apps installed outside a store. In App info, choose Allow restricted settings, then grant permission.",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            TextButton(shape = MaterialTheme.shapes.small, contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp), onClick = {
                context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)))
            }) { Text("Open app settings") }
        }
    }
}

/** Two subscriptions can carry the same display name; the slot disambiguates them. */
private fun simLabel(entry: SmsSubscription, all: List<SmsSubscription>): String =
    if (entry.label.isNotEmpty() && all.count { it.label == entry.label } > 1) "${entry.label} (SIM ${entry.slotIndex + 1})" else entry.label

/** Subscription 0 means the phone default for a sent reply and unknown for a received row. */
private fun simName(subscriptionId: Int, entries: List<SmsSubscription>): String {
    if (subscriptionId == 0) return "Phone default"
    return entries.firstOrNull { it.subscriptionId == subscriptionId }?.let { simLabel(it, entries) } ?: "SIM $subscriptionId"
}

/** Lists the missing capabilities without implying a permission the user has not granted. */
private fun missingLabels(state: SmsPermissionState): String = listOfNotNull(
    if (!state.receive) "receive new messages" else null,
    if (!state.read) "read conversations" else null,
    if (!state.send) "send replies" else null,
).joinToString(", ").ifEmpty { "SMS access" }

private fun sameCalendarDay(aMillis: Long, bMillis: Long): Boolean {
    val calA = java.util.Calendar.getInstance().apply { timeInMillis = aMillis }
    val calB = java.util.Calendar.getInstance().apply { timeInMillis = bMillis }
    return calA.get(java.util.Calendar.YEAR) == calB.get(java.util.Calendar.YEAR) &&
        calA.get(java.util.Calendar.DAY_OF_YEAR) == calB.get(java.util.Calendar.DAY_OF_YEAR)
}

private fun Context.findActivity(): android.app.Activity? {
    var current: Context? = this
    while (current is ContextWrapper) {
        if (current is android.app.Activity) return current
        current = current.baseContext
    }
    return null
}

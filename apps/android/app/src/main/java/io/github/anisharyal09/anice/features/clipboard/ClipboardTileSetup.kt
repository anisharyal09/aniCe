// SPDX-License-Identifier: GPL-3.0-or-later
// Offers the native Quick Settings placement prompt only after an explicit setup tap.
package io.github.anisharyal09.anice.features.clipboard

import android.app.Activity
import android.app.StatusBarManager
import android.content.ComponentName
import android.content.Context
import android.graphics.drawable.Icon
import android.os.Build
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import io.github.anisharyal09.anice.R
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

internal object ClipboardTileState {
    private const val PREFS = "anice_clipboard_tile"
    private const val KEY_ADDED = "added"
    private val _added = MutableStateFlow<Boolean?>(null)

    fun isAdded(context: Context): Boolean {
        val current = _added.value
        if (current != null) return current
        val stored = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_ADDED, false)
        _added.value = stored
        return stored
    }

    fun addedFlow(context: Context): StateFlow<Boolean?> {
        isAdded(context)
        return _added
    }

    fun setAdded(context: Context, added: Boolean) {
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_ADDED, added).apply()
        _added.value = added
    }
}

private fun requestAddClipboardTile(activity: Activity, onResult: (added: Boolean, message: String) -> Unit) {
    if (Build.VERSION.SDK_INT < 33) return
    // System placement is consent-driven; opening Clipboard or Settings never adds or repeatedly prompts for a tile.
    activity.getSystemService(StatusBarManager::class.java).requestAddTileService(
        ComponentName(activity, ClipboardTileService::class.java), "Send to Mac",
        Icon.createWithResource(activity, R.drawable.ic_clipboard_tile), activity.mainExecutor,
    ) { result ->
        val added = result == StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ADDED ||
            result == StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ALREADY_ADDED
        if (added) ClipboardTileState.setAdded(activity, true)
        onResult(added, if (added) "Send to Mac is in Quick Settings" else "Open Quick Settings → Edit to add Send to Mac")
    }
}

@Composable
internal fun ClipboardTileSetup() {
    val context = LocalContext.current
    val activity = LocalActivity.current
    val added by ClipboardTileState.addedFlow(context).collectAsState()
    var feedback by remember { mutableStateOf<String?>(null) }
    if (added == true) {
        Text("Send to Mac is in Quick Settings", style = MaterialTheme.typography.bodySmall)
        return
    }
    if (Build.VERSION.SDK_INT >= 33 && activity != null) {
        TextButton(onClick = { requestAddClipboardTile(activity) { _, msg -> feedback = msg } }) { Text("Add Send to Mac tile") }
    } else Text("Open Quick Settings → Edit and add Send to Mac.", style = MaterialTheme.typography.bodySmall)
    feedback?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
}

@Composable
internal fun ClipboardTileSettingsRow() {
    val activity = LocalActivity.current
    var feedback by remember { mutableStateOf<String?>(null) }
    Column(
        Modifier.fillMaxWidth().padding(vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("Quick Settings tile", style = MaterialTheme.typography.bodyMedium)
                Text(
                    "Send your clipboard to Mac from the notification shade.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (Build.VERSION.SDK_INT >= 33 && activity != null) {
                TextButton(
                    onClick = { requestAddClipboardTile(activity) { _, msg -> feedback = msg } },
                    modifier = Modifier.heightIn(min = 48.dp),
                ) { Text("Add") }
            }
        }
        if (Build.VERSION.SDK_INT < 33 || activity == null) {
            Text(
                "Open Quick Settings → Edit and add Send to Mac.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        feedback?.let {
            Text(
                it,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

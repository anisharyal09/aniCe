// SPDX-License-Identifier: GPL-3.0-or-later
// Stores local Android access-control and notification preferences for built-in mirroring and scrcpy.
package io.github.anisharyal09.anice.features.screenmirroring

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

@Stable
class ScreenMirroringSettings(
    private val prefs: SharedPreferences,
    private val onChanged: () -> Unit = {},
) {
    constructor(context: Context, onChanged: () -> Unit = {}) : this(
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE),
        onChanged,
    )

    var allowMacInvites by mutableStateOf(prefs.getBoolean(KEY_ALLOW_MAC_INVITES, true))
        private set

    var allowRemoteScrcpy by mutableStateOf(prefs.getBoolean(KEY_ALLOW_REMOTE_SCRCPY, true))
        private set

    var notificationsEnabled by mutableStateOf(prefs.getBoolean(KEY_NOTIFICATIONS_ENABLED, true))
        private set

    fun updateAllowMacInvites(enabled: Boolean) {
        if (allowMacInvites == enabled) return
        allowMacInvites = enabled
        prefs.edit().putBoolean(KEY_ALLOW_MAC_INVITES, enabled).apply()
        onChanged()
    }

    fun updateAllowRemoteScrcpy(enabled: Boolean) {
        if (allowRemoteScrcpy == enabled) return
        allowRemoteScrcpy = enabled
        prefs.edit().putBoolean(KEY_ALLOW_REMOTE_SCRCPY, enabled).apply()
        onChanged()
    }

    fun updateNotificationsEnabled(enabled: Boolean) {
        if (notificationsEnabled == enabled) return
        notificationsEnabled = enabled
        prefs.edit().putBoolean(KEY_NOTIFICATIONS_ENABLED, enabled).apply()
        onChanged()
    }

    companion object {
        private const val PREFS_NAME = "anice_screen_mirroring"
        private const val KEY_ALLOW_MAC_INVITES = "allow_mac_invites"
        private const val KEY_ALLOW_REMOTE_SCRCPY = "allow_remote_scrcpy"
        private const val KEY_NOTIFICATIONS_ENABLED = "notifications_enabled"
    }
}

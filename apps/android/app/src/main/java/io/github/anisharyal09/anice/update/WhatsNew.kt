// SPDX-License-Identifier: GPL-3.0-or-later
// Presents offline highlights for the installed Android build.
package io.github.anisharyal09.anice.update

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.unit.dp
import io.github.anisharyal09.anice.BuildConfig

internal data class BundledWhatsNew(
    val releaseTag: String?,
    val headline: String,
    val notes: String,
) {
    fun appliesTo(installedVersion: String, developmentBuild: Boolean): Boolean {
        val tag = releaseTag ?: return developmentBuild
        return tag == "v$installedVersion" && UpdateVersion.parse(tag) != null
    }

    fun versionLabel(installedVersion: String): String = releaseTag ?: "v$installedVersion · Development build"

    val pageUrl: String get() = releaseTag?.let { "$RELEASE_ROOT/tag/$it" } ?: RELEASE_ROOT

    companion object {
        val current = BundledWhatsNew(
            releaseTag = "v1.2.0",
            headline = "Screen Mirroring, scrcpy, and a cleaner workspace",
            notes = """
                ## New

                - **scrcpy mirroring (Recommended):** Prefer scrcpy for smoother video, scrolling, and 1:1 control. Enable Advanced in Mac Settings → Features for USB and Wireless ADB mirroring (one-time Android Developer options setup), and start or stop it right from Android.
                - **Built-in Screen Mirroring (Beta):** Mirror your Android screen (with optional app audio) over encrypted local Wi-Fi into a native Mac window with optional Bluetooth mouse/keyboard control, live Stop rows, and notification Decline actions.
                - **Command Bar & quick actions:** Run `mirror`, `scrcpy`, `audio start`, or `msg` from Mac Command Bar (`⌃⌘A`), and stop active mirroring or scrcpy sessions from Home, Overview, or the menu-bar companion.

                ## Improved

                - **Navigation & UI:** Four-tab Android navigation (Home, Features, Devices, Settings), context-menu Quick access management, **Audio Sharing (Beta)** label, Material 3 segmented controls, Native Glass companion buttons, and refreshed Mac Dock and Android notification icons.
                - **Setup & fixes:** Smoother Android update-sheet scrolling, macOS 27.3 Event Posting (**System & App Protection Override**) guidance, direct Finder reveal from transfer notifications, plus tightened pairing, BLE teardown, session bounds, trust sync, and file transfer checks.
            """.trimIndent(),
        )

        fun highlightsFor(version: String, developmentBuild: Boolean): BundledWhatsNew? =
            if (developmentBuild) current
            else current.takeIf { it.appliesTo(version, developmentBuild = false) }

        val installed = highlightsFor(BuildConfig.VERSION_NAME, BuildConfig.DEBUG)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun WhatsNewSheet(notes: BundledWhatsNew, onDismiss: () -> Unit, onGitHub: (() -> Unit)?) {
    val density = LocalDensity.current
    val height = with(density) { LocalWindowInfo.current.containerSize.height.toDp() * 0.85f }
    val isolateSheetScroll = rememberSheetContentScrollIsolation()
    ModalBottomSheet(onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        CompositionLocalProvider(LocalDensity provides density) {
            Column(Modifier.fillMaxWidth().heightIn(max = height)) {
                UpdateSheetHeader("What’s new", notes.versionLabel(BuildConfig.VERSION_NAME), "Close What’s new", onDismiss)
                Spacer(Modifier.height(12.dp))
                HorizontalDivider(Modifier.padding(horizontal = 24.dp))
                Column(Modifier.weight(1f, fill = false).fillMaxWidth()
                    .nestedScroll(isolateSheetScroll)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 24.dp, vertical = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(notes.headline, style = MaterialTheme.typography.titleSmall)
                    ReleaseNotesBody(notes.notes, version = notes.releaseTag)
                }
                if (onGitHub != null) {
                    HorizontalDivider()
                    TextButton(
                        onClick = onGitHub,
                        modifier = Modifier.align(Alignment.End).padding(horizontal = 24.dp, vertical = 6.dp).heightIn(min = 48.dp),
                        shape = MaterialTheme.shapes.small,
                    ) { Text("View on GitHub") }
                }
            }
        }
    }
}

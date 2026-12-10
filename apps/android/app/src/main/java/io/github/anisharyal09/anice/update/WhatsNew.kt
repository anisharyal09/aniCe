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
            releaseTag = "v1.1.0",
            headline = "Desk Deck, clearer updates, and Mac shortcuts",
            notes = """
                ## Fixed

                - **Mac Desk Deck:** The audio output picker loads again. Tap **Refresh** if it doesn’t appear right away.

                ## Updates on Android

                - **Update review:** Read release notes above the download and install controls, or open the release on GitHub when notes aren’t available.
                - **Offline highlights:** Open **Settings → Updates → What’s new** anytime, including in store builds.

                ## New on Mac

                - **Command Bar & navigation:** Press **⌃⌘A** (default) or **⌘K** inside aniCe (`status`, `find`, `open messages`), use **⌘[ / ⌘]** or **Navigate** for Back and Forward, and check for updates from the **aniCe** menu.
            """.trimIndent(),
        )

        private val beta = BundledWhatsNew(
            releaseTag = "v1.1.0-beta.1",
            headline = "Desk Deck and Mac shortcuts",
            notes = """
                ## Fixed

                - **Mac Desk Deck:** The audio output list loads again.

                ## New on Mac

                - **Command Bar on Mac:** With an updated Mac, press **⌃⌘A** (default) while aniCe is running or **⌘K** inside aniCe. Try `status`, `find`, or `open messages`.

                ## Also worth trying

                - **Send from Quick Settings:** In phone **Settings → Features → Clipboard**, add the **Send to Mac** tile (Android 13+) to send copied text from the notification shade.
                - **Sync Do Not Disturb:** In phone **Settings → Do Not Disturb**, allow access and turn on **Sync phone DND to Mac**. On Mac, choose the On and Off Shortcuts.
                - **See phone alerts on Mac:** In phone **Settings → Notification sync**, enable access and pick apps under **Select apps**. Use **Mirror incoming calls** for supported calls. Some alerts offer action buttons on Mac.
            """.trimIndent(),
        )
        fun highlightsFor(version: String, developmentBuild: Boolean): BundledWhatsNew? =
            if (developmentBuild) current
            else listOf(current, beta).firstOrNull { it.appliesTo(version, developmentBuild = false) }

        val installed = highlightsFor(BuildConfig.VERSION_NAME, BuildConfig.DEBUG)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun WhatsNewSheet(notes: BundledWhatsNew, onDismiss: () -> Unit, onGitHub: (() -> Unit)?) {
    val density = LocalDensity.current
    val height = with(density) { LocalWindowInfo.current.containerSize.height.toDp() * 0.9f }
    ModalBottomSheet(onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        CompositionLocalProvider(LocalDensity provides density) {
            Column(Modifier.fillMaxWidth().heightIn(max = height)) {
                UpdateSheetHeader("What’s new", notes.versionLabel(BuildConfig.VERSION_NAME), "Close What’s new", onDismiss)
                Spacer(Modifier.height(12.dp))
                HorizontalDivider(Modifier.padding(horizontal = 24.dp))
                Column(Modifier.weight(1f, fill = false).fillMaxWidth().verticalScroll(rememberScrollState())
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

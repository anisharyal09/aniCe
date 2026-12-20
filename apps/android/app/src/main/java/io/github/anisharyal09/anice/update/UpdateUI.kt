// SPDX-License-Identifier: GPL-3.0-or-later
// Presents update review, release-check settings and the Android installation handoff.
package io.github.anisharyal09.anice.update

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.widget.Toast
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import io.github.anisharyal09.anice.app.PendingRequestRow
import io.github.anisharyal09.anice.ui.AutomaticConnectionToggle
import io.github.anisharyal09.anice.R
import java.util.Locale

@Composable
internal fun UpdateNotice(manager: AndroidUpdateManager) {
    if (!manager.inAppUpdatesEnabled) return
    val release by manager.available.collectAsState()
    val status by manager.status.collectAsState()
    val showing by manager.reviewing.collectAsState()
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(manager, lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME && manager.status.value == UpdateStatus.PermissionRequired &&
                context.packageManager.canRequestPackageInstalls()) manager.install()
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }
    release?.let { update ->
        PendingRequestRow("Update ${update.version.tag} available", "Review release notes and install", manager::review)
        if (showing) {
            UpdateReviewSheet(update, status, manager::dismissReview, { manager.skip(update.version) }, manager::cancel,
                onInstall = {
                    when (val state = status) {
                        UpdateStatus.PermissionRequired -> try {
                            context.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        } catch (_: Exception) { manager.settingsFailed() }
                        is UpdateStatus.AwaitingConfirmation -> try {
                            context.startActivity(state.intent); manager.confirmationOpened()
                        } catch (_: Exception) { manager.confirmationFailed() }
                        else -> manager.downloadAndInstall(update.version)
                    }
                },
                onGitHub = {
                    try {
                        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(update.pageUrl)))
                    } catch (_: ActivityNotFoundException) {
                        Toast.makeText(context, "No browser is available.", Toast.LENGTH_SHORT).show()
                    }
                })
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun UpdateReviewSheet(
    release: AvailableRelease,
    status: UpdateStatus,
    onDismiss: () -> Unit,
    onSkip: () -> Unit,
    onCancel: () -> Unit,
    onInstall: () -> Unit,
    onGitHub: () -> Unit,
) {
    val density = LocalDensity.current
    val height = with(density) { LocalWindowInfo.current.containerSize.height.toDp() * 0.85f }
    val notesScroll = rememberScrollState()
    val isolateSheetScroll = rememberSheetContentScrollIsolation()
    var moreActions by remember { mutableStateOf(false) }
    val dismissSheet = {
        moreActions = false
        onDismiss()
    }
    DisposableEffect(Unit) { onDispose { moreActions = false } }
    LaunchedEffect(release.version.tag) {
        notesScroll.scrollTo(0)
        moreActions = false
    }
    LaunchedEffect(status) {
        if (status is UpdateStatus.Failed || status == UpdateStatus.PermissionRequired || status is UpdateStatus.AwaitingConfirmation) {
            notesScroll.scrollTo(0)
        }
    }
    ModalBottomSheet(onDismissRequest = dismissSheet,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        // Native dialog and popup roots reset density; retain the app's text-size preference.
        CompositionLocalProvider(LocalDensity provides density) {
            Column(Modifier.fillMaxWidth().heightIn(max = height)) {
                UpdateSheetHeader("Review update", release.version.tag, "Close update review", dismissSheet)
                Spacer(Modifier.height(12.dp))
                HorizontalDivider(Modifier.padding(horizontal = 24.dp))
                Column(Modifier.weight(1f, fill = false).fillMaxWidth()
                    .nestedScroll(isolateSheetScroll)
                    .verticalScroll(notesScroll)
                    .padding(horizontal = 24.dp, vertical = 16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    UpdateReviewStatus(status)
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(
                            "Release notes",
                            Modifier.semantics { heading() },
                            style = MaterialTheme.typography.titleSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        ReleaseNotesBody(release.notes, version = release.version.tag) {
                            Text("No notes are available here for this version.", style = MaterialTheme.typography.bodyMedium)
                            TextButton(
                                onClick = onGitHub,
                                contentPadding = PaddingValues(horizontal = 0.dp),
                                shape = MaterialTheme.shapes.small,
                            ) {
                                Text("View release on GitHub", Modifier.weight(1f, fill = false))
                                Spacer(Modifier.width(8.dp))
                                Icon(painterResource(R.drawable.ic_external_link), contentDescription = null,
                                    modifier = Modifier.size(16.dp))
                            }
                        }
                    }
                }
                HorizontalDivider()
                Column(Modifier.fillMaxWidth().padding(horizontal = 24.dp).padding(top = 12.dp, bottom = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    when (status) {
                        is UpdateStatus.Downloading -> {
                            val total = status.total?.takeIf { it > 0 }
                            if (total == null) {
                                LinearProgressIndicator(Modifier.fillMaxWidth())
                            } else {
                                val progress by animateFloatAsState(
                                    (status.bytes.toDouble() / total).toFloat().coerceIn(0f, 1f),
                                    animationSpec = ProgressIndicatorDefaults.ProgressAnimationSpec, label = "Update download")
                                LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth())
                            }
                            Text(downloadSummary(status.bytes, total), style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        else -> Unit
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        val actionEnabled = status != UpdateStatus.Checking && status != UpdateStatus.Installing
                        FilledTonalButton(onClick = if (status is UpdateStatus.Downloading) onCancel else onInstall,
                            modifier = Modifier.weight(1f).heightIn(min = 48.dp),
                            shape = MaterialTheme.shapes.small,
                            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                            colors = io.github.anisharyal09.anice.ui.aniCeProminentButtonColors(),
                            enabled = actionEnabled) {
                            Text(when (status) {
                                UpdateStatus.PermissionRequired -> "Open Settings"
                                is UpdateStatus.AwaitingConfirmation -> "Continue installation"
                                is UpdateStatus.Downloading -> "Cancel download"
                                UpdateStatus.Installing -> "Preparing installation…"
                                else -> "Install update"
                            }, textAlign = TextAlign.Center)
                        }
                        Box {
                            TextButton(shape = MaterialTheme.shapes.small,
                                contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp),
                                onClick = { moreActions = true }) { Text("More") }
                            DropdownMenu(expanded = moreActions, onDismissRequest = { moreActions = false }) {
                                CompositionLocalProvider(LocalDensity provides density) {
                                    DropdownMenuItem(text = { Text("Skip version") }, onClick = { moreActions = false; onSkip() },
                                        enabled = status != UpdateStatus.Checking && status !is UpdateStatus.Downloading && status != UpdateStatus.Installing && status !is UpdateStatus.AwaitingConfirmation)
                                    DropdownMenuItem(text = { Text("View on GitHub") }, onClick = { moreActions = false; onGitHub() })
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun UpdateReviewStatus(status: UpdateStatus) {
    val (title, detail) = when (status) {
        UpdateStatus.PermissionRequired -> "Allow installation" to
            "Allow aniCe to install apps in Android Settings, then return here."
        UpdateStatus.Installing -> "Preparing the installer" to "Android will ask you to confirm the update."
        is UpdateStatus.AwaitingConfirmation -> "Confirm in Android" to
            "Android needs your confirmation to install this update."
        is UpdateStatus.Failed -> "Update needs attention" to status.message
        else -> return
    }
    val colors = MaterialTheme.colorScheme
    val failed = status is UpdateStatus.Failed
    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = if (failed) colors.errorContainer else colors.secondaryContainer,
        shape = MaterialTheme.shapes.small,
    ) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = MaterialTheme.typography.titleSmall,
                color = if (failed) colors.onErrorContainer else colors.onSecondaryContainer)
            Text(detail, style = MaterialTheme.typography.bodyMedium, color = colors.onSurface)
        }
    }
}

@Composable
internal fun rememberSheetContentScrollIsolation(): NestedScrollConnection = remember {
    // Absorb residual scroll and fling deltas from scrollable sheet content so Material 3's
    // ModalBottomSheet drag anchor does not jitter or bounce when scrolling release notes;
    // the drag handle and header still dismiss the sheet via swipe.
    object : NestedScrollConnection {
        override fun onPostScroll(
            consumed: Offset,
            available: Offset,
            source: NestedScrollSource,
        ): Offset = Offset(0f, available.y)

        override suspend fun onPostFling(consumed: Velocity, available: Velocity): Velocity =
            Velocity(0f, available.y)
    }
}

@Composable
internal fun UpdateSheetHeader(title: String, version: String, closeLabel: String, onClose: () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(start = 24.dp, end = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium)
            Surface(color = MaterialTheme.colorScheme.secondaryContainer, shape = MaterialTheme.shapes.small) {
                Text(version, Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                    style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.Medium)
            }
        }
        IconButton(onClick = onClose, modifier = Modifier.size(48.dp)) {
            Icon(painterResource(R.drawable.ic_close), contentDescription = closeLabel, Modifier.size(20.dp))
        }
    }
}

internal fun downloadSummary(bytes: Long, total: Long?): String {
    fun megabytes(value: Long) = String.format(Locale.getDefault(), "%.1f MB", value.coerceAtLeast(0L) / 1_000_000.0)
    return "Downloaded ${megabytes(bytes)}" + (total?.takeIf { it > 0 }?.let { " of ${megabytes(it)}" } ?: "")
}

@Composable
internal fun UpdateSettings(manager: AndroidUpdateManager) {
    val notes = BundledWhatsNew.installed
    val context = LocalContext.current
    val reviewing by manager.reviewing.collectAsState()
    var showingHighlights by remember { mutableStateOf(false) }
    val onWhatsNew = notes?.let { { showingHighlights = true } }
    if (manager.inAppUpdatesEnabled) {
        val beta by manager.includeBeta.collectAsState()
        val automaticChecks by manager.automaticChecks.collectAsState()
        val status by manager.status.collectAsState()
        val release by manager.available.collectAsState()
        UpdateSettingsContent(beta, automaticChecks, status, release?.version?.tag,
            manager::setIncludeBeta, manager::setAutomaticChecks, onCheck = { manager.check(force = true) },
            onWhatsNew = onWhatsNew)
    } else if (onWhatsNew != null) {
        Text("Updates are managed by your app store.", style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
        WhatsNewAction(onWhatsNew)
    }
    LaunchedEffect(reviewing) { if (reviewing) showingHighlights = false }
    if (showingHighlights && !reviewing && notes != null) {
        WhatsNewSheet(notes, onDismiss = { showingHighlights = false },
            onGitHub = if (manager.inAppUpdatesEnabled) {
                {
                    try {
                        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(notes.pageUrl)))
                    } catch (_: ActivityNotFoundException) {
                        Toast.makeText(context, "No browser is available.", Toast.LENGTH_SHORT).show()
                    }
                }
            } else null)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun UpdateSettingsContent(
    beta: Boolean,
    automaticChecks: Boolean,
    status: UpdateStatus,
    availableVersion: String?,
    onBetaChange: (Boolean) -> Unit,
    onAutomaticChecksChange: (Boolean) -> Unit,
    onCheck: () -> Unit,
    onWhatsNew: (() -> Unit)? = null,
) {
    var optionsExpanded by rememberSaveable { mutableStateOf(false) }
    BetaUpdatePreference(checked = beta, onCheckedChange = onBetaChange)
    val summary = when (val state = status) {
        UpdateStatus.Checking -> null
        UpdateStatus.UpToDate -> "You’re up to date."
        is UpdateStatus.Failed -> state.message
        is UpdateStatus.Downloading -> "Downloading update…"
        UpdateStatus.PermissionRequired -> "Allow installation in Android Settings."
        UpdateStatus.Installing -> "Preparing the Android installer…"
        is UpdateStatus.AwaitingConfirmation -> "Android needs your installation confirmation."
        UpdateStatus.Idle -> availableVersion?.let { "Update $it is available." }
    }
    val idle = status != UpdateStatus.Checking && status !is UpdateStatus.Downloading &&
        status != UpdateStatus.Installing && status !is UpdateStatus.AwaitingConfirmation &&
        status != UpdateStatus.PermissionRequired
    if (summary != null) {
        Text(summary, Modifier.fillMaxWidth().padding(top = 4.dp),
            style = MaterialTheme.typography.bodySmall,
            color = if (status is UpdateStatus.Failed) MaterialTheme.colorScheme.error
                else MaterialTheme.colorScheme.onSurfaceVariant)
    }
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val density = LocalDensity.current
        val textMeasurer = rememberTextMeasurer()
        val optionsWidth = with(density) {
            textMeasurer.measure("More options", MaterialTheme.typography.labelMedium).size.width.toDp()
        } + 20.dp // Chevron and the 4 dp label gap.
        val checkLabel = if (status == UpdateStatus.Checking) "Checking…" else "Check for updates"
        val checkWidth = with(density) {
            textMeasurer.measure(checkLabel, MaterialTheme.typography.labelLarge).size.width.toDp()
        } + if (status == UpdateStatus.Checking) 20.dp else 0.dp
        val spacing = 12.dp
        val highlightsWidth = if (onWhatsNew == null) 0.dp else
            maxOf(ButtonDefaults.MinWidth, with(density) {
                textMeasurer.measure("What’s new", MaterialTheme.typography.labelLarge).size.width.toDp()
            }) + spacing
        val checkActions: @Composable () -> Unit = {
            if (onWhatsNew != null) WhatsNewAction(onWhatsNew)
            UpdateCheckAction(status, idle, onCheck)
        }
        if (maxWidth < optionsWidth + maxOf(ButtonDefaults.MinWidth, checkWidth) + highlightsWidth + 8.dp) {
            Column(Modifier.fillMaxWidth()) {
                UpdateOptionsDisclosure(optionsExpanded) { optionsExpanded = !optionsExpanded }
                FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(spacing, Alignment.End)) {
                    checkActions()
                }
            }
        } else {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween) {
                UpdateOptionsDisclosure(optionsExpanded) { optionsExpanded = !optionsExpanded }
                Row(horizontalArrangement = Arrangement.spacedBy(spacing)) { checkActions() }
            }
        }
    }
    if (optionsExpanded) {
        AutomaticConnectionToggle(
            checked = automaticChecks,
            enabled = true,
            onCheckedChange = onAutomaticChecksChange,
            label = "Check for updates automatically",
            description = if (automaticChecks) "Checks once daily and on launch when due."
                else "Manual checks remain available.",
            compact = true,
            descriptionBottomPadding = 0.dp,
        )
    } else if (!automaticChecks) {
        Text("Automatic checks are off.", style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun WhatsNewAction(onClick: () -> Unit) {
    TextButton(
        onClick = onClick,
        shape = MaterialTheme.shapes.small,
        colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.onSurfaceVariant),
        contentPadding = PaddingValues(0.dp),
        modifier = Modifier.heightIn(min = 48.dp),
    ) { Text("What’s new") }
}

@Composable
private fun UpdateOptionsDisclosure(expanded: Boolean, onClick: () -> Unit) {
    val layoutDirection = LocalLayoutDirection.current
    TextButton(
        onClick = onClick,
        shape = MaterialTheme.shapes.small,
        colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.onSurfaceVariant),
        contentPadding = PaddingValues(0.dp),
        modifier = Modifier.heightIn(min = 48.dp)
            .semantics { stateDescription = if (expanded) "Expanded" else "Collapsed" },
    ) {
        Text("More options", style = MaterialTheme.typography.labelMedium)
        Spacer(Modifier.width(4.dp))
        Icon(painterResource(R.drawable.ic_chevron_forward), contentDescription = null,
            modifier = Modifier.size(16.dp).graphicsLayer(
                rotationZ = if (!expanded) 0f else if (layoutDirection == LayoutDirection.Ltr) 90f else -90f))
    }
}

@Composable
private fun UpdateCheckAction(status: UpdateStatus, enabled: Boolean, onClick: () -> Unit) {
    TextButton(
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier.heightIn(min = 48.dp),
        contentPadding = PaddingValues(0.dp),
    ) {
        if (status == UpdateStatus.Checking) {
            CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp)
            Spacer(Modifier.width(6.dp))
            Text("Checking…")
        } else {
            Text("Check for updates")
        }
    }
}

@Composable
internal fun BetaUpdatePreference(checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    var confirming by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(checked) { if (checked) confirming = false }
    AutomaticConnectionToggle(
        checked = checked,
        enabled = true,
        onCheckedChange = { requested ->
            if (requested && !checked) confirming = true else if (!requested) onCheckedChange(false)
        },
        label = "Include beta releases",
        description = if (checked) "Turning this off keeps your installed version."
            else "Get early builds and help test aniCe.",
        compact = true,
        descriptionBottomPadding = 0.dp,
    )
    if (confirming && !checked) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text("Try beta updates?") },
            text = {
                Text("You’ll be helping test aniCe. Beta builds may have bugs, interrupt connections or file transfers, " +
                    "and occasionally need recovery or re-adding trusted devices. " +
                    "Normal updates are intended to keep your settings and pairings.",
                    modifier = Modifier.heightIn(max = 360.dp).verticalScroll(rememberScrollState()))
            },
            confirmButton = {
                TextButton(onClick = { confirming = false; onCheckedChange(true) }) { Text("Enable beta updates") }
            },
            dismissButton = {
                TextButton(onClick = { confirming = false }) { Text("Not now") }
            },
        )
    }
}

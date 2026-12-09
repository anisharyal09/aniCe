// SPDX-License-Identifier: GPL-3.0-or-later
// Checks update ownership, review, beta consent and About layout on isolated emulators.
package io.github.anisharyal09.anice.app

import android.Manifest
import android.app.Notification
import android.app.NotificationManager
import android.content.Intent
import android.content.SharedPreferences
import android.content.ComponentName
import android.app.job.JobInfo
import android.app.job.JobScheduler
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Rect
import android.os.Build
import android.os.ParcelFileDescriptor
import android.view.accessibility.AccessibilityNodeInfo
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.UriHandler
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.core.view.accessibility.AccessibilityNodeInfoCompat
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.anisharyal09.anice.BuildConfig
import io.github.anisharyal09.anice.MainActivity
import io.github.anisharyal09.anice.features.nowplaying.MediaController
import io.github.anisharyal09.anice.features.nowplaying.MediaView
import io.github.anisharyal09.anice.features.transfer.TransferController
import io.github.anisharyal09.anice.features.transfer.TransferView
import io.github.anisharyal09.anice.ui.theme.AniCeTheme
import io.github.anisharyal09.anice.update.AndroidUpdateManager
import io.github.anisharyal09.anice.update.AvailableRelease
import io.github.anisharyal09.anice.update.BetaUpdatePreference
import io.github.anisharyal09.anice.update.BundledWhatsNew
import io.github.anisharyal09.anice.update.DiscoveryResult
import io.github.anisharyal09.anice.update.RELEASE_ROOT
import io.github.anisharyal09.anice.update.ReleaseDiscovery
import io.github.anisharyal09.anice.update.ReleaseNotes
import io.github.anisharyal09.anice.update.ReleaseResponse
import io.github.anisharyal09.anice.update.ReleaseTransport
import io.github.anisharyal09.anice.update.UpdateNotice
import io.github.anisharyal09.anice.update.UpdateReviewSheet
import io.github.anisharyal09.anice.update.UpdateSettings
import io.github.anisharyal09.anice.update.UpdateSettingsContent
import io.github.anisharyal09.anice.update.UpdateStatus
import io.github.anisharyal09.anice.update.UpdateVersion
import io.github.anisharyal09.anice.update.UpdateCheckService
import io.github.anisharyal09.anice.update.UpdateNotification
import io.github.anisharyal09.anice.update.UPDATE_JOB_ID
import kotlinx.coroutines.Job
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.io.File
import java.net.URI
import java.net.URLDecoder
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.abs
import kotlin.math.ceil
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.Rule
import io.github.anisharyal09.anice.ui.EmulatorPresentationRule
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class SettingsRefinementTests {
    @get:Rule val presentation: org.junit.rules.TestRule = EmulatorPresentationRule()

    @Suppress("DEPRECATION") // Checked-state access remains available on the minimum API.
    @Test fun compactCapsuleKeepsOneSwitchActionAndAccessibleRowAtEveryTextSize() {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        runner.uiAutomation
        for (dark in listOf(false, true)) {
            for (scale in listOf(0.8f, 1.2f)) {
                for (direction in listOf(LayoutDirection.Ltr, LayoutDirection.Rtl)) {
                    val activity = runner.startActivitySync(
                        Intent(runner.targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    ) as MainActivity
                    val checked = mutableStateOf(false)
                    val enabled = mutableStateOf(true)
                    val changes = AtomicInteger()
                    try {
                        val drawn = CountDownLatch(1)
                        runner.runOnMainSync {
                            activity.setContent {
                                Fixture(dark, scale) {
                                    CompositionLocalProvider(LocalLayoutDirection provides direction) {
                                        Column(Modifier.widthIn(max = 300.dp).fillMaxWidth().padding(12.dp)) {
                                            io.github.anisharyal09.anice.ui.AutomaticConnectionToggle(
                                                checked = checked.value, enabled = enabled.value,
                                                onCheckedChange = { checked.value = it; changes.incrementAndGet() },
                                                label = "Capsule preference fixture",
                                                description = "Helper belongs to the same switch.", compact = true,
                                            )
                                        }
                                    }
                                }
                                SideEffect { activity.window.decorView.postOnAnimation { drawn.countDown() } }
                            }
                        }
                        assertTrue(drawn.await(10, TimeUnit.SECONDS))
                        idle()
                        awaitLabel("Capsule preference fixture")
                        val toggle = clickable(find(root(), "Capsule preference fixture"))
                        assertNotNull(toggle)
                        // Compose exposes a switch role description, not android.widget.Switch.
                        assertTrue("The row retains the native switch role", hasSwitchRole(toggle))
                        assertTrue(toggle!!.isCheckable)
                        assertFalse(toggle.isChecked)
                        if (Build.VERSION.SDK_INT >= 30) assertEquals("Off", toggle.stateDescription?.toString())
                        assertTrue(bounds(toggle).height() >= (48 * activity.resources.displayMetrics.density).toInt())
                        assertEquals(0, changes.get())
                        click("Capsule preference fixture")
                        assertTrue(checked.value)
                        assertEquals(1, changes.get())
                        if (Build.VERSION.SDK_INT >= 30) {
                            assertEquals("On", clickable(find(root(), "Capsule preference fixture"))!!.stateDescription?.toString())
                        }
                        click("Helper belongs to the same switch.")
                        assertFalse(checked.value)
                        assertEquals(2, changes.get())
                        runner.runOnMainSync { enabled.value = false }
                        idle()
                        awaitDisabled("Capsule preference fixture")
                        val disabled = checkable(find(root(), "Capsule preference fixture"))
                        assertNotNull("The disabled preference keeps its checkable row", disabled)
                        assertFalse(disabled!!.isEnabled)
                        val area = bounds(disabled)
                        ParcelFileDescriptor.AutoCloseInputStream(runner.uiAutomation.executeShellCommand(
                            "input tap ${area.centerX()} ${area.centerY()}"
                        )).use { it.readBytes() }
                        idle()
                        assertFalse(checked.value)
                        assertEquals(2, changes.get())
                        disabled.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                        idle()
                        assertFalse(checked.value)
                        assertEquals("Disabled accessibility activation must not reach the owner", 2, changes.get())
                        capture("soft-switch-${if (dark) "dark" else "light"}-${(scale * 100).toInt()}-$direction")
                    } finally {
                        runner.runOnMainSync { activity.finish() }
                        runner.waitForIdleSync()
                    }
                }
            }
        }
    }

    @Test fun permissionRowsKeepGrantedDetailsOutOfAllAndReflowAtLargeText() {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        runner.uiAutomation
        var captures = 0
        for (dark in listOf(false, true)) {
            for (scale in listOf(0.8f, 1.2f, 2f)) {
                val activity = runner.startActivitySync(
                    Intent(runner.targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                ) as MainActivity
                val showGranted = mutableStateOf(false)
                val allowed = mutableStateOf(true)
                val requests = AtomicInteger()
                try {
                    val drawn = CountDownLatch(1)
                    runner.runOnMainSync {
                        activity.setContent {
                            Fixture(dark, scale) {
                                Column(Modifier.widthIn(max = 300.dp).fillMaxWidth().padding(12.dp)) {
                                    Text(if (showGranted.value) "Permissions fixture" else "All fixture")
                                    io.github.anisharyal09.anice.ui.PermissionStatusRow(
                                        "Notification Access", allowed.value, "Mirror selected phone alerts.",
                                        showGranted.value,
                                    ) {
                                        TextButton(onClick = { requests.incrementAndGet() },
                                            modifier = Modifier.defaultMinSize(minHeight = 32.dp),
                                            contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp)) {
                                            Text("Allow access fixture")
                                        }
                                    }
                                    Text("Following settings fixture")
                                }
                            }
                            SideEffect { activity.window.decorView.postOnAnimation { drawn.countDown() } }
                        }
                    }
                    assertTrue(drawn.await(10, TimeUnit.SECONDS))
                    idle()
                    awaitLabel("All fixture")
                    assertNull(find(root(), "Notification Access"))
                    assertNull(find(root(), "Mirror selected phone alerts."))
                    runner.runOnMainSync { allowed.value = false }
                    awaitLabel("Notification Access")
                    awaitLabel("Not allowed")
                    awaitLabel("Allow access fixture")
                    assertNull(find(root(), "Mirror selected phone alerts."))
                    click("Allow access fixture")
                    assertEquals(1, requests.get())
                    runner.runOnMainSync { allowed.value = true }
                    awaitNoLabel("Notification Access")
                    assertNull(find(root(), "Allow access fixture"))
                    runner.runOnMainSync { showGranted.value = true }
                    awaitLabel("Notification Access")
                    awaitLabel("Allowed")
                    awaitLabel("Mirror selected phone alerts.")
                    val title = bounds(find(root(), "Notification Access"))
                    val status = bounds(find(root(), "Allowed"))
                    val purpose = bounds(find(root(), "Mirror selected phone alerts."))
                    assertTrue("Title and status must not overlap", title.right <= status.left)
                    assertTrue("Purpose belongs below the name/status row",
                        purpose.top >= maxOf(title.bottom, status.bottom))
                    assertTrue("Permission row remains inside its narrow viewport",
                        purpose.right <= bounds(root()).right && status.right <= bounds(root()).right)
                    assertNull(find(root(), "Allow access fixture"))
                    capture("permissions-${if (dark) "dark" else "light"}-${(scale * 100).toInt()}")
                    captures++
                } finally {
                    runner.runOnMainSync { activity.finish() }
                    runner.waitForIdleSync()
                }
            }
        }
        assertEquals(6, captures)
    }

    @Test fun automaticUpdateOptionIsCollapsedAndManualChecksStayAvailableWhenOff() {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        runner.uiAutomation
        for (dark in listOf(false, true)) {
            for (scale in listOf(0.8f, 1f, 1.2f)) {
                for (width in listOf(300.dp, 600.dp)) {
                    val activity = runner.startActivitySync(
                        Intent(runner.targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    ) as MainActivity
                    val automatic = mutableStateOf(true)
                    val changes = AtomicInteger()
                    val checks = AtomicInteger()
                    try {
                        val drawn = CountDownLatch(1)
                        runner.runOnMainSync {
                            activity.setContent {
                                Fixture(dark, scale) {
                                    Column(Modifier.widthIn(max = width).fillMaxWidth().padding(12.dp)) {
                                        Text("Updates", style = MaterialTheme.typography.titleMedium)
                                        UpdateSettingsContent(false, automatic.value, UpdateStatus.Idle, null, {}, {
                                            automatic.value = it
                                            changes.incrementAndGet()
                                        }, { checks.incrementAndGet() })
                                    }
                                }
                                SideEffect { activity.window.decorView.postOnAnimation { drawn.countDown() } }
                            }
                        }
                        assertTrue(drawn.await(10, TimeUnit.SECONDS))
                        idle()
                        val label = "Check for updates automatically"
                        awaitLabel("More options")
                        assertNull(find(root(), label))
                        assertTrue(automatic.value)
                        val disclosure = clickable(find(root(), "More options"))
                        assertTrue(bounds(disclosure).height() >= (48 * activity.resources.displayMetrics.density).toInt())
                        val checkAction = bounds(clickable(find(root(), "Check for updates")))
                        val optionsAction = bounds(disclosure)
                        assertTrue("More options uses the empty leading space beside manual checking",
                            optionsAction.right <= checkAction.left)
                        assertEquals("Both compact actions share one row at supported text sizes",
                            optionsAction.centerY().toFloat(), checkAction.centerY().toFloat(),
                            3 * activity.resources.displayMetrics.density)
                        if (Build.VERSION.SDK_INT >= 30) assertEquals("Collapsed", disclosure!!.stateDescription?.toString())
                        capture("automatic-updates-collapsed-${if (dark) "dark" else "light"}-${(scale * 100).toInt()}-${width.value.toInt()}")
                        click("More options")
                        awaitLabel(label)
                        val toggle = clickable(find(root(), label))
                        assertNotNull(toggle)
                        assertTrue(toggle!!.isCheckable)
                        assertTrue(toggle.isChecked)
                        assertTrue(bounds(toggle).height() >= (48 * activity.resources.displayMetrics.density).toInt())
                        assertTrue(bounds(toggle).bottom <= bounds(root()).bottom)
                        click(label)
                        assertFalse(automatic.value)
                        assertEquals(1, changes.get())
                        awaitLabel("Manual checks remain available.")
                        capture("automatic-updates-off-${if (dark) "dark" else "light"}-${(scale * 100).toInt()}-${width.value.toInt()}")
                        click("More options")
                        awaitNoLabel(label)
                        awaitLabel("Automatic checks are off.")
                        click("Check for updates")
                        assertEquals(1, checks.get())
                        assertFalse(automatic.value)
                        click("More options")
                        awaitLabel(label)
                        click(label)
                        assertTrue(automatic.value)
                        assertEquals(2, changes.get())
                        awaitLabel("Checks once daily and on launch when due.")
                        assertNull(find(root(), "Nepal time"))
                    } finally {
                        runner.runOnMainSync { activity.finish() }
                        runner.waitForIdleSync()
                    }
                }
            }
        }
    }

    @Test fun updateOptionsKeepLeadingAlignmentAndExpandedStateWhenActionsReflow() {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        runner.uiAutomation
        val activity = runner.startActivitySync(
            Intent(runner.targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ) as MainActivity
        val scale = mutableFloatStateOf(1f)
        val direction = mutableStateOf(LayoutDirection.Ltr)
        try {
            val drawn = CountDownLatch(1)
            val rtlDrawn = CountDownLatch(1)
            runner.runOnMainSync {
                activity.setContent {
                    val layoutDirection = direction.value
                    Fixture(true, scale.floatValue) {
                        CompositionLocalProvider(LocalLayoutDirection provides layoutDirection) {
                            Column(Modifier.widthIn(max = 300.dp).fillMaxWidth().padding(12.dp)) {
                                UpdateSettingsContent(false, true, UpdateStatus.Idle, null, {}, {}, {})
                            }
                        }
                    }
                    SideEffect {
                        activity.window.decorView.postOnAnimation {
                            if (layoutDirection == LayoutDirection.Rtl) rtlDrawn.countDown() else drawn.countDown()
                        }
                    }
                }
            }
            assertTrue(drawn.await(10, TimeUnit.SECONDS))
            idle()
            click("More options")
            awaitLabel("Checks once daily and on launch when due.")
            runner.runOnMainSync { scale.floatValue = 2f }
            idle()
            capture("automatic-updates-reflow-dark-200")
            awaitLabel("Check for updates automatically")
            awaitLabel("More options")
            awaitLabel("Check for updates")
            val largeTree = root()
            val options = bounds(clickable(find(largeTree, "More options")))
            val check = bounds(clickable(find(largeTree, "Check for updates")))
            assertTrue("Large text reflows actions instead of overlapping", options.bottom <= check.top)
            capture("automatic-updates-reflow-dark-200")
            runner.runOnMainSync { scale.floatValue = 1.2f; direction.value = LayoutDirection.Rtl }
            assertTrue("The RTL settings fixture did not draw", rtlDrawn.await(10, TimeUnit.SECONDS))
            idle()
            awaitLabel("Checks once daily and on launch when due.")
            awaitLabel("More options")
            awaitLabel("Check for updates")
            val rtlTree = root()
            val rtlOptions = bounds(clickable(find(rtlTree, "More options")))
            val rtlCheck = bounds(clickable(find(rtlTree, "Check for updates")))
            assertTrue("More options follows the leading edge in RTL: options=$rtlOptions check=$rtlCheck",
                rtlCheck.right <= rtlOptions.left)
            assertEquals(rtlOptions.centerY().toFloat(), rtlCheck.centerY().toFloat(),
                3 * activity.resources.displayMetrics.density)
            capture("automatic-updates-rtl-dark-120")
        } finally {
            runner.runOnMainSync { activity.finish() }
            runner.waitForIdleSync()
        }
    }

    @Test fun automaticOptOutCancelsScheduledJobsAndPersistsWithoutBlockingManualChecks() = runBlocking {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        val preferences = runner.targetContext.getSharedPreferences("update-test-${UUID.randomUUID()}", 0)
        val scheduler = runner.targetContext.getSystemService(JobScheduler::class.java)
        assumeTrue("Do not replace another preview's update job", scheduler.getPendingJob(UPDATE_JOB_ID) == null)
        val calls = AtomicInteger()
        lateinit var manager: AndroidUpdateManager
        var check: Job? = null
        try {
            assertEquals(JobScheduler.RESULT_SUCCESS, scheduler.schedule(
                JobInfo.Builder(UPDATE_JOB_ID, ComponentName(runner.targetContext, UpdateCheckService::class.java))
                    .setMinimumLatency(86_400_000L).build()))
            assertNotNull(scheduler.getPendingJob(UPDATE_JOB_ID))
            runner.runOnMainSync {
                manager = AndroidUpdateManager(runner.targetContext, ReleaseDiscovery(preferences, ReleaseTransport { _, _, _ ->
                    calls.incrementAndGet()
                    ReleaseResponse(200, "[]")
                }), automaticLifecycleEnabled = true)
                assertTrue(manager.automaticChecks.value)
                manager.setAutomaticChecks(false)
                assertNull(manager.check())
                manager.foregroundStarted()
                manager.dismissReview()
                manager.setIncludeBeta(true)
                manager.scheduleNextCheck()
            }
            runner.waitForIdleSync()
            assertNull(scheduler.getPendingJob(UPDATE_JOB_ID))
            assertEquals(0, calls.get())
            runner.runOnMainSync {
                val restarted = AndroidUpdateManager(runner.targetContext, ReleaseDiscovery(preferences))
                assertFalse(restarted.automaticChecks.value)
                assertNull(restarted.check())
                check = manager.check(force = true)
            }
            withTimeout(5000) { check!!.join() }
            assertEquals(1, calls.get())
            assertEquals(UpdateStatus.UpToDate, manager.status.value)
            assertFalse(manager.automaticChecks.value)
            assertNull(scheduler.getPendingJob(UPDATE_JOB_ID))
            runner.runOnMainSync {
                // An already-completed evening arms tomorrow's job instead of an immediate one the preview service cancels.
                assertTrue(preferences.edit().putLong("last_success", System.currentTimeMillis()).commit())
                manager.setAutomaticChecks(true)
                assertTrue(AndroidUpdateManager(runner.targetContext, ReleaseDiscovery(preferences)).automaticChecks.value)
                manager.foregroundStopped()
            }
            assertNotNull("Re-enabling recreates the real native update job", scheduler.getPendingJob(UPDATE_JOB_ID))
            runner.runOnMainSync { manager.setAutomaticChecks(false) }
            assertNull(scheduler.getPendingJob(UPDATE_JOB_ID))
        } finally {
            check?.join()
            scheduler.cancel(UPDATE_JOB_ID)
            assertTrue(preferences.edit().clear().commit())
        }
    }

    @Test fun launchAndNativeJobUseSavedOptOutAndResumeWhenEnabled() = runBlocking {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        val preferences = runner.targetContext.getSharedPreferences("update-test-${UUID.randomUUID()}", 0)
        val scheduler = runner.targetContext.getSystemService(JobScheduler::class.java)
        assumeTrue("Do not replace another preview's update job", scheduler.getPendingJob(UPDATE_JOB_ID) == null)
        val calls = AtomicInteger()
        val requested = CompletableDeferred<Unit>()
        lateinit var manager: AndroidUpdateManager
        var initialized = false
        try {
            assertTrue(preferences.edit().putBoolean("automatic_checks", false).commit())
            runner.runOnMainSync {
                manager = AndroidUpdateManager(runner.targetContext, ReleaseDiscovery(preferences, ReleaseTransport { _, _, _ ->
                    calls.incrementAndGet()
                    requested.complete(Unit)
                    ReleaseResponse(200, "[]")
                }), automaticLifecycleEnabled = true)
                initialized = true
                manager.foregroundStarted()
                manager.scheduleNextCheck()
            }
            runner.waitForIdleSync()
            assertEquals(0, calls.get())
            assertNull(scheduler.getPendingJob(UPDATE_JOB_ID))
            runner.runOnMainSync {
                manager.setAutomaticChecks(true)
                // The preview service treats this build as non-production; drop the immediate overdue job
                // so the foreground check below owns the request and the next job is the real deadline.
                scheduler.cancel(UPDATE_JOB_ID)
            }
            withTimeout(5000) { requested.await(); manager.status.first { it == UpdateStatus.UpToDate } }
            runner.waitForIdleSync()
            assertEquals(1, calls.get())
            // The successful check moved the deadline to tomorrow; arm and inspect the real persisted job.
            runner.runOnMainSync {
                scheduler.cancel(UPDATE_JOB_ID)
                manager.scheduleNextCheck()
            }
            val job = requireNotNull(scheduler.getPendingJob(UPDATE_JOB_ID))
            assertTrue(job.isPersisted)
            assertEquals(JobInfo.NETWORK_TYPE_ANY, job.networkType)
            runner.runOnMainSync {
                manager.setAutomaticChecks(false)
                manager.foregroundStopped()
            }
            assertNull(scheduler.getPendingJob(UPDATE_JOB_ID))
            assertFalse(AndroidUpdateManager(runner.targetContext, ReleaseDiscovery(preferences)).automaticChecks.value)
        } finally {
            runner.runOnMainSync { if (initialized) manager.setAutomaticChecks(false) }
            scheduler.cancel(UPDATE_JOB_ID)
            assertTrue(preferences.edit().clear().commit())
        }
    }

    @Test fun settingsSwitchStopsNativeSchedulingAndManualCheckUsesTheSameOwner() = runBlocking {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        val preferences = runner.targetContext.getSharedPreferences("update-test-${UUID.randomUUID()}", 0)
        val scheduler = runner.targetContext.getSystemService(JobScheduler::class.java)
        assumeTrue("Do not replace another preview's update job", scheduler.getPendingJob(UPDATE_JOB_ID) == null)
        val activity = runner.startActivitySync(
            Intent(runner.targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ) as MainActivity
        val calls = AtomicInteger()
        lateinit var manager: AndroidUpdateManager
        try {
            val drawn = CountDownLatch(1)
            assertTrue(preferences.edit().putLong("last_success", System.currentTimeMillis()).commit())
            runner.runOnMainSync {
                manager = AndroidUpdateManager(runner.targetContext, ReleaseDiscovery(preferences, ReleaseTransport { _, _, _ ->
                    calls.incrementAndGet()
                    ReleaseResponse(200, "[]")
                }), automaticLifecycleEnabled = true)
                manager.scheduleNextCheck()
                activity.setContent {
                    Fixture(true, 1f) {
                        Column(Modifier.fillMaxWidth().padding(12.dp)) {
                            io.github.anisharyal09.anice.update.UpdateSettings(manager)
                        }
                    }
                    SideEffect { activity.window.decorView.postOnAnimation { drawn.countDown() } }
                }
            }
            assertTrue(drawn.await(10, TimeUnit.SECONDS))
            idle()
            assertNotNull(scheduler.getPendingJob(UPDATE_JOB_ID))
            click("More options")
            awaitLabel("Check for updates automatically")
            click("Check for updates automatically")
            assertFalse(manager.automaticChecks.value)
            assertFalse(preferences.getBoolean("automatic_checks", true))
            assertNull(scheduler.getPendingJob(UPDATE_JOB_ID))
            runner.runOnMainSync {
                assertNull(manager.check())
                manager.foregroundStarted()
            }
            idle()
            assertEquals(0, calls.get())
            click("Check for updates")
            withTimeout(5000) { manager.status.first { it == UpdateStatus.UpToDate } }
            assertEquals(1, calls.get())
            assertNull(scheduler.getPendingJob(UPDATE_JOB_ID))
            assertFalse(manager.automaticChecks.value)
        } finally {
            runner.runOnMainSync { activity.finish() }
            scheduler.cancel(UPDATE_JOB_ID)
            assertTrue(preferences.edit().clear().commit())
        }
    }

    @Test fun whatsNewOpensBundledNotesWithoutCheckingForUpdates() {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        val context = runner.targetContext
        val name = "whats-new-test-${UUID.randomUUID()}"
        val preferences = context.getSharedPreferences(name, 0)
        val notes = requireNotNull(BundledWhatsNew.installed)
        val calls = AtomicInteger()
        val layouts = listOf(Triple(false, 1f, 360), Triple(true, 1.2f, 280))
        try {
            for (directUpdates in listOf(true, false)) for ((dark, scale, width) in layouts) {
                val activity = runner.startActivitySync(
                    Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                ) as MainActivity
                try {
                    runner.runOnMainSync {
                        val manager = AndroidUpdateManager(context, ReleaseDiscovery(preferences, ReleaseTransport { _, _, _ ->
                            calls.incrementAndGet()
                            ReleaseResponse(200, "[]")
                        }), inAppUpdatesEnabled = directUpdates, automaticLifecycleEnabled = false)
                        activity.setContent {
                            Fixture(dark, scale) {
                                Column(Modifier.widthIn(max = width.dp).fillMaxWidth().padding(12.dp)) {
                                    UpdateSettings(manager)
                                }
                            }
                        }
                    }
                    idle()
                    awaitLabel("What’s new")
                    if (directUpdates) {
                        val highlights = bounds(clickable(find(root(), "What’s new")))
                        val check = bounds(clickable(find(root(), "Check for updates")))
                        assertTrue("The update actions must not overlap", !Rect.intersects(highlights, check))
                    } else {
                        awaitLabel("Updates are managed by your app store.")
                        assertNull(find(root(), "Check for updates"))
                        assertNull(find(root(), "Include beta releases"))
                    }
                    click("What’s new")
                    awaitLabel(notes.headline)
                    awaitLabel(notes.versionLabel(BuildConfig.VERSION_NAME))
                    if (directUpdates) awaitLabel("View on GitHub")
                    else assertNull(find(root(), "View on GitHub"))
                    capture("whats-new-${if (dark) "dark" else "light"}-${width}-${if (directUpdates) "direct" else "store"}")
                    if (dark) pressBack() else click("Close What’s new")
                    awaitNoLabel(notes.headline)
                    assertEquals("Reading bundled highlights must not check for a release", 0, calls.get())
                } finally {
                    runner.runOnMainSync { activity.finish() }
                    runner.waitForIdleSync()
                }
            }
        } finally {
            context.deleteSharedPreferences(name)
        }
    }

    @Test fun disablingAutomaticChecksCancelsOnlyAutomaticMetadataAndPreservesQueuedManualChecks() = runBlocking {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        val cases = listOf(
            Triple(false, false, false), Triple(true, false, false), Triple(false, true, false),
            Triple(false, false, true), Triple(false, true, true),
        )
        for ((manual, queuedManual, betaChange) in cases) {
            val preferences = runner.targetContext.getSharedPreferences("update-test-${UUID.randomUUID()}", 0)
            val started = CountDownLatch(1)
            val resume = CountDownLatch(1)
            val calls = AtomicInteger()
            lateinit var manager: AndroidUpdateManager
            var check: Job? = null
            try {
                runner.runOnMainSync {
                    manager = AndroidUpdateManager(runner.targetContext, ReleaseDiscovery(preferences, ReleaseTransport { _, _, _ ->
                        if (calls.incrementAndGet() == 1) {
                            started.countDown()
                            check(resume.await(5, TimeUnit.SECONDS))
                        }
                        ReleaseResponse(200, "[]")
                    }))
                    check = manager.check(force = manual)
                }
                assertTrue(started.await(5, TimeUnit.SECONDS))
                runner.runOnMainSync {
                    if (queuedManual) manager.check(force = true)
                    if (betaChange) manager.setIncludeBeta(true)
                    manager.setAutomaticChecks(false)
                }
                resume.countDown()
                withTimeout(5000) { check!!.join() }
                if (queuedManual) {
                    withTimeout(5000) { manager.status.first { it == UpdateStatus.UpToDate } }
                }
                if (manual || queuedManual) {
                    assertEquals(UpdateStatus.UpToDate, manager.status.value)
                    assertTrue(preferences.contains("last_success"))
                } else {
                    assertEquals(UpdateStatus.Idle, manager.status.value)
                    assertFalse(preferences.contains("cached_releases"))
                    assertFalse(preferences.contains("last_success"))
                }
                assertEquals(0, preferences.getInt("failures", 0))
                assertFalse(manager.automaticChecks.value)
                assertEquals(if (queuedManual) 2 else 1, calls.get())
            } finally {
                resume.countDown()
                check?.join()
                assertTrue(preferences.edit().clear().commit())
            }
        }
    }

    @Suppress("DEPRECATION")
    @Test fun betaOptInRequiresConfirmationAndCancelOrBackPreservesTheSetting() {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        runner.uiAutomation
        for (dark in listOf(false, true)) {
            val activity = runner.startActivitySync(
                Intent(runner.targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            ) as MainActivity
            val beta = mutableStateOf(false)
            val enables = AtomicInteger()
            val disables = AtomicInteger()
            try {
                val drawn = CountDownLatch(1)
                runner.runOnMainSync {
                    activity.setContent {
                        Fixture(dark, 1f) {
                            Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                Text("Updates", style = MaterialTheme.typography.titleMedium)
                                BetaUpdatePreference(beta.value) {
                                    beta.value = it
                                    if (it) enables.incrementAndGet() else disables.incrementAndGet()
                                }
                            }
                        }
                        SideEffect { activity.window.decorView.postOnAnimation { drawn.countDown() } }
                    }
                }
                assertTrue(drawn.await(10, TimeUnit.SECONDS))
                idle()
                awaitLabel("Get early builds and help test aniCe.")
                click("Include beta releases")
                awaitLabel("Try beta updates?")
                assertFalse(beta.value)
                assertEquals(0, enables.get())
                capture("beta-confirm-${if (dark) "dark" else "light"}")
                click("Not now")
                awaitNoLabel("Try beta updates?")
                awaitLabel("Get early builds and help test aniCe.")
                assertEquals(0, enables.get())
                click("Include beta releases")
                awaitLabel("Try beta updates?")
                pressBack()
                awaitNoLabel("Try beta updates?")
                awaitLabel("Get early builds and help test aniCe.")
                assertFalse(beta.value)
                assertEquals(0, enables.get())
                click("Include beta releases")
                awaitLabel("Try beta updates?")
                click("Enable beta updates")
                awaitNoLabel("Try beta updates?")
                assertTrue(beta.value)
                awaitLabel("Turning this off keeps your installed version.")
                assertEquals(1, enables.get())
                click("Include beta releases")
                assertFalse(beta.value)
                awaitLabel("Get early builds and help test aniCe.")
                assertEquals(1, disables.get())
                awaitNoLabel("Try beta updates?")
            } finally {
                runner.runOnMainSync { activity.finish() }
                runner.waitForIdleSync()
            }
        }
    }

    @Test fun updateChecksShowAvailableAndBusyStatesWithoutLosingAccessibleActions() {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        runner.uiAutomation
        val states = listOf(
            Triple<UpdateStatus, String, Boolean>(UpdateStatus.Idle, "Update v0.9.0-beta.2 is available.", true),
            Triple(UpdateStatus.UpToDate, "You’re up to date.", true),
            Triple(UpdateStatus.Failed("Could not check for updates. Try again when your connection is available."),
                "Could not check for updates.", true),
            Triple(UpdateStatus.Checking, "Checking…", false),
            Triple(UpdateStatus.Downloading(1, 10), "Downloading update…", false),
            Triple(UpdateStatus.PermissionRequired, "Allow installation in Android Settings.", false),
            Triple(UpdateStatus.Installing, "Preparing the Android installer…", false),
            Triple(UpdateStatus.AwaitingConfirmation(Intent()), "Android needs your installation confirmation.", false),
        )
        assertEquals(8, states.size)
        for (dark in listOf(false, true)) {
            for (scale in listOf(0.8f, 1f, 1.2f, 2f)) {
                val cases = if (scale == 1f) states else listOf(states[0], states[2])
                for ((index, case) in cases.withIndex()) {
                    val (status, summary, checkAllowed) = case
                    val narrow = scale != 1f
                    val activity = runner.startActivitySync(
                        Intent(runner.targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    ) as MainActivity
                    val checks = AtomicInteger()
                    try {
                        val drawn = CountDownLatch(1)
                        runner.runOnMainSync {
                            activity.setContent {
                                Fixture(dark, scale) {
                                    Column(Modifier.widthIn(max = if (narrow) 300.dp else 360.dp).fillMaxWidth().padding(12.dp)) {
                                        Text("Updates", style = MaterialTheme.typography.titleMedium)
                                        UpdateSettingsContent(false, true, status, "v0.9.0-beta.2", {}, {}, { checks.incrementAndGet() })
                                    }
                                }
                                SideEffect { activity.window.decorView.postOnAnimation { drawn.countDown() } }
                            }
                        }
                        assertTrue(drawn.await(10, TimeUnit.SECONDS))
                        idle()
                        awaitLabel(summary)
                        val actionLabel = if (status == UpdateStatus.Checking) "Checking…" else "Check for updates"
                        val action = clickable(find(root(), actionLabel))
                        assertNotNull(action)
                        assertEquals(checkAllowed, action!!.isEnabled)
                        val actionBounds = bounds(action)
                        assertTrue("Update check keeps a 48 dp touch target",
                            actionBounds.height() >= (48 * activity.resources.displayMetrics.density).toInt())
                        if (status != UpdateStatus.Checking) {
                            val statusBounds = bounds(find(root(), summary))
                            assertTrue("Status stays above the compact options/check row", statusBounds.bottom <= actionBounds.top)
                            assertTrue(statusBounds.width() >= (240 * activity.resources.displayMetrics.density).toInt())
                            val options = bounds(clickable(find(root(), "More options")))
                            if (scale == 2f) {
                                assertTrue("Large-text actions reflow without squeezing labels", options.bottom <= actionBounds.top)
                            } else {
                                assertTrue("Options and manual checks never overlap", options.right <= actionBounds.left)
                            }
                            val viewport = bounds(root())
                            assertTrue("The full update status remains onscreen", statusBounds.bottom <= viewport.bottom)
                            assertTrue("The update action remains onscreen", actionBounds.bottom <= viewport.bottom)
                        }
                        if (checkAllowed) {
                            click(actionLabel)
                            assertEquals(1, checks.get())
                        } else {
                            assertEquals(0, checks.get())
                        }
                        capture("updates-${if (dark) "dark" else "light"}-${(scale * 100).toInt()}-$index")
                    } finally {
                        runner.runOnMainSync { activity.finish() }
                        runner.waitForIdleSync()
                    }
                }
            }
        }
    }

    @Test fun updateReviewShowsTheSelectedReleasesNotesAfterApiRateLimiting() = runBlocking {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        val context = runner.targetContext
        val name = "update-notes-test-${UUID.randomUUID()}"
        val preferences = context.getSharedPreferences(name, 0)
        val nextMajor = BuildConfig.VERSION_NAME.substringBefore('.').toInt() + 1
        val tag = "v$nextMajor.0.0"
        val feed = """
            <feed xmlns="http://www.w3.org/2005/Atom">
              <entry>
                <link rel="alternate" href="$RELEASE_ROOT/tag/$tag"/>
                <content type="html">&lt;h3&gt;Fixed&lt;/h3&gt;
                &lt;ul&gt;&lt;li&gt;&lt;strong&gt;Mac Desk Deck:&lt;/strong&gt; The audio output list loads again.&lt;/li&gt;
                &lt;li&gt;Release notes stay available in the update review.&lt;/li&gt;&lt;/ul&gt;
                &lt;h3&gt;New on Mac&lt;/h3&gt;
                &lt;ul&gt;&lt;li&gt;Mac Command Bar: Check connections, ring your phone, or open Messages with a shortcut.&lt;/li&gt;&lt;/ul&gt;
                </content>
              </entry>
              <entry>
                <link rel="alternate" href="$RELEASE_ROOT/tag/v1.0.0"/>
                <content type="html">&lt;p&gt;Notes from an older release.&lt;/p&gt;</content>
              </entry>
              <entry>
                <link rel="alternate" href="$RELEASE_ROOT/tag/v$nextMajor.1.0-beta.1"/>
                <content type="text">Notes from a newer beta.</content>
              </entry>
            </feed>
        """.trimIndent()
        val discovery = ReleaseDiscovery(preferences, ReleaseTransport { url, method, _ ->
            when {
                url.startsWith("https://api.github.com/") && method == "GET" -> ReleaseResponse(429)
                url == "$RELEASE_ROOT.atom" && method == "GET" -> ReleaseResponse(200, feed)
                url == "$RELEASE_ROOT/download/$tag/aniCe-android.apk" && method == "HEAD" -> ReleaseResponse(200)
                else -> error("Unexpected request: $method $url")
            }
        })
        discovery.automaticChecks = false
        val activity = runner.startActivitySync(
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ) as MainActivity
        try {
            lateinit var check: Job
            runner.runOnMainSync {
                val manager = AndroidUpdateManager(context, discovery)
                check = requireNotNull(manager.check(force = true))
                activity.setContent {
                    Fixture(dark = true, scale = 1.2f) { UpdateNotice(manager) }
                }
            }
            withTimeout(8_000) { check.join() }
            awaitLabel("Update $tag available")
            click("Review release notes and install")
            awaitLabel("Release notes")
            awaitLabel("Fixed")
            awaitLabel("Mac Desk Deck: The audio output list loads again.")
            awaitLabel("New on Mac")
            awaitLabel("Install update")
            assertNull(find(root(), "View release on GitHub"))
            assertNull(find(root(), "Notes from an older release."))
            assertNull(find(root(), "Notes from a newer beta."))
            capture("update-review-rate-limited-dark")
            val current = requireNotNull(UpdateVersion.parse("v${BuildConfig.VERSION_NAME}"))
            val cached = ReleaseDiscovery(preferences)
            val notes = requireNotNull(cached.cachedNotice(current)).notes
            assertEquals(
                listOf("Fixed", "New on Mac"),
                ReleaseNotes.blocks(notes, tag).filter { it.heading > 0 }.map { it.text },
            )
            assertEquals(3, ReleaseNotes.blocks(notes, tag).count { it.marker == "•" })
            assertTrue(preferences.edit().remove("atom_notes").commit())
            assertEquals("", cached.cachedNotice(current)?.notes)
            pressBack()
            awaitNoLabel("Install update")
        } finally {
            runner.runOnMainSync { activity.finish() }
            runner.waitForIdleSync()
            context.deleteSharedPreferences(name)
        }
    }

    @Test fun updateReviewKeepsActionsVisibleAndDismissalDoesNotCancelDownloads() {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        val release = AvailableRelease(requireNotNull(UpdateVersion.parse("v0.9.0-beta.2")),
            "<!-- anice-source:fixture -->\n# aniCe v0.9.0-beta.2\n## What’s changed\n---\n" +
                (1..40).joinToString("\n") { "- **Change $it:** A readable release note with enough text to wrap." },
            "https://github.com/anisharyal09/aniCe/releases/download/v0.9.0-beta.2/aniCe-android.apk", 3_000_000)
        var captures = 0
        for (dark in listOf(false, true)) {
            var previousTextHeight = 0
            var previousMenuTextHeight = 0
            for (scale in listOf(0.8f, 1f, 1.2f, 2f)) {
                val activity = runner.startActivitySync(
                    Intent(runner.targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                ) as MainActivity
                val showing = mutableStateOf(true)
                val reviewedRelease = mutableStateOf(release)
                val status = mutableStateOf<UpdateStatus>(UpdateStatus.Downloading(1_500_000, 3_000_000))
                val cancellations = AtomicInteger()
                val installs = AtomicInteger()
                val skips = AtomicInteger()
                val links = AtomicInteger()
                try {
                    runner.runOnMainSync {
                        activity.setContent {
                            Fixture(dark, scale) {
                                Column {
                                    Text("Home fixture")
                                    Button(onClick = { showing.value = true }) { Text("Review update") }
                                }
                                if (showing.value) UpdateReviewSheet(reviewedRelease.value, status.value,
                                    onDismiss = { showing.value = false },
                                    onSkip = { skips.incrementAndGet(); showing.value = false },
                                    onCancel = { cancellations.incrementAndGet(); status.value = UpdateStatus.Idle },
                                    onInstall = { installs.incrementAndGet() },
                                    onGitHub = { links.incrementAndGet() })
                            }
                        }
                    }
                    idle()
                    awaitLabel("Cancel download")
                    awaitLabel("What’s changed")
                    assertNull(find(root(), "aniCe v0.9.0-beta.2"))
                    assertNull(find(root(), "anice-source"))
                    val textHeight = bounds(find(root(), "Cancel download")).height()
                    assertTrue("Sheet text must grow with the requested $scale scale", textHeight > previousTextHeight)
                    previousTextHeight = textHeight
                    val close = clickable(find(root(), "Close update review"))
                    assertNotNull(close)
                    assertTrue(bounds(close).height() >= (48 * activity.resources.displayMetrics.density).toInt())
                    val sheet = root()
                    val footer = bounds(clickable(find(sheet, "Cancel download")))
                    val header = bounds(clickable(find(sheet, "Close update review")))
                    assertTrue(footer.bottom <= bounds(sheet).bottom)
                    val scroll = scrollable(root())
                    assertNotNull("Release notes have their own scroll region", scroll)
                    assertTrue(scroll!!.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD))
                    awaitNoLabel("Change 1:")
                    awaitLabel("Cancel download")
                    idle()
                    val scrolledSheet = root()
                    val scrolledFooter = bounds(clickable(find(scrolledSheet, "Cancel download")))
                    val scrolledHeader = bounds(clickable(find(scrolledSheet, "Close update review")))
                    // Compose can round the sheet's expanded anchor differently after scrolling.
                    val oneDpInPixels = ceil(activity.resources.displayMetrics.density).toInt()
                    val footerOffsetChange = (scrolledFooter.top - scrolledHeader.top) - (footer.top - header.top)
                    assertTrue("Scrolling notes keeps the footer fixed relative to the header ($footerOffsetChange px)",
                        abs(footerOffsetChange) <= oneDpInPixels)
                    assertEquals(footer.height(), scrolledFooter.height())
                    assertTrue(scrolledFooter.bottom <= bounds(scrolledSheet).bottom)
                    capture("update-sheet-${if (dark) "dark" else "light"}-${(scale * 100).toInt()}")
                    captures++
                    click("Close update review")
                    awaitLabel("Home fixture")
                    assertEquals(UpdateStatus.Downloading(1_500_000, 3_000_000), status.value)
                    assertEquals(0, cancellations.get())
                    click("Review update")
                    awaitLabel("Cancel download")
                    pressBack()
                    awaitLabel("Home fixture")
                    assertEquals(0, cancellations.get())
                    click("Review update")
                    awaitLabel("Cancel download")
                    click("Cancel download")
                    awaitLabel("Install update")
                    assertEquals(1, cancellations.get())
                    click("More")
                    awaitLabel("Skip version")
                    val menuTextHeight = bounds(find(root(), "Skip version")).height()
                    assertTrue("Menu text must grow with the requested $scale scale", menuTextHeight > previousMenuTextHeight)
                    previousMenuTextHeight = menuTextHeight
                    click("View on GitHub")
                    assertEquals(1, links.get())
                    assertEquals(0, skips.get())
                    runner.runOnMainSync { status.value = UpdateStatus.PermissionRequired }
                    awaitLabel("Open Settings")
                    awaitLabel("Allow installation")
                    if (scale == 1f) capture("update-notes-permission-${if (dark) "dark" else "light"}")
                    click("Open Settings")
                    assertEquals(1, installs.get())
                    runner.runOnMainSync { status.value = UpdateStatus.AwaitingConfirmation(Intent()) }
                    awaitLabel("Continue installation")
                    click("Continue installation")
                    assertEquals(2, installs.get())
                    runner.runOnMainSync { status.value = UpdateStatus.Failed("This update could not be prepared. Try again.") }
                    awaitLabel("This update could not be prepared.")
                    awaitLabel("Install update")
                    runner.runOnMainSync { status.value = UpdateStatus.Downloading(1_500_000, null) }
                    awaitLabel("Cancel download")
                    awaitNoLabel(" of ")
                    assertTrue(bounds(clickable(find(root(), "Cancel download"))).bottom <= bounds(root()).bottom)
                    if (scale == 1f) {
                        runner.runOnMainSync {
                            status.value = UpdateStatus.Idle
                            reviewedRelease.value = release.copy(notes = "<!-- anice-source:fixture -->")
                        }
                        awaitLabel("View release on GitHub")
                        awaitLabel("Install update")
                        capture("update-review-no-notes-${if (dark) "dark" else "light"}")
                        click("View release on GitHub")
                        assertEquals(2, links.get())
                        assertEquals(2, installs.get())
                    }
                } finally {
                    runner.runOnMainSync { activity.finish() }
                    runner.waitForIdleSync()
                }
            }
        }
        assertEquals(8, captures)
    }

    @Test fun updateOwnerKeepsReviewStableAndRejectsActionsForAnotherVersion() = runBlocking {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        val preferences = runner.targetContext.getSharedPreferences("update-test-${UUID.randomUUID()}", 0)
        val calls = AtomicInteger()
        val installed = runner.targetContext.packageManager.getPackageInfo(runner.targetContext.packageName, 0).versionName.orEmpty()
        val tag = "v${installed.substringBefore(".").toInt() + 1}.0.0"
        val body = """[{"tag_name":"$tag","draft":false,"prerelease":false,"body":"Notes","assets":[{"name":"aniCe-android.apk","state":"uploaded","size":50,"browser_download_url":"https://github.com/anisharyal09/aniCe/releases/download/$tag/aniCe-android.apk"}]}]"""
        val nextTag = tag.replace(".0.0", ".1.0")
        lateinit var manager: AndroidUpdateManager
        var check: Job? = null
        try {
            runner.runOnMainSync {
                manager = AndroidUpdateManager(runner.targetContext, ReleaseDiscovery(preferences, ReleaseTransport { _, _, _ ->
                    ReleaseResponse(200, if (calls.incrementAndGet() == 1) body else body.replace(tag, nextTag), "fixture")
                }))
                check = manager.check(force = true)
            }
            withTimeout(5000) { check!!.join() }
            val release = requireNotNull(manager.available.value)
            assertEquals(tag, release.version.tag)
            lateinit var restarted: AndroidUpdateManager
            var restoredReview: Job? = null
            runner.runOnMainSync {
                restarted = AndroidUpdateManager(runner.targetContext,
                    ReleaseDiscovery(preferences, ReleaseTransport { _, _, _ -> error("Cached review must work offline") }))
                restoredReview = restarted.review()
                check = restarted.check()
            }
            withTimeout(5000) { restoredReview?.join(); check?.join() }
            assertEquals(release, restarted.available.value)
            assertTrue(restarted.reviewing.value)
            runner.runOnMainSync {
                manager.review()
                assertNull(manager.check())
                val stale = requireNotNull(UpdateVersion.parse("v0.8.0"))
                manager.downloadAndInstall(stale)
                manager.skip(stale)
                assertEquals(release, manager.available.value)
                assertEquals(UpdateStatus.Idle, manager.status.value)
                assertTrue(manager.reviewing.value)
                check = manager.check(force = true)
            }
            withTimeout(5000) { check!!.join() }
            runner.runOnMainSync {
                val refreshed = requireNotNull(manager.available.value)
                assertEquals(nextTag, refreshed.version.tag)
                assertTrue(manager.reviewing.value)
                manager.downloadAndInstall(release.version)
                manager.skip(release.version)
                assertEquals(refreshed, manager.available.value)
                manager.dismissReview()
                manager.skip(refreshed.version)
                assertNull(manager.available.value)
            }
            assertEquals(2, calls.get())
        } finally {
            assertTrue(preferences.edit().clear().commit())
        }
    }

    @Test fun automaticChecksKeepAReviewOpenedWhileTheRequestWasRunning() = runBlocking {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        val installed = runner.targetContext.packageManager.getPackageInfo(runner.targetContext.packageName, 0).versionName.orEmpty()
        val major = installed.substringBefore(".").toInt() + 1
        fun response(tag: String) = ReleaseResponse(200,
            """[{"tag_name":"$tag","draft":false,"prerelease":false,"body":"Notes for $tag","assets":[{"name":"aniCe-android.apk","state":"uploaded","size":50,"browser_download_url":"https://github.com/anisharyal09/aniCe/releases/download/$tag/aniCe-android.apk"}]}]""", tag)
        val initial = response("v$major.0.0")
        val newer = response("v$major.1.0")
        val replies = listOf(newer, ReleaseResponse(200, "[]"), ReleaseResponse(500))
        assertEquals(3, replies.size)
        for (reply in replies) {
            val preferences = runner.targetContext.getSharedPreferences("update-test-${UUID.randomUUID()}", 0)
            val started = CountDownLatch(1)
            val resume = CountDownLatch(1)
            val calls = AtomicInteger()
            lateinit var manager: AndroidUpdateManager
            var check: Job? = null
            try {
                runner.runOnMainSync {
                    manager = AndroidUpdateManager(runner.targetContext, ReleaseDiscovery(preferences, ReleaseTransport { _, _, _ ->
                        if (calls.incrementAndGet() == 1) initial else {
                            started.countDown()
                            check(resume.await(5, TimeUnit.SECONDS))
                            reply
                        }
                    }))
                    check = manager.check(force = true)
                }
                withTimeout(5000) { check!!.join() }
                val reviewed = requireNotNull(manager.available.value)
                assertTrue(preferences.edit().putLong("last_success", 0).putLong("last_attempt", 0).commit())
                runner.runOnMainSync { check = manager.check() }
                assertTrue(started.await(5, TimeUnit.SECONDS))
                runner.runOnMainSync { manager.review() }
                resume.countDown()
                withTimeout(5000) { check!!.join() }
                assertEquals(reviewed, manager.available.value)
                assertTrue(manager.reviewing.value)
                if (reply.status == 500) assertTrue(manager.status.value is UpdateStatus.Failed)
                else assertEquals(UpdateStatus.Idle, manager.status.value)
                runner.runOnMainSync {
                    manager.dismissReview()
                    check = manager.check()
                }
                withTimeout(5000) { check!!.join() }
                val expected = when (reply) {
                    newer -> "v$major.1.0"
                    else -> if (reply.status == 500) reviewed.version.tag else null
                }
                assertEquals(expected, manager.available.value?.version?.tag)
                assertFalse(manager.reviewing.value)
                assertEquals("Closing review must reuse the completed check's cache", 2, calls.get())
            } finally {
                resume.countDown()
                check?.join()
                assertTrue(preferences.edit().clear().commit())
            }
        }
    }

    @Test fun aLateCachedReviewCannotRestoreAReleaseRemovedByANewerCheck() = runBlocking {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        val preferences = runner.targetContext.getSharedPreferences("update-test-${UUID.randomUUID()}", 0)
        val installed = runner.targetContext.packageManager.getPackageInfo(runner.targetContext.packageName, 0).versionName.orEmpty()
        val tag = "v${installed.substringBefore(".").toInt() + 1}.0.0"
        val body = """[{"tag_name":"$tag","draft":false,"prerelease":false,"body":"Old cached notes","assets":[{"name":"aniCe-android.apk","state":"uploaded","size":50,"browser_download_url":"https://github.com/anisharyal09/aniCe/releases/download/$tag/aniCe-android.apk"}]}]"""
        val started = CountDownLatch(1)
        val resume = CountDownLatch(1)
        val reads = AtomicInteger()
        val delayed = object : SharedPreferences by preferences {
            override fun getString(key: String?, default: String?): String? {
                val value = preferences.getString(key, default)
                if (key == "cached_releases" && reads.incrementAndGet() == 1) {
                    started.countDown()
                    check(resume.await(5, TimeUnit.SECONDS))
                }
                return value
            }
        }
        lateinit var manager: AndroidUpdateManager
        var review: Job? = null
        var check: Job? = null
        try {
            assertTrue(ReleaseDiscovery(preferences, ReleaseTransport { _, _, _ -> ReleaseResponse(200, body) })
                .check(requireNotNull(UpdateVersion.parse("v$installed")), force = true) is DiscoveryResult.Available)
            runner.runOnMainSync {
                manager = AndroidUpdateManager(runner.targetContext, ReleaseDiscovery(delayed, ReleaseTransport { _, _, _ ->
                    ReleaseResponse(200, "[]")
                }))
                review = manager.review()
            }
            assertTrue(started.await(5, TimeUnit.SECONDS))
            runner.runOnMainSync { check = manager.check(force = true) }
            withTimeout(5000) { check!!.join() }
            assertNull(manager.available.value)
            resume.countDown()
            withTimeout(5000) { review!!.join() }
            assertNull("A cached completion must not resurrect a removed release", manager.available.value)
            assertFalse(manager.reviewing.value)
        } finally {
            resume.countDown()
            review?.join()
            check?.join()
            assertTrue(preferences.edit().clear().commit())
        }
    }

    @Test fun updateReviewTerminationAndStaleNotificationTagPreventResurrection() = runBlocking {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        val preferences = runner.targetContext.getSharedPreferences("update-test-${UUID.randomUUID()}", 0)
        val installed = runner.targetContext.packageManager.getPackageInfo(runner.targetContext.packageName, 0).versionName.orEmpty()
        val tag = "v${installed.substringBefore(".").toInt() + 1}.0.0"
        val body = """[{"tag_name":"$tag","draft":false,"prerelease":false,"body":"Notes","assets":[{"name":"aniCe-android.apk","state":"uploaded","size":50,"browser_download_url":"https://github.com/anisharyal09/aniCe/releases/download/$tag/aniCe-android.apk"}]}]"""
        val calls = AtomicInteger()
        lateinit var manager: AndroidUpdateManager
        var check: Job? = null
        val context = runner.targetContext
        if (Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            ParcelFileDescriptor.AutoCloseInputStream(runner.uiAutomation.executeShellCommand(
                "pm grant ${context.packageName} android.permission.POST_NOTIFICATIONS"
            )).use { it.readBytes() }
        }
        val notices = UpdateNotification(context)
        val system = context.getSystemService(NotificationManager::class.java)
        fun hasNotice(version: String) = system.activeNotifications.any {
            it.notification.extras.getString(Notification.EXTRA_TITLE) == "aniCe $version is available"
        }
        try {
            runner.runOnMainSync {
                manager = AndroidUpdateManager(runner.targetContext, ReleaseDiscovery(preferences, ReleaseTransport { _, _, _ ->
                    calls.incrementAndGet()
                    ReleaseResponse(200, body, "fixture")
                }))
                check = manager.check(force = true)
            }
            withTimeout(5000) { check!!.join() }
            assertTrue(notices.post(requireNotNull(manager.available.value)))
            withTimeout(5000) { while (!hasNotice(tag)) delay(50) }
            runner.runOnMainSync {
                manager.review(expectedTag = "v0.8.0")
                assertFalse("A stale notification tag must not open a different release", manager.reviewing.value)
                val restarted = AndroidUpdateManager(context, ReleaseDiscovery(preferences))
                check = restarted.review(expectedTag = "v0.8.0")
            }
            withTimeout(5000) { check!!.join() }
            assertTrue("A stale response must leave the newer notice up", hasNotice(tag))
            runner.runOnMainSync {
                manager.review(expectedTag = tag)
                assertTrue(manager.reviewing.value)
                manager.hostDestroyed(changingConfigurations = true)
                assertTrue("Rotation preserves an active review", manager.reviewing.value)
                manager.hostDestroyed(changingConfigurations = false)
                assertFalse("Activity termination dismisses review so later launches do not resurrect it", manager.reviewing.value)
                manager.dismissReview()
            }
            withTimeout(5000) { while (hasNotice(tag)) delay(50) }
            assertEquals(1, calls.get())
        } finally {
            notices.clear()
            assertTrue(preferences.edit().clear().commit())
        }
    }

    @Test
    fun storeUpdateManagerRemainsInertWhenInAppUpdatesDisabled() = runBlocking {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        val context = runner.targetContext
        val preferences = context.getSharedPreferences("store-update-test-${UUID.randomUUID()}", 0)
        val system = context.getSystemService(NotificationManager::class.java)
        val scheduler = context.getSystemService(JobScheduler::class.java)
        assumeTrue("Do not replace another preview's update job", scheduler.getPendingJob(UPDATE_JOB_ID) == null)
        val installed = context.packageManager.getPackageInfo(context.packageName, 0).versionName.orEmpty()
        val tag = "v${installed.substringBefore(".").toInt() + 1}.0.0"
        val body = """[{"tag_name":"$tag","draft":false,"prerelease":false,"body":"Cached release","assets":[{"name":"aniCe-android.apk","state":"uploaded","size":50,"browser_download_url":"https://github.com/anisharyal09/aniCe/releases/download/$tag/aniCe-android.apk"}]}]"""
        val calls = AtomicInteger(0)
        try {
            // A direct-release install migrating to the store build leaves both artifacts behind.
            UpdateNotification(context)
            assertNotNull(system.getNotificationChannel(UpdateNotification.CHANNEL))
            assertEquals(JobScheduler.RESULT_SUCCESS, scheduler.schedule(
                JobInfo.Builder(UPDATE_JOB_ID, ComponentName(context, UpdateCheckService::class.java))
                    .setMinimumLatency(86_400_000L).build()))
            assertNotNull(scheduler.getPendingJob(UPDATE_JOB_ID))
            // Seed a cached direct-release notice to simulate migrating from GitHub APK to store APK.
            val seeded = ReleaseDiscovery(preferences, ReleaseTransport { _, _, _ -> ReleaseResponse(200, body, "fixture") })
                .check(requireNotNull(UpdateVersion.parse("v$installed")), force = true)
            assertTrue(seeded is DiscoveryResult.Available)
            val seededVersion = (seeded as DiscoveryResult.Available).release.version

            val discovery = ReleaseDiscovery(preferences, ReleaseTransport { _, _, _ ->
                calls.incrementAndGet()
                ReleaseResponse(200, body, "fixture")
            })
            assertTrue(discovery.automaticChecks)
            assertFalse(discovery.includeBeta)

            lateinit var manager: AndroidUpdateManager
            runner.runOnMainSync {
                manager = AndroidUpdateManager(context, discovery, inAppUpdatesEnabled = false)
                assertFalse(manager.inAppUpdatesEnabled)
                assertFalse(manager.automaticSchedulingEnabled)
                manager.foregroundStarted()
                assertNull(manager.check(force = true))
                assertNull(manager.review())
                assertNull(manager.review(expectedTag = tag))
                manager.setAutomaticChecks(false)
                manager.setIncludeBeta(true)
                manager.skip(seededVersion)
                manager.cancel()
                manager.downloadAndInstall(seededVersion)
                manager.install()
                manager.onInstallStatus(Intent("${context.packageName}.UPDATE_INSTALL"))
                manager.foregroundStopped()
            }
            assertEquals(0, calls.get())
            assertNull(manager.available.value)
            assertFalse(manager.reviewing.value)
            assertEquals(UpdateStatus.Idle, manager.status.value)
            assertTrue("Disabled store manager must not mutate automaticChecks preference", discovery.automaticChecks)
            assertFalse("Disabled store manager must not mutate includeBeta preference", discovery.includeBeta)
            assertNull(
                "Store cleanup must not leave an App updates notification channel behind",
                system.getNotificationChannel(UpdateNotification.CHANNEL),
            )
            assertNull(
                "Store cleanup must cancel the direct-release update job",
                scheduler.getPendingJob(UPDATE_JOB_ID),
            )
        } finally {
            system.deleteNotificationChannel(UpdateNotification.CHANNEL)
            scheduler.cancel(UPDATE_JOB_ID)
            assertTrue(preferences.edit().clear().commit())
        }
    }

    @Test fun aboutContactReflowsAndReportLinkContainsOnlyVersionInformation() {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        runner.uiAutomation
        val cases = listOf(0.8f, 1f, 1.2f, 2f).flatMap { scale ->
            listOf(300.dp, 360.dp).map { width -> scale to width }
        }
        assertEquals(8, cases.size)
        for (dark in listOf(false, true)) {
            for ((scale, width) in cases) {
                val activity = runner.startActivitySync(
                    Intent(runner.targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                ) as MainActivity
                val opened = mutableListOf<String>()
                try {
                    val drawn = CountDownLatch(1)
                    runner.runOnMainSync {
                        activity.setContent {
                            Fixture(dark, scale) {
                                CompositionLocalProvider(LocalUriHandler provides object : UriHandler {
                                    override fun openUri(uri: String) { opened.add(uri) }
                                }) {
                                    Box(Modifier.widthIn(max = width).fillMaxWidth()) { AboutScreen(activity) }
                                }
                            }
                            SideEffect { activity.window.decorView.postOnAnimation { drawn.countDown() } }
                        }
                    }
                    assertTrue(drawn.await(10, TimeUnit.SECONDS))
                    idle()
                    val page = reveal("License", "Report an issue", "GitHub form", "Email",
                        "Reach out", "@anisharyal09", "X profile", "LinkedIn profile")
                    assertNull(find(page, "Developer"))
                    val contact = bounds(find(page, "Reach out"))
                    val profile = bounds(clickable(find(page, "@anisharyal09")))
                    val x = bounds(clickable(find(page, "X profile")))
                    val linkedIn = bounds(clickable(find(page, "LinkedIn profile")))
                    val row = bounds(clickable(find(page, "License")))
                    val email = bounds(clickable(find(page, "Email")))
                    val github = bounds(clickable(find(page, "GitHub form")))
                    assertTrue("GitHub and Email have independent targets", github.right <= email.left)
                    assertEquals("Email stays beside the issue form",
                        github.centerY().toFloat(), email.centerY().toFloat(), 3 * activity.resources.displayMetrics.density)
                    assertTrue(email.height() >= (48 * activity.resources.displayMetrics.density).toInt())
                    assertEquals("Email keeps one readable line even when GitHub form wraps",
                        48 * activity.resources.displayMetrics.density, email.height().toFloat(), 1f)
                    assertEquals("The Email action remains trailing", row.right.toFloat(),
                        email.right.toFloat(), 4 * activity.resources.displayMetrics.density)
                    if (scale <= 1.2f) {
                        assertEquals("Contact name and socials must share one row when they fit",
                            profile.centerY().toFloat(), x.centerY().toFloat(), 3 * activity.resources.displayMetrics.density)
                        assertEquals(x.centerY(), linkedIn.centerY())
                    } else {
                        assertEquals("Wrapped social links must stay together on the right",
                            x.centerY(), linkedIn.centerY())
                        assertTrue(linkedIn.right >= contact.right - (4 * activity.resources.displayMetrics.density).toInt())
                    }
                    assertEquals("Contact name and social actions stay together",
                        profile.centerY().toFloat(), x.centerY().toFloat(), 3 * activity.resources.displayMetrics.density)
                    assertTrue("Links follow the name", x.left > profile.left)
                    assertTrue("Profile and social touch targets must not overlap", profile.right <= x.left)
                    assertEquals("The contact group stays at the trailing edge",
                        row.right.toFloat(), linkedIn.right.toFloat(), 4 * activity.resources.displayMetrics.density)
                    assertEquals("The contact label stays at the leading edge",
                        row.left.toFloat(), contact.left.toFloat(), 4 * activity.resources.displayMetrics.density)
                    assertTrue(x.height() >= (48 * activity.resources.displayMetrics.density).toInt())
                    assertTrue(linkedIn.height() >= (48 * activity.resources.displayMetrics.density).toInt())
                    assertTrue(x.width() >= (48 * activity.resources.displayMetrics.density).toInt())
                    assertTrue(linkedIn.width() >= (48 * activity.resources.displayMetrics.density).toInt())
                    capture("about-${if (dark) "dark" else "light"}-${(scale * 100).toInt()}-${width.value.toInt()}")
                    click("Report an issue")
                    assertEquals(1, opened.size)
                    val url = URI(opened.single())
                    assertEquals("github.com", url.host)
                    assertEquals("/anisharyal09/aniCe/issues/new", url.path)
                    val fields = url.rawQuery.split("&").associate {
                        val pair = it.split("=", limit = 2)
                        pair[0] to URLDecoder.decode(pair[1], "UTF-8")
                    }
                    assertEquals(setOf("template", "app-version", "os-version"), fields.keys)
                    assertEquals("bug_report.yml", fields["template"])
                    assertFalse(fields["app-version"].isNullOrBlank())
                    assertTrue(fields["os-version"]!!.startsWith("Android "))
                    opened.clear()
                    click("Email")
                    assertEquals(listOf(IssueReport.emailUrl), opened)
                    opened.clear()
                    val density = activity.resources.displayMetrics.density
                    val footer = reveal("Support aniCe", "Star aniCe on GitHub",
                        minimumHeight = (48 * density).toInt())
                    val support = bounds(clickable(find(footer, "Support aniCe")))
                    val star = bounds(clickable(find(footer, "Star aniCe on GitHub")))
                    assertTrue(support.height() >= (48 * density).toInt())
                    assertTrue(star.height() >= (48 * density).toInt())
                    assertEquals("Support and star links share the About content center",
                        row.centerX().toFloat(), support.centerX().toFloat(), 3 * density)
                    assertEquals(support.centerX().toFloat(), star.centerX().toFloat(), 3 * density)
                    assertTrue("The quiet reminder stays below support without overlapping its target",
                        support.bottom <= star.top)
                    assertTrue("The complete star text remains inside the viewport",
                        star.left >= bounds(footer).left && star.right <= bounds(footer).right &&
                            star.bottom <= bounds(footer).bottom)
                    assertTrue("Rendering About never opens support or GitHub automatically", opened.isEmpty())
                    capture("about-footer-${if (dark) "dark" else "light"}-${(scale * 100).toInt()}-${width.value.toInt()}")
                    click("Star aniCe on GitHub")
                    assertEquals(listOf("https://github.com/anisharyal09/aniCe"), opened)
                    opened.clear()
                    click("Support aniCe")
                    assertEquals(listOf("https://getanice.app/support"), opened)
                } finally {
                    runner.runOnMainSync { activity.finish() }
                    runner.waitForIdleSync()
                }
            }
        }
    }

    @OptIn(ExperimentalMaterial3Api::class)
    @Test fun contextualGuideOpensFromAppBarShowsCategorizedTopicsAndPreservesAccessibleTargets() {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        for (dark in listOf(false, true)) {
            val activity = runner.startActivitySync(
                Intent(runner.targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            ) as MainActivity
            val transfer = TransferController(runner.targetContext.applicationContext)
            val media = MediaController()
            val navigation = AppNavigation(AppDestination.Features).apply {
                openFeature(AppFeature.Files)
            }
            try {
                runner.runOnMainSync {
                    activity.setContent {
                        Fixture(dark, 1.2f) {
                            Scaffold(
                                topBar = {
                                    TopAppBar(
                                        title = { Text("aniCe") },
                                        navigationIcon = {
                                            if (showsAppBarBack(navigation.destination, navigation.route,
                                                    navigation.settingsRoute, navigation.featurePanel)) {
                                                IconButton(onClick = { navigation.back() }) {
                                                    Icon(
                                                        androidx.compose.ui.res.painterResource(io.github.anisharyal09.anice.R.drawable.ic_back),
                                                        contentDescription = "Back",
                                                    )
                                                }
                                            }
                                        },
                                        actions = {
                                            if (navigation.destination != AppDestination.Guide) {
                                                IconButton(onClick = { navigation.openGuide(GuideTopic.FilesAndEdgeDrop) }) {
                                                    Icon(
                                                        androidx.compose.ui.res.painterResource(io.github.anisharyal09.anice.R.drawable.ic_help),
                                                        contentDescription = "Open Guide",
                                                        modifier = Modifier.size(18.dp),
                                                    )
                                                }
                                            }
                                            if (navigation.destination != AppDestination.About) {
                                                IconButton(onClick = { navigation.select(AppDestination.About, unpaired = false) }) {
                                                    Icon(
                                                        androidx.compose.ui.res.painterResource(io.github.anisharyal09.anice.R.drawable.ic_about),
                                                        contentDescription = "About aniCe",
                                                        modifier = Modifier.size(18.dp),
                                                    )
                                                }
                                            }
                                        },
                                    )
                                },
                            ) { padding ->
                                Box(Modifier.fillMaxSize().padding(padding)) {
                                    if (navigation.destination == AppDestination.Guide) {
                                        GuideScreen(navigation.guideTopic)
                                    } else {
                                        Column(
                                            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
                                            verticalArrangement = Arrangement.spacedBy(8.dp),
                                        ) {
                                            TransferView(transfer, onChooseFiles = {})
                                            MediaView(media, compact = false, overview = false)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                idle()
                awaitLabel("Open Guide")
                assertNotNull(find(root(), "About aniCe"))
                assertNull("Inline help must be removed from Transfer", find(root(), "How transfers work"))
                assertNull("Inline help must be removed from Now Playing", find(root(), "How Now Playing works"))
                assertNull("Inline help must be removed from Connections", find(root(), "How connections work"))

                val helpButton = clickable(find(root(), "Open Guide"))
                assertNotNull(helpButton)
                val density = activity.resources.displayMetrics.density
                assertTrue(bounds(helpButton).height() >= (48 * density).toInt() - 1)

                val contextualTopic = navigation.featurePanel
                assertEquals(AppFeature.Files, contextualTopic)
                click("Open Guide")
                assertEquals(AppDestination.Guide, navigation.destination)
                assertEquals(GuideTopic.FilesAndEdgeDrop, navigation.guideTopic)
                awaitLabel("resume checkpoints")

                click("Back")
                awaitLabel("Open Guide")
                assertEquals(AppDestination.Features, navigation.destination)
                assertEquals(AppFeature.Files, navigation.featurePanel)

                runner.runOnMainSync { navigation.openGuide(null) }
                awaitLabel("aniCe Guide")
                reveal("Open Link in Mac", minimumHeight = (48 * density).toInt() - 1)
                assertNull("Collapsed Guide keeps topic bodies hidden", find(root(), "without overwriting your Mac clipboard"))

                val linkTrigger = clickable(find(root(), "Open Link in Mac"))
                assertNotNull(linkTrigger)
                assertTrue(bounds(linkTrigger).height() >= (48 * density).toInt() - 1)
                if (Build.VERSION.SDK_INT >= 30) {
                    assertTrue(linkTrigger!!.stateDescription?.toString()?.contains("Collapsed") == true)
                }

                click("Open Link in Mac")
                reveal("without overwriting your Mac clipboard")
                val bodyBounds = bounds(find(root(), "without overwriting your Mac clipboard"))
                assertTrue(bodyBounds.left >= bounds(root()).left && bodyBounds.right <= bounds(root()).right)
                capture("guide-${if (dark) "dark" else "light"}-120")

                reveal("Expand all", scrollForward = false)
                click("Share & Files")
                idle()
                awaitNoLabel("Pairing & Connections")
                assertNotNull(find(root(), "Open Link in Mac"))
                click("Control")
                awaitLabel("Control Mac (from phone)")
                click("Sync & Alerts")
                reveal("Mirrored notifications & call controls", minimumHeight = (48 * density).toInt() - 1)
                click("Mirrored notifications & call controls")
                reveal("outside that list")
                reveal("Expand all", scrollForward = false)
                click("All")
                awaitLabel("Pairing & Connections")

                click("Expand all")
                awaitLabel("Collapse all")
                click("Collapse all")
                awaitLabel("Expand all")

                click("Back")
                awaitLabel("Open Guide")
                assertEquals(AppDestination.Features, navigation.destination)
                assertEquals(AppFeature.Files, navigation.featurePanel)
            } finally {
                runner.runOnMainSync { transfer.dismiss(); activity.finish() }
                runner.waitForIdleSync()
            }
        }
    }

    @Test fun guideRestoresItsFilterAndBulkActionsOverrideManualChanges() {
        assumeEmulator()
        val runner = InstrumentationRegistry.getInstrumentation()
        ActivityScenario.launch<MainActivity>(Intent(runner.targetContext, MainActivity::class.java)).use { scenario ->
            idle()
            awaitLabel("Open Guide")
            click("Open Guide")
            click("Connect")
            awaitNoLabel("Open Link in Mac")
            click("Expand all")
            awaitLabel("compare all six digits")

            scenario.recreate()
            idle()
            awaitLabel("Collapse all")
            awaitLabel("compare all six digits")
            click("Collapse all")
            awaitNoLabel("compare all six digits")
            assertNull("A restored Connect filter must still hide the next category", find(root(), "Open Link in Mac"))
            click("All")
            reveal("Open Link in Mac")
        }
    }

    @Composable private fun Fixture(dark: Boolean, scale: Float, content: @Composable () -> Unit) {
        val configuration = Configuration(LocalConfiguration.current).apply {
            uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
                if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        }
        val density = LocalDensity.current
        CompositionLocalProvider(LocalConfiguration provides configuration) {
            AniCeTheme {
                CompositionLocalProvider(LocalDensity provides Density(density.density, scale)) {
                    Surface(Modifier.fillMaxSize()) {
                        Box(Modifier.fillMaxSize().safeDrawingPadding()) { content() }
                    }
                }
            }
        }
    }

    private fun assumeEmulator() {
        assumeTrue("Settings fixtures run only on an isolated emulator", Build.HARDWARE in setOf("ranchu", "goldfish"))
        assumeTrue("Settings fixtures never use the normal aniCe package",
            InstrumentationRegistry.getInstrumentation().targetContext.packageName == "io.github.anisharyal09.anice.preview")
    }
    private fun idle() {
        val runner = InstrumentationRegistry.getInstrumentation()
        runner.waitForIdleSync()
        runner.uiAutomation.waitForIdle(250, 5000)
    }
    private fun root(): AccessibilityNodeInfo? {
        val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
        if (Build.VERSION.SDK_INT >= 34) {
            automation.clearCache()
        } else {
            // Reapplying the service info invalidates cached nodes on older Android versions.
            automation.serviceInfo = automation.serviceInfo
        }
        return automation.rootInActiveWindow
    }
    private fun find(node: AccessibilityNodeInfo?, label: String): AccessibilityNodeInfo? {
        if (node == null) return null
        if (node.text?.toString()?.contains(label) == true || node.contentDescription?.toString()?.contains(label) == true) return node
        for (i in 0 until node.childCount) { find(node.getChild(i), label)?.let { return it } }
        return null
    }
    private fun clickable(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
        var current = node
        while (current != null) {
            if (current.isClickable) return current
            current = current.parent
        }
        return null
    }
    private fun hasSwitchRole(node: AccessibilityNodeInfo?): Boolean {
        if (node == null) return false
        if (AccessibilityNodeInfoCompat.wrap(node).roleDescription?.toString()?.equals("Switch", ignoreCase = true) == true) return true
        for (index in 0 until node.childCount) { if (hasSwitchRole(node.getChild(index))) return true }
        return false
    }
    private fun checkable(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
        var current = node
        while (current != null) {
            if (current.isCheckable) return current
            current = current.parent
        }
        return null
    }
    private fun awaitDisabled(label: String) {
        val deadline = System.nanoTime() + 5_000_000_000
        while (System.nanoTime() < deadline) {
            if (checkable(find(root(), label))?.isEnabled == false) return
            Thread.sleep(50)
        }
        fail("Timed out waiting for the checkable row to be disabled: $label")
    }
    private fun scrollable(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
        if (node == null) return null
        if (node.isScrollable) return node
        for (i in 0 until node.childCount) { scrollable(node.getChild(i))?.let { return it } }
        return null
    }
    private fun click(label: String) {
        val action = clickable(find(root(), label))
        assertNotNull("Missing action: $label", action)
        assertTrue(action!!.performAction(AccessibilityNodeInfo.ACTION_CLICK))
        idle()
    }
    private fun reveal(vararg labels: String, minimumHeight: Int = 1, scrollForward: Boolean = true): AccessibilityNodeInfo {
        repeat(6) {
            val page = root()
            if (page != null && labels.all { label ->
                    val node = find(page, label)
                    val target = clickable(node) ?: node
                    target != null && target.isVisibleToUser && bounds(target).height() >= minimumHeight
                }) return page
            val scroll = scrollable(page)
            assertNotNull("Missing scroll container for ${labels.joinToString()}", scroll)
            val area = bounds(scroll)
            val startY = area.top + area.height() * 2 / 3
            val distance = area.height() / 4
            val endY = if (scrollForward) startY - distance else startY + distance
            val command = "input swipe ${area.centerX()} $startY ${area.centerX()} $endY 300"
            ParcelFileDescriptor.AutoCloseInputStream(
                InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(command)
            ).use { it.readBytes() }
            idle()
        }
        capture("settings-or-guide-reveal-failure")
        error("Could not reveal ${labels.joinToString()} within ${bounds(root())}")
    }
    private fun pressBack() {
        val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
        ParcelFileDescriptor.AutoCloseInputStream(automation.executeShellCommand("input keyevent KEYCODE_BACK"))
            .use { it.readBytes() }
        idle()
    }
    private fun awaitLabel(label: String, timeoutMillis: Long = 5_000) {
        val deadline = System.nanoTime() + timeoutMillis * 1_000_000
        while (System.nanoTime() < deadline) {
            if (find(root(), label) != null) return
            Thread.sleep(50)
        }
        fail("Timed out waiting for \"$label\"")
    }
    private fun awaitNoLabel(label: String, timeoutMillis: Long = 5_000) {
        val deadline = System.nanoTime() + timeoutMillis * 1_000_000
        while (System.nanoTime() < deadline) {
            if (find(root(), label) == null) return
            Thread.sleep(50)
        }
        fail("Timed out waiting for \"$label\" to disappear")
    }
    private fun bounds(node: AccessibilityNodeInfo?): Rect {
        assertNotNull(node)
        return Rect().also { node!!.getBoundsInScreen(it) }
    }
    private fun capture(name: String) {
        val runner = InstrumentationRegistry.getInstrumentation()
        val bitmap = runner.uiAutomation.takeScreenshot()
        assertNotNull(bitmap)
        val file = File(runner.targetContext.getExternalFilesDir(null), "settings-review/$name.png")
        check(file.parentFile!!.isDirectory || file.parentFile!!.mkdirs())
        file.outputStream().use { assertTrue(bitmap!!.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)) }
        bitmap!!.recycle()
    }
}

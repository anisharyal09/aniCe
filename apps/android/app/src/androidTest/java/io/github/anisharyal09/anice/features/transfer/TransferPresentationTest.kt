// SPDX-License-Identifier: GPL-3.0-or-later
// Reviews transfer controls in disposable native fixtures without trust, radio or file operations.
package io.github.anisharyal09.anice.features.transfer

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Rect
import android.app.KeyguardManager
import android.net.Uri
import android.os.Build
import android.view.accessibility.AccessibilityNodeInfo
import android.view.WindowManager
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.anisharyal09.anice.MainActivity
import io.github.anisharyal09.anice.AniCeApplication
import io.github.anisharyal09.anice.features.clipboard.ClipboardSettings
import io.github.anisharyal09.anice.features.notifications.NotificationSettings
import io.github.anisharyal09.anice.infrastructure.connections.ChannelDescriptor
import io.github.anisharyal09.anice.infrastructure.connections.SecuredChannel
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.ui.theme.AniCeTheme
import io.github.anisharyal09.anice.update.UpdateSettingsContent
import io.github.anisharyal09.anice.update.UpdateStatus
import kotlinx.coroutines.cancel
import java.io.File
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.Rule
import io.github.anisharyal09.anice.ui.EmulatorPresentationRule
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class TransferPresentationTest {
    @get:Rule val presentation: org.junit.rules.TestRule = EmulatorPresentationRule()
    private data class Layout(val dark: Boolean, val scale: Float, val width: Int)
    private val layouts = listOf(
        Layout(false, 0.8f, 280), Layout(true, 1.2f, 280),
        Layout(false, 1.2f, 600), Layout(true, 0.8f, 600),
    )

    @Test fun fileReviewKeepsItsFilesAndRecipientAcrossActivityRecreation() {
        requireDisposableReview()
        val runner = InstrumentationRegistry.getInstrumentation()
        val owner = (runner.targetContext.applicationContext as AniCeApplication).transfer
        val peer = DeviceIdentity("mac-a", "Reviewed Mac", "macos", "key-a", "fingerprint-a")
        fun channel(recipient: DeviceIdentity) = object : SecuredChannel {
            override val descriptor = ChannelDescriptor(recipient.fingerprint, "ble", recipient)
            override suspend fun sendData(bytes: ByteArray) = error("Review must not send files")
        }
        val file = Uri.parse("content://io.github.anisharyal09.anice.test.files/rotation-review.txt")
        val picker = runner.addMonitor(
            IntentFilter(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                addDataType("*/*")
            },
            Instrumentation.ActivityResult(Activity.RESULT_OK, Intent().setData(file)),
            true,
        )
        val requestLan = owner.onDemandLanConnection
        try {
            ActivityScenario.launch<MainActivity>(Intent(runner.targetContext, MainActivity::class.java)).use { scenario ->
                scenario.onActivity {
                    owner.onDemandLanConnection = null
                    owner.activeChannel = channel(peer)
                    owner.peerConnected = true
                    owner.peerCompatible = true
                }
                fun click(label: String) {
                    val page = awaitLabels(listOf(label))
                    assertTrue(clickable(labels(page, label).single())!!.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                }
                click("Features")
                click("Send files")
                val approvalTitle = TransferApprovalInfo.title
                val approvalDetails = TransferApprovalInfo.summary + "\n\n" + TransferApprovalInfo.details
                val initialPage = awaitLabels(listOf(approvalTitle))
                assertTrue(labels(initialPage, approvalDetails).isEmpty())
                click(approvalTitle)
                awaitLabels(listOf(approvalDetails))
                click(approvalTitle)
                awaitLabels(listOf(approvalTitle), absent = listOf(approvalDetails))
                click("Choose files")
                awaitLabels(listOf("Review files", "rotation-review.txt", "To Reviewed Mac", "Send files"))
                assertEquals(1, picker.hits)

                scenario.recreate()
                scenario.onActivity {
                    owner.activeChannel = channel(peer.copy(
                        deviceName = "Replacement Mac", publicKey = "key-b", fingerprint = "fingerprint-b",
                    ))
                }
                val review = awaitLabels(listOf("Review files", "rotation-review.txt", "To Reviewed Mac", "Review current device"))
                assertTrue(labels(review, "Send files").isEmpty())
                assertEquals("Recreation must not open the picker again", 1, picker.hits)
            }
        } finally {
            runner.removeMonitor(picker)
            runner.runOnMainSync {
                owner.onDemandLanConnection = requestLan
                owner.endPicker()
                owner.activeChannel = null
                owner.peerConnected = false
                owner.peerCompatible = false
            }
        }
    }

    @Test fun oversizedReviewOffersReselectionAndCannotSendToAReplacementMac() {
        requireDisposableReview()
        val runner = InstrumentationRegistry.getInstrumentation()
        val activity = startActivity()
        val owner = TransferController()
        val review = TransferSendReview(owner)
        val mac = DeviceIdentity("mac-a", "Reviewed Mac", "macos", "key-a", "fingerprint-a")
        val original = object : SecuredChannel {
            override val descriptor = ChannelDescriptor("original", "ble", mac)
            override suspend fun sendData(bytes: ByteArray) { error("Review must not send any files") }
        }
        val replacement = object : SecuredChannel {
            override val descriptor = ChannelDescriptor("replacement", "ble", mac.copy(
                deviceName = "Replacement Mac", publicKey = "key-b", fingerprint = "fingerprint-b",
            ))
            override suspend fun sendData(bytes: ByteArray) { error("Review must not send any files") }
        }
        val pickerOpens = AtomicInteger()
        try {
            runner.runOnMainSync {
                owner.activeChannel = original
                owner.peerConnected = true
                owner.peerCompatible = true
                review.installPicker { pickerOpens.incrementAndGet() }
                review.chooseFiles()
                assertNull(review.selectionReturned(129))
                activity.setContent { Fixture(layouts[1]) { review.ReviewDialog(null, emptyList()) } }
            }
            val oversized = awaitLabels(listOf("Choose no more than 128 files.", "Choose fewer files"))
            assertTrue(labels(oversized, "Send files").isEmpty())
            capture("oversized-review")
            assertTrue(clickable(labels(oversized, "Choose fewer files").single())!!
                .performAction(AccessibilityNodeInfo.ACTION_CLICK))
            runner.runOnMainSync {
                assertEquals(2, pickerOpens.get())
                val revision = requireNotNull(review.selectionReturned(1))
                owner.activeChannel = replacement
                review.resolved(listOf(TransferReviewFile(Uri.parse("content://files/one"), "example.txt", 1L)), revision)
            }
            val changed = awaitLabels(listOf("To Reviewed Mac", "example.txt", "Review current device"))
            assertTrue(labels(changed, "Send files").isEmpty())
            assertTrue(clickable(labels(changed, "Review current device").single())!!
                .performAction(AccessibilityNodeInfo.ACTION_CLICK))
            awaitLabels(listOf("To Replacement Mac", "example.txt", "Send files"))
        } finally {
            runner.runOnMainSync { owner.scope.cancel(); activity.finish() }
        }
    }

    @Test fun transferStatesKeepOneOverviewHeadingAndAccessibleActions() {
        requireDisposableReview()
        val runner = InstrumentationRegistry.getInstrumentation()
        val file = TransferFile(UUID.randomUUID().toString(), "Review image.png", 1_048_576, ByteArray(32))
        val batch = TransferBatch(UUID.randomUUID().toString(), listOf(file), file.size, "Fixture Mac")
        val states = listOf(
            TransferState.Idle, TransferState.Connecting(batch.peerName),
            TransferState.WaitingForPeerApproval(batch), TransferState.IncomingOffer(batch),
            TransferState.Transferring(batch, 1, file.name, 524_288, file.size, 524_288, 65_536.0),
            TransferState.Paused(batch, 1, file.name, 524_288, file.size, 524_288, "Connection lost", true),
            TransferState.Completed(batch.id, 1, file.size), TransferState.Rejected(batch.id, 0),
            TransferState.Failed("Connection unavailable"), TransferState.Cancelled,
        )
        for (layout in layouts) {
            val activity = startActivity()
            val owner = TransferController()
            val revision = mutableIntStateOf(0)
            try {
                runner.runOnMainSync {
                    owner.peerConnected = true
                    owner.peerCompatible = true
                    activity.setContent {
                        Fixture(layout) {
                            key(revision.intValue) { TransferView(owner, onChooseFiles = {}, open = {}, overview = true) }
                        }
                    }
                }
                for ((index, state) in states.withIndex()) {
                    val directions = if (state is TransferState.Transferring || state is TransferState.Paused ||
                        state is TransferState.Completed) listOf(false, true) else listOf(false)
                    for (receiving in directions) {
                        runner.runOnMainSync {
                            owner.state = state
                            owner.receiving = receiving
                            revision.intValue++
                        }
                        idle()
                        val actions = when (state) {
                            TransferState.Idle -> listOf("Send files…")
                            is TransferState.Connecting, is TransferState.WaitingForPeerApproval,
                            is TransferState.Transferring -> listOf("Cancel")
                            is TransferState.IncomingOffer -> listOf("Accept", "Decline")
                            is TransferState.Paused -> listOf("Continue over Bluetooth", "Cancel transfer")
                            is TransferState.Completed -> listOf("Send files…", "Done")
                            else -> listOf("Send files…", "Dismiss")
                        }
                        val tree = awaitLabels(listOf("File transfer") + actions)
                        assertEquals("Overview has one File transfer heading", 1, labels(tree, "File transfer").size)
                        assertTrue(labels(tree, "Automatically receive files").isEmpty())
                        assertTrue(labels(tree, "Save received files to").isEmpty())
                        assertTrue(labels(tree, "Show transfer notifications").isEmpty())
                        val viewport = bounds(tree)
                        val density = minOf(activity.resources.displayMetrics.density,
                            activity.resources.displayMetrics.widthPixels / layout.width.toFloat())
                        val actionBounds = actions.map { label ->
                            val action = clickable(labels(tree, label).singleOrNull())
                            assertNotNull("Missing $label in $state", action)
                            bounds(action).also {
                                assertTrue("$label retains its 48 dp interaction area", it.height() >= (48 * density).toInt() - 1)
                                assertTrue("$label fits the viewport", viewport.contains(it))
                            }
                        }
                        actionBounds.zipWithNext().forEach { (first, second) ->
                            assertFalse("Action targets must not overlap", Rect.intersects(first, second))
                        }
                        capture("${layout.width}-${layout.scale}-${layout.dark}-$index-$receiving")
                    }
                }
            } finally {
                runner.runOnMainSync { owner.scope.cancel(); activity.finish() }
                runner.waitForIdleSync()
            }
        }
    }

    @Test fun sharedActionMatchesHomeSizeAndFiresOnlyOnce() {
        requireDisposableReview()
        val runner = InstrumentationRegistry.getInstrumentation()
        for (layout in layouts) {
            val activity = startActivity()
            val events = AtomicInteger()
            val drawn = CountDownLatch(1)
            try {
                runner.runOnMainSync {
                    activity.setContent {
                        Fixture(layout) {
                            OutlinedButton(onClick = {}, shape = MaterialTheme.shapes.small,
                                colors = ButtonDefaults.outlinedButtonColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                                contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
                                modifier = Modifier.defaultMinSize(minHeight = 32.dp)) { Text("Home action") }
                            TransferActionButton(onClick = { events.incrementAndGet() }) { Text("Transfer action") }
                        }
                        SideEffect { activity.window.decorView.postOnAnimation { drawn.countDown() } }
                    }
                }
                assertTrue(drawn.await(10, TimeUnit.SECONDS))
                idle()
                val tree = awaitLabels(listOf("Home action", "Transfer action"))
                val reference = clickable(labels(tree, "Home action").singleOrNull())
                val transfer = clickable(labels(tree, "Transfer action").singleOrNull())
                assertNotNull(reference)
                assertNotNull(transfer)
                assertEquals("Shared transfer sizing matches Home", bounds(reference).height(), bounds(transfer).height())
                assertTrue(transfer!!.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                idle()
                assertEquals(1, events.get())
            } finally {
                runner.runOnMainSync { activity.finish() }
                runner.waitForIdleSync()
            }
        }
    }

    @Test fun groupedSettingsKeepCompactHelpersAndPermissionActions() {
        requireDisposableReview()
        val runner = InstrumentationRegistry.getInstrumentation()
        for (layout in layouts) {
            val activity = startActivity()
            val app = activity.application as AniCeApplication
            try {
                runner.runOnMainSync {
                    activity.setContent {
                        Fixture(layout) {
                            Column(Modifier.verticalScroll(rememberScrollState()),
                                verticalArrangement = Arrangement.spacedBy(12.dp)) {
                                Text("Updates")
                                Surface(shape = MaterialTheme.shapes.small, color = MaterialTheme.colorScheme.surfaceContainer) {
                                    Column(Modifier.padding(horizontal = 12.dp, vertical = 4.dp)) {
                                        UpdateSettingsContent(false, true, UpdateStatus.Idle, null, {}, {}, {})
                                    }
                                }
                                Text("Clipboard")
                                Surface(shape = MaterialTheme.shapes.small, color = MaterialTheme.colorScheme.surfaceContainer) {
                                    Column(Modifier.padding(horizontal = 12.dp, vertical = 4.dp)) {
                                        ClipboardSettings(app.clipboard, emptyList(), grouped = true)
                                    }
                                }
                                Text("Notification sync")
                                Surface(shape = MaterialTheme.shapes.small, color = MaterialTheme.colorScheme.surfaceContainer) {
                                    Column(Modifier.padding(horizontal = 12.dp, vertical = 4.dp)) {
                                        NotificationSettings(app.notificationMirror)
                                    }
                                }
                            }
                        }
                    }
                }
                idle()
                val tree = awaitLabels(listOf("Saved on this phone. Pausing keeps saved clips.",
                    "Check for updates", "Enable notification access"))
                assertEquals(1, labels(tree, "Saved on this phone. Pausing keeps saved clips.").size)
                for (label in listOf("Check for updates", "Enable notification access")) {
                    val action = clickable(labels(tree, label).singleOrNull())
                    assertNotNull("Missing $label", action)
                    val density = minOf(activity.resources.displayMetrics.density,
                        activity.resources.displayMetrics.widthPixels / layout.width.toFloat())
                    assertTrue("$label retains 48 dp", bounds(action).height() >= (48 * density).toInt() - 1)
                }
                capture("settings-${layout.width}-${layout.scale}-${layout.dark}")
            } finally {
                runner.runOnMainSync { activity.finish() }
                runner.waitForIdleSync()
            }
        }
    }

    @Composable private fun Fixture(layout: Layout, content: @Composable ColumnScope.() -> Unit) {
        val configuration = Configuration(LocalConfiguration.current).apply {
            uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
                if (layout.dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        }
        val nativeDensity = LocalDensity.current
        // Expanded logical widths stay within this physical display; no device setting is changed.
        val density = minOf(nativeDensity.density,
            InstrumentationRegistry.getInstrumentation().targetContext.resources.displayMetrics.widthPixels / layout.width.toFloat())
        CompositionLocalProvider(LocalConfiguration provides configuration) {
            AniCeTheme {
                CompositionLocalProvider(LocalDensity provides Density(density, layout.scale)) {
                    Surface(Modifier.fillMaxSize()) {
                        Box(Modifier.fillMaxSize()) {
                            Column(Modifier.widthIn(max = layout.width.dp).fillMaxWidth().safeDrawingPadding().padding(12.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp), content = content)
                        }
                    }
                }
            }
        }
    }

    private fun requireDisposableReview() {
        val runner = InstrumentationRegistry.getInstrumentation()
        assumeTrue("UI fixtures require aniCe Preview",
            runner.targetContext.packageName == "io.github.anisharyal09.anice.preview")
        assumeTrue("Physical UI review needs explicit opt-in", Build.HARDWARE in setOf("ranchu", "goldfish") ||
            InstrumentationRegistry.getArguments().getString("allowPhysicalUiReview") == "true")
        check(!runner.targetContext.getSystemService(KeyguardManager::class.java).isKeyguardLocked) {
            "Unlock the phone before native UI review; the fixture does not bypass the lock screen."
        }
    }

    private fun startActivity(): MainActivity {
        val runner = InstrumentationRegistry.getInstrumentation()
        runner.uiAutomation
        val activity = runner.startActivitySync(Intent(runner.targetContext, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as MainActivity
        runner.runOnMainSync { activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) }
        return activity
    }

    private fun idle() {
        val runner = InstrumentationRegistry.getInstrumentation()
        runner.waitForIdleSync()
        runner.uiAutomation.waitForIdle(250, 5000)
    }

    private fun root(): AccessibilityNodeInfo? {
        val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
        if (Build.VERSION.SDK_INT >= 34) automation.clearCache()
        return automation.rootInActiveWindow
    }

    private fun awaitLabels(required: List<String>, absent: List<String> = emptyList()): AccessibilityNodeInfo? {
        val deadline = android.os.SystemClock.uptimeMillis() + 5000
        do {
            val tree = root()
            if (required.all { labels(tree, it).isNotEmpty() } && absent.all { labels(tree, it).isEmpty() }) return tree
            Thread.sleep(50)
        } while (android.os.SystemClock.uptimeMillis() < deadline)
        capture("missing-fixture")
        error("Expected $required to be visible and $absent to be absent in ${root()?.packageName}:\n${describe(root())}")
    }

    private fun describe(node: AccessibilityNodeInfo?, depth: Int = 0): String {
        if (node == null || depth > 24) return ""
        return "  ".repeat(depth) + "${node.className} text=${node.text} description=${node.contentDescription}\n" +
            (0 until node.childCount).joinToString("") { describe(node.getChild(it), depth + 1) }
    }

    private fun labels(node: AccessibilityNodeInfo?, label: String): List<AccessibilityNodeInfo> {
        if (node == null) return emptyList()
        return (if (node.text?.toString() == label || node.contentDescription?.toString() == label) listOf(node) else emptyList()) +
            (0 until node.childCount).flatMap { labels(node.getChild(it), label) }
    }

    private fun clickable(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
        var current = node
        while (current != null) {
            if (current.isClickable) return current
            current = current.parent
        }
        return null
    }

    private fun bounds(node: AccessibilityNodeInfo?): Rect {
        assertNotNull(node)
        return Rect().also { node!!.getBoundsInScreen(it) }
    }

    private fun capture(name: String) {
        val runner = InstrumentationRegistry.getInstrumentation()
        val bitmap = runner.uiAutomation.takeScreenshot()
        assertNotNull(bitmap)
        val file = File(runner.targetContext.getExternalFilesDir(null), "transfer-review/$name.png")
        check(file.parentFile!!.isDirectory || file.parentFile!!.mkdirs())
        file.outputStream().use { assertTrue(bitmap!!.compress(Bitmap.CompressFormat.PNG, 100, it)) }
        bitmap!!.recycle()
    }
}

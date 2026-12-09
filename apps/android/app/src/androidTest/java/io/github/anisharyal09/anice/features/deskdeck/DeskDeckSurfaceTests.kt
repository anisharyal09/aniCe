// SPDX-License-Identifier: GPL-3.0-or-later
// Reviews the native deck and shortcut migration with isolated channels, without grants or ringing.
package io.github.anisharyal09.anice.features.deskdeck

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.accessibility.AccessibilityNodeInfo
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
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
import io.github.anisharyal09.anice.features.finddevice.*
import io.github.anisharyal09.anice.features.phoneinput.PhoneInputController
import io.github.anisharyal09.anice.features.phoneinput.PhoneInputMessage
import io.github.anisharyal09.anice.features.phoneinput.PhoneInputTrackpad
import io.github.anisharyal09.anice.infrastructure.connections.*
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.pairing.PairingMethod
import io.github.anisharyal09.anice.infrastructure.pairing.PeerTrustRecord
import io.github.anisharyal09.anice.infrastructure.session.Cbor
import io.github.anisharyal09.anice.ui.EmulatorPresentationRule
import io.github.anisharyal09.anice.ui.theme.AniCeTheme
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class DeskDeckSurfaceTests {
    @get:Rule val presentation: org.junit.rules.TestRule = EmulatorPresentationRule()
    private val runner get() = InstrumentationRegistry.getInstrumentation()
    private val context get() = runner.targetContext

    @Test fun twoFingerTapRightClicksButTwoFingerScrollDoesNot() {
        requirePreview()
        val harness = Harness(context)
        val owner = PhoneInputController()
        val channel = Harness.Channel(harness.peer, "ble")
        val activity = startActivity()
        fun messages() = channel.sent.mapNotNull(PhoneInputMessage::decode)
        try {
            onMain {
                owner.available(channel)
                owner.handle(channel.descriptor, PhoneInputMessage.of(1, Cbor.Integer(1024), Cbor.Integer(7)).encode())
                assertTrue(owner.start(harness.peer))
                val id = messages().single { it.kind == 2L }.text(0)
                owner.handle(channel.descriptor, PhoneInputMessage.of(3, Cbor.Text(id), Cbor.Integer(0)).encode())
                assertTrue(owner.active)
            }
            show(activity) { AniCeTheme { PhoneInputTrackpad(owner, true, false, onFullScreen = {}) } }
            val pad = bounds(awaitControl("Trackpad for the connected Mac"))
            assertTrue(pad.width() > 240 && pad.height() > 240)

            fun gesture(scroll: Boolean) {
                val start = SystemClock.uptimeMillis()
                fun send(action: Int, pointers: Int, moved: Boolean = false) {
                    val properties = Array(pointers) { index -> MotionEvent.PointerProperties().apply {
                        id = index
                        toolType = MotionEvent.TOOL_TYPE_FINGER
                    } }
                    val coordinates = Array(pointers) { index -> MotionEvent.PointerCoords().apply {
                        x = pad.exactCenterX() + index * 52f
                        y = pad.exactCenterY() + if (moved) 90f else 0f
                        pressure = 1f
                        size = 1f
                    } }
                    val event = MotionEvent.obtain(start, SystemClock.uptimeMillis(), action, pointers,
                        properties, coordinates, 0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, 0)
                    try { assertTrue(runner.uiAutomation.injectInputEvent(event, true)) }
                    finally { event.recycle() }
                }
                send(MotionEvent.ACTION_DOWN, 1)
                send(MotionEvent.ACTION_POINTER_DOWN or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT), 2)
                if (scroll) send(MotionEvent.ACTION_MOVE, 2, moved = true)
                send(MotionEvent.ACTION_POINTER_UP or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT), 2, moved = scroll)
                send(MotionEvent.ACTION_UP, 1, moved = scroll)
                idle()
            }

            gesture(scroll = false)
            assertEquals(listOf(2L, 0L), messages().filter { it.kind == 7L }.map { it.number(2) })
            assertFalse(messages().any { it.kind == 8L })
            gesture(scroll = true)
            assertTrue(messages().any { it.kind == 8L })
            assertEquals(listOf(2L, 0L), messages().filter { it.kind == 7L }.map { it.number(2) })
        } finally {
            onMain { owner.retired(channel.descriptor); harness.close(); activity.finish() }
        }
    }

    @Test fun findMacUsesItsOwnReadinessFeedbackAndRequestLifecycleInTheActualDeck() {
        requirePreview()
        val restore = overridePreferences("desk_deck", mapOf("selected_peer" to "mac-a", "keep_awake_charging" to false))
        val activity = startActivity()
        val h = Harness(context)
        var connects = 0
        try {
            onMain { h.connect(findCapable = false); h.deck.start(h.peer); h.sample() }
            show(activity) {
                Fixture(false, 1f, 320) {
                    DeskDeckView(h.deck, h.power, h.find, listOf(record(h.peer)), true,
                        onConnect = { connects++ }, onPairMac = {})
                }
            }
            reveal("Find Mac is not available on this connection.")
            awaitControl("Find Mac", enabled = false)
            assertTrue(h.deck.readingsAreFresh)
            onMain { h.find.handle(h.channel.descriptor, FindDeviceMessage(1).encode()) }
            awaitControl("Notify Mac")
            awaitControl("Find Mac", enabled = true)
            onMain { assertTrue(h.deck.command(1)); assertTrue(h.deck.isBusy(1)) }
            click("Find Mac")
            awaitControl("Waiting for Mac")
            awaitControl("Find Mac", enabled = false)
            assertEquals(1, h.requests().size)
            assertEquals(1, h.deckCommands())
            assertEquals(0, connects)
            assertEquals(0, h.posts)
            assertNull(find(root(), "Allow Find Phone alerts"))
            awaitControl("Waiting for Mac").performAction(AccessibilityNodeInfo.ACTION_CLICK)
            idle()
            assertEquals("Disabled activation cannot send twice", 1, h.requests().size)

            onMain { h.reply(FindResult.BLOCKED) }
            awaitControl("aniCe → Settings → Permissions → Notifications")
            awaitControl("Find Mac", enabled = true)
            assertEquals("Sending…", h.deck.actionFeedback(1))
            capture(activity, "find-blocked-actual-deck")
            onMain { h.advance(4_000) }
            assertFalse(h.deck.readingsAreFresh)
            assertEquals(DeskDeckConnectionState.STALE, h.deck.connectionState)
            reveal("Lock Mac", AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD)
            assertFalse(awaitControl("Lock Mac").isEnabled)
            reveal("Find Mac")
            assertTrue(awaitControl("Find Mac").isEnabled)
            click("Find Mac")
            onMain { h.reply(FindResult.SUBMITTED) }
            awaitControl("Mac submitted the notification")
            awaitControl("Find Mac", enabled = true)
            capture(activity, "find-submitted-stale-deck")

            click("Find Mac")
            onMain { h.advance(10_000) }
            awaitControl("No response received")
            awaitControl("Find Mac", enabled = true)
            assertEquals(3, h.requests().size)
            onMain { h.deck.refresh() }
            idle()
            assertEquals("Refresh cannot replay a Find request", 3, h.requests().size)
            assertEquals("Refresh cannot replay Lock Mac", 1, h.deckCommands())
            click("Find Mac")
            val retired = h.channel
            val old = h.requests().last()
            onMain { h.deck.retired(retired.descriptor); h.find.retired(retired.descriptor) }
            awaitControl("Connection closed")
            awaitControl("Find Mac", enabled = false)
            onMain { h.connect() }
            awaitControl("Find Mac", enabled = true)
            assertTrue(h.requests().isEmpty())
            onMain {
                assertEquals(DataHandling.DISCARDED, h.find.handle(retired.descriptor,
                    FindDeviceMessage(3, old.id, old.sequence, 0).encode()))
            }
            awaitControl("Connection closed")
            assertEquals(0, connects)
            assertEquals(0, h.posts)
        } finally {
            onMain { h.close(); activity.finish() }
            restore()
        }
    }

    @Test fun screenshotTrackpadEndsAndDoesNotReplayAcrossDoneBackOrRecreation() {
        requirePreview()
        val restore = overridePreferences("desk_deck", mapOf(
            "selected_peer" to "mac-a",
            "screenshot_open_trackpad" to true,
        ))
        val harness = Harness(context)
        val input = PhoneInputController()
        val bluetooth = Harness.Channel(harness.peer, "ble")
        val version = DESK_DECK_CAPTURE_STATE_VERSION
        val screenshotActions = 72L
        var sequence = 0L
        fun deckCommands() = harness.channel.sent.mapNotNull(DeskDeckMessage::decode).filter { it.kind == 4L }
        fun inputMessages() = bluetooth.sent.mapNotNull(PhoneInputMessage::decode)
        fun report(active: Boolean) = onMain {
            val actions = screenshotActions or (if (active) DESK_DECK_SELECTION_ACTIVE else 0L)
            harness.sample(version = version, actions = actions, sequence = ++sequence)
        }
        fun reply(command: DeskDeckMessage, result: Long = 0) = onMain {
            val response = DeskDeckMessage(kind = 5, version = version, subscription = command.subscription,
                commandId = command.commandId, result = result)
            assertEquals(DataHandling.HANDLED, harness.deck.handle(harness.channel.descriptor, response.encode()))
        }
        fun beginTrackpad() {
            reveal("Screenshot")
            click("Screenshot")
            click("Selected area")
            val command = deckCommands().last()
            assertEquals("selection", command.target)
            report(active = true)
            reply(command)
            awaitControl("Mac trackpad")
            onMain {
                val start = inputMessages().last { it.kind == 2L }
                val accepted = PhoneInputMessage.of(3, Cbor.Text(start.text(0)), Cbor.Integer(0))
                assertEquals(DataHandling.HANDLED, input.handle(bluetooth.descriptor, accepted.encode()))
            }
            awaitControl("Move to point")
        }

        try {
            onMain {
                harness.connect(version = version, actions = screenshotActions)
                input.available(bluetooth)
                val capability = PhoneInputMessage.of(1, Cbor.Integer(1024), Cbor.Integer(7))
                input.handle(bluetooth.descriptor, capability.encode())
            }
            val intent = Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            ActivityScenario.launch<MainActivity>(intent).use { scenario ->
                fun attachDeck() {
                    lateinit var activity: MainActivity
                    scenario.onActivity { activity = it }
                    show(activity) {
                        AniCeTheme {
                            DeskDeckView(harness.deck, harness.power, harness.find, listOf(record(harness.peer)), true,
                                onConnect = {}, onPairMac = {}, canControlMac = true,
                                phoneInput = input, controlMacPeer = harness.peer)
                        }
                    }
                    report(active = false)
                }
                attachDeck()

                beginTrackpad()
                report(active = false)
                awaitAbsent("Mac trackpad")
                awaitInactive(input)
                assertEquals(1, inputMessages().count { it.kind == 10L })
                assertTrue(deckCommands().none { it.target == "cancel" })

                beginTrackpad()
                click("Done")
                awaitAbsent("Mac trackpad")
                awaitInactive(input)
                assertEquals("cancel", deckCommands().last().target)
                onMain { harness.advance(6_001) }
                assertTrue(harness.deck.interactiveScreenshotActive)
                assertFalse(harness.deck.readingsAreFresh)
                assertFalse(harness.deck.screenshotCancellationPending)
                reveal("Screenshot")
                click("Screenshot")
                awaitControl("Full-screen timer")
                reveal("Cancel capture")
                click("Cancel capture")
                assertEquals(2, deckCommands().count { it.target == "cancel" })
                reply(deckCommands().last())
                report(active = false)
                click("Done")

                beginTrackpad()
                ParcelFileDescriptor.AutoCloseInputStream(runner.uiAutomation.executeShellCommand("input keyevent KEYCODE_BACK"))
                    .use { it.readBytes() }
                idle()
                awaitAbsent("Mac trackpad")
                awaitInactive(input)
                assertEquals(3, deckCommands().count { it.target == "cancel" })
                reply(deckCommands().last())
                report(active = false)

                beginTrackpad()
                val previous = deckCommands().last().subscription
                val started = inputMessages().count { it.kind == 2L }
                val commands = deckCommands().size
                scenario.recreate()
                attachDeck()
                awaitAbsent("Mac trackpad")
                awaitInactive(input)
                assertEquals(started, inputMessages().count { it.kind == 2L })
                assertEquals(commands, deckCommands().size)
                assertTrue(harness.channel.sent.mapNotNull(DeskDeckMessage::decode)
                    .any { it.kind == 6L && it.subscription == previous })
            }
        } finally {
            onMain { input.retired(bluetooth.descriptor); harness.close() }
            restore()
        }
    }

    @Test fun findCardAndPeerChoicesReflowAcrossThemesWidthsAndTextSizes() {
        requirePreview()
        val restoreDeck = overridePreferences("desk_deck", mapOf("selected_peer" to "mac-a", "keep_awake_charging" to false))
        val restoreAppearance = overridePreferences("appearance", mapOf("mode" to "System"))
        try {
            for (dark in listOf(false, true)) for (scale in listOf(0.8f, 1.2f)) for (width in listOf(280, 640)) {
                val activity = startActivity()
                val h = Harness(context)
                val other = h.peer.copy(deviceId = "mac-b", fingerprint = "fingerprint-b",
                    deviceName = "Second studio Mac with a long name")
                try {
                    onMain { h.connect(); h.deck.start(h.peer); h.sample() }
                    show(activity) {
                        Fixture(dark, scale, width) {
                            Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                Text("Mac Desk Deck", style = MaterialTheme.typography.titleMedium)
                                DeskDeckView(h.deck, h.power, h.find, listOf(record(h.peer), record(other)), true,
                                    onConnect = {}, onPairMac = {}, modifier = Modifier.weight(1f))
                            }
                        }
                    }
                    reveal("Find Mac")
                    val ready = awaitControl("Find Mac")
                    val density = minOf(activity.resources.displayMetrics.density,
                        activity.resources.displayMetrics.widthPixels / width.toFloat())
                    assertTrue(ready.isEnabled)
                    assertTrue(bounds(ready).height() >= (48 * density).toInt() - 1)
                    assertTrue(bounds(root()).contains(bounds(ready)))
                    val id = "${if (dark) "dark" else "light"}-${(scale * 100).toInt()}-$width"
                    capture(activity, "find-ready-$id")
                    click("Find Mac")
                    onMain { h.reply(FindResult.BLOCKED); h.advance(4_000) }
                    awaitControl("aniCe → Settings → Permissions → Notifications")
                    val guidance = awaitControl("Find Mac", enabled = true)
                    assertTrue(bounds(root()).contains(bounds(guidance)))
                    capture(activity, "find-recovery-$id")
                    click(other.deviceName)
                    assertFalse(h.find.canFind(other))
                    reveal("Find Mac")
                    awaitControl("Connect this Mac to send an alert")
                    awaitControl("Find Mac", enabled = false)
                    assertNull("Another peer must not inherit permission feedback",
                        find(root(), "aniCe → Settings → Permissions → Notifications"))
                    capture(activity, "find-other-peer-$id")
                    click(h.peer.deviceName)
                    reveal("Find Mac")
                    awaitControl("aniCe → Settings → Permissions → Notifications")
                    awaitControl("Find Mac", enabled = true)
                    assertEquals("Selection never sends another request", 1, h.channels.sumOf { channel ->
                        channel.sent.count { FindDeviceMessage.decode(it)?.kind == 2L }
                    })
                } finally { onMain { h.close(); activity.finish() } }
            }
        } finally { restoreDeck(); restoreAppearance() }
    }

    @Test fun findPhonePermissionRecoveryRetainsIndependentLocalActionsAndNativeReceiverIdentity() {
        requirePreview()
        val activity = startActivity()
        val allowed = mutableStateOf(false)
        val showGranted = mutableStateOf(false)
        val requestable = mutableStateOf(true)
        var requests = 0
        var settings = 0
        try {
            show(activity) {
                Fixture(true, 1.2f, 280) {
                    Column(Modifier.fillMaxWidth().padding(12.dp)) {
                        FindPhonePermissionRow(allowed.value, showGranted.value, requestable.value,
                            request = { requests++ }, openSettings = { settings++ })
                    }
                }
            }
            val action = awaitControl("Allow Find Phone alerts")
            assertTrue(bounds(action).height() >= (48 * activity.resources.displayMetrics.density).toInt() - 1)
            click("Allow Find Phone alerts")
            assertEquals(1, requests)
            assertEquals(0, settings)
            runner.runOnMainSync { requestable.value = false }
            click("Notification settings")
            assertEquals(1, requests)
            assertEquals(1, settings)
            capture(activity, "find-phone-permission-denied")
            runner.runOnMainSync { allowed.value = true }
            awaitAbsent("Find Phone notifications")
            runner.runOnMainSync { showGranted.value = true }
            awaitControl("Find Phone notifications")
            awaitControl("Receive Find Phone ringing requests")
            assertNull(find(root(), "Notification settings"))
            assertNull(find(root(), "Allow Find Phone alerts"))
            capture(activity, "find-phone-permission-granted")

            val service = context.packageManager.getServiceInfo(ComponentName(context, FindDeviceRingService::class.java), 0)
            assertFalse(service.exported)
            assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK, service.foregroundServiceType)
            val receiver = context.packageManager.getReceiverInfo(ComponentName(context, FindDeviceDismissReceiver::class.java), 0)
            assertFalse(receiver.exported)
            assertEquals("anice_find_device", FindDeviceNotification.CHANNEL)
            val intent = findPhoneNotificationSettingsIntent(context)
            assertEquals(context.packageName, intent.getStringExtra(android.provider.Settings.EXTRA_APP_PACKAGE))
        } finally { runner.runOnMainSync { activity.finish() } }
    }

    @Test fun nativeLauncherMigratesOneDeskDeckShortcutAndKeepsEmptyFavouritesAfterRestart() {
        requirePreview()
        val restore = overridePreferences("ui_preferences", mapOf(
            "favourite_features" to "Files,FindDevice,DeskDeck,Clipboard",
            "feature_order" to "Files,FindDevice,Clipboard,DeskDeck",
        ))
        var activity: MainActivity? = null
        try {
            activity = startActivity()
            click("Favourites")
            awaitControl("Mac Desk Deck")
            assertEquals(1, count(root(), "Mac Desk Deck"))
            assertNull(find(root(), "Find Device"))
            capture(activity, "favourites-migrated-native-shell")
            val prefs = context.getSharedPreferences("ui_preferences", Context.MODE_PRIVATE)
            assertEquals("Files,DeskDeck,Clipboard", prefs.getString("favourite_features", null))
            assertEquals("Files,DeskDeck,Clipboard", prefs.getString("feature_order", null))
            click("Mac Desk Deck")
            awaitControl("Pair a Mac to use Desk Deck")
            click("Back")
            awaitControl("Your selected shortcuts")
            assertNotNull(find(root(), "Mac Desk Deck"))
            click("Features")
            awaitControl("Open a feature")
            assertNull(find(root(), "Find Device"))
            capture(activity, "features-without-standalone-find")
            reveal("More in aniCe")
            val guideFooter = awaitControl("More in aniCe")
            assertTrue(bounds(guideFooter).height() >= (48 * activity.resources.displayMetrics.density).toInt() - 1)
            capture(activity, "features-footer-native-shell")
            click("More in aniCe")
            awaitControl("aniCe Guide")
            click("Back")
            reveal("Open a feature", AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD)
            val current = activity
            runner.runOnMainSync { current.finish() }
            activity = null
            idle()
            assertTrue(prefs.edit().putString("favourite_features", "").commit())
            activity = startActivity()
            click("Favourites")
            awaitControl("No favourites yet")
            assertNull(find(root(), "Mac Desk Deck"))
            assertEquals("", prefs.getString("favourite_features", null))
        } finally {
            activity?.let { current -> runner.runOnMainSync { current.finish() } }
            restore()
        }
    }

    @Test fun nativePermissionsKeepsFindPhoneRecoveryOutsideTheDeckWithoutRequestingAccess() {
        requirePreview()
        val app = context.applicationContext as io.github.anisharyal09.anice.AniCeApplication
        val allowed = app.findDeviceNotification.permitted()
        val activity = startActivity()
        try {
            click("Settings")
            click("Permissions")
            // Wait for Permissions-only purpose details before scrolling so an in-flight category switch cannot overshoot.
            awaitControl("Relay incoming SMS to Mac.")
            reveal("Find Phone notifications")
            awaitControl("Find Phone notifications")
            awaitControl("Receive Find Phone ringing requests from your Mac")
            if (!allowed) {
                reveal("Allow Find Phone alerts")
                awaitControl("Allow Find Phone alerts")
            }
            capture(activity, "find-phone-native-permissions")
            assertEquals("Viewing recovery never grants permission", allowed, app.findDeviceNotification.permitted())
            assertNull(app.findDevice.incomingAlert)
        } finally { runner.runOnMainSync { activity.finish() } }
    }

    @Test fun statusDetailsStayInlineOnPhoneAndAudioOutputCardSwitchesRoutesAndShowsPingMac() {
        requirePreview()
        val restoreDeck = overridePreferences("desk_deck", mapOf("selected_peer" to "mac-a", "keep_awake_charging" to false))
        val restoreAppearance = overridePreferences("appearance", mapOf("mode" to "System"))
        val speakerID = UUID.randomUUID().toString()
        val airpodsID = UUID.randomUUID().toString()
        val catalogRevision = UUID.randomUUID().toString()
        try {
            for (dark in listOf(false, true)) {
                val activity = startActivity()
                val h = Harness(context)
                try {
                    onMain {
                        h.connect(version = 7, actions = 41)
                        h.deck.start(h.peer)
                        h.sample(version = 7, actions = 41, outputRouteID = speakerID)
                        // Older Macs answer the v7 subscription with a v5 output page.
                        h.outputCatalog(catalogRevision, listOf(
                            DeskDeckOutputRoute(speakerID, "MacBook Pro Speakers"),
                            DeskDeckOutputRoute(airpodsID, "AirPods Pro (USB-C)"),
                        ))
                    }
                    show(activity) {
                        Fixture(dark, 1f, 412) {
                            Column(Modifier.fillMaxSize().padding(horizontal = 4.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                Text("Mac Desk Deck", style = MaterialTheme.typography.titleMedium)
                                DeskDeckView(h.deck, h.power, h.find, listOf(record(h.peer)), true,
                                    onConnect = {}, onPairMac = {}, modifier = Modifier.weight(1f))
                            }
                        }
                    }
                    val density = minOf(activity.resources.displayMetrics.density,
                        activity.resources.displayMetrics.widthPixels / 412f)
                    val details = awaitControl("Details")
                    val detailsBounds = bounds(details)
                    val liveSummary = awaitControl("Live ·")
                    val summaryBounds = bounds(liveSummary)
                    assertTrue("Details must stay inline with status summary on phone",
                        detailsBounds.top <= summaryBounds.bottom && detailsBounds.left >= summaryBounds.left)
                    assertTrue("Details must keep 48dp minimum height", detailsBounds.height() >= (48 * density).toInt() - 1)
                    assertTrue("Details height must stay single-row", detailsBounds.height() < (72 * density).toInt())

                    capture(activity, "desk-deck-top-${if (dark) "dark" else "light"}")

                    reveal("Mac output volume")
                    val selector = awaitControl("MacBook Pro Speakers")
                    awaitControl("2 Mac outputs · tap to switch")
                    awaitControl("35%")
                    val refreshOutputs = awaitControl("Refresh output devices")
                    assertTrue(bounds(selector).height() >= (48 * density).toInt() - 1)
                    assertTrue(bounds(refreshOutputs).height() >= (48 * density).toInt() - 1)
                    assertTrue(bounds(root()).contains(bounds(selector)))
                    capture(activity, "desk-deck-output-${if (dark) "dark" else "light"}")

                    if (!dark) {
                        click("Refresh output devices")
                        awaitControl("Loading Mac outputs…")
                        onMain {
                            h.advance(8_000)
                            h.sample(version = 7, actions = 41, outputRouteID = speakerID, sequence = 2)
                        }
                        awaitControl("Couldn’t load Mac outputs")
                        assertTrue(awaitControl("Refresh output devices").isEnabled)
                        assertTrue(awaitControl("Mac output volume").isEnabled)
                        click("Refresh output devices")
                        onMain {
                            h.outputCatalog(catalogRevision, listOf(
                                DeskDeckOutputRoute(speakerID, "MacBook Pro Speakers"),
                                DeskDeckOutputRoute(airpodsID, "AirPods Pro (USB-C)"),
                            ), version = 7)
                        }
                        click("MacBook Pro Speakers")
                        awaitControl("AirPods Pro (USB-C)")
                        capture(activity, "desk-deck-output-menu-light")
                        click("AirPods Pro (USB-C)")
                        val commands = h.channels.flatMap { c -> c.sent.mapNotNull(DeskDeckMessage::decode).filter { it.kind == 4L } }
                        assertTrue("Selecting an output route sends action 10 for the chosen route",
                            commands.any { it.action == 10L && it.target == airpodsID && it.revision == catalogRevision })
                    }
                    reveal("Find Mac")
                    awaitControl("Ping Mac")
                } finally { onMain { h.close(); activity.finish() } }
            }

            val compactActivity = startActivity()
            val compactHarness = Harness(context)
            try {
                onMain {
                    compactHarness.connect(version = 5, actions = 41)
                    compactHarness.deck.start(compactHarness.peer)
                    compactHarness.sample(version = 5, actions = 41, outputRouteID = speakerID)
                    compactHarness.outputCatalog(catalogRevision, listOf(
                        DeskDeckOutputRoute(speakerID, "MacBook Pro Speakers"),
                        DeskDeckOutputRoute(airpodsID, "AirPods Pro (USB-C)"),
                    ))
                    compactHarness.close()
                }
                show(compactActivity) {
                    Fixture(false, 1.2f, 280) {
                        Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text("Mac Desk Deck", style = MaterialTheme.typography.titleMedium)
                            DeskDeckView(compactHarness.deck, compactHarness.power, compactHarness.find,
                                listOf(record(compactHarness.peer)), true, onConnect = {}, onPairMac = {}, modifier = Modifier.weight(1f))
                        }
                    }
                }
                val compactDensity = minOf(compactActivity.resources.displayMetrics.density,
                    compactActivity.resources.displayMetrics.widthPixels / 280f)
                val connectButton = awaitControl("Connect")
                val detailsButton = awaitControl("Details")
                assertTrue(bounds(root()).contains(bounds(connectButton)))
                assertTrue(bounds(root()).contains(bounds(detailsButton)))
                assertTrue(bounds(detailsButton).height() >= (48 * compactDensity).toInt() - 1)
                reveal("Output device")
                awaitControl("Output device")
                reveal("Output volume")
                awaitControl("Output volume")
                capture(compactActivity, "desk-deck-v5-compact-light")
                reveal("Find Mac")
                awaitControl("Ping Mac")
            } finally { onMain { compactHarness.close(); compactActivity.finish() } }
        } finally { restoreDeck(); restoreAppearance() }
    }

    private class Harness(context: Context) {
        val peer = DeviceIdentity("mac-a", "Studio Mac with a long device name", "macos", "key", "fingerprint-a")
        private var time = 1_000L
        private data class Timer(val deadline: Long, val wake: CompletableDeferred<Unit>)
        private val timers = mutableListOf<Timer>()
        private suspend fun wait(millis: Long) {
            val timer = Timer(time + millis, CompletableDeferred())
            timers.add(timer)
            try { timer.wake.await() } finally { timers.remove(timer) }
        }
        var posts = 0
        val find = FindDeviceController(object : FindDeviceNotifying {
            override suspend fun post(identifier: String, peerName: String): FindResult { posts++; return FindResult.SUBMITTED }
            override fun clear(identifier: String) {}
        }, now = { time }, wait = ::wait)
        val deck = DeskDeckController(clock = { time }, wait = ::wait)
        val power = DevicePowerController(context)
        val channels = mutableListOf<Channel>()
        lateinit var channel: Channel
        class Channel(peer: DeviceIdentity, transport: String = "lan") : SecuredChannel {
            override val descriptor = ChannelDescriptor(UUID.randomUUID().toString(), transport, peer)
            val sent = mutableListOf<ByteArray>()
            override suspend fun sendData(bytes: ByteArray) { sent.add(bytes) }
        }
        suspend fun connect(findCapable: Boolean = true, version: Long = 3, actions: Long = 9) {
            channel = Channel(peer).also { channels.add(it) }
            deck.available(channel)
            find.available(channel)
            deck.handle(channel.descriptor, DeskDeckMessage(kind = 1, version = version, actions = actions).encode())
            if (findCapable) find.handle(channel.descriptor, FindDeviceMessage(1).encode())
        }
        suspend fun sample(version: Long = 3, actions: Long = 9, outputRouteID: String = "", sequence: Long = 1) {
            val subscription = channel.sent.mapNotNull(DeskDeckMessage::decode).last { it.kind == 2L }.subscription
            val gib = 1_073_741_824L
            deck.handle(channel.descriptor, DeskDeckMessage(
                kind = 3, version = version, subscription = subscription, sequence = sequence,
                cpuPercent = 12, memoryUsed = 8 * gib, memoryTotal = 16 * gib, thermalState = 0, actions = actions,
                memoryActive = 4 * gib, memoryWired = 2 * gib, memoryCompressed = gib,
                memoryApp = 3 * gib, memoryCached = 5 * gib, memoryFree = 3 * gib, memorySwap = 0,
                outputRouteID = outputRouteID,
                outputSupported = true, outputTarget = UUID.randomUUID().toString(),
                outputRevision = UUID.randomUUID().toString(), outputLevel = 35,
                powerState = 3, powerPercent = 72, powerSource = 2,
            ).encode())
        }
        suspend fun outputCatalog(catalogRevision: String, routes: List<DeskDeckOutputRoute>, version: Long = 5) {
            val subscription = channel.sent.mapNotNull(DeskDeckMessage::decode).last { it.kind == 2L }.subscription
            assertEquals(DataHandling.HANDLED, deck.handle(channel.descriptor, DeskDeckMessage(
                kind = 12, version = version, subscription = subscription,
                page = 0, pageCount = 1, catalogRevision = catalogRevision, outputRoutes = routes,
            ).encode()))
        }
        fun requests() = channel.sent.mapNotNull(FindDeviceMessage::decode).filter { it.kind == 2L }
        fun deckCommands() = channels.sumOf { c -> c.sent.mapNotNull(DeskDeckMessage::decode).count { it.kind == 4L } }
        suspend fun reply(result: FindResult) {
            val request = requests().last()
            find.handle(channel.descriptor, FindDeviceMessage(3, request.id, request.sequence, result.ordinal.toLong()).encode())
        }
        fun advance(millis: Long) {
            time += millis
            timers.filter { it.deadline <= time }.toList().forEach { it.wake.complete(Unit) }
        }
        fun close() {
            deck.stop()
            channels.forEach { deck.retired(it.descriptor); find.retired(it.descriptor) }
        }
    }

    @Composable private fun Fixture(dark: Boolean, scale: Float, width: Int, content: @Composable () -> Unit) {
        val configuration = Configuration(LocalConfiguration.current).apply {
            uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
                if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        }
        val realDensity = LocalDensity.current.density
        val fittedDensity = minOf(realDensity, context.resources.displayMetrics.widthPixels / width.toFloat())
        CompositionLocalProvider(LocalConfiguration provides configuration) {
            AniCeTheme {
                CompositionLocalProvider(LocalDensity provides Density(fittedDensity, scale)) {
                    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                        // Surface propagates its minimum width; a separate Box makes the requested viewport real.
                        Box(Modifier.fillMaxSize().safeDrawingPadding()) {
                            Box(Modifier.width(width.dp).heightIn(max = if (width >= 600) 480.dp else 720.dp)
                                .padding(12.dp)) { content() }
                        }
                    }
                }
            }
        }
    }
    private fun record(peer: DeviceIdentity) = PeerTrustRecord(peer, "local", PairingMethod.QR, 1, byteArrayOf(), active = true)
    private fun requirePreview() {
        assumeTrue(Build.HARDWARE in setOf("ranchu", "goldfish"))
        assumeTrue(context.packageName == "io.github.anisharyal09.anice.preview")
        runner.uiAutomation
    }
    private fun startActivity() = runner.startActivitySync(
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as MainActivity
    private fun onMain(block: suspend () -> Unit) { runner.runOnMainSync { runBlocking { block() } } }
    private fun show(activity: MainActivity, content: @Composable () -> Unit) {
        val drawn = CountDownLatch(1)
        runner.runOnMainSync {
            activity.setContent {
                content()
                SideEffect { activity.window.decorView.postOnAnimation {
                    activity.window.decorView.postOnAnimation { drawn.countDown() }
                } }
            }
        }
        assertTrue(drawn.await(10, TimeUnit.SECONDS))
        idle()
    }
    private fun idle() { runner.waitForIdleSync(); runner.uiAutomation.waitForIdle(250, 5_000) }
    private fun root(): AccessibilityNodeInfo? {
        val automation = runner.uiAutomation
        if (Build.VERSION.SDK_INT >= 34) {
            automation.clearCache()
        } else {
            // Reapplying the same service info clears stale nodes on older Android versions.
            automation.serviceInfo = automation.serviceInfo
        }
        return automation.rootInActiveWindow
    }
    private fun find(node: AccessibilityNodeInfo?, label: String): AccessibilityNodeInfo? {
        if (node == null) return null
        if (node.text?.toString()?.contains(label) == true || node.contentDescription?.toString()?.contains(label) == true) return node
        for (i in 0 until node.childCount) find(node.getChild(i), label)?.let { return it }
        return null
    }
    private fun findText(node: AccessibilityNodeInfo?, label: String): AccessibilityNodeInfo? {
        if (node == null) return null
        if (node.text?.toString()?.contains(label) == true) return node
        for (i in 0 until node.childCount) findText(node.getChild(i), label)?.let { return it }
        return null
    }
    private fun count(node: AccessibilityNodeInfo?, label: String): Int {
        if (node == null) return 0
        return (if (node.text?.toString() == label || node.contentDescription?.toString() == label) 1 else 0) +
            (0 until node.childCount).sumOf { count(node.getChild(it), label) }
    }
    private fun awaitControl(label: String, enabled: Boolean? = null): AccessibilityNodeInfo {
        val deadline = android.os.SystemClock.uptimeMillis() + 5_000
        do {
            val tree = root()
            // Start at visible text rather than a neighbouring star whose description contains the row label.
            (findText(tree, label) ?: find(tree, label))?.takeIf { it.isVisibleToUser }?.let { node ->
                var current: AccessibilityNodeInfo? = node
                while (current != null) {
                    if (current.isClickable) break
                    current = current.parent
                }
                val control = current ?: node
                if (enabled == null || control.isEnabled == enabled) return control
            }
            android.os.SystemClock.sleep(50)
        } while (android.os.SystemClock.uptimeMillis() < deadline)
        error("Missing deck control: $label enabled=$enabled\n${describe(root())}")
    }
    private fun click(label: String) {
        assertTrue("Cannot activate $label", awaitControl(label).performAction(AccessibilityNodeInfo.ACTION_CLICK))
        idle()
    }
    private fun reveal(label: String, direction: Int = AccessibilityNodeInfo.ACTION_SCROLL_FORWARD) {
        fun scrollable(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
            if (node == null) return null
            if (node.isScrollable) return node
            for (i in 0 until node.childCount) scrollable(node.getChild(i))?.let { return it }
            return null
        }
        val deadline = android.os.SystemClock.uptimeMillis() + 5_000
        while (android.os.SystemClock.uptimeMillis() < deadline) {
            val tree = root()
            if (tree != null && find(tree, label)?.let { it.isVisibleToUser && bounds(tree).contains(bounds(it)) } == true) return
            val scroll = scrollable(tree)
            if (scroll != null && scroll.performAction(direction)) {
                idle()
            } else {
                // A dialog or activity transition can briefly leave no active root or scroll container.
                android.os.SystemClock.sleep(50)
            }
        }
        error("Could not reveal $label\n${describe(root())}")
    }
    private fun awaitAbsent(label: String) {
        val deadline = android.os.SystemClock.uptimeMillis() + 5_000
        do {
            // A transiently null active window is not evidence that the label went away.
            val tree = root()
            if (tree != null && find(tree, label) == null) return
            android.os.SystemClock.sleep(50)
        } while (android.os.SystemClock.uptimeMillis() < deadline)
        error("Deck control remained visible: $label")
    }
    private fun awaitInactive(owner: PhoneInputController) {
        val deadline = android.os.SystemClock.uptimeMillis() + 2_000
        while (owner.active && android.os.SystemClock.uptimeMillis() < deadline) {
            android.os.SystemClock.sleep(20)
        }
        assertFalse("Phone input session did not end", owner.active)
    }
    private fun bounds(node: AccessibilityNodeInfo?) = Rect().also { node?.getBoundsInScreen(it) }
    private fun describe(node: AccessibilityNodeInfo?, depth: Int = 0): String {
        if (node == null || depth > 24) return ""
        return "  ".repeat(depth) + "${node.className} ${node.text} ${node.contentDescription} enabled=${node.isEnabled} clickable=${node.isClickable} actions=${node.actionList}\n" +
            (0 until node.childCount).joinToString("") { describe(node.getChild(it), depth + 1) }
    }
    private fun capture(activity: MainActivity, name: String) {
        val view = activity.window.decorView
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        val copied = CountDownLatch(1)
        var result = PixelCopy.ERROR_UNKNOWN
        PixelCopy.request(activity.window, bitmap, { result = it; copied.countDown() }, Handler(Looper.getMainLooper()))
        assertTrue(copied.await(10, TimeUnit.SECONDS))
        assertEquals(PixelCopy.SUCCESS, result)
        val file = File(context.getExternalFilesDir(null), "desk-deck-review/$name.png")
        check(file.parentFile!!.isDirectory || file.parentFile!!.mkdirs())
        file.outputStream().use { assertTrue(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
        bitmap.recycle()
    }
    private fun overridePreferences(name: String, values: Map<String, Any>): () -> Unit {
        val preferences = context.getSharedPreferences(name, Context.MODE_PRIVATE)
        val saved = preferences.all.filterKeys { it in values }
        fun write(next: Map<String, Any?>) {
            val edit = preferences.edit()
            values.keys.forEach { key ->
                when (val value = next[key]) {
                    null -> edit.remove(key)
                    is String -> edit.putString(key, value)
                    is Boolean -> edit.putBoolean(key, value)
                    else -> error("Unexpected fixture preference")
                }
            }
            assertTrue(edit.commit())
        }
        write(values)
        return { write(saved) }
    }
}

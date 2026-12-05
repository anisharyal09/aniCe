// SPDX-License-Identifier: GPL-3.0-or-later
// Checks share-intent validation and the share activity's workspace handoff on Android.
package io.github.anisharyal09.anice.features.transfer

import android.content.ClipData
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.MediaStore
import android.view.KeyEvent
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.platform.app.InstrumentationRegistry
import io.github.anisharyal09.anice.MainActivity
import io.github.anisharyal09.anice.features.clipboard.SendToMacActivity
import io.github.anisharyal09.anice.ui.EmulatorPresentationRule
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test

class SharedFileIntentTest {
    @get:Rule val presentation: org.junit.rules.TestRule = EmulatorPresentationRule()

    @Test fun acceptsSingleMultipleAndClipDataFiles() {
        val one = Uri.parse("content://example/one")
        val two = Uri.parse("content://example/two")
        assertEquals(listOf(one), sharedFileUris(Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, one)))
        assertEquals(listOf(one, two), sharedFileUris(Intent(Intent.ACTION_SEND_MULTIPLE)
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(one, two))))
        assertEquals(listOf(one), sharedFileUris(Intent(Intent.ACTION_SEND).apply {
            clipData = ClipData.newRawUri("File", one)
        }))
    }
    @Test fun rejectsTextUnsafeUrisAndOversizedBatches() {
        assertNull(sharedFileUris(Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_TEXT, "hello")))
        assertNull(sharedFileUris(Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, Uri.parse("file:///private/file"))))
        assertNull(sharedFileUris(Intent(Intent.ACTION_SEND_MULTIPLE).putParcelableArrayListExtra(
            Intent.EXTRA_STREAM, ArrayList(List(129) { Uri.parse("content://example/$it") }))))
    }

    @Test fun textPreviewUrisAreIgnoredAndOnlyFileAttachmentsAreForwarded() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val preview = Uri.parse("content://example/preview")
        val file = Uri.parse("content://example/attachment")
        val text = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, "A shared link")
            .apply { clipData = ClipData.newRawUri("Link preview", preview) }
        assertFalse(isFileShare(text))
        assertFalse(isFileShare(Intent(text).setAction(Intent.ACTION_PROCESS_TEXT).putExtra(Intent.EXTRA_STREAM, file)))
        assertTrue(isFileShare(Intent(Intent.ACTION_SEND).setType("image/png").apply { clipData = text.clipData }))

        val files = Intent(text).putExtra(Intent.EXTRA_STREAM, file).apply {
            data = preview
            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        assertTrue(isFileShare(files))
        val forwarded = fileShareIntent(context, files)
        assertEquals(Intent.ACTION_SEND, forwarded.action)
        assertEquals(listOf(file), sharedFileUris(forwarded))
        assertNull(forwarded.data)
        assertNull(forwarded.extras)
        assertEquals(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
            forwarded.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                Intent.FLAG_GRANT_PREFIX_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION))

        val invalid = fileShareIntent(context, Intent(files).putExtra(Intent.EXTRA_STREAM, Uri.parse("file:///private/file")))
        assertNull(invalid.clipData)
        assertNull(sharedFileUris(invalid))
        assertEquals(0, invalid.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }

    @Test fun openingAnExistingWorkspaceKeepsTheDisconnectedShareOnBack() {
        val instrument = InstrumentationRegistry.getInstrumentation()
        val context = instrument.targetContext
        assumeTrue("Use an isolated emulator preview", Build.HARDWARE in setOf("ranchu", "goldfish") &&
            context.packageName == "io.github.anisharyal09.anice.preview")
        val main = instrument.startActivitySync(Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        val resolver = context.contentResolver
        val file = requireNotNull(resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, "anice-share-test-${SystemClock.uptimeMillis()}.txt")
            put(MediaStore.MediaColumns.MIME_TYPE, "text/plain")
        }))
        val automation = instrument.uiAutomation
        fun root(): AccessibilityNodeInfo? {
            if (Build.VERSION.SDK_INT >= 34) automation.clearCache()
            return automation.rootInActiveWindow
        }
        fun findControl(node: AccessibilityNodeInfo?, label: String): AccessibilityNodeInfo? {
            if (node == null) return null
            if (node.isVisibleToUser && node.text?.toString()?.contains(label) == true) {
                var target: AccessibilityNodeInfo? = node
                while (target != null) {
                    if (target.isClickable) return target
                    target = target.parent
                }
            }
            for (index in 0 until node.childCount) {
                findControl(node.getChild(index), label)?.let { return it }
            }
            return null
        }
        fun labels(node: AccessibilityNodeInfo?): List<String> = if (node == null) emptyList()
            else listOfNotNull(node.text?.toString()) + (0 until node.childCount).flatMap { labels(node.getChild(it)) }
        fun control(label: String): AccessibilityNodeInfo {
            val deadline = SystemClock.uptimeMillis() + 5_000
            do {
                findControl(root(), label)?.let { return it }
                SystemClock.sleep(50)
            } while (SystemClock.uptimeMillis() < deadline)
            throw AssertionError("Missing action $label. Screen: ${labels(root())}")
        }
        try {
            requireNotNull(resolver.openOutputStream(file)).use { it.write(1) }
            instrument.runOnMainSync {
                main.startActivity(Intent(main, SendToMacActivity::class.java)
                    .setAction(Intent.ACTION_SEND).setType("text/plain")
                    .putExtra(Intent.EXTRA_TEXT, "https://example.com/shared")
                    .apply { clipData = ClipData.newRawUri("Link preview", file) })
            }
            val close = control("Close")
            val linkActions = labels(root())
            assertTrue(linkActions.containsAll(listOf("Open in Mac", "Send as clipboard")))
            assertFalse(linkActions.contains("Send files to Mac"))
            assertTrue(close.performAction(AccessibilityNodeInfo.ACTION_CLICK))
            assertTrue(control("Favourites").isEnabled)

            instrument.runOnMainSync {
                main.startActivity(Intent(main, SendToMacActivity::class.java)
                    .setAction(Intent.ACTION_SEND).setType("application/octet-stream")
                    .putExtra(Intent.EXTRA_STREAM, file))
            }
            assertTrue(control("Retry").isEnabled)
            assertTrue(control("Open aniCe").performAction(AccessibilityNodeInfo.ACTION_CLICK))
            assertTrue(control("Favourites").isEnabled)
            instrument.sendKeyDownUpSync(KeyEvent.KEYCODE_BACK)
            assertTrue("The original share still contains its selection", control("Retry").isEnabled)
            assertTrue(control("Close").performAction(AccessibilityNodeInfo.ACTION_CLICK))
        } finally {
            instrument.runOnMainSync { main.finish() }
            resolver.delete(file, null, null)
        }
    }
}

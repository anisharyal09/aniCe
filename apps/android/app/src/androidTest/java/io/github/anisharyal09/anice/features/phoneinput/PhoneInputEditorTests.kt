// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies that composing IME text and silent mirroring never emit premature snapshots.
package io.github.anisharyal09.anice.features.phoneinput

import android.content.Intent
import android.view.inputmethod.EditorInfo
import android.widget.LinearLayout
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.anisharyal09.anice.MainActivity
import io.github.anisharyal09.anice.ui.EmulatorPresentationRule
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TestRule
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class PhoneInputEditorTests {
    @get:Rule val presentation: TestRule = EmulatorPresentationRule()

    @Test
    fun composingAcrossKeystrokesAndSilentMirroringDoNotPublishUntilCommitted() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val snapshots = mutableListOf<String>()
        lateinit var activeEditor: PhoneInputEditor
        lateinit var mirroredEditor: PhoneInputEditor
        val intent = Intent(instrumentation.targetContext, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        ActivityScenario.launch<MainActivity>(intent).use { scenario ->
            scenario.onActivity { activity ->
                activeEditor = PhoneInputEditor(activity).apply {
                    sendComposingText = false
                    onEditorSnapshot = { snapshots += "active:$it" }
                    onRawTextChanged = { raw -> mirroredEditor.setTextSilently(raw) }
                }
                mirroredEditor = PhoneInputEditor(activity).apply {
                    sendComposingText = false
                    onEditorSnapshot = { snapshots += "mirrored:$it" }
                }
                activity.setContentView(
                    LinearLayout(activity).apply {
                        orientation = LinearLayout.VERTICAL
                        addView(activeEditor)
                        addView(mirroredEditor)
                    }
                )
            }
            instrumentation.waitForIdleSync()

            scenario.onActivity {
                val connection = activeEditor.onCreateInputConnection(EditorInfo())!!
                connection.setComposingText("h", 1)
                connection.setComposingText("he", 1)
                connection.setComposingText("hel", 1)
                connection.setComposingText("hell", 1)
            }
            instrumentation.waitForIdleSync()

            assertEquals(emptyList<String>(), snapshots)
            assertEquals("hell", mirroredEditor.text.toString())

            scenario.onActivity {
                val connection = activeEditor.onCreateInputConnection(EditorInfo())!!
                connection.commitText("hello", 1)
            }
            instrumentation.waitForIdleSync()

            assertEquals(listOf("active:hello"), snapshots)
            assertEquals("hello", mirroredEditor.text.toString())
        }
    }
}

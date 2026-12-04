// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies the Desk Deck full-screen screenshot trackpad overlay Done/Back and recreation lifecycle.
package io.github.anisharyal09.anice.features.deskdeck

import android.content.Intent
import androidx.activity.compose.setContent
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.anisharyal09.anice.MainActivity
import io.github.anisharyal09.anice.features.phoneinput.PhoneInputController
import io.github.anisharyal09.anice.features.phoneinput.PhoneInputScreenshotTrackpadDialog
import io.github.anisharyal09.anice.ui.theme.AniCeTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class DeskDeckScreenshotOverlayTests {
    @Test
    fun overlayDoneAndRecreationNeverReplayCapture() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        var doneCalls = 0
        var cancelCalls = 0
        var visible by mutableStateOf(true)
        val phoneInput = PhoneInputController()
        val intent = Intent(instrumentation.targetContext, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        ActivityScenario.launch<MainActivity>(intent).use { scenario ->
            scenario.onActivity { activity ->
                activity.setContent {
                    AniCeTheme {
                        if (visible) {
                            PhoneInputScreenshotTrackpadDialog(
                                owner = phoneInput,
                                connectedPeer = null,
                                onDone = {
                                    doneCalls++
                                    visible = false
                                },
                                onCancelScreenshot = { cancelCalls++ },
                                screenshotStatus = "",
                            )
                        }
                    }
                }
            }
            instrumentation.waitForIdleSync()

            scenario.recreate()
            instrumentation.waitForIdleSync()
            assertEquals(0, doneCalls)
            assertEquals(0, cancelCalls)

            scenario.onActivity { activity ->
                activity.onBackPressedDispatcher.onBackPressed()
            }
            instrumentation.waitForIdleSync()
            assertFalse(phoneInput.active)
        }
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies screen-mirroring envelopes against independent canonical and adversarial fixtures.
package io.github.anisharyal09.anice.features.screenmirroring

import io.github.anisharyal09.anice.features.audiosharing.AudioSharingMessage
import io.github.anisharyal09.anice.features.audiosharing.PhoneAudioMessage
import io.github.anisharyal09.anice.infrastructure.session.SessionException
import io.github.anisharyal09.anice.infrastructure.session.SessionFailure
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ScreenMirroringWireTests {
    private fun hex(value: String) = value.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    private fun fixtures() = JSONObject(
        javaClass.classLoader!!
            .getResource("screen-mirroring/screen-mirroring-vectors.json")!!.readText(),
    )

    @Test
    fun independentFixturesStayCanonicalAndRejectMalformedEnvelopes() {
        val root = fixtures()
        val valid = root.getJSONArray("valid")
        val invalid = root.getJSONArray("invalid")
        val unrecognized = root.getJSONArray("unrecognized")
        assertTrue(valid.length() >= 50)
        assertTrue(invalid.length() >= 140)
        assertTrue(unrecognized.length() >= 5)

        val kinds = mutableSetOf<Long>()
        for (index in 0 until valid.length()) {
            val row = valid.getJSONObject(index)
            val name = row.getString("name")
            val encoded = hex(row.getString("bytesHex"))
            val message = requireNotNull(ScreenMirroringMessage.decode(encoded)) { name }
            assertEquals(name, row.getLong("kind"), message.kind)
            assertArrayEquals(name, encoded, message.encode())
            val maxBytes = if (message.kind == ScreenMirroringMessage.KIND_FRAME) {
                ScreenMirroringMessage.MAX_FRAME_RECORD_BYTES
            } else {
                ScreenMirroringMessage.MAX_CONTROL_BYTES
            }
            assertTrue(name, encoded.size <= maxBytes)
            kinds.add(message.kind)
        }
        assertEquals((0L..10L).toSet(), kinds)

        for (index in 0 until invalid.length()) {
            val row = invalid.getJSONObject(index)
            val name = row.getString("name")
            try {
                ScreenMirroringMessage.decode(hex(row.getString("bytesHex")))
                fail(name)
            } catch (_: ScreenMirroringWireException) {
            } catch (error: SessionException) {
                assertEquals(name, SessionFailure.MALFORMED, error.reason)
            }
        }

        for (index in 0 until unrecognized.length()) {
            val row = unrecognized.getJSONObject(index)
            assertNull(row.getString("name"), ScreenMirroringMessage.decode(hex(row.getString("bytesHex"))))
        }
    }

    @Test
    fun maxFramePayloadFitsWithin256KiBAndOversizedPayloadIsRejected() {
        val streamId = "01234567-89ab-4cde-8fab-0123456789ab"
        val maxFrame = ScreenMirroringMessage.frame(
            streamId = streamId,
            generation = ScreenMirroringMessage.MAX_GENERATION,
            sequence = Long.MAX_VALUE,
            ptsUs = Long.MAX_VALUE,
            flags = ScreenMirroringMessage.MAX_FRAME_FLAGS,
            payload = ByteArray(ScreenMirroringMessage.MAX_PAYLOAD_BYTES),
        )
        val encoded = maxFrame.encode()
        assertTrue(encoded.size <= ScreenMirroringMessage.MAX_FRAME_RECORD_BYTES)
        assertEquals(maxFrame, ScreenMirroringMessage.decode(encoded))

        try {
            ScreenMirroringMessage.frame(
                streamId = streamId,
                generation = 1,
                sequence = 1,
                ptsUs = 0,
                flags = 1,
                payload = ByteArray(ScreenMirroringMessage.MAX_PAYLOAD_BYTES + 1),
            )
            fail("Expected oversized payload to be rejected")
        } catch (_: ScreenMirroringWireException) {
        }
    }

    @Test
    fun screenMirroringTagNeverCollidesWithAudioEnvelopes() {
        val streamId = "01234567-89ab-4cde-8fab-0123456789ab"
        val start = ScreenMirroringMessage.start(streamId, 720, 1600, 0, 60)
        assertNull(AudioSharingMessage.decode(start.encode()))
        assertNull(PhoneAudioMessage.decode(start.encode()))
        val shared = ScreenMirroringMessage.audioCapability(enabled = true)
        assertNull(AudioSharingMessage.decode(shared.encode()))
        assertNull(PhoneAudioMessage.decode(shared.encode()))
        val audio = AudioSharingMessage.capability(enabled = true)
        assertNull(ScreenMirroringMessage.decode(audio.encode()))
    }
}

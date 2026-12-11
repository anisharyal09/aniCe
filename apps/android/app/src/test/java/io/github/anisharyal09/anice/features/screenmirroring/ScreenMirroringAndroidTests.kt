// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies H.264 Annex-B/AVCC framing, hardware alignment, bounded send window, and Android controller lifecycle.
package io.github.anisharyal09.anice.features.screenmirroring

import io.github.anisharyal09.anice.infrastructure.connections.ChannelDescriptor
import io.github.anisharyal09.anice.infrastructure.connections.ChannelMaintenance
import io.github.anisharyal09.anice.infrastructure.connections.DataHandling
import io.github.anisharyal09.anice.infrastructure.connections.SecuredChannel
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.session.SessionBackpressure
import io.github.anisharyal09.anice.infrastructure.session.SessionMaintenanceSnapshot
import io.github.anisharyal09.anice.infrastructure.session.SessionProfile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer

class ScreenMirroringAndroidTests {
    private val macPeer = DeviceIdentity(
        identitySchemaVersion = 1,
        deviceId = "11111111-2222-4333-8444-555555555555",
        deviceName = "MacBook Pro",
        platform = "macos",
        algorithm = "ECDSA_P256_SHA256",
        publicKey = "AQID",
        fingerprint = "a".repeat(64),
    )

    private class FakeChannel(
        override val descriptor: ChannelDescriptor,
        now: () -> Long = { 0L },
    ) : SecuredChannel {
        override val maintenance = ChannelMaintenance(now)
        val sent = mutableListOf<ScreenMirroringMessage>()
        var refuseNextKind: Long? = null
        override suspend fun sendData(bytes: ByteArray) {
            val message = requireNotNull(ScreenMirroringMessage.decode(bytes))
            if (message.kind == refuseNextKind) {
                refuseNextKind = null
                throw SessionBackpressure()
            }
            sent.add(message)
        }
    }

    private class FakeCaptureControl : ScreenMirroringCaptureControl {
        var startedWith: Pair<Int, Int>? = null
        var keyframeRequests = 0
        var fallbackSwitches = 0
        var paused = false
        var resumedCount = 0
        var closed = false
        override var available: Boolean = true

        override fun start(maxLongEdge: Int, maxFps: Int) {
            startedWith = maxLongEdge to maxFps
        }

        override fun requestKeyframe() {
            keyframeRequests++
        }

        override fun switchToFallbackProfile() {
            fallbackSwitches++
        }

        override fun pauseForwarding() {
            paused = true
        }

        override fun resumeForwarding() {
            paused = false
            resumedCount++
        }

        override fun close() {
            closed = true
            available = false
        }
    }

    @Test
    fun profileComputationPreservesAspectRatioAndHardwareAlignment() {
        val portrait = ScreenMirroringProfile.compute(1080, 2400, maxLongEdge = 1600, widthAlignment = 16, heightAlignment = 16)
        assertEquals(720, portrait.width)
        assertEquals(1600, portrait.height)
        assertEquals(60, portrait.fps)

        val landscape = ScreenMirroringProfile.compute(2400, 1080, maxLongEdge = 1280, fps = 30, bitrateBps = 3_500_000)
        assertEquals(1280, landscape.width)
        assertEquals(576, landscape.height)
        assertEquals(30, landscape.fps)
    }

    @Test
    fun annexBToAvccExtractsInlineParameterSetsAndPrefixesLengths() {
        val sps = byteArrayOf(0x67, 0x42, 0xC0.toByte(), 0x1F)
        val pps = byteArrayOf(0x68, 0xCE.toByte(), 0x3C, 0x80.toByte())
        val idr = byteArrayOf(0x65, 0x88.toByte(), 0x84.toByte(), 0x21, 0xA0.toByte())
        val annexB = byteArrayOf(0, 0, 0, 1) + sps + byteArrayOf(0, 0, 1) + pps + byteArrayOf(0, 0, 0, 1) + idr

        val params = requireNotNull(H264Framing.extractParameterSets(annexB))
        assertArrayEquals(sps, params.sps)
        assertArrayEquals(pps, params.pps)

        val avcc = requireNotNull(H264Framing.annexBToAvcc(annexB))
        assertTrue(avcc.isKeyframe)
        assertEquals(params, avcc.inlineParameterSets)
        val buf = ByteBuffer.wrap(avcc.payload)
        assertEquals(idr.size, buf.int)
        val decodedIdr = ByteArray(idr.size)
        buf.get(decodedIdr)
        assertArrayEquals(idr, decodedIdr)
        assertEquals(0, buf.remaining())
    }

    @Test
    fun sendWindowEnforcesInFlightCapsAndRecoversViaIdrAfterDrop() {
        val window = ScreenMirroringSendWindow(maxInFlightFrames = 3, maxInFlightBytes = 1500)
        window.reset(generation = 1)

        // P-frame before initial IDR is dropped.
        assertFalse(window.offer(ScreenMirroringEncodedFrame(1, 1, 0, false, ByteArray(100))))
        assertEquals(1L, window.droppedFrames)

        // IDR admitted and sent.
        assertFalse(window.offer(ScreenMirroringEncodedFrame(1, 2, 16_667, true, ByteArray(300))))
        val first = requireNotNull(window.takeNextToSend())
        assertEquals(ScreenMirroringMessage.FRAME_FLAG_KEYFRAME, first.flags)
        assertEquals(1, window.inFlightCount)

        // Fill up to 3 frames in flight.
        assertFalse(window.offer(ScreenMirroringEncodedFrame(1, 3, 33_333, false, ByteArray(200))))
        assertNotNull(window.takeNextToSend())
        assertFalse(window.offer(ScreenMirroringEncodedFrame(1, 4, 50_000, false, ByteArray(200))))
        assertNotNull(window.takeNextToSend())
        assertEquals(3, window.inFlightCount)
        assertEquals(1468, window.inFlightByteCount)

        // 4th frame sits in 1-frame pending slot; 5th P-frame triggers drop + IDR request.
        assertFalse(window.offer(ScreenMirroringEncodedFrame(1, 5, 66_666, false, ByteArray(200))))
        assertNull(window.takeNextToSend())
        assertTrue(window.offer(ScreenMirroringEncodedFrame(1, 6, 83_333, false, ByteArray(200))))
        assertTrue(window.isAwaitingKeyframe)

        // Subsequent P-frame stays dropped until IDR arrives.
        assertFalse(window.offer(ScreenMirroringEncodedFrame(1, 7, 100_000, false, ByteArray(200))))

        // ACK frees capacity; fresh IDR carries KEYFRAME | DISCONTINUITY.
        window.acknowledge(1, 4)
        assertEquals(0, window.inFlightCount)
        assertFalse(window.offer(ScreenMirroringEncodedFrame(1, 8, 116_666, true, ByteArray(400))))
        val recovered = requireNotNull(window.takeNextToSend())
        assertEquals(
            ScreenMirroringMessage.FRAME_FLAG_KEYFRAME or ScreenMirroringMessage.FRAME_FLAG_DISCONTINUITY,
            recovered.flags,
        )
    }

    @Test
    fun controllerBindsConsentEnforcesMutualExclusionAndHandlesRenewal() = runBlocking {
        var clock = 1000L
        val controller = ScreenMirroringController(
            now = { clock },
            dispatcher = Dispatchers.Unconfined,
            automaticTicks = false,
            sendDispatcher = Dispatchers.Unconfined,
        )
        var phoneAudioBusy = false
        controller.projectionConflict = { phoneAudioBusy }

        val fakeCapture = FakeCaptureControl()
        var startedRequest: ScreenMirroringRequest? = null
        controller.startService = { req, grant ->
            assertNotNull(grant.consume())
            startedRequest = req
        }

        val descriptor = ChannelDescriptor("lan-1", "lan", macPeer, maximumDataBytes = 524416)
        val channel = FakeChannel(descriptor) { clock }
        controller.available(channel)
        assertEquals(1, channel.sent.size)
        assertEquals(ScreenMirroringMessage.KIND_CAPABILITY, channel.sent[0].kind)

        // Mac advertises capability.
        val cap = ScreenMirroringMessage.capability(1600, 60, 262144, enabled = true).encode()
        assertEquals(DataHandling.HANDLED, controller.handle(descriptor, cap))
        assertTrue(controller.canStart)

        // Mutual exclusion blocks start while Phone Audio is active.
        phoneAudioBusy = true
        assertFalse(controller.canStart)
        assertNull(controller.requestConsent())
        phoneAudioBusy = false
        assertTrue(controller.canStart)

        // Mac invite does NOT auto-start capture; requires explicit user consent.
        val inviteId = "01234567-89ab-4cde-8fab-0123456789ab"
        val inviteBytes = ScreenMirroringMessage.invite(inviteId, 1600, 60).encode()
        assertEquals(DataHandling.HANDLED, controller.handle(descriptor, inviteBytes))
        assertEquals(inviteId, controller.pendingInvite?.streamId)
        assertFalse(controller.active)

        val consentId = requireNotNull(controller.acceptInvite())
        val grant = ScreenMirroringGrant(resultCode = -1, intent = Object())
        controller.completeConsent(consentId, grant)
        assertFalse(grant.unused)
        assertTrue(controller.active)
        val req = requireNotNull(startedRequest)
        assertEquals(inviteId, req.id)
        val service = Any()
        assertTrue(controller.serviceAttached(req, service, fakeCapture))

        // Mac sends Ready.
        val readyBytes = ScreenMirroringMessage.startResult(inviteId, 0).encode()
        assertEquals(DataHandling.HANDLED, controller.handle(descriptor, readyBytes))
        assertEquals(2L, controller.state)
        assertEquals(1600 to 60, fakeCapture.startedWith)

        // Codec config + IDR frame sent; feedback REQUEST_IDR triggers keyframe.
        val profile = ScreenMirroringProfile(720, 1600, 60, 6_000_000)
        val params = H264ParameterSets(byteArrayOf(0x67, 0x42, 0x00, 0x1F), byteArrayOf(0x68, 0xCE.toByte()))
        controller.onCodecConfig(req, 1L, profile, params)
        controller.onEncodedFrame(req, ScreenMirroringEncodedFrame(1L, 1L, 0L, true, byteArrayOf(0, 0, 0, 2, 0x65, 0x01)))
        assertEquals(ScreenMirroringMessage.KIND_FRAME, channel.sent.last().kind)

        val fb = ScreenMirroringMessage.feedback(inviteId, 1L, 1L, ScreenMirroringMessage.FEEDBACK_FLAG_REQUEST_IDR).encode()
        assertEquals(DataHandling.HANDLED, controller.handle(descriptor, fb))
        assertEquals(1, fakeCapture.keyframeRequests)

        // Retained-socket LAN renewal pauses and resumes forwarding.
        channel.maintenance.update(SessionMaintenanceSnapshot(revision = 1, sinceMillis = clock, elapsedMillis = 0))
        controller.tick()
        assertEquals(4L, controller.state)
        assertTrue(fakeCapture.paused)

        clock += 500L
        channel.maintenance.update(SessionMaintenanceSnapshot(revision = 2, sinceMillis = null, elapsedMillis = 500))
        controller.capacityAvailable(descriptor)
        assertEquals(2L, controller.state)
        assertFalse(fakeCapture.paused)
        assertEquals(1, fakeCapture.resumedCount)
        val previousRecords = channel.sent.size
        controller.onEncodedFrame(req, ScreenMirroringEncodedFrame(1, 2, 16000, true, byteArrayOf(1)))
        assertEquals(previousRecords, channel.sent.size)
        controller.onCodecConfig(req, 2, profile, params)
        controller.onEncodedFrame(req, ScreenMirroringEncodedFrame(2, 3, 32000, true, byteArrayOf(1)))
        assertEquals(listOf(ScreenMirroringMessage.KIND_CODEC_CONFIG, ScreenMirroringMessage.KIND_FRAME),
            channel.sent.drop(previousRecords).map { it.kind })
        assertEquals(2L, channel.sent.last().number(1))

        // A renewal that begins and ends before Main sees it still requires a fresh config.
        channel.maintenance.update(SessionMaintenanceSnapshot(revision = 4, sinceMillis = null, elapsedMillis = 600))
        controller.capacityAvailable(descriptor)
        assertEquals(2, fakeCapture.resumedCount)

        // Stop closes capture cleanly and notifies peer.
        controller.stop()
        assertFalse(controller.active)
        assertTrue(controller.busy)
        assertTrue(fakeCapture.closed)
        assertEquals(ScreenMirroringMessage.KIND_STOP, channel.sent.last().kind)
        controller.serviceDestroyed(req, service)
        assertFalse(controller.busy)
    }

    @Test
    fun backpressureRetainsConfigAndStopWhileRejectedFrameReleasesCredit() = runBlocking {
        val controller = ScreenMirroringController(now = { 0 }, dispatcher = Dispatchers.Unconfined, automaticTicks = false)
        val descriptor = ChannelDescriptor("profile-4", "lan", macPeer, SessionProfile.LAN_TRANSFER_512.maximumPlaintext)
        val channel = FakeChannel(descriptor)
        controller.available(channel)
        controller.handle(descriptor, ScreenMirroringMessage.capability(1600, 60, 262144, true).encode())
        lateinit var request: ScreenMirroringRequest
        controller.startService = { ticket, _ -> request = ticket }
        controller.completeConsent(requireNotNull(controller.requestConsent()), ScreenMirroringGrant(-1, Any()))
        val capture = FakeCaptureControl()
        assertTrue(controller.serviceAttached(request, Any(), capture))
        controller.handle(descriptor, ScreenMirroringMessage.startResult(request.id, 0).encode())

        channel.refuseNextKind = ScreenMirroringMessage.KIND_CODEC_CONFIG
        controller.onCodecConfig(request, 1, ScreenMirroringProfile(720, 1600, 60, 6_000_000),
            H264ParameterSets(byteArrayOf(0x67), byteArrayOf(0x68)))
        assertEquals(ScreenMirroringMessage.KIND_START, channel.sent.last().kind)
        controller.capacityAvailable(descriptor)
        assertEquals(ScreenMirroringMessage.KIND_CODEC_CONFIG, channel.sent.last().kind)

        channel.refuseNextKind = ScreenMirroringMessage.KIND_FRAME
        val maximumIDR = ByteArray(ScreenMirroringMessage.MAX_PAYLOAD_BYTES)
        controller.onEncodedFrame(request, ScreenMirroringEncodedFrame(1, 1, 0, true, maximumIDR))
        assertEquals(1, capture.keyframeRequests)
        controller.onEncodedFrame(request, ScreenMirroringEncodedFrame(1, 2, 1, true, maximumIDR))
        controller.capacityAvailable(descriptor)
        val recovered = channel.sent.last()
        assertEquals(ScreenMirroringMessage.KIND_FRAME, recovered.kind)
        assertEquals(2L, recovered.number(2))
        assertEquals(ScreenMirroringMessage.FRAME_FLAG_KEYFRAME or ScreenMirroringMessage.FRAME_FLAG_DISCONTINUITY,
            recovered.number(4))

        channel.refuseNextKind = ScreenMirroringMessage.KIND_STOP
        controller.stop()
        assertEquals(recovered, channel.sent.last())
        controller.capacityAvailable(descriptor)
        assertEquals(ScreenMirroringMessage.KIND_STOP, channel.sent.last().kind)
    }

    @Test
    fun profileThreeAndCancelledInvitesCannotStartCapture() = runBlocking {
        val controller = ScreenMirroringController(now = { 0 }, dispatcher = Dispatchers.Unconfined, automaticTicks = false)
        val legacy = ChannelDescriptor("profile-3", "lan", macPeer, SessionProfile.LAN_TRANSFER.maximumPlaintext)
        val capability = ScreenMirroringMessage.capability(1600, 60, 262144, true).encode()
        val oldChannel = FakeChannel(legacy)
        controller.available(oldChannel)
        assertTrue(oldChannel.sent.isEmpty())
        assertEquals(DataHandling.UNRECOGNIZED, controller.handle(legacy, capability))
        assertNull(controller.requestConsent())

        val current = legacy.copy(instance = "profile-4", maximumDataBytes = SessionProfile.LAN_TRANSFER_512.maximumPlaintext)
        controller.available(FakeChannel(current))
        controller.handle(current, capability)
        val streamId = "01234567-89ab-4cde-8fab-0123456789ab"
        controller.handle(current, ScreenMirroringMessage.invite(streamId, 1600, 60).encode())
        val consent = requireNotNull(controller.acceptInvite())
        controller.handle(current, ScreenMirroringMessage.stop(streamId, 0).encode())
        controller.startService = { _, _ -> fail("Cancelled invitation started capture") }
        val grant = ScreenMirroringGrant(-1, Any())
        controller.completeConsent(consent, grant)
        assertFalse(grant.unused)
        assertFalse(controller.consentPending)
        assertFalse(controller.active)
    }
}

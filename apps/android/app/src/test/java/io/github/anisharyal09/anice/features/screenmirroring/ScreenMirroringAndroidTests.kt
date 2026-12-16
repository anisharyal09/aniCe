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
        assertEquals(1600, ScreenMirroringProfile.DEFAULT_MAX_LONG_EDGE)
        assertEquals(6_000_000, ScreenMirroringProfile.DEFAULT_BITRATE_BPS)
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
        val window = ScreenMirroringSendWindow(maxInFlightFrames = 3, maxInFlightBytes = 1500, maxPendingFrames = 1)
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

        // A later drop leaves the still-decodable pending frame available when credit returns.
        assertFalse(window.offer(ScreenMirroringEncodedFrame(1, 5, 66_666, false, ByteArray(200))))
        assertNull(window.takeNextToSend())
        assertTrue(window.offer(ScreenMirroringEncodedFrame(1, 6, 83_333, false, ByteArray(200))))
        assertTrue(window.isAwaitingKeyframe)
        assertFalse(window.offer(ScreenMirroringEncodedFrame(1, 7, 100_000, false, ByteArray(200))))
        assertEquals(3L, window.droppedFrames)

        window.acknowledge(1, 4)
        val queued = requireNotNull(window.takeNextToSend())
        assertEquals(5L, queued.frame.sequence)
        assertEquals(0L, queued.flags)
        assertFalse(window.offer(ScreenMirroringEncodedFrame(1, 8, 116_666, true, ByteArray(400))))
        val recovered = requireNotNull(window.takeNextToSend())
        assertEquals(
            ScreenMirroringMessage.FRAME_FLAG_KEYFRAME or ScreenMirroringMessage.FRAME_FLAG_DISCONTINUITY,
            recovered.flags,
        )
    }

    @Test
    fun sendWindowDefaultCapsInFlightAndPendingForLowLatencyAndAllowsLargeIdrWhenIdle() {
        val window = ScreenMirroringSendWindow()
        window.reset(generation = 1)
        // Default 4 in-flight frames + 2-frame pending FIFO hold P-frames 5..6 without requesting IDR.
        assertFalse(window.offer(ScreenMirroringEncodedFrame(1, 1, 0, true, ByteArray(200))))
        assertNotNull(window.takeNextToSend())
        for (seq in 2L..4L) {
            assertFalse(window.offer(ScreenMirroringEncodedFrame(1, seq, seq * 16_667, false, ByteArray(200))))
            assertNotNull(window.takeNextToSend())
        }
        assertEquals(4, window.inFlightCount)

        for (seq in 5L..6L) {
            assertFalse(window.offer(ScreenMirroringEncodedFrame(1, seq, seq * 16_667, false, ByteArray(200))))
            assertNull(window.takeNextToSend())
        }
        assertFalse(window.isAwaitingKeyframe)
        assertEquals(0L, window.droppedFrames)

        // A 3rd pending P-frame overflows and requests IDR; a newer IDR supersedes queued pending frames.
        assertTrue(window.offer(ScreenMirroringEncodedFrame(1, 7, 7 * 16_667, false, ByteArray(200))))
        assertTrue(window.isAwaitingKeyframe)
        assertEquals(1L, window.droppedFrames)
        assertFalse(window.offer(ScreenMirroringEncodedFrame(1, 8, 8 * 16_667, true, ByteArray(200_000))))
        assertFalse(window.isAwaitingKeyframe)
        assertEquals(3L, window.droppedFrames)

        // Even with a smaller audio-active byte cap, an idle window admits an IDR up to 384 KiB.
        window.acknowledge(1, 4)
        assertTrue(window.canSendNext(maxFrames = 3, maxBytes = 131_072))
        val recovered = requireNotNull(window.takeNextToSend(maxFrames = 3, maxBytes = 131_072))
        assertEquals(8L, recovered.frame.sequence)
        assertEquals(
            ScreenMirroringMessage.FRAME_FLAG_KEYFRAME or ScreenMirroringMessage.FRAME_FLAG_DISCONTINUITY,
            recovered.flags,
        )
    }

    @Test
    fun stalePendingFrameIsDroppedAndRejectCanRecoverWithAnAlreadyQueuedIdr() {
        val window = ScreenMirroringSendWindow()
        window.reset(1)
        val idr = ScreenMirroringEncodedFrame(1, 1, 0, true, byteArrayOf(1), encodedAtNanos = 1_000_000)
        assertFalse(window.offer(idr))
        // Keep the only recovery picture if the source went idle.
        assertFalse(window.expirePending(200_000_000))
        assertNotNull(window.takeNextToSend())

        assertFalse(window.offer(idr.copy(sequence = 2, isKeyframe = false)))
        assertFalse(window.expirePending(151_000_000))
        assertTrue(window.expirePending(151_000_001))
        assertNull(window.takeNextToSend())
        assertFalse(window.offer(idr.copy(sequence = 3, isKeyframe = false)))
        assertNull(window.takeNextToSend())
        window.acknowledge(1, 1)

        assertFalse(window.offer(idr.copy(sequence = 4)))
        val first = requireNotNull(window.takeNextToSend())
        assertEquals(ScreenMirroringMessage.FRAME_FLAG_KEYFRAME or ScreenMirroringMessage.FRAME_FLAG_DISCONTINUITY, first.flags)
        assertFalse(window.offer(idr.copy(sequence = 5)))
        // The queued keyframe can recover without another encoder request or a reset marker.
        assertFalse(window.reject(1, 4))
        assertEquals(0, window.inFlightCount)
        val replacement = requireNotNull(window.takeNextToSend())
        assertEquals(5L, replacement.frame.sequence)
        assertEquals(ScreenMirroringMessage.FRAME_FLAG_KEYFRAME, replacement.flags)
    }

    @Test
    fun sustainedSenderDropsSwitchProfileOnceButABriefBurstDoesNot() = runBlocking {
        var clock = 1_000L
        val controller = ScreenMirroringController(now = { clock }, dispatcher = Dispatchers.Unconfined,
            automaticTicks = false)
        val descriptor = ChannelDescriptor("profile-4", "lan", macPeer, SessionProfile.LAN_TRANSFER_512.maximumPlaintext)
        val channel = FakeChannel(descriptor) { clock }
        controller.available(channel)
        controller.handle(descriptor, ScreenMirroringMessage.capability(1600, 60, 262144, true).encode())
        lateinit var request: ScreenMirroringRequest
        controller.startService = { ticket, _ -> request = ticket }
        controller.completeConsent(requireNotNull(controller.requestConsent()), ScreenMirroringGrant(-1, Any()))
        val capture = FakeCaptureControl()
        assertTrue(controller.serviceAttached(request, Any(), capture))
        controller.handle(descriptor, ScreenMirroringMessage.startResult(request.id, 0).encode())
        val params = H264ParameterSets(byteArrayOf(0x67), byteArrayOf(0x68))
        controller.onCodecConfig(request, 1, ScreenMirroringProfile(736, 1600, 60, 6_000_000), params)
        val idr = ScreenMirroringEncodedFrame(1, 1, 0, true, byteArrayOf(1))
        controller.onEncodedFrame(request, idr)
        for (sequence in 2L..22L) {
            controller.onEncodedFrame(request, idr.copy(sequence = sequence, isKeyframe = false))
        }
        clock += 500
        controller.onEncodedFrame(request, idr.copy(sequence = 23, isKeyframe = false))
        assertEquals(0, capture.fallbackSwitches)

        clock += 600
        for (sequence in 24L..36L) {
            controller.onEncodedFrame(request, idr.copy(sequence = sequence, isKeyframe = false))
        }
        assertEquals(1, capture.fallbackSwitches)
        assertEquals(1, capture.keyframeRequests)
        assertTrue(controller.active)
        controller.stop()
    }

    @Test
    fun workerHandlerProcessesFeedbackAndDeclinesControlMessages() = runBlocking {
        val controller = ScreenMirroringController(now = { 0L }, dispatcher = Dispatchers.Unconfined, automaticTicks = false)
        val descriptor = ChannelDescriptor("profile-4", "lan", macPeer, SessionProfile.LAN_TRANSFER_512.maximumPlaintext)
        val channel = FakeChannel(descriptor)
        controller.available(channel)
        controller.handle(descriptor, ScreenMirroringMessage.capability(1920, 60, 262144, true).encode())
        lateinit var request: ScreenMirroringRequest
        controller.startService = { ticket, _ -> request = ticket }
        controller.completeConsent(requireNotNull(controller.requestConsent()), ScreenMirroringGrant(-1, Any()))
        val capture = FakeCaptureControl()
        assertTrue(controller.serviceAttached(request, Any(), capture))
        controller.handle(descriptor, ScreenMirroringMessage.startResult(request.id, 0).encode())
        val params = H264ParameterSets(byteArrayOf(0x67), byteArrayOf(0x68))
        controller.onCodecConfig(request, 1, ScreenMirroringProfile(1080, 1920, 60, 8_000_000), params)
        controller.onEncodedFrame(request, ScreenMirroringEncodedFrame(1, 1, 0, true, byteArrayOf(1)))

        val nonFeedback = ScreenMirroringMessage.stop(request.id, 0).encode()
        assertEquals(DataHandling.UNRECOGNIZED, controller.handleOnWorker(descriptor, nonFeedback))

        val ackAndIdr = ScreenMirroringMessage.feedback(
            request.id, 1, 1, ScreenMirroringMessage.FEEDBACK_FLAG_REQUEST_IDR,
        ).encode()
        assertEquals(DataHandling.HANDLED, controller.handleOnWorker(descriptor, ackAndIdr))
        assertEquals(1, capture.keyframeRequests)
        controller.stop()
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
        val grant = ScreenMirroringGrant(resultCode = -1, intent = Any())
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
    fun audioRequiresLocalOptInAndOnlySendsCurrentPacketsAcrossBackpressureAndRenewal() = runBlocking {
        var clock = 1_000L
        val controller = ScreenMirroringController(now = { clock }, dispatcher = Dispatchers.Unconfined,
            automaticTicks = false)
        val descriptor = ChannelDescriptor("profile-4", "lan", macPeer, SessionProfile.LAN_TRANSFER_512.maximumPlaintext)
        val channel = FakeChannel(descriptor) { clock }
        controller.available(channel)
        controller.handle(descriptor, ScreenMirroringMessage.capability(1600, 60, 262144, true).encode())
        val videoOnly = requireNotNull(controller.requestConsent(includeAudio = true))
        assertFalse(controller.consentIncludesAudio(videoOnly))
        controller.cancelConsent(videoOnly)
        controller.handle(descriptor, ScreenMirroringMessage.audioCapability(enabled = true).encode())
        val stillVideoOnly = requireNotNull(controller.requestConsent())
        assertFalse(controller.consentIncludesAudio(stillVideoOnly))
        controller.cancelConsent(stillVideoOnly)

        lateinit var request: ScreenMirroringRequest
        controller.startService = { ticket, _ -> request = ticket }
        val consent = requireNotNull(controller.requestConsent(includeAudio = true))
        assertTrue(controller.consentIncludesAudio(consent))
        controller.completeConsent(consent, ScreenMirroringGrant(-1, Any()))
        assertTrue(request.includeAudio)
        assertTrue(controller.serviceAttached(request, Any(), FakeCaptureControl()))
        controller.handle(descriptor, ScreenMirroringMessage.startResult(request.id, 0).encode())
        val profile = ScreenMirroringProfile(720, 1600, 60, 6_000_000)
        val params = H264ParameterSets(byteArrayOf(0x67), byteArrayOf(0x68))
        val pcm = ByteArray(ScreenMirroringMessage.AUDIO_PCM_BYTES)
        fun keyframe(generation: Long, sequence: Long, ptsUs: Long) {
            controller.onEncodedFrame(request, ScreenMirroringEncodedFrame(generation, sequence, ptsUs, true, byteArrayOf(1)))
        }
        fun audio() = channel.sent.filter { it.kind == ScreenMirroringMessage.KIND_AUDIO_PACKET }

        controller.onCodecConfig(request, 1, profile, params)
        channel.refuseNextKind = ScreenMirroringMessage.KIND_AUDIO_PACKET
        controller.onAudioPacket(request, 1, pcm)
        assertEquals(ScreenMirroringMessage.audioState(request.id, available = true), channel.sent.last())
        for (seq in 2L..5L) controller.onAudioPacket(request, seq, pcm)
        controller.capacityAvailable(descriptor)
        // Packet 1 dropped on backpressure; the 3-packet foreground window retained 3..5.
        assertEquals(listOf(60_000L, 80_000L, 100_000L), audio().map { it.number(2) })
        controller.onAudioPacket(request, 5, pcm)
        assertEquals(3, audio().size)

        // Queued audio drains strictly before queued video frames, and in-flight video stays capped at 3 frames while audio is active.
        keyframe(1, 1, 10_000)
        for (seq in 2L..4L) {
            controller.onEncodedFrame(request, ScreenMirroringEncodedFrame(1, seq, seq * 10_000, false, byteArrayOf(seq.toByte())))
        }
        assertEquals(3, channel.sent.count { it.kind == ScreenMirroringMessage.KIND_FRAME })
        channel.refuseNextKind = ScreenMirroringMessage.KIND_AUDIO_PACKET
        controller.onAudioPacket(request, 6, pcm)
        channel.refuseNextKind = null
        controller.onAudioPacket(request, 7, pcm)
        controller.onEncodedFrame(request, ScreenMirroringEncodedFrame(1, 8, 80_000, true, byteArrayOf(8)))
        controller.capacityAvailable(descriptor)
        assertEquals(ScreenMirroringMessage.KIND_AUDIO_PACKET, channel.sent.last().kind)
        assertEquals(140_000L, channel.sent.last().number(2))

        channel.maintenance.update(SessionMaintenanceSnapshot(revision = 1, sinceMillis = clock, elapsedMillis = 0))
        controller.tick()
        clock += 500
        channel.maintenance.update(SessionMaintenanceSnapshot(revision = 2, sinceMillis = null, elapsedMillis = 500))
        controller.capacityAvailable(descriptor)
        // Audio captured before the new codec config arrives must not be sent on the obsolete generation.
        controller.onAudioPacket(request, 8, pcm)
        assertEquals(4, audio().size)
        controller.onCodecConfig(request, 2, profile, params)
        controller.onAudioPacket(request, 9, pcm)
        assertEquals(5, audio().size)
        assertEquals(2L, audio().last().number(1))
        assertEquals(180_000L, audio().last().number(2))

        // Background mode expands the mirroring audio send window capacity from 3 to 6 packets.
        controller.foregroundChanged(false)
        channel.refuseNextKind = ScreenMirroringMessage.KIND_AUDIO_PACKET
        for (seq in 10L..16L) controller.onAudioPacket(request, seq, pcm)
        controller.capacityAvailable(descriptor)
        assertEquals(11, audio().size)
        assertEquals(
            listOf(220_000L, 240_000L, 260_000L, 280_000L, 300_000L, 320_000L),
            audio().takeLast(6).map { it.number(2) },
        )

        controller.onAudioUnavailable(request)
        assertEquals(ScreenMirroringMessage.audioState(request.id, available = false), channel.sent.last())
        controller.onAudioPacket(request, 17, pcm)
        assertEquals(11, audio().size)
        assertTrue(controller.active)
        controller.stop()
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

    @Test
    fun inviteAccessControlBlocksInvitesAndFiresNotificationCallback() = runBlocking {
        val controller = ScreenMirroringController(now = { 0 }, dispatcher = Dispatchers.Unconfined, automaticTicks = false)
        val descriptor = ChannelDescriptor("profile-4", "lan", macPeer, SessionProfile.LAN_TRANSFER_512.maximumPlaintext)
        val channel = FakeChannel(descriptor)
        var invitesObserved = mutableListOf<ScreenMirroringInvite?>()
        var allowInvites = false
        controller.allowMacInvites = { allowInvites }
        controller.onPendingInviteChanged = { invitesObserved.add(it) }

        controller.available(channel)
        controller.handle(descriptor, ScreenMirroringMessage.capability(1600, 60, 262144, true).encode())

        val blockedStream = "11111111-1111-4111-8111-111111111111"
        controller.handle(descriptor, ScreenMirroringMessage.invite(blockedStream, 1600, 60).encode())
        assertNull(controller.pendingInvite)
        assertEquals(ScreenMirroringMessage.KIND_STOP, channel.sent.last().kind)
        assertEquals(ScreenMirroringController.STOP_USER, channel.sent.last().number(1))

        allowInvites = true
        val allowedStream = "22222222-2222-4222-8222-222222222222"
        controller.handle(descriptor, ScreenMirroringMessage.invite(allowedStream, 1600, 60).encode())
        assertEquals(allowedStream, controller.pendingInvite?.streamId)
        assertEquals(allowedStream, invitesObserved.lastOrNull()?.streamId)

        controller.declineInvite()
        assertNull(controller.pendingInvite)
        assertNull(invitesObserved.lastOrNull())

        // Stale-channel declineInvite() must still notify onPendingInviteChanged(null).
        val staleStream = "33333333-3333-4333-8333-333333333333"
        controller.handle(descriptor, ScreenMirroringMessage.invite(staleStream, 1600, 60).encode())
        assertEquals(staleStream, controller.pendingInvite?.streamId)
        controller.retired(descriptor)
        controller.declineInvite()
        assertNull(controller.pendingInvite)
        assertNull(invitesObserved.lastOrNull())
    }
}

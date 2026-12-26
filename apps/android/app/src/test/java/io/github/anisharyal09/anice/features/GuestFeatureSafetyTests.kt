// SPDX-License-Identifier: GPL-3.0-or-later
// Exercises guest-session safety hooks across Android TransferController and ClipboardController without touching primary state.
package io.github.anisharyal09.anice.features

import io.github.anisharyal09.anice.features.clipboard.*
import io.github.anisharyal09.anice.features.transfer.*
import io.github.anisharyal09.anice.infrastructure.connections.*
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.session.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import java.util.UUID

class GuestFeatureSafetyTests {
    private class FakeChannel(
        override val descriptor: ChannelDescriptor,
    ) : SecuredChannel {
        val sent = mutableListOf<ByteArray>()
        override suspend fun sendData(bytes: ByteArray) {
            sent.add(bytes)
        }
    }

    private class FakeNativeClipboard : NativeClipboard {
        var sample: ClipboardSample? = ClipboardSample("initial", token = "t1")
        val writes = mutableListOf<Pair<String, Boolean>>()
        val observeCalls = mutableListOf<Boolean>()
        var observer: (() -> Unit)? = null
        override fun read(): ClipboardSample? = sample
        override fun token(): String? = sample?.token
        override fun write(text: String, sensitive: Boolean): Boolean {
            writes.add(text to sensitive)
            sample = ClipboardSample(text, sensitive, true, "w-${writes.size}")
            return true
        }
        override fun observe(enabled: Boolean, changed: () -> Unit) {
            observeCalls.add(enabled)
            observer = if (enabled) changed else null
        }
    }

    private fun makeMacPeer(name: String = "Guest Mac"): DeviceIdentity =
        DeviceIdentity(
            deviceId = UUID.randomUUID().toString(),
            deviceName = name,
            platform = "macos",
            publicKey = "key-${UUID.randomUUID()}",
            fingerprint = "fp-${UUID.randomUUID()}"
        )

    @Test
    fun guestTransferDisablesAutoReceiveRejectsDrainOffersAndTracksProgress() = runBlocking {
        val peer = makeMacPeer()
        val channel = FakeChannel(ChannelDescriptor(UUID.randomUUID().toString(), "lan", peer, maximumDataBytes = 524416))
        val guestAutoPrefs = TransferAutoReceivePreferences(storage = null, defaultEnabled = false)
        guestAutoPrefs.set(peer, true)

        var accepting = true
        var progressCount = 0
        val controller = TransferController(
            context = null,
            dispatcher = Dispatchers.Unconfined,
            receiveDispatcher = Dispatchers.Unconfined,
            recoveryFile = null,
            allowAutoReceive = false,
            acceptingNewOffers = { accepting },
            onAuthenticatedProgress = { progressCount++ },
            customAutoReceivePreferences = guestAutoPrefs,
        )

        controller.available(channel)
        controller.handle(channel.descriptor, TransferMessage.capability(4L, 524288L, 8L).encode(524288))

        val payload = "hello".toByteArray()
        val sha = MessageDigest.getInstance("SHA-256").digest(payload)
        val batchId = UUID.randomUUID().toString()
        val fileId = UUID.randomUUID().toString()
        val offer = TransferMessage.offer(
            batch = batchId,
            sliceIndex = 0L,
            totalSlices = 1L,
            totalFiles = 1L,
            totalBytes = payload.size.toLong(),
            files = listOf(Cbor.Array(listOf(Cbor.Text(fileId), Cbor.Text("note.txt"), Cbor.Integer(payload.size.toLong()), Cbor.Bytes(sha)))),
        )
        controller.handle(channel.descriptor, offer.encode())
        assertTrue(controller.state is TransferState.IncomingOffer)
        assertNull(controller.pendingAutomaticReceive)

        // Draining rejects new incoming offer with reason 3 and blocks outgoing send.
        accepting = false
        val secondBatch = UUID.randomUUID().toString()
        val secondOffer = TransferMessage.offer(
            batch = secondBatch,
            sliceIndex = 0L,
            totalSlices = 1L,
            totalFiles = 1L,
            totalBytes = 3L,
            files = listOf(Cbor.Array(listOf(Cbor.Text(UUID.randomUUID().toString()), Cbor.Text("other.txt"), Cbor.Integer(3L), Cbor.Bytes(MessageDigest.getInstance("SHA-256").digest("hey".toByteArray()))))),
        )
        controller.handle(channel.descriptor, secondOffer.encode())
        val reject = channel.sent.mapNotNull { TransferMessage.decode(it, 524288) }
            .firstOrNull { it.kind == 4L && it.string(0) == secondBatch }
        assertEquals(3L, reject?.number(1))

        // Receiver chunk write triggers authenticated progress callback.
        val destDir = Files.createTempDirectory("guest-recv-").toFile()
        try {
            controller.acceptIncomingOffer(destDir)
            controller.handle(channel.descriptor, TransferMessage.chunk(batchId, fileId, 0L, payload).encode())
            assertEquals(1, progressCount)
        } finally {
            destDir.deleteRecursively()
        }

        controller.cancelTransfer()

        // With no active transfer, draining still blocks outgoing send.
        val tmpFile = File.createTempFile("guest-send-", ".txt")
        tmpFile.writeText("abc")
        try {
            controller.sendFiles(listOf(tmpFile))
            val failed = controller.state as? TransferState.Failed
            assertNotNull(failed)
            assertTrue(failed!!.reason.contains("ending"))
        } finally {
            tmpFile.delete()
        }
    }

    @Test
    fun guestClipboardDisablesAutomaticOpenLinkAndCleansUpOnShutdown() = runBlocking {
        val peer = makeMacPeer()
        val channel = FakeChannel(ChannelDescriptor(UUID.randomUUID().toString(), "lan", peer, maximumDataBytes = 524416))
        val native = FakeNativeClipboard()
        val prefs = ClipboardPreferences(storage = null)
        prefs.set(peer, true)
        val history = ClipboardHistory(dispatcher = Dispatchers.Unconfined)
        var accepting = true

        val controller = ClipboardController(
            native = native,
            preferences = prefs,
            dispatcher = Dispatchers.Unconfined,
            history = history,
            now = { System.currentTimeMillis() },
            allowAutomatic = false,
            allowOpenLink = false,
            acceptingNewSends = { accepting },
        )

        controller.available(channel)
        val initMsgs = channel.sent.mapNotNull { ClipboardMessage.decode(it) }
        val settingsMsg = initMsgs.firstOrNull { it.kind == 2L }
        assertEquals(false, settingsMsg?.flag(1))
        assertFalse(controller.supportsOpenLink(peer))

        controller.focus(true)
        controller.setAutomaticEnabled(true)
        assertFalse(controller.automatic)
        assertFalse(native.observeCalls.contains(true))

        val peerEpoch = UUID.randomUUID().toString()
        controller.handle(channel.descriptor, ClipboardMessage.of(1, Cbor.Text(peerEpoch), Cbor.Integer(65536), Cbor.Integer(3072)).encode())
        controller.handle(channel.descriptor, ClipboardMessage.of(8).encode())
        assertFalse(controller.supportsOpenLink(peer))

        // Mode 1 (auto) rejected without pasteboard write.
        val autoPayload = "auto-secret".toByteArray()
        val autoId = UUID.randomUUID().toString()
        controller.handle(
            channel.descriptor,
            ClipboardMessage.of(
                3, Cbor.Text(peerEpoch), Cbor.Integer(1), Cbor.Text(autoId), Cbor.Integer(1),
                Cbor.Bool(false), Cbor.Integer(autoPayload.size.toLong()), Cbor.Integer(1),
                Cbor.Bytes(MessageDigest.getInstance("SHA-256").digest(autoPayload))
            ).encode()
        )
        assertTrue(native.writes.isEmpty())

        // Mode 0 (manual) applies to pasteboard and replies result 0 with empty history.
        val manualPayload = "manual-guest-text".toByteArray()
        val manualId = UUID.randomUUID().toString()
        controller.handle(
            channel.descriptor,
            ClipboardMessage.of(
                3, Cbor.Text(peerEpoch), Cbor.Integer(2), Cbor.Text(manualId), Cbor.Integer(0),
                Cbor.Bool(false), Cbor.Integer(manualPayload.size.toLong()), Cbor.Integer(1),
                Cbor.Bytes(MessageDigest.getInstance("SHA-256").digest(manualPayload))
            ).encode()
        )
        controller.handle(channel.descriptor, ClipboardMessage.of(4, Cbor.Text(manualId), Cbor.Integer(0), Cbor.Bytes(manualPayload)).encode())
        controller.handle(channel.descriptor, ClipboardMessage.of(5, Cbor.Text(manualId)).encode())
        assertEquals("manual-guest-text", native.writes.last().first)
        assertTrue(history.entries.isEmpty())
        val ack = channel.sent.mapNotNull { ClipboardMessage.decode(it) }.firstOrNull { it.kind == 6L && it.text(0) == manualId }
        assertEquals(0L, ack?.number(1))

        // Draining blocks outgoing send.
        accepting = false
        val sentBefore = channel.sent.size
        controller.send(pasted = "blocked-during-drain")
        assertEquals(sentBefore, channel.sent.size)
        assertTrue(controller.status.contains("ending"))

        controller.shutdown()
        assertNull(native.observer)
    }

    @Test
    fun selectionSendStatePromptsDualTargetsAndRoutesOpenLinkToPrimaryOnly() = runBlocking {
        val dispatcher = coroutineContext[kotlin.coroutines.ContinuationInterceptor] as kotlinx.coroutines.CoroutineDispatcher
        val primaryPeer = makeMacPeer("Primary Mac")
        val guestPeer = makeMacPeer("Temporary Mac")
        val primaryChannel = FakeChannel(ChannelDescriptor(UUID.randomUUID().toString(), "lan", primaryPeer, maximumDataBytes = 524416))
        val guestChannel = FakeChannel(ChannelDescriptor(UUID.randomUUID().toString(), "lan", guestPeer, maximumDataBytes = 524416))

        val primary = ClipboardController(
            native = FakeNativeClipboard(),
            preferences = ClipboardPreferences(storage = null),
            dispatcher = dispatcher,
            history = ClipboardHistory(dispatcher = dispatcher),
            now = { System.currentTimeMillis() },
        )
        val guest = ClipboardController(
            native = FakeNativeClipboard(),
            preferences = ClipboardPreferences(storage = null),
            dispatcher = dispatcher,
            history = ClipboardHistory(dispatcher = dispatcher),
            now = { System.currentTimeMillis() },
            allowAutomatic = false,
            allowOpenLink = false,
        )
        suspend fun pumpUntil(predicate: () -> Boolean) {
            repeat(40) {
                if (predicate()) return
                kotlinx.coroutines.delay(5)
            }
            assertTrue(predicate())
        }
        primary.available(primaryChannel)
        guest.available(guestChannel)
        val pEpoch = UUID.randomUUID().toString()
        val gEpoch = UUID.randomUUID().toString()
        primary.handle(primaryChannel.descriptor, ClipboardMessage.of(1, Cbor.Text(pEpoch), Cbor.Integer(65536), Cbor.Integer(3072)).encode())
        primary.handle(primaryChannel.descriptor, ClipboardMessage.of(2, Cbor.Integer(1), Cbor.Bool(false)).encode())
        primary.handle(primaryChannel.descriptor, ClipboardMessage.of(8).encode())
        guest.handle(guestChannel.descriptor, ClipboardMessage.of(1, Cbor.Text(gEpoch), Cbor.Integer(65536), Cbor.Integer(3072)).encode())
        guest.handle(guestChannel.descriptor, ClipboardMessage.of(2, Cbor.Integer(1), Cbor.Bool(false)).encode())
        pumpUntil { primary.supportsOpenLink(primaryPeer) && guest.supports(guestPeer) }

        val primarySentBefore = primaryChannel.sent.size
        val guestSentBefore = guestChannel.sent.size

        // Plain text waits in pendingText until user selects Guest.
        val textState = SelectionSendState(primary, guest)
        textState.start("hello guest")
        assertEquals("hello guest", textState.pendingText)
        assertNull(textState.operation)
        assertEquals(primarySentBefore, primaryChannel.sent.size)
        textState.choosePendingTarget(useGuest = true)
        assertNull(textState.pendingText)
        assertNotNull(textState.operation)
        pumpUntil { guestChannel.sent.size > guestSentBefore }
        assertEquals(primarySentBefore, primaryChannel.sent.size)
        textState.cancel()

        // Shared URL keeps Open Link on Primary while Send as clipboard can target Guest.
        val guestSentAfterText = guestChannel.sent.size
        val urlState = SelectionSendState(primary, guest)
        urlState.start("https://example.com/guest")
        assertEquals("https://example.com/guest", urlState.sharedLink)
        assertTrue(urlState.canOpenLink)
        urlState.chooseClipboardSend(useGuest = true)
        assertNull(urlState.sharedLink)
        pumpUntil { guestChannel.sent.size > guestSentAfterText }
        assertEquals(primarySentBefore, primaryChannel.sent.size)
        urlState.cancel()

        val openLinkState = SelectionSendState(primary, guest)
        openLinkState.start("https://example.com/primary")
        openLinkState.chooseOpenLink()
        assertTrue(openLinkState.openingLink)
        pumpUntil { primaryChannel.sent.size > primarySentBefore }
        openLinkState.cancel()

        primary.invalidate()
        guest.invalidate()
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies Mac screen mirroring session lifecycle, aspect-fit geometry, generation fencing, and real VideoToolbox decode.
import AppKit
import CoreMedia
import CoreVideo
import Foundation
import os
import QuartzCore
import UserNotifications
import VideoToolbox
import XCTest
@testable import aniCe

@MainActor
final class MacScreenMirroringTests: XCTestCase {
  private func makePhonePeer() throws -> DeviceIdentity {
    let json = """
    {
      "identitySchemaVersion": 1,
      "deviceId": "11111111-2222-4333-8444-555555555555",
      "deviceName": "Pixel",
      "platform": "android",
      "algorithm": "ECDSA_P256_SHA256",
      "publicKey": "AQID",
      "fingerprint": "\(String(repeating: "b", count: 64))"
    }
    """
    return try JSONDecoder().decode(DeviceIdentity.self, from: Data(json.utf8))
  }

  private final class FakeChannel: SecuredChannel {
    let descriptor: ChannelDescriptor
    let maintenance: ChannelMaintenance? = ChannelMaintenance()
    var sent = [ScreenMirroringMessage]()

    init(descriptor: ChannelDescriptor) {
      self.descriptor = descriptor
    }

    func sendData(_ bytes: Data) async throws {
      sent.append(try XCTUnwrap(ScreenMirroringMessage.decode(bytes)))
    }
  }

  private final class FakeAudioPlayer: ScreenMirroringAudioPlaying {
    var isPrepared = false
    var offered = [(ptsCount: Int, afterGap: Bool)]()
    var discards = 0
    var stops = 0
    var failNextOffer = false
    var failNextDiscard = false

    func start(onFailure: @escaping @MainActor () -> Void) {
      isPrepared = true
    }

    func offer(_ pcm: Data, afterGap: Bool) async -> Bool {
      offered.append((pcm.count, afterGap))
      return !failNextOffer
    }

    func discardPending() async -> Bool {
      discards += 1
      return !failNextDiscard
    }

    func stop() {
      isPrepared = false
      stops += 1
    }
  }

  private actor FakePhoneAudioOutput: PhoneAudioOutput {
    var preparedCount = 0
    var stoppedCount = 0
    var discardedCount = 0
    var offered = [(bytes: Int, afterGap: Bool)]()
    var nextOfferAdmission: PhoneAudioOutputAdmission = .accepted

    func prepare() async throws { preparedCount += 1 }
    func offer(_ pcm: Data, afterGap: Bool) async -> PhoneAudioOutputAdmission {
      offered.append((pcm.count, afterGap))
      return nextOfferAdmission
    }
    func stop() { stoppedCount += 1 }
    func discardPending() -> PhoneAudioOutputAdmission {
      discardedCount += 1
      return .accepted
    }
    var queuedFrames: Int { 0 }
  }

  func testAspectFitRectCentersPortraitAndLandscapeCorrectly() {
    let portraitInWide = ScreenMirroringMetalView.aspectFitRect(
      contentWidth: 720, contentHeight: 1600, containerWidth: 1600, containerHeight: 1600)
    XCTAssertEqual(portraitInWide.width, 720, accuracy: 0.5)
    XCTAssertEqual(portraitInWide.height, 1600, accuracy: 0.5)
    XCTAssertEqual(portraitInWide.origin.x, 440, accuracy: 0.5)
    XCTAssertEqual(portraitInWide.origin.y, 0, accuracy: 0.5)

    let landscapeInSquare = ScreenMirroringMetalView.aspectFitRect(
      contentWidth: 1600, contentHeight: 800, containerWidth: 1000, containerHeight: 1000)
    XCTAssertEqual(landscapeInSquare.width, 1000, accuracy: 0.5)
    XCTAssertEqual(landscapeInSquare.height, 500, accuracy: 0.5)
    XCTAssertEqual(landscapeInSquare.origin.x, 0, accuracy: 0.5)
    XCTAssertEqual(landscapeInSquare.origin.y, 250, accuracy: 0.5)
  }

  func testViewerLocksTheVideoAreaToTheRotatedCaptureAspect() throws {
    let controller = ScreenMirroringWindowController()
    let window = try XCTUnwrap(controller.window)
    let accessory = NSTitlebarAccessoryViewController()
    accessory.automaticallyAdjustsSize = false
    accessory.view = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 40))
    window.addTitlebarAccessoryViewController(accessory)
    defer { controller.dismiss() }

    controller.updateVideoGeometry(width: 800, height: 1600, rotation: 0)
    XCTAssertEqual(window.contentAspectRatio, NSSize(width: 800, height: 1600))
    var size = try XCTUnwrap(window.contentView?.bounds.size)
    XCTAssertEqual(size.width, size.height / 2, accuracy: 1)

    controller.updateVideoGeometry(width: 800, height: 1600, rotation: 90)
    XCTAssertEqual(window.contentAspectRatio, NSSize(width: 1600, height: 800))
    size = try XCTUnwrap(window.contentView?.bounds.size)
    XCTAssertEqual(size.height, size.width / 2, accuracy: 1)
  }

  func testModelLifecycleHandlesCapabilityInviteStartBusyAndStop() async throws {
    let model = MacScreenMirroringModel(windowFactory: { nil })
    let descriptor = ChannelDescriptor(instance: "lan-1", transport: "lan", peer: try makePhonePeer(), maximumDataBytes: 524416)
    let channel = FakeChannel(descriptor: descriptor)

    let legacy = FakeChannel(descriptor: ChannelDescriptor(instance: "legacy", transport: "lan",
      peer: descriptor.peer, maximumDataBytes: SessionProfile.lanTransfer.maximumPlaintext))
    model.available(legacy)
    XCTAssertTrue(legacy.sent.isEmpty)
    XCTAssertFalse(model.canRequestMirroring)
    model.available(channel)
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(channel.sent.first?.kind, ScreenMirroringMessage.kindCapability)
    XCTAssertEqual(channel.sent.last, .audioCapability(enabled: true))

    let phoneCap = try ScreenMirroringMessage.capability(
      maxLongEdge: 1600, maxFPS: 60, maxFrameBytes: 262144, enabled: true).encode()
    let capResult: DataHandling = await model.handle(phoneCap, on: descriptor)
    XCTAssertEqual(capResult, DataHandling.handled)
    XCTAssertTrue(model.canRequestMirroring)

    // Request mirroring sends an invite and waits for phone approval.
    model.requestMirroring()
    XCTAssertTrue(model.invitePending)
    try await Task.sleep(for: .milliseconds(30))
    let invite: ScreenMirroringMessage = try XCTUnwrap(channel.sent.last)
    XCTAssertEqual(invite.kind, ScreenMirroringMessage.kindInvite)
    let streamID = invite.text(0)

    // Phone starts the stream; Mac responds Ready (0).
    let start = try ScreenMirroringMessage.start(
      streamID: streamID, width: 720, height: 1600, rotation: 0, maxFPS: 60).encode()
    let startResult: DataHandling = await model.handle(start, on: descriptor)
    XCTAssertEqual(startResult, DataHandling.handled)
    XCTAssertTrue(model.active)
    XCTAssertFalse(model.invitePending)
    try await Task.sleep(for: .milliseconds(30))
    let ready: ScreenMirroringMessage = try XCTUnwrap(channel.sent.last)
    XCTAssertEqual(ready.kind, ScreenMirroringMessage.kindStartResult)
    XCTAssertEqual(ready.number(1), 0)

    // Second concurrent stream is rejected with busy (2).
    let otherID = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
    let otherStart = try ScreenMirroringMessage.start(
      streamID: otherID, width: 720, height: 1600, rotation: 0, maxFPS: 60).encode()
    _ = await model.handle(otherStart, on: descriptor)
    try await Task.sleep(for: .milliseconds(30))
    let busy: ScreenMirroringMessage = try XCTUnwrap(channel.sent.last)
    XCTAssertEqual(busy.kind, ScreenMirroringMessage.kindStartResult)
    XCTAssertEqual(busy.text(0), otherID)
    XCTAssertEqual(busy.number(1), 2)

    // Stop notifies peer and clears active state.
    model.stop()
    XCTAssertFalse(model.active)
    try await Task.sleep(for: .milliseconds(30))
    let stopMsg: ScreenMirroringMessage = try XCTUnwrap(channel.sent.last)
    XCTAssertEqual(stopMsg.kind, ScreenMirroringMessage.kindStop)
    XCTAssertEqual(stopMsg.text(0), streamID)

    // A cancelled or retired stream cannot put the viewer back on screen.
    _ = await model.handle(start, on: descriptor)
    XCTAssertFalse(model.active)
    model.requestMirroring()
    try await Task.sleep(for: .milliseconds(30))
    let cancelled = try XCTUnwrap(channel.sent.last)
    model.cancelInvite()
    let late = try ScreenMirroringMessage.start(
      streamID: cancelled.text(0), width: 720, height: 1600, rotation: 0, maxFPS: 60).encode()
    _ = await model.handle(late, on: descriptor)
    XCTAssertFalse(model.active)
  }

  private func encodeTestFrame() throws -> (sps: Data, pps: Data, payload: Data) {
    var compressionSession: VTCompressionSession?
    let createStatus = VTCompressionSessionCreate(
      allocator: kCFAllocatorDefault,
      width: 320,
      height: 240,
      codecType: kCMVideoCodecType_H264,
      encoderSpecification: nil,
      imageBufferAttributes: nil,
      compressedDataAllocator: nil,
      outputCallback: nil,
      refcon: nil,
      compressionSessionOut: &compressionSession)
    XCTAssertEqual(createStatus, noErr)
    let encoder = try XCTUnwrap(compressionSession)
    defer { VTCompressionSessionInvalidate(encoder) }

    VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
    VTCompressionSessionPrepareToEncodeFrames(encoder)

    var pixelBuffer: CVPixelBuffer?
    let pbStatus = CVPixelBufferCreate(
      kCFAllocatorDefault, 320, 240, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
    XCTAssertEqual(pbStatus, kCVReturnSuccess)
    let inputBuffer = try XCTUnwrap(pixelBuffer)

    let encodedExpectation = expectation(description: "encoded")
    let encoded = OSAllocatedUnfairLock<(sps: Data, pps: Data, payload: Data)?>(initialState: nil)

    let encodeStatus = VTCompressionSessionEncodeFrame(
      encoder,
      imageBuffer: inputBuffer,
      presentationTimeStamp: CMTime(value: 0, timescale: 1_000_000),
      duration: .invalid,
      frameProperties: [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary,
      infoFlagsOut: nil) { status, _, sampleBuffer in
        defer { encodedExpectation.fulfill() }
        guard status == noErr, let sampleBuffer,
          let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
          let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

        var spsPtr: UnsafePointer<UInt8>?
        var spsLen = 0
        var ppsPtr: UnsafePointer<UInt8>?
        var ppsLen = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
          desc, parameterSetIndex: 0, parameterSetPointerOut: &spsPtr,
          parameterSetSizeOut: &spsLen, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
          CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            desc, parameterSetIndex: 1, parameterSetPointerOut: &ppsPtr,
            parameterSetSizeOut: &ppsLen, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
          let spsPtr, let ppsPtr else { return }

        let length = CMBlockBufferGetDataLength(dataBuffer)
        var payload = Data(count: length)
        payload.withUnsafeMutableBytes { raw in
          if let base = raw.baseAddress {
            CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: length, destination: base)
          }
        }
        let frame = (sps: Data(bytes: spsPtr, count: spsLen), pps: Data(bytes: ppsPtr, count: ppsLen), payload: payload)
        encoded.withLock { $0 = frame }
      }
    XCTAssertEqual(encodeStatus, noErr)
    VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
    wait(for: [encodedExpectation], timeout: 5.0)

    return try XCTUnwrap(encoded.withLock { $0 })
  }

  func testVideoToolboxRoundTripEncodesAndDecodesAvccFrame() async throws {
    let (sps, pps, payload) = try encodeTestFrame()
    let decoder = ScreenMirroringDecoder()
    defer { decoder.reset() }
    try await decoder.configure(width: 320, height: 240, sps: sps, pps: pps)
    let image = await decoder.decodeFrame(ptsUs: 0, payload: payload)
    let result = try XCTUnwrap(image)
    XCTAssertEqual(CVPixelBufferGetWidth(result.pixelBuffer), 320)
    XCTAssertEqual(CVPixelBufferGetHeight(result.pixelBuffer), 240)
    XCTAssertEqual(
      CVPixelBufferGetPixelFormatType(result.pixelBuffer),
      kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
  }

  func testAudioPlayerWrapsPhoneAudioOutputLifecycleAndGaps() async throws {
    let output = FakePhoneAudioOutput()
    let player = ScreenMirroringAudioPlayer(output: output)
    var failures = 0
    player.start { failures += 1 }
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertTrue(player.isPrepared)
    XCTAssertEqual(failures, 0)

    let pcm = Data(count: ScreenMirroringMessage.audioPCMBytes)
    let firstAccepted = await player.offer(pcm, afterGap: false)
    XCTAssertTrue(firstAccepted)
    let secondAccepted = await player.offer(pcm, afterGap: true)
    XCTAssertTrue(secondAccepted)
    let discarded = await player.discardPending()
    XCTAssertTrue(discarded)

    let recorded = await output.offered
    XCTAssertEqual(recorded.count, 2)
    XCTAssertEqual(recorded[0].afterGap, false)
    XCTAssertEqual(recorded[1].afterGap, true)
    let discardCount = await output.discardedCount
    XCTAssertEqual(discardCount, 1)

    player.stop()
    XCTAssertFalse(player.isPrepared)
    try await Task.sleep(for: .milliseconds(20))
    let stopCount = await output.stoppedCount
    XCTAssertEqual(stopCount, 1)
  }

  func testRenewalRequiresNewConfigAndRejectedFramesStillAdvanceCredit() async throws {
    let (sps, pps, payload) = try encodeTestFrame()
    let features = FeatureDispatch()
    let audioPlayer = FakeAudioPlayer()
    let model = MacScreenMirroringModel(windowFactory: { nil }, audioPlayerFactory: { audioPlayer })
    features.register(model)
    let peer = try makePhonePeer()
    let instance = "retained-lan"
    let descriptor = ChannelDescriptor(instance: instance, transport: "lan", peer: peer,
      maximumDataBytes: SessionProfile.lanTransfer512.maximumPlaintext)
    var outgoing = [ScreenMirroringMessage]()
    features.available(descriptor) { bytes in
      outgoing.append(try XCTUnwrap(ScreenMirroringMessage.decode(bytes)))
    }
    let id = UUID().uuidString.lowercased()
    func receive(_ message: ScreenMirroringMessage) async throws -> DataHandling {
      await features.handle(try message.encode(), transport: "lan", instance: instance)
    }
    func config(_ generation: Int64) throws -> ScreenMirroringMessage {
      try .codecConfig(streamID: id, generation: generation, width: 320, height: 240,
        rotation: 0, sps: sps, pps: pps)
    }
    func frame(_ generation: Int64, _ sequence: Int64, keyframe: Bool) throws -> ScreenMirroringMessage {
      try .frame(streamID: id, generation: generation, sequence: sequence, ptsUs: sequence * 16000,
        flags: keyframe ? ScreenMirroringMessage.frameFlagKeyframe : 0, payload: payload)
    }
    func audio(_ generation: Int64, _ ptsUs: Int64, streamID: String? = nil) throws -> ScreenMirroringMessage {
      try .audioPacket(streamID: streamID ?? id, generation: generation, ptsUs: ptsUs,
        pcm: Data(count: ScreenMirroringMessage.audioPCMBytes))
    }
    _ = try await receive(.capability(maxLongEdge: 1600, maxFPS: 60, maxFrameBytes: 262144, enabled: true))
    _ = try await receive(.start(streamID: id, width: 320, height: 240, rotation: 0, maxFPS: 60))
    let configured = try await receive(config(1))
    XCTAssertEqual(configured, .handled)
    let available = try await receive(.audioState(streamID: id, available: true))
    XCTAssertEqual(available, .handled)
    XCTAssertTrue(model.audioEnabled)
    XCTAssertTrue(audioPlayer.isPrepared)

    // Muting discards incoming audio packets; conflict blocks re-enabling until cleared.
    model.toggleAudio()
    XCTAssertFalse(model.audioEnabled)
    let muted = try await receive(audio(1, 60_000))
    XCTAssertEqual(muted, .discarded)
    model.audioConflict = { true }
    model.toggleAudio()
    XCTAssertFalse(model.audioEnabled)
    model.audioConflict = { false }
    model.toggleAudio()
    XCTAssertTrue(model.audioEnabled)
    XCTAssertTrue(audioPlayer.isPrepared)

    let missedIDR = try await receive(frame(1, 1, keyframe: false))
    XCTAssertEqual(missedIDR, .discarded)
    try await Task.sleep(for: .milliseconds(30))
    let recovery = try XCTUnwrap(outgoing.last)
    XCTAssertEqual(recovery.kind, ScreenMirroringMessage.kindFeedback)
    XCTAssertEqual(recovery.number(2), 1)
    XCTAssertEqual(recovery.number(3), ScreenMirroringMessage.feedbackFlagRequestIDR)

    let first = try await receive(frame(1, 2, keyframe: true))
    XCTAssertEqual(first, .handled)
    XCTAssertEqual(model.state, 2)
    let wrongStream = try await receive(audio(1, 60_000, streamID: UUID().uuidString.lowercased()))
    XCTAssertEqual(wrongStream, .discarded)
    let live = try await receive(audio(1, 60_000))
    XCTAssertEqual(live, .handled)
    let duplicate = try await receive(audio(1, 60_000))
    XCTAssertEqual(duplicate, .discarded)
    let gapped = try await receive(audio(1, 100_000))
    XCTAssertEqual(gapped, .handled)
    XCTAssertEqual(audioPlayer.offered.count, 2)
    XCTAssertFalse(audioPlayer.offered[0].afterGap)
    XCTAssertTrue(audioPlayer.offered[1].afterGap)

    features.maintenance("lan", instance: instance, snapshot: .init(elapsedMillis: 500, revision: 2))
    features.capacityAvailable("lan")
    XCTAssertTrue(model.active)
    XCTAssertEqual(model.state, 1)
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertGreaterThanOrEqual(audioPlayer.discards, 1)
    let staleAudio = try await receive(audio(1, 120_000))
    XCTAssertEqual(staleAudio, .discarded)
    let stale = try await receive(frame(1, 3, keyframe: true))
    XCTAssertEqual(stale, .discarded)
    let reconfigured = try await receive(config(2))
    XCTAssertEqual(reconfigured, .handled)
    XCTAssertGreaterThanOrEqual(audioPlayer.discards, 2)
    let resumed = try await receive(frame(2, 4, keyframe: true))
    XCTAssertEqual(resumed, .handled)
    XCTAssertEqual(model.state, 2)
    XCTAssertEqual(model.videoWidth, 320)
    let retiredGeneration = try await receive(audio(1, 140_000))
    XCTAssertEqual(retiredGeneration, .discarded)
    let currentAudio = try await receive(audio(2, 140_000))
    XCTAssertEqual(currentAudio, .handled)
    XCTAssertEqual(audioPlayer.offered.count, 3)
    XCTAssertFalse(audioPlayer.offered[2].afterGap)
    try await Task.sleep(for: .milliseconds(30))
    let progress = try XCTUnwrap(outgoing.last)
    XCTAssertEqual(progress.kind, ScreenMirroringMessage.kindFeedback)
    XCTAssertEqual(progress.number(1), 2)
    XCTAssertEqual(progress.number(2), 4)
    let unavailable = try await receive(.audioState(streamID: id, available: false))
    XCTAssertEqual(unavailable, .handled)
    XCTAssertEqual(audioPlayer.stops, 2)
    XCTAssertFalse(model.audioEnabled)
    XCTAssertTrue(model.active)
    features.retired("lan")
    XCTAssertFalse(model.active)
  }

  @MainActor func testLiveFramesDecodeNonBlockingAndAckAfterDecode() async throws {
    let (sps, pps, payload) = try encodeTestFrame()
    let features = FeatureDispatch()
    let audioPlayer = FakeAudioPlayer()
    let model = MacScreenMirroringModel(windowFactory: { nil }, audioPlayerFactory: { audioPlayer })
    features.register(model)
    let peer = try makePhonePeer()
    let instance = "nonblocking-lan"
    let descriptor = ChannelDescriptor(instance: instance, transport: "lan", peer: peer,
      maximumDataBytes: SessionProfile.lanTransfer512.maximumPlaintext)
    var outgoing = [ScreenMirroringMessage]()
    features.available(descriptor) { bytes in
      outgoing.append(try XCTUnwrap(ScreenMirroringMessage.decode(bytes)))
    }
    try await Task.sleep(for: .milliseconds(20))
    let capability = try XCTUnwrap(outgoing.first { $0.kind == ScreenMirroringMessage.kindCapability })
    XCTAssertEqual(capability.number(0), 1600)

    let id = UUID().uuidString.lowercased()
    func receive(_ message: ScreenMirroringMessage) async throws -> DataHandling {
      await features.handle(try message.encode(), transport: "lan", instance: instance)
    }
    _ = try await receive(.capability(maxLongEdge: 1600, maxFPS: 60, maxFrameBytes: 262144, enabled: true))
    _ = try await receive(.start(streamID: id, width: 1080, height: 1600, rotation: 0, maxFPS: 60))
    _ = try await receive(.codecConfig(streamID: id, generation: 1, width: 320, height: 240, rotation: 0, sps: sps, pps: pps))
    _ = try await receive(.audioState(streamID: id, available: true))
    try await Task.sleep(for: .milliseconds(20))

    // First frame sets showingVideo = true, then subsequent live frames return immediately while decoding off-receive.
    let first = try await receive(.frame(streamID: id, generation: 1, sequence: 1, ptsUs: 16_000,
      flags: ScreenMirroringMessage.frameFlagKeyframe, payload: payload))
    XCTAssertEqual(first, .handled)
    let second = try await receive(.frame(streamID: id, generation: 1, sequence: 2, ptsUs: 32_000,
      flags: 0, payload: payload))
    XCTAssertEqual(second, .handled)
    let third = try await receive(.frame(streamID: id, generation: 1, sequence: 3, ptsUs: 48_000,
      flags: 0, payload: payload))
    XCTAssertEqual(third, .handled)
    let audio = try await receive(.audioPacket(streamID: id, generation: 1, ptsUs: 20_000,
      pcm: Data(count: ScreenMirroringMessage.audioPCMBytes)))
    XCTAssertEqual(audio, .handled)

    try await Task.sleep(for: .milliseconds(50))
    let latestFeedback = try XCTUnwrap(outgoing.last { $0.kind == ScreenMirroringMessage.kindFeedback })
    XCTAssertEqual(latestFeedback.number(2), 3)
    XCTAssertEqual(audioPlayer.offered.count, 1)

    // Even after early ACK on queue entry, a decode failure still requests an IDR and gates P-frames.
    let corrupt = try await receive(.frame(streamID: id, generation: 1, sequence: 4, ptsUs: 64_000,
      flags: 0, payload: Data([0x00, 0x00, 0x00, 0xFF, 0x65])))
    XCTAssertEqual(corrupt, .handled)
    try await Task.sleep(for: .milliseconds(50))
    let recoveryFeedback = try XCTUnwrap(outgoing.last { $0.kind == ScreenMirroringMessage.kindFeedback })
    XCTAssertEqual(recoveryFeedback.number(2), 4)
    XCTAssertEqual(recoveryFeedback.number(3), ScreenMirroringMessage.feedbackFlagRequestIDR)

    let dependentPFrame = try await receive(.frame(streamID: id, generation: 1, sequence: 5, ptsUs: 80_000,
      flags: 0, payload: payload))
    XCTAssertEqual(dependentPFrame, .discarded)

    let freshIDR = try await receive(.frame(streamID: id, generation: 1, sequence: 6, ptsUs: 96_000,
      flags: ScreenMirroringMessage.frameFlagKeyframe, payload: payload))
    XCTAssertEqual(freshIDR, .handled)
  }

  @MainActor func testControlOptionsMenuUpdatesKeyboardTrackpadModel() throws {
    let peer = try makePhonePeer()
    let model = MacKeyboardTrackpadModel(preferences: UserDefaults(suiteName: "MacScreenMirroringTests.menu.\(UUID().uuidString)")!)
    defer { model.shutdown() }
    let controller = ScreenMirroringWindowController(keyboardTrackpad: model)
    let menu = controller.buildControlOptionsMenu(for: peer)
    XCTAssertEqual(menu.title, "Control options")

    let pointerRoot = try XCTUnwrap(menu.items.first { $0.title == "Pointer speed" })
    let pointerMenu = try XCTUnwrap(pointerRoot.submenu)
    let fastPointer = try XCTUnwrap(pointerMenu.items.first { ($0.representedObject as? String) == KeyboardTrackpadSpeed.fast.rawValue })
    _ = try XCTUnwrap(fastPointer.target).perform(fastPointer.action, with: fastPointer)
    XCTAssertEqual(model.pointerSpeed, .fast)

    let reverseItem = try XCTUnwrap(pointerMenu.items.first { $0.title == "Reverse vertical pointer" })
    let wasReversed = model.reverseVerticalPointer
    _ = try XCTUnwrap(reverseItem.target).perform(reverseItem.action, with: reverseItem)
    XCTAssertEqual(model.reverseVerticalPointer, !wasReversed)

    let scrollRoot = try XCTUnwrap(menu.items.first { $0.title == "Scroll speed" })
    let scrollMenu = try XCTUnwrap(scrollRoot.submenu)
    let fastScroll = try XCTUnwrap(scrollMenu.items.first { ($0.representedObject as? String) == KeyboardTrackpadSpeed.fast.rawValue })
    _ = try XCTUnwrap(fastScroll.target).perform(fastScroll.action, with: fastScroll)
    XCTAssertEqual(model.scrollSpeed, .fast)

    var openedPeer: DeviceIdentity?
    controller.onOpenControlSetup = { openedPeer = $0 }
    let openItem = try XCTUnwrap(menu.items.first { $0.title == "Open Control Android…" })
    _ = try XCTUnwrap(openItem.target).perform(openItem.action, with: openItem)
    XCTAssertEqual(openedPeer, peer)
  }

  @MainActor func testIncomingAccessControlBlocksUninvitedStartAndNotifierHandlesStop() async throws {
    let features = FeatureDispatch()
    let suite = UserDefaults(suiteName: "MacScreenMirroringTests.access.\(UUID().uuidString)")!
    let model = MacScreenMirroringModel(windowFactory: { nil }, storage: suite)
    model.allowIncomingMirroring = false
    features.register(model)

    let peer = try makePhonePeer()
    let instance = "access-lan"
    let descriptor = ChannelDescriptor(instance: instance, transport: "lan", peer: peer,
      maximumDataBytes: SessionProfile.lanTransfer512.maximumPlaintext)
    var outgoing = [ScreenMirroringMessage]()
    features.available(descriptor) { bytes in
      outgoing.append(try XCTUnwrap(ScreenMirroringMessage.decode(bytes)))
    }
    try await Task.sleep(for: .milliseconds(20))

    _ = await features.handle(
      try ScreenMirroringMessage.capability(maxLongEdge: 1600, maxFPS: 60, maxFrameBytes: 262144, enabled: true).encode(),
      transport: "lan",
      instance: instance
    )

    let blockedID = UUID().uuidString.lowercased()
    _ = await features.handle(
      try ScreenMirroringMessage.start(streamID: blockedID, width: 1080, height: 1600, rotation: 0, maxFPS: 60).encode(),
      transport: "lan",
      instance: instance
    )
    try await Task.sleep(for: .milliseconds(20))
    let rejected = try XCTUnwrap(outgoing.last { $0.kind == ScreenMirroringMessage.kindStartResult })
    XCTAssertEqual(rejected.text(0), blockedID)
    XCTAssertEqual(rejected.number(1), 5)
    XCTAssertFalse(model.active)

    let prefs = ScreenMirroringNotificationPreferences(storage: suite)
    let fakeCenter = FakeMirroringNotificationCenter()
    let notifier = MacScreenMirroringNotifier(preferences: prefs, center: fakeCenter)
    var stoppedBuiltIn = 0
    var stoppedScrcpySerial: String?
    notifier.onStopBuiltIn = { stoppedBuiltIn += 1 }
    notifier.onStopScrcpy = { stoppedScrcpySerial = $0 }

    notifier.notifyBuiltInStarted(peerName: "Pixel 9", streamID: "s1")
    notifier.notifyScrcpyStarted(deviceName: "Pixel 9", serial: "SER123", triggeredRemotely: true)
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertEqual(fakeCenter.added.count, 2)

    notifier.handleAction(
      category: MacScreenMirroringNotifier.builtInCategory,
      action: MacScreenMirroringNotifier.stopBuiltInAction,
      identifier: "anice-mirroring-builtin"
    )
    notifier.handleAction(
      category: MacScreenMirroringNotifier.scrcpyCategory,
      action: MacScreenMirroringNotifier.stopScrcpyAction,
      identifier: "anice-scrcpy-SER123",
      scrcpySerial: "SER123"
    )
    XCTAssertEqual(stoppedBuiltIn, 1)
    XCTAssertEqual(stoppedScrcpySerial, "SER123")

    // Clearing while authorizationStatus() is suspended must prevent a stale notification from sticking.
    let slowCenter = FakeMirroringNotificationCenter()
    let slowNotifier = MacScreenMirroringNotifier(preferences: prefs, center: slowCenter)
    slowCenter.suspendAuth = true
    slowNotifier.notifyBuiltInStarted(peerName: "Pixel 9", streamID: "s2")
    slowNotifier.clearBuiltIn()
    slowCenter.resumeAuth()
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertTrue(slowCenter.added.isEmpty)
  }
}

@MainActor private final class FakeMirroringNotificationCenter: ScreenMirroringNotificationCenter {
  var added: [UNNotificationRequest] = []
  var removedDelivered: [[String]] = []
  var removedPending: [[String]] = []
  var suspendAuth = false
  private var authContinuations: [CheckedContinuation<UNAuthorizationStatus, Never>] = []

  func add(_ request: UNNotificationRequest) async throws {
    added.append(request)
  }

  func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
    removedDelivered.append(identifiers)
  }

  func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
    removedPending.append(identifiers)
  }

  func authorizationStatus() async -> UNAuthorizationStatus {
    if suspendAuth {
      return await withCheckedContinuation { authContinuations.append($0) }
    }
    return .authorized
  }

  func resumeAuth(_ status: UNAuthorizationStatus = .authorized) {
    let pending = authContinuations
    authContinuations.removeAll()
    for cont in pending { cont.resume(returning: status) }
  }
}

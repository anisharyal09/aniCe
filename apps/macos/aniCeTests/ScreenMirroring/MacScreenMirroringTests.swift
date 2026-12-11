// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies Mac screen mirroring session lifecycle, aspect-fit geometry, generation fencing, and real VideoToolbox decode.
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox
import XCTest
@testable import aniCe

@MainActor
final class MacScreenMirroringTests: XCTestCase {
  private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { storage = value }
    var value: T {
      get { lock.lock(); defer { lock.unlock() }; return storage }
      set { lock.lock(); defer { lock.unlock() }; storage = newValue }
    }
  }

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

  func testModelLifecycleHandlesCapabilityInviteStartBusyAndStop() async throws {
    let model = MacScreenMirroringModel(windowFactory: { nil })
    let descriptor = ChannelDescriptor(instance: "lan-1", transport: "lan", peer: try makePhonePeer(), maximumDataBytes: 524416)
    let channel = FakeChannel(descriptor: descriptor)

    model.available(channel)
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(channel.sent.first?.kind, ScreenMirroringMessage.kindCapability)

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
  }

  func testVideoToolboxRoundTripEncodesAndDecodesAvccFrame() throws {
    // Encode a single synthetic 320x240 BGRA frame with VTCompressionSession to produce valid SPS/PPS + AVCC IDR,
    // then verify ScreenMirroringDecoder decodes it into a CVPixelBuffer of matching dimensions.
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
    var capturedSPS: Data?
    var capturedPPS: Data?
    var capturedPayload: Data?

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
        if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
          desc, parameterSetIndex: 0, parameterSetPointerOut: &spsPtr,
          parameterSetSizeOut: &spsLen, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
          CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            desc, parameterSetIndex: 1, parameterSetPointerOut: &ppsPtr,
            parameterSetSizeOut: &ppsLen, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
          let spsPtr, let ppsPtr {
          capturedSPS = Data(bytes: spsPtr, count: spsLen)
          capturedPPS = Data(bytes: ppsPtr, count: ppsLen)
        }

        let length = CMBlockBufferGetDataLength(dataBuffer)
        var payload = Data(count: length)
        payload.withUnsafeMutableBytes { raw in
          if let base = raw.baseAddress {
            CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: length, destination: base)
          }
        }
        capturedPayload = payload
      }
    XCTAssertEqual(encodeStatus, noErr)
    VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
    wait(for: [encodedExpectation], timeout: 5.0)

    let sps = try XCTUnwrap(capturedSPS)
    let pps = try XCTUnwrap(capturedPPS)
    let payload = try XCTUnwrap(capturedPayload)

    let decoder = ScreenMirroringDecoder()
    defer { decoder.flushAndClose() }
    let decodedExpectation = expectation(description: "decoded")
    let decodedBox = LockedBox<ScreenMirroringDecodedFrame?>(nil)
    decoder.onFrame = { frame in
      decodedBox.value = frame
      decodedExpectation.fulfill()
    }

    decoder.configure(generation: 1, width: 320, height: 240, rotation: 0, sps: sps, pps: pps)
    decoder.decodeFrame(
      generation: 1,
      sequence: 1,
      ptsUs: 0,
      flags: ScreenMirroringMessage.frameFlagKeyframe,
      payload: payload)

    wait(for: [decodedExpectation], timeout: 5.0)
    let result = try XCTUnwrap(decodedBox.value)
    XCTAssertEqual(CVPixelBufferGetWidth(result.pixelBuffer), 320)
    XCTAssertEqual(CVPixelBufferGetHeight(result.pixelBuffer), 240)
    XCTAssertEqual(result.sequence, 1)
  }
}

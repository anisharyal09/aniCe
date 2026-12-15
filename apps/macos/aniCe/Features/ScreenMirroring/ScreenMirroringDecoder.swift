// SPDX-License-Identifier: GPL-3.0-or-later
// Decodes AVCC H.264 access units with real-time VideoToolbox on an off-main serial queue.
import CoreMedia
import CoreVideo
import Foundation
import os
import VideoToolbox

enum ScreenMirroringDecodeError: Error {
  case formatDescriptionFailed(OSStatus)
  case decompressionSessionFailed(OSStatus)
  case blockBufferFailed(OSStatus)
  case sampleBufferFailed(OSStatus)
  case unexpectedDimensions
}

// The decoder hands a retained, read-only image to the presentation thread.
struct ScreenMirroringDecodedImage: @unchecked Sendable {
  let pixelBuffer: CVPixelBuffer
}

final class ScreenMirroringDecoder: @unchecked Sendable {
  private let queue = DispatchQueue(label: "io.github.anisharyal09.anice.screen-mirroring.decode", qos: .userInteractive)
  private var session: VTDecompressionSession?
  private var formatDescription: CMVideoFormatDescription?

  deinit {
    if let existing = session {
      VTDecompressionSessionInvalidate(existing)
    }
  }

  func configure(width: Int, height: Int, sps: Data, pps: Data) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      queue.async {
        continuation.resume(with: Result { try self.configureOnQueue(width: width, height: height, sps: sps, pps: pps) })
      }
    }
  }

  func decodeFrame(ptsUs: Int64, payload: Data) async -> ScreenMirroringDecodedImage? {
    await withCheckedContinuation { continuation in
      queue.async {
        continuation.resume(returning: self.decodeFrameOnQueue(ptsUs: ptsUs, payload: payload))
      }
    }
  }

  func enqueueDecode(
    ptsUs: Int64,
    payload: Data,
    completion: @escaping @Sendable (ScreenMirroringDecodedImage?) -> Void
  ) {
    queue.async {
      completion(self.decodeFrameOnQueue(ptsUs: ptsUs, payload: payload))
    }
  }

  func reset() {
    queue.async { self.teardownOnQueue() }
  }

  private func configureOnQueue(width: Int, height: Int, sps: Data, pps: Data) throws {
    teardownOnQueue()
    let description = try Self.makeFormatDescription(sps: sps, pps: pps)
    let dimensions = CMVideoFormatDescriptionGetDimensions(description)
    guard dimensions.width == width, dimensions.height == height else {
      throw ScreenMirroringDecodeError.unexpectedDimensions
    }
    let attributes: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
      kCVPixelBufferMetalCompatibilityKey: true,
      kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
    ]
    var newSession: VTDecompressionSession?
    let status = VTDecompressionSessionCreate(
      allocator: kCFAllocatorDefault,
      formatDescription: description,
      decoderSpecification: [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true] as CFDictionary,
      imageBufferAttributes: attributes as CFDictionary,
      outputCallback: nil,
      decompressionSessionOut: &newSession)
    guard status == noErr, let created = newSession else {
      throw ScreenMirroringDecodeError.decompressionSessionFailed(status)
    }
    VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    formatDescription = description
    session = created
  }

  private func decodeFrameOnQueue(ptsUs: Int64, payload: Data) -> ScreenMirroringDecodedImage? {
    guard let session, let formatDescription,
      let sample = try? Self.makeSampleBuffer(payload: payload, ptsUs: ptsUs, formatDescription: formatDescription)
    else { return nil }
    let output = OSAllocatedUnfairLock<ScreenMirroringDecodedImage?>(initialState: nil)
    // Without asynchronous or temporal processing, the output handler completes before this call returns.
    let status = VTDecompressionSessionDecodeFrame(
      session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { result, _, pixelBuffer, _, _ in
        if result == noErr, let pixelBuffer {
          let image = ScreenMirroringDecodedImage(pixelBuffer: pixelBuffer)
          output.withLock { $0 = image }
        }
      }
    return status == noErr ? output.withLock { $0 } : nil
  }

  private func teardownOnQueue() {
    if let existing = session {
      VTDecompressionSessionInvalidate(existing)
    }
    session = nil
    formatDescription = nil
  }

  static func makeFormatDescription(sps: Data, pps: Data) throws -> CMVideoFormatDescription {
    var description: CMVideoFormatDescription?
    let status: OSStatus = sps.withUnsafeBytes { spsRaw in
      pps.withUnsafeBytes { ppsRaw in
        guard let spsPtr = spsRaw.bindMemory(to: UInt8.self).baseAddress,
          let ppsPtr = ppsRaw.bindMemory(to: UInt8.self).baseAddress else {
          return kCMFormatDescriptionError_InvalidParameter
        }
        let parameterSets: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
        let sizes: [Int] = [sps.count, pps.count]
        return parameterSets.withUnsafeBufferPointer { setsBuf in
          sizes.withUnsafeBufferPointer { sizesBuf in
            CMVideoFormatDescriptionCreateFromH264ParameterSets(
              allocator: kCFAllocatorDefault,
              parameterSetCount: 2,
              parameterSetPointers: setsBuf.baseAddress!,
              parameterSetSizes: sizesBuf.baseAddress!,
              nalUnitHeaderLength: 4,
              formatDescriptionOut: &description)
          }
        }
      }
    }
    guard status == noErr, let format = description else {
      throw ScreenMirroringDecodeError.formatDescriptionFailed(status)
    }
    return format
  }

  static func makeSampleBuffer(
    payload: Data,
    ptsUs: Int64,
    formatDescription: CMVideoFormatDescription
  ) throws -> CMSampleBuffer {
    let block = try makeScreenMirroringBlockBuffer(payload)
    var timing = CMSampleTimingInfo(
      duration: .invalid,
      presentationTimeStamp: CMTime(value: ptsUs, timescale: 1_000_000),
      decodeTimeStamp: .invalid)
    var sampleSize = payload.count
    var sampleBuffer: CMSampleBuffer?
    let status = CMSampleBufferCreateReady(
      allocator: kCFAllocatorDefault,
      dataBuffer: block,
      formatDescription: formatDescription,
      sampleCount: 1,
      sampleTimingEntryCount: 1,
      sampleTimingArray: &timing,
      sampleSizeEntryCount: 1,
      sampleSizeArray: &sampleSize,
      sampleBufferOut: &sampleBuffer)
    guard status == noErr, let ready = sampleBuffer else {
      throw ScreenMirroringDecodeError.sampleBufferFailed(status)
    }
    return ready
  }
}

func makeScreenMirroringBlockBuffer(_ payload: Data) throws -> CMBlockBuffer {
  var blockBuffer: CMBlockBuffer?
  let count = payload.count
  var status = CMBlockBufferCreateWithMemoryBlock(
    allocator: kCFAllocatorDefault,
    memoryBlock: nil,
    blockLength: count,
    blockAllocator: kCFAllocatorDefault,
    customBlockSource: nil,
    offsetToData: 0,
    dataLength: count,
    flags: 0,
    blockBufferOut: &blockBuffer)
  guard status == kCMBlockBufferNoErr, let block = blockBuffer else {
    throw ScreenMirroringDecodeError.blockBufferFailed(status)
  }
  status = payload.withUnsafeBytes { raw in
    guard let base = raw.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
    return CMBlockBufferReplaceDataBytes(
      with: base,
      blockBuffer: block,
      offsetIntoDestination: 0,
      dataLength: count)
  }
  guard status == kCMBlockBufferNoErr else {
    throw ScreenMirroringDecodeError.blockBufferFailed(status)
  }
  return block
}

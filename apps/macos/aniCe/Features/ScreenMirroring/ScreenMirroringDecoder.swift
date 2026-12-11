// SPDX-License-Identifier: GPL-3.0-or-later
// Decodes AVCC H.264 access units with real-time VideoToolbox on an off-main serial queue.
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

enum ScreenMirroringDecodeError: Error {
  case formatDescriptionFailed(OSStatus)
  case decompressionSessionFailed(OSStatus)
  case blockBufferFailed(OSStatus)
  case sampleBufferFailed(OSStatus)
  case decodeFailed(OSStatus)
}

struct ScreenMirroringDecodedFrame: @unchecked Sendable {
  let pixelBuffer: CVPixelBuffer
  let generation: Int64
  let sequence: Int64
  let ptsUs: Int64
  let width: Int
  let height: Int
  let rotation: Int
}

final class ScreenMirroringDecoder: @unchecked Sendable {
  private let queue = DispatchQueue(label: "io.github.anisharyal09.anice.screen-mirroring.decode", qos: .userInteractive)
  private var session: VTDecompressionSession?
  private var formatDescription: CMVideoFormatDescription?
  private var currentGeneration: Int64 = 0
  private var currentWidth: Int = 0
  private var currentHeight: Int = 0
  private var currentRotation: Int = 0
  private var waitingForKeyframe = true

  var onFrame: (@Sendable (ScreenMirroringDecodedFrame) -> Void)?
  var onNeedsIDR: (@Sendable (Int64) -> Void)?
  var onError: (@Sendable (Int64, String) -> Void)?

  func configure(
    generation: Int64,
    width: Int,
    height: Int,
    rotation: Int,
    sps: Data,
    pps: Data
  ) {
    queue.async { [weak self] in
      self?.configureOnQueue(
        generation: generation,
        width: width,
        height: height,
        rotation: rotation,
        sps: sps,
        pps: pps)
    }
  }

  func decodeFrame(
    generation: Int64,
    sequence: Int64,
    ptsUs: Int64,
    flags: Int64,
    payload: Data
  ) {
    queue.async { [weak self] in
      self?.decodeFrameOnQueue(
        generation: generation,
        sequence: sequence,
        ptsUs: ptsUs,
        flags: flags,
        payload: payload)
    }
  }

  func reset() {
    queue.async { [weak self] in
      self?.teardownOnQueue()
    }
  }

  func flushAndClose() {
    queue.sync {
      teardownOnQueue()
    }
  }

  private func configureOnQueue(
    generation: Int64,
    width: Int,
    height: Int,
    rotation: Int,
    sps: Data,
    pps: Data
  ) {
    teardownOnQueue()
    do {
      let desc = try Self.makeFormatDescription(sps: sps, pps: pps)
      let attributes: [CFString: Any] = [
        kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey: true,
        kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
      ]
      var newSession: VTDecompressionSession?
      let status = VTDecompressionSessionCreate(
        allocator: kCFAllocatorDefault,
        formatDescription: desc,
        decoderSpecification: nil,
        imageBufferAttributes: attributes as CFDictionary,
        outputCallback: nil,
        decompressionSessionOut: &newSession)
      guard status == noErr, let created = newSession else {
        throw ScreenMirroringDecodeError.decompressionSessionFailed(status)
      }
      VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
      VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_ThreadCount, value: 1 as CFNumber)
      // Disable frame reordering / temporal processing for minimum glass-to-glass latency.
      VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_MaximizePowerEfficiency, value: kCFBooleanFalse)

      formatDescription = desc
      session = created
      currentGeneration = generation
      currentWidth = width
      currentHeight = height
      currentRotation = rotation
      waitingForKeyframe = true
    } catch {
      onError?(generation, "Could not initialize VideoToolbox H.264 decoder (\(error)).")
    }
  }

  private func decodeFrameOnQueue(
    generation: Int64,
    sequence: Int64,
    ptsUs: Int64,
    flags: Int64,
    payload: Data
  ) {
    guard generation == currentGeneration,
      let session,
      let formatDescription else { return }

    let isKeyframe = (flags & ScreenMirroringMessage.frameFlagKeyframe) != 0
    if waitingForKeyframe && !isKeyframe {
      return
    }

    do {
      let sampleBuffer = try Self.makeSampleBuffer(
        payload: payload,
        ptsUs: ptsUs,
        formatDescription: formatDescription)
      var infoFlags = VTDecodeInfoFlags()
      let width = currentWidth
      let height = currentHeight
      let rotation = currentRotation
      let frameCallback = onFrame

      let status = VTDecompressionSessionDecodeFrame(
        session,
        sampleBuffer: sampleBuffer,
        flags: [],
        infoFlagsOut: &infoFlags) { decodeStatus, _, imageBuffer, _, _ in
          guard decodeStatus == noErr, let imageBuffer else { return }
          frameCallback?(ScreenMirroringDecodedFrame(
            pixelBuffer: imageBuffer,
            generation: generation,
            sequence: sequence,
            ptsUs: ptsUs,
            width: width,
            height: height,
            rotation: rotation))
        }

      if status == noErr {
        waitingForKeyframe = false
      } else {
        waitingForKeyframe = true
        onNeedsIDR?(generation)
      }
    } catch {
      waitingForKeyframe = true
      onNeedsIDR?(generation)
    }
  }

  private func teardownOnQueue() {
    if let existing = session {
      VTDecompressionSessionInvalidate(existing)
    }
    session = nil
    formatDescription = nil
    currentGeneration = 0
    currentWidth = 0
    currentHeight = 0
    currentRotation = 0
    waitingForKeyframe = true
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

    var timing = CMSampleTimingInfo(
      duration: .invalid,
      presentationTimeStamp: CMTime(value: ptsUs, timescale: 1_000_000),
      decodeTimeStamp: .invalid)
    var sampleSize = count
    var sampleBuffer: CMSampleBuffer?
    status = CMSampleBufferCreateReady(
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

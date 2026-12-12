// SPDX-License-Identifier: GPL-3.0-or-later
// Plays timestamped phone audio and schedules the Metal picture on the same media clock.
import AVFoundation
import QuartzCore

private struct ScreenMirroringPlayoutAnchor {
  let sourcePTS: Int64
  let hostTime: CFTimeInterval

  func mediaTime(for ptsUs: Int64) -> CMTime {
    CMTime(value: ptsUs - sourcePTS, timescale: 1_000_000)
  }
}

@MainActor protocol ScreenMirroringPlaying: AnyObject {
  func appendAudio(_ pcm: Data, ptsUs: Int64) -> Bool
  func appendVideo(_ image: CVPixelBuffer, rotation: Int, ptsUs: Int64)
  func reset()
  func stop()
}

@MainActor final class ScreenMirroringPlayback: ScreenMirroringPlaying {
  typealias Display = (CVPixelBuffer, Int, CFTimeInterval?) -> Void

  private struct Picture {
    let image: CVPixelBuffer
    let rotation: Int
    let deadline: CFTimeInterval
  }

  private static let playoutLead: CFTimeInterval = 0.120
  private static let maximumLead: CFTimeInterval = 0.450
  private static let preparePictureLead: CFTimeInterval = 0.006
  private let renderer = AVSampleBufferAudioRenderer()
  private let synchronizer = AVSampleBufferRenderSynchronizer()
  private let format: CMAudioFormatDescription
  private let display: Display
  private var anchor: ScreenMirroringPlayoutAnchor?
  private var latestVideoArrival: ScreenMirroringPlayoutAnchor?
  private var lastEnqueuedAudioAt: CFTimeInterval?
  private var consecutiveAudioOutliers = 0
  private var pictures: [Picture] = []
  private var presentation: Task<Void, Never>?
  private var flushObserver: NSObjectProtocol?

  init?(display: @escaping Display) {
    var stream = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
      mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
      mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &stream,
      layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
      extensions: nil, formatDescriptionOut: &format) == noErr, let format else { return nil }
    self.format = format
    self.display = display
    synchronizer.addRenderer(renderer)
    synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
    flushObserver = NotificationCenter.default.addObserver(
      forName: .AVSampleBufferAudioRendererWasFlushedAutomatically, object: renderer, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.flushObserver != nil else { return }
        self.reset()
      }
    }
  }

  /// Returns false if native playback failed; unusably early or late packets are only dropped.
  func appendAudio(_ pcm: Data, ptsUs: Int64) -> Bool {
    if renderer.status == .failed { return false }
    let now = CACurrentMediaTime()
    if let anchor {
      let mediaTime = anchor.mediaTime(for: ptsUs)
      let ahead = hostTime(for: mediaTime, anchor: anchor, now: now) - now
      if ahead < 0.005 || ahead > Self.maximumLead {
        consecutiveAudioOutliers += 1
        guard consecutiveAudioOutliers >= 15 else { return true }
        reset()
      }
    }
    consecutiveAudioOutliers = 0
    guard renderer.isReadyForMoreMediaData else { return true }
    let timing = anchor ?? makeAnchor(ptsUs: ptsUs, now: now)
    guard let buffer = makeBuffer(pcm, at: timing.mediaTime(for: ptsUs)) else { return false }
    renderer.enqueue(buffer)
    lastEnqueuedAudioAt = now
    if anchor == nil {
      anchor = timing
      synchronizer.setRate(1, time: .zero,
        atHostTime: CMTime(seconds: timing.hostTime, preferredTimescale: 1_000_000_000))
      renderer.isMuted = false
    }
    return true
  }

  func appendVideo(_ image: CVPixelBuffer, rotation: Int, ptsUs: Int64) {
    let now = CACurrentMediaTime()
    if let lastEnqueuedAudioAt, now - lastEnqueuedAudioAt > 1.0 { reset() }
    latestVideoArrival = ScreenMirroringPlayoutAnchor(sourcePTS: ptsUs, hostTime: now)
    guard let anchor else { display(image, rotation, nil); return }
    let deadline = hostTime(for: anchor.mediaTime(for: ptsUs), anchor: anchor, now: now)
    if deadline <= now || deadline > now + Self.maximumLead {
      // Never flush audio for late video; show the current picture promptly instead.
      if pictures.isEmpty { display(image, rotation, nil) }
      return
    }
    if let last = pictures.last, last.deadline >= deadline { return }
    if pictures.count == 12 { pictures.removeFirst() }
    pictures.append(Picture(image: image, rotation: rotation, deadline: deadline))
    schedulePicture()
  }

  private func makeAnchor(ptsUs: Int64, now: CFTimeInterval) -> ScreenMirroringPlayoutAnchor {
    // Encoding and decoding can delay the picture more than PCM. Allow time for both to arrive.
    var lead = Self.playoutLead
    if let video = latestVideoArrival, now - video.hostTime < 0.5 {
      let videoEquivalent = video.hostTime + video.mediaTime(for: ptsUs).seconds
      lead += min(max(0, videoEquivalent - now), Self.maximumLead - Self.playoutLead - 0.020)
    }
    return ScreenMirroringPlayoutAnchor(sourcePTS: ptsUs, hostTime: now + lead)
  }

  private func hostTime(for mediaTime: CMTime, anchor: ScreenMirroringPlayoutAnchor, now: CFTimeInterval) -> CFTimeInterval {
    // AVFoundation applies setRate asynchronously; use its audio-device clock once started.
    let expected = anchor.hostTime + mediaTime.seconds
    guard now >= anchor.hostTime else { return expected }
    let actual = CMSyncConvertTime(mediaTime, from: synchronizer.timebase, to: CMClockGetHostTimeClock()).seconds
    return actual.isFinite && abs(actual - expected) < 1 ? actual : expected
  }

  private func schedulePicture() {
    guard presentation == nil, let next = pictures.first else { return }
    let wait = max(0, next.deadline - CACurrentMediaTime() - Self.preparePictureLead)
    presentation = Task { [weak self] in
      try? await Task.sleep(for: .seconds(wait))
      guard let self, !Task.isCancelled else { return }
      self.presentation = nil
      let due = CACurrentMediaTime() + Self.preparePictureLead
      var current: Picture?
      while let first = self.pictures.first, first.deadline <= due {
        current = self.pictures.removeFirst()
      }
      if let current { self.display(current.image, current.rotation, current.deadline) }
      self.schedulePicture()
    }
  }

  func reset() {
    presentation?.cancel()
    presentation = nil
    pictures.removeAll(keepingCapacity: true)
    anchor = nil
    latestVideoArrival = nil
    lastEnqueuedAudioAt = nil
    consecutiveAudioOutliers = 0
    renderer.isMuted = true
    synchronizer.rate = 0
    renderer.flush()
  }

  func stop() {
    if let flushObserver { NotificationCenter.default.removeObserver(flushObserver) }
    flushObserver = nil
    reset()
  }

  private func makeBuffer(_ pcm: Data, at time: CMTime) -> CMSampleBuffer? {
    guard pcm.count == ScreenMirroringMessage.audioPCMBytes,
      let storage = try? makeScreenMirroringBlockBuffer(pcm) else { return nil }
    var size = 4
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
      presentationTimeStamp: time, decodeTimeStamp: .invalid)
    var buffer: CMSampleBuffer?
    let result = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: storage,
      formatDescription: format, sampleCount: pcm.count / size, sampleTimingEntryCount: 1,
      sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &buffer)
    return result == noErr ? buffer : nil
  }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Plays mirrored phone audio through AniCe's bounded AVAudioEngine output pipeline.
import Foundation

@MainActor protocol ScreenMirroringAudioPlaying: AnyObject {
  var isPrepared: Bool { get }
  func start(onFailure: @escaping @MainActor () -> Void)
  func offer(_ pcm: Data, afterGap: Bool) async -> Bool
  func discardPending() async -> Bool
  func stop()
}

@MainActor final class ScreenMirroringAudioPlayer: ScreenMirroringAudioPlaying {
  private let output: any PhoneAudioOutput
  private var generation = 0
  private var cleanupGeneration = 0
  private(set) var isPrepared = false
  private var prepareTask: Task<Void, Never>?
  private var cleanupTask: Task<Void, Never>?

  init(output: any PhoneAudioOutput = MacPhoneAudioOutput(rebufferThresholdNanos: 12_000_000)) {
    self.output = output
  }

  func start(onFailure: @escaping @MainActor () -> Void) {
    generation &+= 1
    isPrepared = false
    prepareTask?.cancel()
    let token = generation
    let pendingCleanup = cleanupTask
    let output = output
    prepareTask = Task { @MainActor [weak self] in
      _ = await pendingCleanup?.value
      guard let self, self.generation == token, !Task.isCancelled else { return }
      do {
        try await output.prepare()
      } catch {
        guard self.generation == token, !Task.isCancelled else { return }
        self.prepareTask = nil
        onFailure()
        return
      }
      guard self.generation == token, !Task.isCancelled else {
        await output.stop()
        return
      }
      self.prepareTask = nil
      self.isPrepared = true
    }
  }

  func offer(_ pcm: Data, afterGap: Bool) async -> Bool {
    guard isPrepared else { return true }
    let token = generation
    let admission = await output.offer(pcm, afterGap: afterGap)
    guard generation == token else { return true }
    guard admission == .accepted else {
      stop()
      return false
    }
    return true
  }

  func discardPending() async -> Bool {
    guard isPrepared else { return true }
    let token = generation
    let admission = await output.discardPending()
    guard generation == token else { return true }
    guard admission == .accepted else {
      stop()
      return false
    }
    return true
  }

  func stop() {
    generation &+= 1
    cleanupGeneration &+= 1
    isPrepared = false
    let pendingPrepare = prepareTask
    prepareTask = nil
    pendingPrepare?.cancel()
    let previousCleanup = cleanupTask
    let cleanupToken = cleanupGeneration
    let output = output
    cleanupTask = Task { @MainActor [weak self] in
      _ = await previousCleanup?.value
      _ = await pendingPrepare?.value
      await output.stop()
      if self?.cleanupGeneration == cleanupToken {
        self?.cleanupTask = nil
      }
    }
  }
}

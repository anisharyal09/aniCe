// SPDX-License-Identifier: GPL-3.0-or-later
// Owns Mac-side screen mirroring lifecycle, VideoToolbox decoding, feedback ACKs, and viewer window coordination.
import AppKit
import Foundation
import Observation
import QuartzCore

@Observable @MainActor final class MacScreenMirroringModel: FeatureHandler {
  private final class Session {
    let streamID: String
    let descriptor: ChannelDescriptor
    var codecGeneration: Int64 = 0
    var lastQueuedSequence: Int64 = 0
    var lastAckedSequence: Int64 = 0
    var lastPresentedSequence: Int64 = 0
    var pendingDecodes: Int = 0
    var lastAudioPTS: Int64?
    var rotation: Int = 0
    var awaitingKeyframe = true
    var requestedKeyframe = false
    var showingVideo = false
    var needsCodecConfig = true
    var maintenanceTotal: Int64

    init(streamID: String, descriptor: ChannelDescriptor, maintenanceTotal: Int64) {
      self.streamID = streamID
      self.descriptor = descriptor
      self.maintenanceTotal = maintenanceTotal
    }
  }

  private let decoder: ScreenMirroringDecoder
  private let windowFactory: () -> ScreenMirroringWindowController?
  private let audioPlayerFactory: () -> any ScreenMirroringAudioPlaying
  private let storage: UserDefaults?
  private static let allowIncomingKey = "screenMirroring.allowIncoming"
  @ObservationIgnored private var windowController: ScreenMirroringWindowController?
  @ObservationIgnored private var audioPlayer: (any ScreenMirroringAudioPlaying)?
  private var channel: (any SecuredChannel)?
  @ObservationIgnored private var session: Session?
  @ObservationIgnored private var pendingInviteID: String?
  @ObservationIgnored private var usedStreamIDs = Set<String>()
  @ObservationIgnored private var outgoing = [ScreenMirroringMessage]()
  @ObservationIgnored private var terminal: ScreenMirroringMessage?
  @ObservationIgnored private var pendingFeedback: ScreenMirroringMessage?
  @ObservationIgnored private var sendTask: Task<Void, Never>?
  @ObservationIgnored private var waitingForCapacity = false
  @ObservationIgnored private var sendGeneration = 0
  @ObservationIgnored private var capacityRevision = 0
  @ObservationIgnored private var sleepObserver: NSObjectProtocol?
  @ObservationIgnored private var latencyActivity: NSObjectProtocol?

  private(set) var state: Int64 = 0
  private(set) var status = "Connect your trusted phone over local network to mirror its screen."
  private(set) var phoneSupported = false
  private(set) var active = false
  private(set) var invitePending = false
  private(set) var videoWidth: Int = 0
  private(set) var audioAvailable: Bool?
  private(set) var audioEnabled = false
  private(set) var audioNotice: String?
  var allowIncomingMirroring: Bool {
    didSet { storage?.set(allowIncomingMirroring, forKey: Self.allowIncomingKey) }
  }

  var onActiveChanged: (Bool) -> Void = { _ in }
  var onLanRequired: () -> Bool = { false }
  var onOpenControlSetup: (DeviceIdentity) -> Void = { _ in }
  var audioConflict: () -> Bool = { false }
  var onAudioEnabledChanged: (Bool) -> Void = { _ in }
  var onMirroringStarted: (String, String) -> Void = { _, _ in }
  var onMirroringEnded: () -> Void = {}

  var peer: DeviceIdentity? { channel?.descriptor.peer }
  var canRequestMirroring: Bool {
    channel != nil &&
      channel?.descriptor.maximumDataBytes == SessionProfile.lanTransfer512.maximumPlaintext &&
      phoneSupported &&
      !active &&
      !invitePending &&
      usedStreamIDs.count < Self.maximumStreamIDs &&
      channel?.maintenance?.active != true
  }

  init(
    decoder: ScreenMirroringDecoder = ScreenMirroringDecoder(),
    windowFactory: @escaping () -> ScreenMirroringWindowController? = { ScreenMirroringWindowController() },
    audioPlayerFactory: @escaping () -> any ScreenMirroringAudioPlaying = { ScreenMirroringAudioPlayer() },
    storage: UserDefaults? = nil
  ) {
    self.decoder = decoder
    self.windowFactory = windowFactory
    self.audioPlayerFactory = audioPlayerFactory
    self.storage = storage
    self.allowIncomingMirroring = storage?.object(forKey: Self.allowIncomingKey) as? Bool ?? true
  }

  func installLifecycle() {
    guard sleepObserver == nil else { return }
    sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor in
          self?.stop(reason: Self.stopSleepOrQuit, message: "Screen mirroring stopped for Mac sleep.")
        }
      }
  }

  func shutdown() {
    if let observer = sleepObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      sleepObserver = nil
    }
    if let activity = latencyActivity {
      ProcessInfo.processInfo.endActivity(activity)
      latencyActivity = nil
    }
    stop(reason: Self.stopSleepOrQuit, message: "Screen mirroring stopped.", notify: true)
  }

  func invalidate() {
    stop(reason: Self.stopUser, message: "Device trust changed.", notify: false)
    channel = nil
    phoneSupported = false
    usedStreamIDs.removeAll()
  }

  func requestMirroring() {
    guard let channel else {
      _ = onLanRequired()
      status = "Connect your trusted phone over local network first."
      return
    }
    guard channel.descriptor.maximumDataBytes == SessionProfile.lanTransfer512.maximumPlaintext else {
      status = "Update aniCe on your phone for screen mirroring support."
      return
    }
    guard phoneSupported else {
      status = "Screen mirroring is not ready on your phone."
      return
    }
    guard canRequestMirroring else { return }
    let streamID = UUID().uuidString.lowercased()
    guard let invite = try? ScreenMirroringMessage.invite(
      streamID: streamID, maxLongEdge: Self.maximumLongEdge, maxFPS: Self.maximumFPS)
    else { return }
    usedStreamIDs.insert(streamID)
    pendingInviteID = streamID
    invitePending = true
    status = "Approve screen mirroring on your phone…"
    enqueueControl(invite)
  }

  func cancelInvite() {
    guard pendingInviteID != nil else { return }
    stop(message: "Screen mirroring request cancelled.")
  }

  func toggleAudio() {
    reflectMaintenance()
    guard let session, audioAvailable == true else { return }
    if audioEnabled {
      stopAudioPlayback()
      audioNotice = nil
      updateAudioControls()
    } else {
      enableAudioPlayback(for: session)
    }
  }

  private func enableAudioPlayback(for session: Session) {
    guard !audioConflict() else {
      audioNotice = "Stop the other audio session to hear the mirrored phone."
      updateAudioControls()
      return
    }
    let player = audioPlayer ?? audioPlayerFactory()
    audioPlayer = player
    session.lastAudioPTS = nil
    audioEnabled = true
    audioNotice = nil
    onAudioEnabledChanged(true)
    updateAudioControls()
    player.start { [weak self, weak player] in
      guard let self, let player, self.audioPlayer === player else { return }
      self.stopAudioPlayback()
      self.audioNotice = "This Mac could not open the audio output."
      self.updateAudioControls()
    }
  }

  private func stopAudioPlayback(releasePlayer: Bool = false) {
    audioPlayer?.stop()
    if releasePlayer {
      audioPlayer = nil
    }
    if audioEnabled {
      audioEnabled = false
      onAudioEnabledChanged(false)
    }
  }

  private func updateAudioControls() {
    windowController?.updateAudio(available: audioAvailable, enabled: audioEnabled, notice: audioNotice)
  }

  func stop(
    reason: Int64 = stopUser,
    message: String = "Screen mirroring stopped.",
    notify: Bool = true
  ) {
    let streamID = session?.streamID ?? pendingInviteID
    let wasActive = active
    session = nil
    stopAudioPlayback(releasePlayer: true)
    audioAvailable = nil
    audioNotice = nil
    pendingInviteID = nil
    invitePending = false
    active = false
    state = 0
    videoWidth = 0
    status = message
    outgoing.removeAll()
    pendingFeedback = nil
    terminal = nil
    sendGeneration += 1
    sendTask?.cancel()
    sendTask = nil

    if wasActive {
      if let activity = latencyActivity {
        ProcessInfo.processInfo.endActivity(activity)
        latencyActivity = nil
      }
      decoder.reset()
      windowController?.dismiss()
      windowController = nil
      onActiveChanged(false)
      onMirroringEnded()
    }
    if notify, let streamID, channel != nil,
      let stopMsg = try? ScreenMirroringMessage.stop(streamID: streamID, reason: reason) {
      terminal = stopMsg
      pump()
    }
  }

  func available(_ channel: any SecuredChannel) {
    guard channel.descriptor.transport == "lan", channel.descriptor.peer.platform == "android" else { return }
    guard !matches(channel.descriptor) else { return }
    if let old = self.channel { retired(old.descriptor) }
    self.channel = channel
    sendGeneration += 1
    phoneSupported = false
    pendingInviteID = nil
    invitePending = false
    waitingForCapacity = false
    state = 0
    let supported = channel.descriptor.maximumDataBytes == SessionProfile.lanTransfer512.maximumPlaintext
    status = supported
      ? "Waiting for phone screen mirroring capability…"
      : "Update aniCe on your phone for screen mirroring support."
    if supported, let cap = try? ScreenMirroringMessage.capability(
      maxLongEdge: Self.maximumLongEdge,
      maxFPS: Self.maximumFPS,
      maxFrameBytes: Int64(ScreenMirroringMessage.maximumFrameRecordBytes),
      enabled: true) {
      enqueueControl(cap)
      enqueueControl(.audioCapability(enabled: true))
    }
  }

  func retired(_ descriptor: ChannelDescriptor) {
    guard matches(descriptor) else { return }
    stop(reason: Self.stopDisconnected, message: "Local network ended. Reconnect to mirror again.", notify: false)
    channel = nil
    phoneSupported = false
    usedStreamIDs.removeAll()
    waitingForCapacity = false
  }

  func capacityAvailable(_ descriptor: ChannelDescriptor) {
    guard matches(descriptor) else { return }
    capacityRevision += 1
    waitingForCapacity = false
    reflectMaintenance()
    pump()
  }

  func handle(_ bytes: Data, on descriptor: ChannelDescriptor) async -> DataHandling {
    guard matches(descriptor), descriptor.maximumDataBytes == SessionProfile.lanTransfer512.maximumPlaintext,
      ScreenMirroringMessage.hasEnvelopePrefix(bytes) else { return .unrecognized }
    let message: ScreenMirroringMessage
    do {
      guard let decoded = try ScreenMirroringMessage.decode(bytes) else { return .unrecognized }
      message = decoded
    } catch {
      stop(reason: Self.stopProtocolError, message: "Invalid screen mirroring message.", notify: true)
      return .discarded
    }

    switch message.kind {
    case ScreenMirroringMessage.kindCapability:
      let enabled = message.flag(3)
      phoneSupported = enabled
      if !enabled {
        if active || invitePending {
          stop(reason: Self.stopUser, message: "Screen mirroring was disabled on your phone.", notify: false)
        } else {
          pendingInviteID = nil
          invitePending = false
          status = "Screen mirroring is disabled on your phone."
        }
      } else if !active && !invitePending {
        status = "Ready to mirror your phone’s screen."
      }
      return .handled

    case ScreenMirroringMessage.kindStart:
      let streamID = message.text(0)
      let result = admitStart(message, on: descriptor)
      if let response = try? ScreenMirroringMessage.startResult(streamID: streamID, result: result) {
        enqueueControl(response)
      }
      return .handled

    case ScreenMirroringMessage.kindCodecConfig:
      guard let session, message.text(0) == session.streamID else { return .discarded }
      reflectMaintenance()
      guard channel?.maintenance?.active != true else { return .discarded }
      let generation = message.number(1)
      guard generation > session.codecGeneration else { return .discarded }
      let width = Int(message.number(2))
      let height = Int(message.number(3))
      let rotation = Int(message.number(4))
      guard max(width, height) <= Self.maximumLongEdge else {
        stop(reason: Self.stopProtocolError, message: "The phone sent an unsupported video size.")
        return .discarded
      }
      session.codecGeneration = generation
      session.lastQueuedSequence = 0
      session.lastAckedSequence = 0
      session.lastPresentedSequence = 0
      session.pendingDecodes = 0
      session.lastAudioPTS = nil
      session.awaitingKeyframe = true
      session.requestedKeyframe = false
      session.needsCodecConfig = false
      session.showingVideo = false
      session.rotation = rotation
      pendingFeedback = nil
      if let player = audioPlayer, await !player.discardPending(), self.audioPlayer === player {
        stopAudioPlayback()
        audioNotice = "Mac audio output stopped. Turn on audio to retry."
        updateAudioControls()
      }
      guard self.session === session, session.codecGeneration == generation else { return .discarded }
      windowController?.waitForVideo()
      do {
        try await decoder.configure(width: width, height: height, sps: message.bytes(5), pps: message.bytes(6))
      } catch {
        if self.session === session, session.codecGeneration == generation {
          stop(reason: Self.stopDecoderFailure, message: "The Mac could not initialize the H.264 decoder.")
        }
        return .discarded
      }
      reflectMaintenance()
      guard self.session === session, session.codecGeneration == generation, !session.needsCodecConfig else { return .discarded }
      videoWidth = width
      windowController?.updateVideoGeometry(width: width, height: height, rotation: rotation)
      return .handled

    case ScreenMirroringMessage.kindFrame:
      return await receiveFrame(message)

    case ScreenMirroringMessage.kindAudioState:
      guard let session, message.text(0) == session.streamID, audioAvailable != false else { return .discarded }
      let available = message.flag(1)
      audioAvailable = available
      if available {
        if !audioEnabled {
          enableAudioPlayback(for: session)
        } else {
          updateAudioControls()
        }
      } else {
        stopAudioPlayback()
        audioNotice = "Phone audio is unavailable. Video sharing continues."
        updateAudioControls()
      }
      return .handled

    case ScreenMirroringMessage.kindAudioPacket:
      return await receiveAudioPacket(message)

    case ScreenMirroringMessage.kindStop:
      let streamID = message.text(0)
      if pendingInviteID == streamID {
        let detail = switch message.number(1) {
        case 2: "Your phone is busy. Stop Phone Audio or the current sharing session and try again."
        case 3: "Your phone could not start screen capture."
        default: "Screen mirroring request ended on your phone."
        }
        stop(message: detail, notify: false)
        return .handled
      }
      if let session, session.streamID == streamID {
        let reason = message.number(1)
        let detail = switch reason {
        case 3: "Screen capture stopped on your phone."
        case 5: "Screen capture did not start in time."
        default: "Screen mirroring ended on your phone."
        }
        stop(reason: reason, message: detail, notify: false)
        return .handled
      }
      return .discarded

    default:
      return .discarded
    }
  }

  private func admitStart(_ message: ScreenMirroringMessage, on descriptor: ChannelDescriptor) -> Int64 {
    let streamID = message.text(0)
    guard phoneSupported else { return 1 }
    guard channel?.maintenance?.active != true else { return 4 }
    if let session { return session.streamID == streamID ? 0 : 2 }
    let invited = pendingInviteID == streamID
    if !invited && !allowIncomingMirroring {
      status = "Blocked mirroring request from \(descriptor.peer.displayName) (incoming mirroring is off)."
      return 5
    }
    guard invited || (pendingInviteID == nil && usedStreamIDs.count < Self.maximumStreamIDs &&
      !usedStreamIDs.contains(streamID)) else { return 2 }
    guard max(message.number(2), message.number(3)) <= Self.maximumLongEdge,
      message.number(5) <= Self.maximumFPS else { return 3 }
    pendingInviteID = nil
    invitePending = false
    usedStreamIDs.insert(streamID)
    let viewer = windowFactory()
    if let viewer, !viewer.isAvailable {
      status = "The Mac could not open the Metal viewer."
      return 6
    }
    viewer?.onWindowClosed = { [weak self] in
      self?.stop(reason: Self.stopWindowClosed, message: "Screen mirroring window closed.")
    }
    viewer?.onOpenControlSetup = { [weak self] peer in self?.onOpenControlSetup(peer) }
    viewer?.onToggleAudio = { [weak self] in self?.toggleAudio() }
    windowController = viewer
    if latencyActivity == nil {
      latencyActivity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .latencyCritical],
        reason: "aniCe screen mirroring")
    }
    session = Session(streamID: streamID, descriptor: descriptor,
      maintenanceTotal: channel?.maintenance?.elapsedMillis ?? 0)
    active = true
    onActiveChanged(true)
    onMirroringStarted(descriptor.peer.displayName, streamID)
    reflectMaintenance()
    viewer?.present(peer: descriptor.peer)
    return 0
  }

  private func receiveAudioPacket(_ message: ScreenMirroringMessage) async -> DataHandling {
    reflectMaintenance()
    let ptsUs = message.number(2)
    guard let session, session.streamID == message.text(0), !session.needsCodecConfig,
      session.codecGeneration == message.number(1),
      audioAvailable == true, audioEnabled, let player = audioPlayer, player.isPrepared,
      session.lastAudioPTS.map({ ptsUs > $0 }) != false else {
      return .discarded
    }
    let afterGap = session.lastAudioPTS.map { ptsUs - $0 > 20_000 } ?? false
    session.lastAudioPTS = ptsUs
    let accepted = await player.offer(message.bytes(3), afterGap: afterGap)
    guard self.session === session, self.audioPlayer === player else { return .discarded }
    guard accepted else {
      stopAudioPlayback()
      audioNotice = "Mac audio output stopped. Turn on audio to retry."
      updateAudioControls()
      return .discarded
    }
    return .handled
  }

  private func receiveFrame(_ message: ScreenMirroringMessage) async -> DataHandling {
    reflectMaintenance()
    guard let session, message.text(0) == session.streamID,
      !session.needsCodecConfig,
      message.number(1) == session.codecGeneration, message.number(2) > session.lastQueuedSequence
    else { return .discarded }
    let generation = message.number(1)
    let sequence = message.number(2)
    let flags = message.number(4)
    let keyframe = flags & ScreenMirroringMessage.frameFlagKeyframe != 0
    let discontinuity = flags & ScreenMirroringMessage.frameFlagDiscontinuity != 0
    let sequential = session.lastQueuedSequence == sequence - 1
    if !keyframe && (session.awaitingKeyframe || discontinuity || !sequential) {
      session.lastQueuedSequence = sequence
      acknowledgeDroppedFrame(session, sequence: sequence, retryIDR: false)
      return .discarded
    }
    session.lastQueuedSequence = sequence
    session.awaitingKeyframe = false
    session.requestedKeyframe = false
    let ptsUs = message.number(3)
    let payload = message.bytes(5)
    let streamID = session.streamID
    let shouldAwait = !session.showingVideo || session.pendingDecodes >= 3
    session.pendingDecodes += 1
    if shouldAwait {
      let delivered: Bool = await withCheckedContinuation { continuation in
        decoder.enqueueDecode(ptsUs: ptsUs, payload: payload) { [weak self] image in
          // Deliver every frame through the same FIFO Main queue hop to guarantee strict presentation order.
          DispatchQueue.main.async {
            MainActor.assumeIsolated {
              guard let self, let currentSession = self.session,
                currentSession.streamID == streamID, currentSession.codecGeneration == generation else {
                continuation.resume(returning: false)
                return
              }
              currentSession.pendingDecodes = max(0, currentSession.pendingDecodes - 1)
              let ok = self.completeDecodedFrame(
                session: currentSession,
                generation: generation,
                sequence: sequence,
                keyframe: keyframe,
                image: image)
              continuation.resume(returning: ok)
            }
          }
        }
      }
      return delivered ? .handled : .discarded
    }
    decoder.enqueueDecode(ptsUs: ptsUs, payload: payload) { [weak self] image in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, let currentSession = self.session,
            currentSession.streamID == streamID, currentSession.codecGeneration == generation else { return }
          currentSession.pendingDecodes = max(0, currentSession.pendingDecodes - 1)
          _ = self.completeDecodedFrame(
            session: currentSession,
            generation: generation,
            sequence: sequence,
            keyframe: keyframe,
            image: image)
        }
      }
    }
    return .handled
  }

  @discardableResult
  private func completeDecodedFrame(
    session: Session,
    generation: Int64,
    sequence: Int64,
    keyframe: Bool,
    image: ScreenMirroringDecodedImage?
  ) -> Bool {
    reflectMaintenance()
    guard self.session === session, session.codecGeneration == generation, !session.needsCodecConfig else { return false }
    guard sequence > session.lastPresentedSequence else { return false }
    // If an earlier queued frame failed decode, drop dependent P-frames until a fresh IDR arrives.
    if !keyframe && session.awaitingKeyframe {
      acknowledgeDroppedFrame(session, sequence: sequence, retryIDR: false)
      return false
    }
    guard let image else {
      acknowledgeDroppedFrame(session, sequence: sequence, retryIDR: keyframe)
      return false
    }
    session.awaitingKeyframe = false
    session.requestedKeyframe = false
    session.lastPresentedSequence = sequence
    let previousAcked = session.lastAckedSequence
    session.lastAckedSequence = max(previousAcked, sequence)
    windowController?.display(pixelBuffer: image.pixelBuffer, rotation: session.rotation)
    if !session.showingVideo {
      session.showingVideo = true
      reflectMaintenance()
    }
    if sequence > previousAcked {
      sendFeedback(session, flags: 0)
    }
    return true
  }

  private func acknowledgeDroppedFrame(_ session: Session, sequence: Int64, retryIDR: Bool) {
    let requestIDR = !session.requestedKeyframe || retryIDR
    session.lastQueuedSequence = max(session.lastQueuedSequence, sequence)
    session.lastPresentedSequence = max(session.lastPresentedSequence, sequence)
    session.lastAckedSequence = max(session.lastAckedSequence, sequence)
    session.awaitingKeyframe = true
    session.requestedKeyframe = true
    sendFeedback(session, flags: requestIDR ? ScreenMirroringMessage.feedbackFlagRequestIDR : 0)
  }

  private func sendFeedback(_ session: Session, flags: Int64) {
    guard let message = try? ScreenMirroringMessage.feedback(
      streamID: session.streamID, generation: session.codecGeneration,
      ackSequence: session.lastAckedSequence, flags: flags) else { return }
    retainFeedback(message)
    pump()
  }

  private func retainFeedback(_ message: ScreenMirroringMessage) {
    guard let session, !session.needsCodecConfig, session.streamID == message.text(0),
      session.codecGeneration == message.number(1) else { return }
    if let queued = pendingFeedback {
      let flags = session.awaitingKeyframe ? message.number(3) | queued.number(3) : 0
      pendingFeedback = try? ScreenMirroringMessage.feedback(
        streamID: session.streamID, generation: session.codecGeneration,
        ackSequence: max(message.number(2), queued.number(2)), flags: flags)
    } else {
      pendingFeedback = message
    }
  }

  private func reflectMaintenance() {
    guard let session else { return }
    let maintenance = channel?.maintenance
    let renewing = maintenance?.active == true
    let total = maintenance?.elapsedMillis ?? 0
    if renewing || total > session.maintenanceTotal {
      if !session.needsCodecConfig {
        session.lastAudioPTS = nil
        session.lastQueuedSequence = 0
        session.lastAckedSequence = 0
        session.lastPresentedSequence = 0
        session.pendingDecodes = 0
        if let player = audioPlayer {
          Task { @MainActor [weak self, weak player] in
            guard let self, let player, self.audioPlayer === player else { return }
            if await !player.discardPending(), self.audioPlayer === player {
              self.stopAudioPlayback()
              self.audioNotice = "Mac audio output stopped. Turn on audio to retry."
              self.updateAudioControls()
            }
          }
        }
        windowController?.waitForVideo()
      }
      session.maintenanceTotal = total
      session.needsCodecConfig = true
      session.showingVideo = false
      pendingFeedback = nil
    }
    let next: Int64 = renewing ? 4 : session.showingVideo ? 2 : 1
    guard next != state else { return }
    state = next
    switch next {
    case 4: status = "Renewing secure LAN…"
    case 2: status = "Mirroring \(session.descriptor.peer.displayName)."
    default: status = "Preparing to mirror \(session.descriptor.peer.displayName)…"
    }
  }

  private func enqueueControl(_ message: ScreenMirroringMessage) {
    if message.kind == ScreenMirroringMessage.kindStartResult {
      outgoing.removeAll { $0.kind == message.kind && $0.text(0) == message.text(0) }
    }
    if outgoing.count == 8 {
      guard message.kind != ScreenMirroringMessage.kindStartResult ||
        session?.streamID == message.text(0) else { return }
      outgoing.removeLast()
    }
    outgoing.append(message)
    pump()
  }

  private func pump() {
    guard sendTask == nil, !waitingForCapacity, let activeChannel = channel,
      activeChannel.maintenance?.active != true,
      !outgoing.isEmpty || terminal != nil || pendingFeedback != nil else { return }
    let token = sendGeneration
    sendTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if self.sendGeneration == token {
          self.sendTask = nil
          self.pump()
        }
      }
      while self.sendGeneration == token, !Task.isCancelled, activeChannel.maintenance?.active != true {
        let next: ScreenMirroringMessage?
        let isTerminal = self.terminal != nil
        if let term = self.terminal {
          self.terminal = nil
          next = term
        } else if !self.outgoing.isEmpty {
          next = self.outgoing.removeFirst()
        } else {
          next = self.pendingFeedback
          self.pendingFeedback = nil
        }
        guard let next else { break }
        let revision = self.capacityRevision
        do {
          let encoded = try next.encode()
          try await activeChannel.sendData(encoded)
        } catch is SessionBackpressure {
          guard self.sendGeneration == token else { return }
          self.waitingForCapacity = self.capacityRevision == revision
          if isTerminal {
            self.terminal = next
          } else if next.kind == ScreenMirroringMessage.kindFeedback {
            self.retainFeedback(next)
          } else {
            if self.outgoing.count == 8 { self.outgoing.removeLast() }
            self.outgoing.insert(next, at: 0)
          }
          break
        } catch {
          if self.sendGeneration == token, !isTerminal, self.session != nil {
            self.stop(reason: Self.stopDisconnected, message: "Screen mirroring send failed.", notify: false)
          }
          break
        }
      }
    }
  }

  private func matches(_ descriptor: ChannelDescriptor) -> Bool {
    guard let current = channel?.descriptor else { return false }
    return current == descriptor && current.peer.publicKey == descriptor.peer.publicKey &&
      current.peer.algorithm == descriptor.peer.algorithm && current.peer.platform == descriptor.peer.platform &&
      current.peer.identitySchemaVersion == descriptor.peer.identitySchemaVersion
  }

  private static let maximumLongEdge: Int64 = 1600
  private static let maximumFPS: Int64 = 60
  private static let maximumStreamIDs = 256
  static let stopUser: Int64 = 0
  static let stopDisconnected: Int64 = 1
  static let stopDecoderFailure: Int64 = 4
  static let stopWindowClosed: Int64 = 6
  static let stopSleepOrQuit: Int64 = 7
  static let stopProtocolError: Int64 = 8
}

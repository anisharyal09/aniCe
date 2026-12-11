// SPDX-License-Identifier: GPL-3.0-or-later
// Owns Mac-side screen mirroring lifecycle, VideoToolbox decoding, feedback ACKs, and viewer window coordination.
import AppKit
import Foundation
import Observation

@Observable @MainActor final class MacScreenMirroringModel: FeatureHandler {
  private final class Session {
    let streamID: String
    let descriptor: ChannelDescriptor
    let startedAt: Int64
    var codecGeneration: Int64 = 0
    var lastAckedSequence: Int64 = 0
    var width: Int = 0
    var height: Int = 0
    var rotation: Int = 0
    var maintenanceActive = false

    init(streamID: String, descriptor: ChannelDescriptor, startedAt: Int64) {
      self.streamID = streamID
      self.descriptor = descriptor
      self.startedAt = startedAt
    }
  }

  private let decoder: ScreenMirroringDecoder
  private let now: () -> Int64
  private let windowFactory: () -> ScreenMirroringWindowController?
  @ObservationIgnored private var windowController: ScreenMirroringWindowController?
  @ObservationIgnored private var channel: (any SecuredChannel)?
  @ObservationIgnored private var session: Session?
  @ObservationIgnored private var pendingInviteID: String?
  @ObservationIgnored private var outgoing = [ScreenMirroringMessage]()
  @ObservationIgnored private var terminal: ScreenMirroringMessage?
  @ObservationIgnored private var sendTask: Task<Void, Never>?
  @ObservationIgnored private var waitingForCapacity = false
  @ObservationIgnored private var channelGeneration = 0
  @ObservationIgnored private var sleepObserver: NSObjectProtocol?

  private(set) var state: Int64 = 0
  private(set) var status = "Connect your trusted phone over local network to mirror its screen."
  private(set) var phoneSupported = false
  private(set) var active = false
  private(set) var invitePending = false
  private(set) var videoWidth: Int = 0
  private(set) var videoHeight: Int = 0
  private(set) var decodedFrames: Int64 = 0

  var onActiveChanged: (Bool) -> Void = { _ in }
  var onLanRequired: () -> Bool = { false }

  var peer: DeviceIdentity? { channel?.descriptor.peer }
  var canRequestMirroring: Bool {
    channel != nil &&
      (channel?.descriptor.maximumDataBytes ?? 0) >= ScreenMirroringMessage.maximumFrameRecordBytes &&
      phoneSupported &&
      !active &&
      !invitePending &&
      channel?.maintenance?.active != true
  }

  init(
    decoder: ScreenMirroringDecoder = ScreenMirroringDecoder(),
    now: @escaping () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1000) },
    windowFactory: @escaping () -> ScreenMirroringWindowController? = { ScreenMirroringWindowController() }
  ) {
    self.decoder = decoder
    self.now = now
    self.windowFactory = windowFactory
    wireDecoderCallbacks()
  }

  private func wireDecoderCallbacks() {
    decoder.onFrame = { [weak self] frame in
      guard let self else { return }
      Task { @MainActor in
        self.handleDecodedFrame(frame)
      }
    }
    decoder.onNeedsIDR = { [weak self] generation in
      guard let self else { return }
      Task { @MainActor in
        self.sendFeedback(generation: generation, flags: ScreenMirroringMessage.feedbackFlagRequestIDR)
      }
    }
    decoder.onError = { [weak self] generation, message in
      guard let self else { return }
      Task { @MainActor in
        guard self.session?.codecGeneration == generation else { return }
        self.stop(reason: Self.stopDecoderFailure, message: message, notify: true)
      }
    }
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
    stop(reason: Self.stopSleepOrQuit, message: "Screen mirroring stopped.", notify: true)
    decoder.flushAndClose()
  }

  func invalidate() {
    stop(reason: Self.stopUser, message: "Device trust changed.", notify: false)
    channel = nil
    phoneSupported = false
    pendingInviteID = nil
    invitePending = false
  }

  func requestMirroring(maxLongEdge: Int64 = 1600, maxFPS: Int64 = 60) {
    guard let channel else {
      _ = onLanRequired()
      status = "Connect your trusted phone over local network first."
      return
    }
    guard channel.descriptor.maximumDataBytes >= ScreenMirroringMessage.maximumFrameRecordBytes else {
      status = "Update aniCe on your phone for screen mirroring support."
      return
    }
    guard phoneSupported else {
      status = "Screen mirroring is not ready on your phone."
      return
    }
    guard !active, !invitePending else { return }
    let streamID = UUID().uuidString.lowercased()
    pendingInviteID = streamID
    invitePending = true
    status = "Approve screen mirroring on your phone…"
    if let invite = try? ScreenMirroringMessage.invite(
      streamID: streamID,
      maxLongEdge: maxLongEdge,
      maxFPS: maxFPS) {
      enqueueControl(invite)
    }
  }

  func cancelInvite() {
    guard let streamID = pendingInviteID else { return }
    pendingInviteID = nil
    invitePending = false
    status = "Screen mirroring request cancelled."
    if let stopMsg = try? ScreenMirroringMessage.stop(streamID: streamID, reason: Self.stopUser) {
      enqueueControl(stopMsg)
    }
  }

  func stop(
    reason: Int64 = stopUser,
    message: String = "Screen mirroring stopped.",
    notify: Bool = true
  ) {
    let existing = session
    let wasActive = active
    session = nil
    pendingInviteID = nil
    invitePending = false
    active = false
    state = 0
    videoWidth = 0
    videoHeight = 0
    status = message
    outgoing.removeAll()
    terminal = nil
    sendTask?.cancel()
    sendTask = nil
    decoder.reset()
    windowController?.dismiss()

    if wasActive {
      onActiveChanged(false)
    }
    if notify, let existing, matches(existing.descriptor),
      let stopMsg = try? ScreenMirroringMessage.stop(streamID: existing.streamID, reason: reason) {
      terminal = stopMsg
      pump()
    }
  }

  func available(_ channel: any SecuredChannel) {
    guard channel.descriptor.transport == "lan", channel.descriptor.peer.platform == "android" else { return }
    guard !matches(channel.descriptor) else { return }
    if let old = self.channel { retired(old.descriptor) }
    self.channel = channel
    channelGeneration += 1
    phoneSupported = false
    pendingInviteID = nil
    invitePending = false
    waitingForCapacity = false
    decodedFrames = 0
    state = 0
    let supported = channel.descriptor.maximumDataBytes >= ScreenMirroringMessage.maximumFrameRecordBytes
    status = supported
      ? "Waiting for phone screen mirroring capability…"
      : "Update aniCe on your phone for screen mirroring support."
    if supported, let cap = try? ScreenMirroringMessage.capability(
      maxLongEdge: 1600,
      maxFPS: 60,
      maxFrameBytes: Int64(ScreenMirroringMessage.maximumFrameRecordBytes),
      enabled: true) {
      enqueueControl(cap)
    }
  }

  func retired(_ descriptor: ChannelDescriptor) {
    guard matches(descriptor) else { return }
    stop(reason: Self.stopDisconnected, message: "Local network ended. Reconnect to mirror again.", notify: false)
    channel = nil
    phoneSupported = false
    waitingForCapacity = false
  }

  func capacityAvailable(_ descriptor: ChannelDescriptor) {
    guard matches(descriptor) else { return }
    waitingForCapacity = false
    reflectMaintenance()
    pump()
  }

  func handle(_ bytes: Data, on descriptor: ChannelDescriptor) async -> DataHandling {
    guard matches(descriptor) else { return .unrecognized }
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
        if active {
          stop(reason: Self.stopUser, message: "Screen mirroring was disabled on your phone.", notify: false)
        } else {
          pendingInviteID = nil
          invitePending = false
          status = "Screen mirroring is disabled on your phone."
        }
      } else if !active {
        status = "Ready to mirror your phone’s screen."
      }
      return .handled

    case ScreenMirroringMessage.kindStart:
      let streamID = message.text(0)
      if active && session?.streamID != streamID {
        if let busy = try? ScreenMirroringMessage.startResult(streamID: streamID, result: 2) {
          enqueueControl(busy)
        }
        return .handled
      }
      if session?.streamID == streamID {
        if let ready = try? ScreenMirroringMessage.startResult(streamID: streamID, result: 0) {
          enqueueControl(ready)
        }
        return .handled
      }
      pendingInviteID = nil
      invitePending = false
      let newSession = Session(streamID: streamID, descriptor: descriptor, startedAt: now())
      newSession.width = Int(message.number(2))
      newSession.height = Int(message.number(3))
      newSession.rotation = Int(message.number(4))
      session = newSession
      active = true
      state = 2
      decodedFrames = 0
      videoWidth = newSession.width
      videoHeight = newSession.height
      status = "Mirroring \(descriptor.peer.deviceName)."
      onActiveChanged(true)
      presentViewer(peerName: descriptor.peer.deviceName, width: newSession.width, height: newSession.height, rotation: newSession.rotation)
      if let ready = try? ScreenMirroringMessage.startResult(streamID: streamID, result: 0) {
        enqueueControl(ready)
      }
      return .handled

    case ScreenMirroringMessage.kindCodecConfig:
      guard let session, message.text(0) == session.streamID else { return .discarded }
      let generation = message.number(1)
      guard generation >= session.codecGeneration else { return .discarded }
      let width = Int(message.number(2))
      let height = Int(message.number(3))
      let rotation = Int(message.number(4))
      let sps = message.bytes(5)
      let pps = message.bytes(6)
      session.codecGeneration = generation
      session.lastAckedSequence = 0
      session.width = width
      session.height = height
      session.rotation = rotation
      videoWidth = width
      videoHeight = height
      windowController?.updateVideoGeometry(width: width, height: height, rotation: rotation)
      decoder.configure(
        generation: generation,
        width: width,
        height: height,
        rotation: rotation,
        sps: sps,
        pps: pps)
      return .handled

    case ScreenMirroringMessage.kindFrame:
      guard let session, message.text(0) == session.streamID else { return .discarded }
      let generation = message.number(1)
      guard generation == session.codecGeneration else { return .discarded }
      let sequence = message.number(2)
      let ptsUs = message.number(3)
      let flags = message.number(4)
      let payload = message.bytes(5)
      decoder.decodeFrame(
        generation: generation,
        sequence: sequence,
        ptsUs: ptsUs,
        flags: flags,
        payload: payload)
      return .handled

    case ScreenMirroringMessage.kindStop:
      let streamID = message.text(0)
      if pendingInviteID == streamID {
        pendingInviteID = nil
        invitePending = false
        status = "Screen mirroring request was declined on your phone."
        return .handled
      }
      if let session, session.streamID == streamID {
        stop(reason: message.number(1), message: "Screen mirroring ended on your phone.", notify: false)
        return .handled
      }
      return .discarded

    default:
      return .discarded
    }
  }

  private func handleDecodedFrame(_ frame: ScreenMirroringDecodedFrame) {
    guard let session, frame.generation == session.codecGeneration else { return }
    decodedFrames += 1
    windowController?.display(pixelBuffer: frame.pixelBuffer, rotation: frame.rotation)
    if frame.sequence > session.lastAckedSequence {
      session.lastAckedSequence = frame.sequence
      sendFeedback(generation: frame.generation, flags: 0)
    }
  }

  private func sendFeedback(generation: Int64, flags: Int64) {
    guard let session, generation == session.codecGeneration else { return }
    if let fb = try? ScreenMirroringMessage.feedback(
      streamID: session.streamID,
      generation: generation,
      ackSequence: session.lastAckedSequence,
      flags: flags) {
      enqueueControl(fb)
    }
  }

  private func presentViewer(peerName: String, width: Int, height: Int, rotation: Int) {
    if windowController == nil {
      let controller = windowFactory()
      controller?.onWindowClosed = { [weak self] in
        self?.stop(reason: Self.stopWindowClosed, message: "Screen mirroring window closed.", notify: true)
      }
      windowController = controller
    }
    windowController?.updateVideoGeometry(width: width, height: height, rotation: rotation)
    windowController?.present(peerName: peerName)
  }

  private func reflectMaintenance() {
    guard let session else { return }
    let maintenanceActive = channel?.maintenance?.active == true
    guard maintenanceActive != session.maintenanceActive else { return }
    session.maintenanceActive = maintenanceActive
    if maintenanceActive {
      state = 4
      status = "Renewing secure LAN…"
    } else {
      state = 2
      status = "Mirroring \(session.descriptor.peer.deviceName)."
    }
  }

  private func enqueueControl(_ message: ScreenMirroringMessage) {
    outgoing.append(message)
    pump()
  }

  private func pump() {
    guard sendTask == nil, !waitingForCapacity, let activeChannel = channel else { return }
    guard !outgoing.isEmpty || terminal != nil else { return }
    let gen = channelGeneration
    sendTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        self.sendTask = nil
        if !self.waitingForCapacity, self.channel === activeChannel,
          self.channelGeneration == gen, (!self.outgoing.isEmpty || self.terminal != nil) {
          self.pump()
        }
      }
      while self.channel === activeChannel, self.channelGeneration == gen {
        let next: ScreenMirroringMessage?
        if !self.outgoing.isEmpty {
          next = self.outgoing.removeFirst()
        } else if let term = self.terminal {
          self.terminal = nil
          next = term
        } else {
          next = nil
        }
        guard let next else { break }
        do {
          let encoded = try next.encode()
          try await activeChannel.sendData(encoded)
        } catch is SessionBackpressure {
          self.outgoing.insert(next, at: 0)
          self.waitingForCapacity = true
          break
        } catch {
          if self.channel === activeChannel, self.session != nil {
            self.stop(reason: Self.stopDisconnected, message: "Screen mirroring send failed.", notify: false)
          }
          break
        }
      }
    }
  }

  private func matches(_ descriptor: ChannelDescriptor) -> Bool {
    channel?.descriptor == descriptor
  }

  static let stopUser: Int64 = 0
  static let stopDisconnected: Int64 = 1
  static let stopBusy: Int64 = 2
  static let stopEncoderFailure: Int64 = 3
  static let stopDecoderFailure: Int64 = 4
  static let stopTimeout: Int64 = 5
  static let stopWindowClosed: Int64 = 6
  static let stopSleepOrQuit: Int64 = 7
  static let stopProtocolError: Int64 = 8
}

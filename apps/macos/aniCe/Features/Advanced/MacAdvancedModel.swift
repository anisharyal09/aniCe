// SPDX-License-Identifier: GPL-3.0-or-later
// Coordinates optional ADB toolchain downloads, USB/Wireless ADB devices, and GUI scrcpy sessions.
import AppKit
import Foundation
import Observation

@Observable @MainActor final class MacAdvancedModel: FeatureHandler {
  enum ToolchainState: Equatable {
    case idle
    case checking
    case notInstalled
    case downloading(progress: Double, status: String)
    case ready(AdbToolchainInstallation)
    case failed(String)
  }

  private let toolchainManager: AdbToolchainManager
  private let deviceController: AdbDeviceController
  private let launcher: ScrcpyLauncher
  private let storage: UserDefaults
  private let wirelessBrowser: AdbWirelessDiscoveryBrowser
  private let deviceTracker: AdbDeviceTracker

  private(set) var toolchainState: ToolchainState = .idle
  private(set) var latestRelease: ScrcpyReleaseInfo?
  private(set) var checkingUpdate = false
  private(set) var updateCheckNote: String?
  private(set) var updateCheckFailed = false

  private(set) var devices: [AdbDevice] = []
  private(set) var refreshingDevices = false
  private(set) var deviceError: String?
  private(set) var actionMessage: String?
  private(set) var busySerial: String?

  private(set) var runningSerials: Set<String> = []
  private(set) var launchError: String?

  private(set) var discoveredEndpoints: [AdbDiscoveredEndpoint] = []
  private(set) var wirelessBusy = false
  private(set) var wirelessMessage: String?
  private(set) var wirelessError: String?

  var options: ScrcpyOptions {
    didSet { options.save(to: storage) }
  }
  private static let allowRemoteKey = "advanced.allowRemoteScrcpy"
  var allowRemoteScrcpy: Bool {
    didSet {
      storage.set(allowRemoteScrcpy, forKey: Self.allowRemoteKey)
      broadcastRemoteStatusIfSubscribed()
    }
  }
  var onScrcpyStarted: (String, String, Bool) -> Void = { _, _, _ in }
  var onScrcpyEnded: (String) -> Void = { _ in }

  @ObservationIgnored private var isVisible = false
  @ObservationIgnored private var isMirroringVisible = false
  @ObservationIgnored private var downloadTask: Task<Void, Never>?
  @ObservationIgnored private var downloadGeneration: UInt64 = 0
  @ObservationIgnored private var toolchainCheckTask: Task<Void, Never>?
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var remoteBroadcastTask: Task<Void, Never>?
  @ObservationIgnored private var sleepObserver: NSObjectProtocol?
  @ObservationIgnored private var activeObserver: NSObjectProtocol?
  @ObservationIgnored private var friendlyNamesBySerial: [String: String] = [:]
  @ObservationIgnored private var pendingNameLookups: Set<String> = []
  @ObservationIgnored private var launchedModelsBySerial: [String: String] = [:]
  @ObservationIgnored private var remoteLinks: [String: any SecuredChannel] = [:]
  @ObservationIgnored private var remoteModelsByTransport: [String: String] = [:]
  @ObservationIgnored private var remoteModelsByPeer: [String: String] = [:]

  init(
    toolchainManager: AdbToolchainManager = AdbToolchainManager(),
    deviceController: AdbDeviceController = AdbDeviceController(),
    launcher: ScrcpyLauncher = ScrcpyLauncher(),
    storage: UserDefaults = .standard
  ) {
    self.toolchainManager = toolchainManager
    self.deviceController = deviceController
    self.launcher = launcher
    self.storage = storage
    self.wirelessBrowser = AdbWirelessDiscoveryBrowser()
    self.deviceTracker = AdbDeviceTracker()
    self.options = ScrcpyOptions.load(from: storage)
    self.allowRemoteScrcpy = storage.object(forKey: Self.allowRemoteKey) as? Bool ?? true

    self.launcher.onSessionEnded = { [weak self] exit in
      guard let self else { return }
      self.runningSerials = self.launcher.runningSerials
      let endedModel = self.launchedModelsBySerial.removeValue(forKey: exit.serial)
      if let message = exit.errorMessage {
        self.launchError = message
      }
      self.onScrcpyEnded(exit.serial)
      self.pushActiveScrcpyStatus(forAndroidModel: endedModel)
    }
    self.wirelessBrowser.onEndpointsChanged = { [weak self] endpoints in
      self?.discoveredEndpoints = endpoints
    }
    self.deviceTracker.onDevicesChanged = { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isTrackingNeeded, self.busySerial == nil, !self.wirelessBusy else { return }
        let previous = self.devices
        await self.refreshDevices(silent: true)
        if self.devices != previous {
          self.broadcastRemoteStatusIfSubscribed()
        }
      }
    }
  }

  private var isTrackingNeeded: Bool { isVisible || isMirroringVisible }

  var installation: AdbToolchainInstallation? {
    if case .ready(let installed) = toolchainState { return installed }
    return nil
  }

  var updateAvailable: Bool {
    guard let latest = latestRelease, let installed = installation else { return false }
    return ScrcpyReleaseSelector.isNewer(remoteTag: latest.tag, than: installed.version)
  }

  func installLifecycle() {
    if sleepObserver == nil {
      sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.willSleepNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          let stoppedSerials = Array(self.runningSerials)
          self.launcher.stopAll()
          self.runningSerials = []
          self.launchedModelsBySerial.removeAll()
          for serial in stoppedSerials { self.onScrcpyEnded(serial) }
          self.pushActiveScrcpyStatus(forAndroidModel: nil)
        }
      }
    }
    if activeObserver == nil {
      activeObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self, self.isTrackingNeeded else { return }
          if self.installation != nil {
            await self.refreshDevices(silent: true)
            self.startTrackingIfReady()
          } else {
            await self.ensureToolchainChecked()
            self.startTrackingIfReady()
          }
        }
      }
    }
  }

  func setVisible(_ visible: Bool) {
    guard isVisible != visible else { return }
    isVisible = visible
    updateTrackingForVisibility()
  }

  func setMirroringPanelVisible(_ visible: Bool) {
    guard isMirroringVisible != visible else { return }
    isMirroringVisible = visible
    updateTrackingForVisibility()
  }

  private func updateTrackingForVisibility() {
    if isTrackingNeeded {
      Task { @MainActor [weak self] in
        guard let self else { return }
        await self.ensureToolchainChecked()
        if self.installation != nil {
          await self.refreshDevices(silent: true)
        }
        self.startTrackingIfReady()
      }
    } else {
      stopTracking()
    }
  }

  func ensureToolchainChecked(force: Bool = false) async {
    if let existing = toolchainCheckTask {
      await existing.value
      if !force { return }
    }
    switch toolchainState {
    case .downloading:
      return
    case .ready:
      if !force { return }
      toolchainState = .checking
    case .idle, .notInstalled, .failed, .checking:
      toolchainState = .checking
    }

    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      let found = await self.toolchainManager.detectInstallation()
      guard case .checking = self.toolchainState else { return }
      if let found {
        self.toolchainState = .ready(found)
      } else {
        self.toolchainState = .notInstalled
        self.devices = []
      }
    }
    toolchainCheckTask = task
    await task.value
    if toolchainCheckTask == task { toolchainCheckTask = nil }
  }

  func checkForLatestRelease() async {
    guard !checkingUpdate else { return }
    checkingUpdate = true
    updateCheckNote = nil
    updateCheckFailed = false
    defer { checkingUpdate = false }
    do {
      let release = try await toolchainManager.fetchLatestRelease()
      latestRelease = release
      if let installed = installation {
        if ScrcpyReleaseSelector.isNewer(remoteTag: release.tag, than: installed.version) {
          updateCheckNote = installed.source == .system
            ? "scrcpy \(release.tag) is available. Update your Mac copy or install an aniCe-managed copy."
            : "scrcpy \(release.tag) is available."
        } else {
          updateCheckNote = "Up to date (\(installed.displayVersion))."
        }
      }
    } catch {
      updateCheckFailed = true
      updateCheckNote = error.localizedDescription
    }
  }

  func downloadLatestToolchain() {
    guard downloadTask == nil else { return }
    launchError = nil
    deviceError = nil
    actionMessage = nil
    updateCheckNote = nil
    updateCheckFailed = false
    downloadGeneration &+= 1
    let generation = downloadGeneration
    toolchainState = .downloading(progress: 0.02, status: "Checking latest scrcpy release…")

    downloadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if self.downloadGeneration == generation {
          self.downloadTask = nil
        }
      }
      do {
        let release = try await self.toolchainManager.fetchLatestRelease()
        self.latestRelease = release
        self.launcher.stopAll()
        self.runningSerials = []
        self.launchedModelsBySerial.removeAll()

        let installed = try await self.toolchainManager.downloadAndInstall(release: release) { [weak self] progress, status in
          Task { @MainActor [weak self] in
            guard let self,
                  self.downloadGeneration == generation,
                  case .downloading = self.toolchainState else { return }
            self.toolchainState = .downloading(progress: progress, status: status)
          }
        }
        guard self.downloadGeneration == generation else { return }
        self.toolchainState = .ready(installed)
        self.updateCheckNote = "Installed scrcpy \(installed.displayVersion)."
        await self.refreshDevices()
        self.startTrackingIfReady()
        self.broadcastRemoteStatusIfSubscribed()
      } catch is CancellationError {
        guard self.downloadGeneration == generation else { return }
        self.toolchainState = await self.toolchainManager.detectInstallation().map(ToolchainState.ready) ?? .notInstalled
        self.broadcastRemoteStatusIfSubscribed()
      } catch {
        guard self.downloadGeneration == generation else { return }
        self.toolchainState = .failed(error.localizedDescription)
      }
    }
  }

  func cancelDownload() {
    downloadTask?.cancel()
  }

  func removeManagedToolchain() {
    stopTracking()
    launcher.stopAll()
    runningSerials = []
    launchedModelsBySerial.removeAll()
    do {
      try toolchainManager.removeManagedInstallation()
      latestRelease = nil
      updateCheckNote = nil
      actionMessage = "Removed downloaded scrcpy tools."
      Task { @MainActor in
        await ensureToolchainChecked(force: true)
        broadcastRemoteStatusIfSubscribed()
      }
    } catch {
      deviceError = "Could not remove downloaded tools: \(error.localizedDescription)"
    }
  }

  func revealToolchainInFinder() {
    guard let installed = installation else { return }
    NSWorkspace.shared.activateFileViewerSelecting([installed.scrcpyURL])
  }

  func refreshDevices(silent: Bool = false) async {
    if let existing = refreshTask {
      await existing.value
      return
    }
    guard let installed = installation else {
      devices = []
      return
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      if !silent { self.refreshingDevices = true }
      defer { if !silent { self.refreshingDevices = false } }
      do {
        let found = try await self.deviceController.listDevices(adbURL: installed.adbURL)
        let enriched = found.map { device -> AdbDevice in
          var copy = device
          copy.friendlyName = self.friendlyNamesBySerial[device.serial]
          return copy
        }
        self.devices = enriched
        self.deviceError = nil
        if self.friendlyNamesBySerial.count > 64 {
          let active = Set(enriched.map(\.serial))
          self.friendlyNamesBySerial = self.friendlyNamesBySerial.filter { active.contains($0.key) }
        }
        self.resolveMissingFriendlyNames(for: enriched, adbURL: installed.adbURL)
      } catch {
        self.deviceError = error.localizedDescription
      }
    }
    refreshTask = task
    await task.value
    if refreshTask == task { refreshTask = nil }
  }

  private func resolveMissingFriendlyNames(for currentDevices: [AdbDevice], adbURL: URL) {
    let missing = currentDevices.filter {
      $0.state == .ready && friendlyNamesBySerial[$0.serial] == nil && !pendingNameLookups.contains($0.serial)
    }
    for device in missing {
      let serial = device.serial
      pendingNameLookups.insert(serial)
      Task { @MainActor [weak self] in
        guard let self else { return }
        defer { self.pendingNameLookups.remove(serial) }
        guard let name = await self.deviceController.resolveFriendlyName(adbURL: adbURL, serial: serial) else { return }
        self.friendlyNamesBySerial[serial] = name
        self.devices = self.devices.map { item in
          guard item.serial == serial else { return item }
          var updated = item
          updated.friendlyName = name
          return updated
        }
      }
    }
  }

  func startMirroring(device: AdbDevice) {
    guard let installed = installation else { return }
    launchError = nil
    actionMessage = nil
    do {
      try launcher.launch(device: device, installation: installed, options: options)
      runningSerials = launcher.runningSerials
      if let model = device.model { launchedModelsBySerial[device.serial] = model }
      onScrcpyStarted(device.displayName, device.serial, false)
      pushActiveScrcpyStatus(forAndroidModel: device.model)
    } catch {
      launchError = error.localizedDescription
    }
  }

  func stopMirroring(serial: String) {
    launcher.stop(serial: serial)
    runningSerials = launcher.runningSerials
    let stoppedModel = launchedModelsBySerial.removeValue(forKey: serial)
    onScrcpyEnded(serial)
    pushActiveScrcpyStatus(forAndroidModel: stoppedModel)
  }

  // MARK: - Remote scrcpy (Android -> Mac over encrypted Bluetooth or LAN)

  var advancedToolsEnabled: Bool { storage.bool(forKey: "ui.advancedToolsEnabled") }

  func notifyEnabledPreferenceChanged() {
    broadcastRemoteStatusIfSubscribed()
  }

  func invalidate() {
    remoteBroadcastTask?.cancel()
    remoteBroadcastTask = nil
    remoteLinks.removeAll()
    remoteModelsByTransport.removeAll()
    remoteModelsByPeer.removeAll()
  }

  func available(_ channel: any SecuredChannel) {
    let descriptor = channel.descriptor
    guard descriptor.peer.platform == "android" else { return }
    if remoteLinks[descriptor.transport]?.descriptor == descriptor { return }
    remoteLinks[descriptor.transport] = channel
    sendRemote(.capability(enabled: true), on: channel)
  }

  func retired(_ descriptor: ChannelDescriptor) {
    guard remoteLinks[descriptor.transport]?.descriptor == descriptor else { return }
    remoteLinks.removeValue(forKey: descriptor.transport)
    remoteModelsByTransport.removeValue(forKey: descriptor.transport)
    let fingerprint = descriptor.peer.fingerprint
    if !remoteLinks.values.contains(where: { $0.descriptor.peer.fingerprint == fingerprint }) {
      remoteModelsByPeer.removeValue(forKey: fingerprint)
    }
  }

  func capacityAvailable(_ descriptor: ChannelDescriptor) {}

  func handle(_ bytes: Data, on descriptor: ChannelDescriptor) async -> DataHandling {
    let message: RemoteScrcpyMessage
    do {
      guard let decoded = try RemoteScrcpyMessage.decode(bytes) else { return .unrecognized }
      message = decoded
    } catch {
      return .discarded
    }
    guard remoteLinks[descriptor.transport]?.descriptor == descriptor else {
      return .discarded
    }

    // Dispatch ADB/scrcpy work off the FeatureDispatch receive loop so BLE/LAN never stalls.
    switch message {
    case .capability, .status:
      return .handled
    case .query(let deviceModel):
      remoteModelsByTransport[descriptor.transport] = deviceModel
      remoteModelsByPeer[descriptor.peer.fingerprint] = deviceModel
      Task { @MainActor [weak self] in
        guard let self else { return }
        await self.prepareRemoteProbe()
        guard let channel = self.remoteLinks[descriptor.transport], channel.descriptor == descriptor else { return }
        self.sendRemote(self.buildRemoteStatus(forAndroidModel: deviceModel), on: channel)
      }
      return .handled
    case .command(let action, let deviceModel, let preferredTransport):
      remoteModelsByTransport[descriptor.transport] = deviceModel
      remoteModelsByPeer[descriptor.peer.fingerprint] = deviceModel
      Task { @MainActor [weak self] in
        guard let self else { return }
        let reply = await self.executeRemoteCommand(
          action,
          forAndroidModel: deviceModel,
          preferredTransport: preferredTransport
        )
        guard let channel = self.remoteLinks[descriptor.transport], channel.descriptor == descriptor else { return }
        self.sendRemote(reply, on: channel)
      }
      return .handled
    }
  }

  func readyScrcpyDevices(forPeer peer: DeviceIdentity?) -> (usb: AdbDevice?, wireless: AdbDevice?) {
    guard advancedToolsEnabled, installation != nil else { return (nil, nil) }
    let ready = devices.filter { $0.state == .ready }
    let pool: [AdbDevice]
    if let peer {
      if let queriedModel = remoteModelsByPeer[peer.fingerprint] {
        pool = ready.filter { $0.matchesAndroidModel(queriedModel) }
      } else {
        pool = ready.filter { $0.matchesPeerName(peer.deviceName) }
      }
    } else {
      let distinctModels = Set(ready.compactMap { $0.model?.lowercased() }.filter { !$0.isEmpty })
      let unambiguousSingleDevice = ready.count == 1 || (distinctModels.count == 1 && ready.allSatisfy { $0.model != nil })
      pool = unambiguousSingleDevice ? ready : []
    }
    return (
      usb: pool.first(where: { $0.transport == .usb }),
      wireless: pool.first(where: { $0.transport == .wireless })
    )
  }

  func resolveMatchingDevice(
    forAndroidModel model: String,
    preferredTransport: RemoteScrcpyTransport = .none,
    in candidates: [AdbDevice]
  ) -> AdbDevice? {
    let matched = candidates.filter { $0.state == .ready && $0.matchesAndroidModel(model) }
    if preferredTransport == .usb, let usb = matched.first(where: { $0.transport == .usb }) { return usb }
    if preferredTransport == .wireless, let wireless = matched.first(where: { $0.transport == .wireless }) { return wireless }
    if let running = matched.first(where: { runningSerials.contains($0.serial) }) { return running }
    if let usb = matched.first(where: { $0.transport == .usb }) { return usb }
    return matched.first
  }

  private func availableTransportsMask(forAndroidModel model: String) -> Int64 {
    let matched = devices.filter { $0.state == .ready && $0.matchesAndroidModel(model) }
    let hasUsb = matched.contains { $0.transport == .usb }
    let hasWireless = matched.contains { $0.transport == .wireless }
    return (hasUsb ? 1 : 0) | (hasWireless ? 2 : 0)
  }

  private func prepareRemoteProbe() async {
    guard advancedToolsEnabled else { return }
    await ensureToolchainChecked()
    if installation != nil {
      await refreshDevices()
    }
  }

  private func buildRemoteStatus(forAndroidModel model: String, missingDeviceDetail: String = "") -> RemoteScrcpyMessage {
    guard advancedToolsEnabled, installation != nil else {
      return .status(state: .disabled, transport: .none, detail: "")
    }
    if let deviceError {
      return .status(state: .error, transport: .none, detail: deviceError)
    }
    if let device = resolveMatchingDevice(forAndroidModel: model, in: devices) {
      let running = runningSerials.contains(device.serial)
      let transport = RemoteScrcpyTransport(device.transport)
      let available = availableTransportsMask(forAndroidModel: model) | transport.bitmask
      return .status(
        state: running ? .running : .ready,
        transport: transport,
        detail: "",
        availableTransports: available
      )
    }
    if devices.contains(where: { $0.state == .unauthorized }) {
      return .status(state: .unavailable, transport: .none, detail: "Tap Allow USB debugging on your phone.")
    }
    return .status(state: .unavailable, transport: .none, detail: missingDeviceDetail)
  }

  private func executeRemoteCommand(
    _ action: RemoteScrcpyAction,
    forAndroidModel model: String,
    preferredTransport: RemoteScrcpyTransport = .none
  ) async -> RemoteScrcpyMessage {
    guard advancedToolsEnabled else {
      return .status(state: .disabled, transport: .none, detail: "")
    }
    if action == .start && !allowRemoteScrcpy {
      return .status(
        state: .unavailable,
        transport: .none,
        detail: "Remote scrcpy start is disabled on your Mac."
      )
    }
    await prepareRemoteProbe()
    guard let installed = installation else {
      return .status(state: .disabled, transport: .none, detail: "")
    }

    switch action {
    case .stop:
      let matchingRunning = Set(
        devices.filter { $0.matchesAndroidModel(model) && runningSerials.contains($0.serial) }.map(\.serial)
      ).union(
        launchedModelsBySerial.compactMap { serial, storedModel in
          let dummy = AdbDevice(serial: serial, state: .ready, transport: .usb, model: storedModel)
          return (runningSerials.contains(serial) && dummy.matchesAndroidModel(model)) ? serial : nil
        }
      )
      for serial in matchingRunning {
        launcher.stop(serial: serial)
        launchedModelsBySerial.removeValue(forKey: serial)
        onScrcpyEnded(serial)
      }
      runningSerials = launcher.runningSerials
      return buildRemoteStatus(forAndroidModel: model)

    case .start:
      guard allowRemoteScrcpy else {
        return .status(
          state: .unavailable,
          transport: .none,
          detail: "Remote scrcpy start is disabled on your Mac."
        )
      }
      guard let device = resolveMatchingDevice(
        forAndroidModel: model,
        preferredTransport: preferredTransport,
        in: devices
      ) else {
        return buildRemoteStatus(
          forAndroidModel: model,
          missingDeviceDetail: "Connect this phone via USB or Wireless ADB on your Mac."
        )
      }
      let transport = RemoteScrcpyTransport(device.transport)
      let available = availableTransportsMask(forAndroidModel: model) | transport.bitmask
      if runningSerials.contains(device.serial) {
        return .status(state: .running, transport: transport, detail: "", availableTransports: available)
      }
      launchError = nil
      do {
        try launcher.launch(device: device, installation: installed, options: options)
        runningSerials = launcher.runningSerials
        if let deviceModel = device.model { launchedModelsBySerial[device.serial] = deviceModel }
        onScrcpyStarted(device.displayName, device.serial, true)
        return .status(state: .running, transport: transport, detail: "", availableTransports: available)
      } catch {
        launchError = error.localizedDescription
        return .status(
          state: .error,
          transport: transport,
          detail: error.localizedDescription,
          availableTransports: available
        )
      }
    }
  }

  private func pushActiveScrcpyStatus(forAndroidModel model: String?) {
    if !remoteModelsByTransport.isEmpty {
      broadcastRemoteStatusIfSubscribed()
      return
    }
    guard advancedToolsEnabled, installation != nil, !remoteLinks.isEmpty, let model else { return }
    let probe = AdbDevice(serial: "", state: .ready, transport: .usb, model: model)
    for (_, channel) in remoteLinks {
      let peer = channel.descriptor.peer
      let targetModel = remoteModelsByPeer[peer.fingerprint]
      let matchesPeer = targetModel.map { AdbDevice(serial: "", state: .ready, transport: .usb, model: $0).matchesAndroidModel(model) }
        ?? probe.matchesAndroidModel(peer.deviceName)
      guard matchesPeer else { continue }
      sendRemote(buildRemoteStatus(forAndroidModel: targetModel ?? model), on: channel)
    }
  }

  private func broadcastRemoteStatusIfSubscribed() {
    guard !remoteModelsByTransport.isEmpty else { return }
    remoteBroadcastTask?.cancel()
    remoteBroadcastTask = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.prepareRemoteProbe()
      guard !Task.isCancelled else { return }
      for (transport, model) in self.remoteModelsByTransport {
        guard let channel = self.remoteLinks[transport] else { continue }
        self.sendRemote(self.buildRemoteStatus(forAndroidModel: model), on: channel)
      }
    }
  }

  private func sendRemote(_ message: RemoteScrcpyMessage, on channel: any SecuredChannel) {
    guard let bytes = try? message.encode() else { return }
    Task { try? await channel.sendData(bytes) }
  }

  private func runDeviceAction(serial: String, _ work: (AdbToolchainInstallation) async throws -> String) async {
    guard let installed = installation, busySerial == nil else { return }
    busySerial = serial
    deviceError = nil
    actionMessage = nil
    defer { busySerial = nil }
    do {
      actionMessage = try await work(installed)
      await refreshDevices()
      broadcastRemoteStatusIfSubscribed()
    } catch {
      deviceError = error.localizedDescription
    }
  }

  func switchToWireless(device: AdbDevice) async {
    await runDeviceAction(serial: device.serial) { installed in
      let endpoint = try await deviceController.switchToWireless(adbURL: installed.adbURL, serial: device.serial)
      return "Wireless ADB connected at \(endpoint). You can unplug the USB cable."
    }
  }

  func disconnectWireless(device: AdbDevice) async {
    if launcher.isRunning(serial: device.serial) {
      stopMirroring(serial: device.serial)
    }
    await runDeviceAction(serial: device.serial) { installed in
      try await deviceController.disconnectWireless(adbURL: installed.adbURL, serial: device.serial)
      return "Disconnected \(device.displayName)."
    }
  }

  func setWirelessSheetOpen(_ open: Bool) {
    wirelessMessage = nil
    wirelessError = nil
    open ? wirelessBrowser.start() : wirelessBrowser.stop()
  }

  private func runWirelessSheetAction(_ work: (AdbToolchainInstallation) async throws -> String) async -> Bool {
    guard let installed = installation, !wirelessBusy else { return false }
    wirelessBusy = true
    wirelessError = nil
    wirelessMessage = nil
    defer { wirelessBusy = false }
    do {
      wirelessMessage = try await work(installed)
      await refreshDevices()
      broadcastRemoteStatusIfSubscribed()
      return true
    } catch {
      wirelessError = error.localizedDescription
      return false
    }
  }

  func pairWireless(endpoint: String, code: String) async -> Bool {
    await runWirelessSheetAction { installed in
      try await deviceController.pairWireless(adbURL: installed.adbURL, endpoint: endpoint, code: code)
      return "Paired with \(endpoint). Now connect using the IP & Port shown on Android’s Wireless debugging screen."
    }
  }

  func connectWireless(endpoint: String) async -> Bool {
    await runWirelessSheetAction { installed in
      try await deviceController.connectWireless(adbURL: installed.adbURL, endpoint: endpoint)
      actionMessage = "Connected wirelessly to \(endpoint)."
      return "Connected to \(endpoint)."
    }
  }

  func shutdown() {
    isVisible = false
    isMirroringVisible = false
    stopTracking()
    downloadTask?.cancel()
    downloadTask = nil
    toolchainCheckTask?.cancel()
    toolchainCheckTask = nil
    refreshTask?.cancel()
    refreshTask = nil
    invalidate()
    wirelessBrowser.stop()
    let stoppedSerials = Array(runningSerials)
    launcher.stopAll()
    runningSerials = []
    launchedModelsBySerial.removeAll()
    for serial in stoppedSerials { onScrcpyEnded(serial) }
    if let sleepObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
      self.sleepObserver = nil
    }
    if let activeObserver {
      NotificationCenter.default.removeObserver(activeObserver)
      self.activeObserver = nil
    }
  }

  private func startTrackingIfReady() {
    guard isTrackingNeeded, let installed = installation else { return }
    deviceTracker.start(adbURL: installed.adbURL)
  }

  private func stopTracking() {
    deviceTracker.stop()
  }
}

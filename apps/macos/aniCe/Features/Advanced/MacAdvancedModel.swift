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

  @ObservationIgnored private var isVisible = false
  @ObservationIgnored private var pollingTask: Task<Void, Never>?
  @ObservationIgnored private var downloadTask: Task<Void, Never>?
  @ObservationIgnored private var sleepObserver: NSObjectProtocol?
  @ObservationIgnored private var activeObserver: NSObjectProtocol?
  @ObservationIgnored private var friendlyNamesBySerial: [String: String] = [:]
  @ObservationIgnored private var pendingNameLookups: Set<String> = []
  @ObservationIgnored private var remoteLinks: [String: any SecuredChannel] = [:]
  @ObservationIgnored private var remoteModelsByTransport: [String: String] = [:]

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
    self.options = ScrcpyOptions.load(from: storage)

    self.launcher.onSessionEnded = { [weak self] exit in
      guard let self else { return }
      self.runningSerials = self.launcher.runningSerials
      if let message = exit.errorMessage {
        self.launchError = message
      }
      self.broadcastRemoteStatusIfSubscribed()
    }
    self.wirelessBrowser.onEndpointsChanged = { [weak self] endpoints in
      self?.discoveredEndpoints = endpoints
    }
  }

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
          self?.launcher.stopAll()
          self?.runningSerials = []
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
          guard let self, self.isVisible else { return }
          if self.installation != nil {
            await self.refreshDevices()
          } else {
            await self.ensureToolchainChecked()
            self.startPollingIfReady()
          }
        }
      }
    }
  }

  func setVisible(_ visible: Bool) {
    guard isVisible != visible else { return }
    isVisible = visible
    if visible {
      Task { @MainActor in
        await ensureToolchainChecked()
        startPollingIfReady()
      }
    } else {
      stopPolling()
    }
  }

  func ensureToolchainChecked() async {
    switch toolchainState {
    case .downloading:
      return
    case .idle, .notInstalled, .failed:
      toolchainState = .checking
    case .checking, .ready:
      break
    }

    if let found = await toolchainManager.detectInstallation() {
      toolchainState = .ready(found)
      await refreshDevices()
    } else {
      toolchainState = .notInstalled
      devices = []
    }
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
          if installed.source == .system {
            updateCheckNote = "scrcpy \(release.tag) is available. Update your Mac copy or install an aniCe-managed copy."
          } else {
            updateCheckNote = "scrcpy \(release.tag) is available."
          }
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
    toolchainState = .downloading(progress: 0.02, status: "Checking latest scrcpy release…")

    downloadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.downloadTask = nil }
      do {
        let release = try await self.toolchainManager.fetchLatestRelease()
        self.latestRelease = release
        // Stop any running scrcpy windows before replacing the managed toolchain binaries.
        self.launcher.stopAll()
        self.runningSerials = []

        let installed = try await self.toolchainManager.downloadAndInstall(release: release) { [weak self] progress, status in
          Task { @MainActor [weak self] in
            self?.toolchainState = .downloading(progress: progress, status: status)
          }
        }
        self.toolchainState = .ready(installed)
        self.updateCheckNote = "Installed scrcpy \(installed.displayVersion)."
        await self.refreshDevices()
        self.startPollingIfReady()
      } catch is CancellationError {
        if let existing = await self.toolchainManager.detectInstallation() {
          self.toolchainState = .ready(existing)
        } else {
          self.toolchainState = .notInstalled
        }
      } catch {
        self.toolchainState = .failed(error.localizedDescription)
      }
    }
  }

  func cancelDownload() {
    downloadTask?.cancel()
    downloadTask = nil
  }

  func removeManagedToolchain() {
    stopPolling()
    launcher.stopAll()
    runningSerials = []
    do {
      try toolchainManager.removeManagedInstallation()
      latestRelease = nil
      updateCheckNote = nil
      actionMessage = "Removed downloaded scrcpy tools."
      Task { @MainActor in
        await ensureToolchainChecked()
      }
    } catch {
      deviceError = "Could not remove downloaded tools: \(error.localizedDescription)"
    }
  }

  func revealToolchainInFinder() {
    guard let installed = installation else { return }
    NSWorkspace.shared.activateFileViewerSelecting([installed.scrcpyURL])
  }

  func refreshDevices() async {
    guard let installed = installation else {
      devices = []
      return
    }
    guard !refreshingDevices else { return }
    refreshingDevices = true
    defer { refreshingDevices = false }
    do {
      let found = try await deviceController.listDevices(adbURL: installed.adbURL)
      let enriched = found.map { device -> AdbDevice in
        var copy = device
        copy.friendlyName = friendlyNamesBySerial[device.serial]
        return copy
      }
      devices = enriched
      deviceError = nil
      resolveMissingFriendlyNames(for: enriched, adbURL: installed.adbURL)
    } catch {
      deviceError = error.localizedDescription
    }
  }

  private func resolveMissingFriendlyNames(for currentDevices: [AdbDevice], adbURL: URL) {
    let missing = currentDevices.filter {
      $0.state == .ready
        && friendlyNamesBySerial[$0.serial] == nil
        && !pendingNameLookups.contains($0.serial)
    }
    guard !missing.isEmpty else { return }
    for device in missing {
      pendingNameLookups.insert(device.serial)
      let serial = device.serial
      Task { @MainActor [weak self] in
        guard let self else { return }
        defer { self.pendingNameLookups.remove(serial) }
        if let name = await self.deviceController.resolveFriendlyName(adbURL: adbURL, serial: serial) {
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
  }

  func startMirroring(device: AdbDevice) {
    guard let installed = installation else { return }
    launchError = nil
    actionMessage = nil
    do {
      try launcher.launch(device: device, installation: installed, options: options)
      runningSerials = launcher.runningSerials
      broadcastRemoteStatusIfSubscribed()
    } catch {
      launchError = error.localizedDescription
    }
  }

  func stopMirroring(serial: String) {
    launcher.stop(serial: serial)
    runningSerials = launcher.runningSerials
    broadcastRemoteStatusIfSubscribed()
  }

  // MARK: - Remote scrcpy (Android -> Mac over encrypted Bluetooth or LAN)

  var advancedToolsEnabled: Bool {
    storage.bool(forKey: "ui.advancedToolsEnabled")
  }

  func notifyEnabledPreferenceChanged() {
    broadcastRemoteStatusIfSubscribed()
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
    guard let channel = remoteLinks[descriptor.transport], channel.descriptor == descriptor else {
      return .discarded
    }

    switch message {
    case .capability, .status:
      return .handled
    case .query(let deviceModel):
      remoteModelsByTransport[descriptor.transport] = deviceModel
      let status = await evaluateRemoteStatus(forAndroidModel: deviceModel)
      sendRemote(status, on: channel)
      return .handled
    case .command(let action, let deviceModel):
      remoteModelsByTransport[descriptor.transport] = deviceModel
      let status = await executeRemoteCommand(action, forAndroidModel: deviceModel)
      sendRemote(status, on: channel)
      return .handled
    }
  }

  func resolveMatchingDevice(forAndroidModel model: String, in candidates: [AdbDevice]) -> AdbDevice? {
    let matched = candidates.filter { $0.state == .ready && $0.matchesAndroidModel(model) }
    if let running = matched.first(where: { runningSerials.contains($0.serial) }) {
      return running
    }
    if let usb = matched.first(where: { $0.transport == .usb }) {
      return usb
    }
    return matched.first
  }

  private func evaluateRemoteStatus(forAndroidModel model: String) async -> RemoteScrcpyMessage {
    guard advancedToolsEnabled else {
      return .status(state: .disabled, transport: .none, detail: "")
    }
    await ensureToolchainChecked()
    guard installation != nil else {
      return .status(state: .disabled, transport: .none, detail: "")
    }
    await refreshDevices()
    if let deviceError {
      return .status(state: .error, transport: .none, detail: deviceError)
    }
    if let device = resolveMatchingDevice(forAndroidModel: model, in: devices) {
      let running = runningSerials.contains(device.serial)
      return .status(
        state: running ? .running : .ready,
        transport: RemoteScrcpyTransport(device.transport),
        detail: ""
      )
    }
    if devices.contains(where: { $0.state == .unauthorized }) {
      return .status(state: .unavailable, transport: .none, detail: "Tap Allow USB debugging on your phone.")
    }
    return .status(state: .unavailable, transport: .none, detail: "")
  }

  private func executeRemoteCommand(_ action: RemoteScrcpyAction, forAndroidModel model: String) async -> RemoteScrcpyMessage {
    guard advancedToolsEnabled else {
      return .status(state: .disabled, transport: .none, detail: "")
    }
    await ensureToolchainChecked()
    guard let installed = installation else {
      return .status(state: .disabled, transport: .none, detail: "")
    }
    await refreshDevices()
    guard let device = resolveMatchingDevice(forAndroidModel: model, in: devices) else {
      if devices.contains(where: { $0.state == .unauthorized }) {
        return .status(state: .unavailable, transport: .none, detail: "Tap Allow USB debugging on your phone.")
      }
      return .status(state: .unavailable, transport: .none, detail: "Connect this phone via USB or Wireless ADB on your Mac.")
    }

    switch action {
    case .start:
      if runningSerials.contains(device.serial) {
        return .status(state: .running, transport: RemoteScrcpyTransport(device.transport), detail: "")
      }
      launchError = nil
      do {
        try launcher.launch(device: device, installation: installed, options: options)
        runningSerials = launcher.runningSerials
        return .status(state: .running, transport: RemoteScrcpyTransport(device.transport), detail: "")
      } catch {
        launchError = error.localizedDescription
        return .status(state: .error, transport: RemoteScrcpyTransport(device.transport), detail: error.localizedDescription)
      }
    case .stop:
      let matchingRunning = devices
        .filter { $0.matchesAndroidModel(model) && runningSerials.contains($0.serial) }
        .map(\.serial)
      for serial in matchingRunning {
        launcher.stop(serial: serial)
      }
      runningSerials = launcher.runningSerials
      return .status(state: .ready, transport: RemoteScrcpyTransport(device.transport), detail: "")
    }
  }

  private func broadcastRemoteStatusIfSubscribed() {
    guard !remoteModelsByTransport.isEmpty else { return }
    let subscriptions = remoteModelsByTransport
    Task { @MainActor [weak self] in
      guard let self else { return }
      for (transport, model) in subscriptions {
        guard let channel = self.remoteLinks[transport] else { continue }
        let status = await self.evaluateRemoteStatus(forAndroidModel: model)
        self.sendRemote(status, on: channel)
      }
    }
  }

  private func sendRemote(_ message: RemoteScrcpyMessage, on channel: any SecuredChannel) {
    guard let bytes = try? message.encode() else { return }
    Task {
      try? await channel.sendData(bytes)
    }
  }

  func switchToWireless(device: AdbDevice) async {
    guard let installed = installation, busySerial == nil else { return }
    busySerial = device.serial
    deviceError = nil
    actionMessage = nil
    defer { busySerial = nil }
    do {
      let endpoint = try await deviceController.switchToWireless(adbURL: installed.adbURL, serial: device.serial)
      actionMessage = "Wireless ADB connected at \(endpoint). You can unplug the USB cable."
      await refreshDevices()
    } catch {
      deviceError = error.localizedDescription
    }
  }

  func disconnectWireless(device: AdbDevice) async {
    guard let installed = installation, busySerial == nil else { return }
    busySerial = device.serial
    deviceError = nil
    actionMessage = nil
    defer { busySerial = nil }
    if launcher.isRunning(serial: device.serial) {
      launcher.stop(serial: device.serial)
      runningSerials = launcher.runningSerials
    }
    do {
      try await deviceController.disconnectWireless(adbURL: installed.adbURL, serial: device.serial)
      actionMessage = "Disconnected \(device.displayName)."
      await refreshDevices()
    } catch {
      deviceError = error.localizedDescription
    }
  }

  func setWirelessSheetOpen(_ open: Bool) {
    wirelessMessage = nil
    wirelessError = nil
    if open {
      wirelessBrowser.start()
    } else {
      wirelessBrowser.stop()
    }
  }

  func pairWireless(endpoint: String, code: String) async -> Bool {
    guard let installed = installation, !wirelessBusy else { return false }
    wirelessBusy = true
    wirelessError = nil
    wirelessMessage = nil
    defer { wirelessBusy = false }
    do {
      try await deviceController.pairWireless(adbURL: installed.adbURL, endpoint: endpoint, code: code)
      wirelessMessage = "Paired with \(endpoint). Now connect using the IP & Port shown on Android’s Wireless debugging screen."
      await refreshDevices()
      return true
    } catch {
      wirelessError = error.localizedDescription
      return false
    }
  }

  func connectWireless(endpoint: String) async -> Bool {
    guard let installed = installation, !wirelessBusy else { return false }
    wirelessBusy = true
    wirelessError = nil
    wirelessMessage = nil
    defer { wirelessBusy = false }
    do {
      try await deviceController.connectWireless(adbURL: installed.adbURL, endpoint: endpoint)
      wirelessMessage = "Connected to \(endpoint)."
      actionMessage = "Connected wirelessly to \(endpoint)."
      await refreshDevices()
      return true
    } catch {
      wirelessError = error.localizedDescription
      return false
    }
  }

  func shutdown() {
    isVisible = false
    stopPolling()
    downloadTask?.cancel()
    downloadTask = nil
    wirelessBrowser.stop()
    launcher.stopAll()
    runningSerials = []
    if let sleepObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
      self.sleepObserver = nil
    }
    if let activeObserver {
      NotificationCenter.default.removeObserver(activeObserver)
      self.activeObserver = nil
    }
  }

  private func startPollingIfReady() {
    guard isVisible, installation != nil, pollingTask == nil else { return }
    pollingTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled, let self, self.isVisible, self.installation != nil else { break }
        if self.busySerial == nil && !self.wirelessBusy {
          await self.refreshDevices()
        }
      }
      self?.pollingTask = nil
    }
  }

  private func stopPolling() {
    pollingTask?.cancel()
    pollingTask = nil
  }
}

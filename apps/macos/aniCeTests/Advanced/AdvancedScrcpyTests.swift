// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies ADB toolchain selection, device parsing, command handling, and graphical scrcpy argument building.
import Foundation
import XCTest

@testable import aniCe

private final class FakeAdbRunner: AdbProcessRunning, @unchecked Sendable {
  struct Invocation: Equatable {
    let executablePath: String
    let arguments: [String]
  }

  private let lock = NSLock()
  private var recorded: [Invocation] = []
  var handler: @Sendable (URL, [String]) -> AdbProcessOutput

  init(handler: @escaping @Sendable (URL, [String]) -> AdbProcessOutput) {
    self.handler = handler
  }

  var invocations: [Invocation] {
    lock.lock()
    defer { lock.unlock() }
    return recorded
  }

  func run(
    executableURL: URL,
    arguments: [String],
    environment: [String: String]?,
    timeout: Duration
  ) async throws -> AdbProcessOutput {
    record(executablePath: executableURL.path, arguments: arguments)
    return handler(executableURL, arguments)
  }

  private func record(executablePath: String, arguments: [String]) {
    lock.withLock {
      recorded.append(Invocation(executablePath: executablePath, arguments: arguments))
    }
  }
}

final class AdvancedScrcpyTests: XCTestCase {
  func testReleaseSelectorPicksMatchingArchitectureAndVerifiesHost() throws {
    let json = """
    {
      "tag_name": "v5.1",
      "html_url": "https://github.com/Genymobile/scrcpy/releases/tag/v5.1",
      "assets": [
        {
          "name": "scrcpy-macos-aarch64-v5.1.tar.gz",
          "size": 12909236,
          "browser_download_url": "https://github.com/Genymobile/scrcpy/releases/download/v5.1/scrcpy-macos-aarch64-v5.1.tar.gz"
        },
        {
          "name": "scrcpy-macos-x86_64-v5.1.tar.gz",
          "size": 13835553,
          "browser_download_url": "https://github.com/Genymobile/scrcpy/releases/download/v5.1/scrcpy-macos-x86_64-v5.1.tar.gz"
        },
        {
          "name": "SHA256SUMS.txt",
          "size": 647,
          "browser_download_url": "https://github.com/Genymobile/scrcpy/releases/download/v5.1/SHA256SUMS.txt"
        }
      ]
    }
    """
    let data = Data(json.utf8)
    let arm64 = try ScrcpyReleaseSelector.select(from: data, archToken: "aarch64")
    XCTAssertEqual(arm64.tag, "v5.1")
    XCTAssertEqual(arm64.assetName, "scrcpy-macos-aarch64-v5.1.tar.gz")
    XCTAssertEqual(arm64.checksumsURL?.lastPathComponent, "SHA256SUMS.txt")
    XCTAssertEqual(arm64.assetSizeBytes, 12909236)

    let intel = try ScrcpyReleaseSelector.select(from: data, archToken: "x86_64")
    XCTAssertEqual(intel.assetName, "scrcpy-macos-x86_64-v5.1.tar.gz")

    XCTAssertThrowsError(try ScrcpyReleaseSelector.select(from: data, archToken: "riscv64")) { error in
      XCTAssertEqual(error as? AdbToolchainError, .unsupportedArchitecture)
    }

    let badHostJSON = json.replacingOccurrences(of: "https://github.com/Genymobile/scrcpy/releases/download", with: "https://evil.example/download")
    XCTAssertThrowsError(try ScrcpyReleaseSelector.select(from: Data(badHostJSON.utf8), archToken: "aarch64")) { error in
      XCTAssertEqual(error as? AdbToolchainError, .untrustedDownloadHost("evil.example"))
    }

    // Redirect tag extraction and deterministic release URL construction (avoids GitHub API 403 rate limits).
    let redirectURL = URL(string: "https://github.com/Genymobile/scrcpy/releases/tag/v5.1")!
    XCTAssertEqual(ScrcpyReleaseSelector.tag(fromReleasePageURL: redirectURL), "v5.1")
    XCTAssertNil(ScrcpyReleaseSelector.tag(fromReleasePageURL: URL(string: "https://evil.example/Genymobile/scrcpy/releases/tag/v5.1")!))
    XCTAssertNil(ScrcpyReleaseSelector.tag(fromReleasePageURL: URL(string: "https://github.com/Other/scrcpy/releases/tag/v5.1")!))

    let resolved = try ScrcpyReleaseSelector.releaseInfo(forTag: "v5.1", archToken: "aarch64")
    XCTAssertEqual(resolved.assetName, "scrcpy-macos-aarch64-v5.1.tar.gz")
    XCTAssertEqual(resolved.downloadURL.absoluteString, "https://github.com/Genymobile/scrcpy/releases/download/v5.1/scrcpy-macos-aarch64-v5.1.tar.gz")
    XCTAssertEqual(resolved.checksumsURL?.absoluteString, "https://github.com/Genymobile/scrcpy/releases/download/v5.1/SHA256SUMS.txt")
    XCTAssertTrue(ScrcpyReleaseSelector.isAllowedHost(URL(string: "https://github-releases.githubusercontent.com/asset")!))
  }

  func testSha256SumsAndVersionParsing() {
    let sums = """
    7adb82c9634e015df3b34d7eef44a2a0fde4cd2a5d302a886e438e47f15c1739  scrcpy-server-v5.1
    7b7a3323ab4936bcfee60b4312c58406a8367339f528f5d3a0b871798a8eaa26  scrcpy-macos-aarch64-v5.1.tar.gz
    54a6b3184c72d6fb1a0dda7cb1f38cc6c83ea76f1d8d5ff221fe1a6870a2af93 *scrcpy-macos-x86_64-v5.1.tar.gz
    """
    XCTAssertEqual(
      ScrcpyReleaseSelector.parseSha256Sums(sums, filename: "scrcpy-macos-aarch64-v5.1.tar.gz"),
      "7b7a3323ab4936bcfee60b4312c58406a8367339f528f5d3a0b871798a8eaa26"
    )
    XCTAssertEqual(
      ScrcpyReleaseSelector.parseSha256Sums(sums, filename: "scrcpy-macos-x86_64-v5.1.tar.gz"),
      "54a6b3184c72d6fb1a0dda7cb1f38cc6c83ea76f1d8d5ff221fe1a6870a2af93"
    )
    XCTAssertNil(ScrcpyReleaseSelector.parseSha256Sums(sums, filename: "missing.tar.gz"))

    XCTAssertEqual(
      ScrcpyReleaseSelector.parseVersionOutput("scrcpy 5.1 <https://github.com/Genymobile/scrcpy>\n\nDependencies:\n"),
      "5.1"
    )
    XCTAssertTrue(ScrcpyReleaseSelector.isNewer(remoteTag: "v5.1", than: "3.3.1"))
    XCTAssertFalse(ScrcpyReleaseSelector.isNewer(remoteTag: "v5.1", than: "5.1"))
    XCTAssertFalse(ScrcpyReleaseSelector.isNewer(remoteTag: "v5.0", than: "v5.1"))
    XCTAssertTrue(ScrcpyReleaseSelector.isNewer(remoteTag: "v5.1.1", than: "v5.1"))
  }

  func testAdbDeviceParserClassifiesUsbWirelessAndStates() {
    let output = """
    * daemon not running; starting now at tcp:5037
    * daemon started successfully
    adb server version (41) doesn't match this client (40); killing...
    List of devices attached
    RZCW916NELW            device usb:1-1 product:a34xnsxx model:SM_A346E device:a34x transport_id:1
    192.168.1.42:5555      device product:a34xnsxx model:SM_A346E device:a34x transport_id:2
    adb-RZCW916NELW-abc12._adb-tls-connect._tcp device product:a34xnsxx model:Pixel_9 transport_id:3
    TEST1234               unauthorized usb:1-2 transport_id:4
    192.168.1.99:41234     offline transport_id:5
    """
    let devices = AdbDeviceParser.parse(output)
    XCTAssertEqual(devices.count, 5)

    XCTAssertEqual(devices[0].serial, "RZCW916NELW")
    XCTAssertEqual(devices[0].transport, .usb)
    XCTAssertEqual(devices[0].state, .ready)
    XCTAssertEqual(devices[0].displayName, "SM A346E")

    XCTAssertEqual(devices[1].serial, "192.168.1.42:5555")
    XCTAssertEqual(devices[1].transport, .wireless)
    XCTAssertEqual(devices[1].state, .ready)

    XCTAssertEqual(devices[2].transport, .wireless)
    XCTAssertEqual(devices[2].displayName, "Pixel 9")

    XCTAssertEqual(devices[3].serial, "TEST1234")
    XCTAssertEqual(devices[3].state, .unauthorized)
    XCTAssertEqual(devices[3].displayName, "TEST1234")

    XCTAssertEqual(devices[4].transport, .wireless)
    XCTAssertEqual(devices[4].state, .offline)

    var namedUsb = devices[0]
    namedUsb.friendlyName = "Galaxy A34 5G"
    XCTAssertEqual(namedUsb.displayName, "Galaxy A34 5G")
    XCTAssertEqual(namedUsb.connectionDetail, "USB · SM A346E")
    XCTAssertEqual(devices[1].connectionDetail, "Wi-Fi · 192.168.1.42")
    XCTAssertEqual(devices[2].connectionDetail, "Wi-Fi")
  }

  func testAdbWifiIpAndInputSanitization() {
    let route = """
    127.0.0.0/8 dev lo scope link src 127.0.0.1
    10.0.0.0/24 dev rmnet_data0 proto kernel scope link src 10.0.0.7
    169.254.0.0/16 dev wlan0 proto kernel scope link src 169.254.12.3
    192.168.1.0/24 dev wlan0 proto kernel scope link src 192.168.1.42
    """
    XCTAssertEqual(AdbDeviceParser.parseWifiIPv4(route), "192.168.1.42")
    XCTAssertNil(AdbDeviceParser.parseWifiIPv4("127.0.0.0/8 dev lo src 127.0.0.1"))

    XCTAssertEqual(AdbDeviceParser.sanitizeHostPort(" 192.168.1.42:5555 \n"), "192.168.1.42:5555")
    XCTAssertNil(AdbDeviceParser.sanitizeHostPort("192.168.1.42"))
    XCTAssertNil(AdbDeviceParser.sanitizeHostPort("192.168.1.42:0"))
    XCTAssertNil(AdbDeviceParser.sanitizeHostPort("--help:5555"))
    XCTAssertNil(AdbDeviceParser.sanitizeHostPort("-H:5555"))
    XCTAssertNil(AdbDeviceParser.sanitizeHostPort("192.168.1.42:5555; rm -rf /"))

    XCTAssertEqual(AdbDeviceParser.sanitizePairingCode("123 456"), "123456")
    XCTAssertNil(AdbDeviceParser.sanitizePairingCode("12345"))
  }

  func testAdbDeviceControllerExecutesWirelessUpgradeAndPairing() async throws {
    let fake = FakeAdbRunner { _, args in
      if args == ["devices", "-l"] {
        return AdbProcessOutput(exitCode: 0, stdout: "List of devices attached\nRZCW916NELW device model:SM_A346E\n", stderr: "", timedOut: false)
      }
      if args == ["-s", "RZCW916NELW", "shell", "ip", "route"] {
        return AdbProcessOutput(exitCode: 0, stdout: "192.168.1.0/24 dev wlan0 src 192.168.1.42\n", stderr: "", timedOut: false)
      }
      if args == ["-s", "RZCW916NELW", "tcpip", "5555"] {
        return AdbProcessOutput(exitCode: 0, stdout: "restarting in TCP mode port: 5555\n", stderr: "", timedOut: false)
      }
      if args == ["connect", "192.168.1.42:5555"] {
        return AdbProcessOutput(exitCode: 0, stdout: "connected to 192.168.1.42:5555\n", stderr: "", timedOut: false)
      }
      if args == ["pair", "192.168.1.42:37123", "654321"] {
        return AdbProcessOutput(exitCode: 0, stdout: "Successfully paired to 192.168.1.42:37123\n", stderr: "", timedOut: false)
      }
      if args == ["connect", "192.168.1.99:5555"] {
        return AdbProcessOutput(exitCode: 0, stdout: "unable to connect to 192.168.1.99:5555: Connection refused\n", stderr: "", timedOut: false)
      }
      if args == ["-s", "RZCW916NELW", "shell", "settings", "get", "global", "device_name"] {
        return AdbProcessOutput(exitCode: 0, stdout: "Anish's Galaxy A34\n", stderr: "", timedOut: false)
      }
      return AdbProcessOutput(exitCode: 1, stdout: "", stderr: "unexpected command", timedOut: false)
    }

    let controller = AdbDeviceController(runner: fake)
    let adbURL = URL(fileURLWithPath: "/usr/bin/true")

    let devices = try await controller.listDevices(adbURL: adbURL)
    XCTAssertEqual(devices.count, 1)
    XCTAssertEqual(devices[0].serial, "RZCW916NELW")

    let friendlyName = await controller.resolveFriendlyName(adbURL: adbURL, serial: "RZCW916NELW")
    XCTAssertEqual(friendlyName, "Anish's Galaxy A34")

    let endpoint = try await controller.switchToWireless(adbURL: adbURL, serial: "RZCW916NELW")
    XCTAssertEqual(endpoint, "192.168.1.42:5555")

    try await controller.pairWireless(adbURL: adbURL, endpoint: "192.168.1.42:37123", code: "654 321")

    do {
      try await controller.connectWireless(adbURL: adbURL, endpoint: "192.168.1.99:5555")
      XCTFail("Expected connect failure for unable-to-connect stdout")
    } catch let error as AdbCommandError {
      if case .commandFailed(let detail) = error {
        XCTAssertTrue(detail.contains("unable to connect"))
      } else {
        XCTFail("Unexpected error \(error)")
      }
    }
  }

  func testScrcpyOptionsPersistenceAndDeterministicArguments() throws {
    let suite = "aniCe.ScrcpyOptionsTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    var opts = ScrcpyOptions()
    opts.resolution = .p1080
    opts.maxFps = .fps90
    opts.bitrate = .mbps16
    opts.videoCodec = .h265
    opts.forwardAudio = false
    opts.turnScreenOff = true
    opts.stayAwake = true
    opts.alwaysOnTop = true
    opts.borderless = true
    opts.showTouches = true
    opts.useUhidKeyboard = true
    opts.save(to: defaults)

    let loaded = ScrcpyOptions.load(from: defaults)
    XCTAssertEqual(loaded, opts)

    let usbDevice = AdbDevice(serial: "RZCW916NELW", state: .ready, transport: .usb, model: "SM_A346E")
    let usbArgs = loaded.buildArguments(for: usbDevice)
    XCTAssertEqual(usbArgs, [
      "-s", "RZCW916NELW",
      "--window-title", "SM A346E — scrcpy",
      "-m", "1080",
      "--max-fps", "90",
      "-b", "16M",
      "--video-codec", "h265",
      "--no-audio",
      "--turn-screen-off",
      "--stay-awake",
      "--always-on-top",
      "--window-borderless",
      "--show-touches",
      "--keyboard=uhid"
    ])

    let wifiDevice = AdbDevice(serial: "192.168.1.42:5555", state: .ready, transport: .wireless, model: "SM_A346E")
    let wifiArgs = loaded.buildArguments(for: wifiDevice)
    XCTAssertFalse(wifiArgs.contains("--stay-awake"), "Wireless devices should omit USB-only --stay-awake")

    var nativeUnlimited = ScrcpyOptions()
    nativeUnlimited.resolution = .native
    nativeUnlimited.maxFps = .unlimited
    let nativeArgs = nativeUnlimited.buildArguments(for: wifiDevice)
    XCTAssertFalse(nativeArgs.contains("-m"))
    XCTAssertFalse(nativeArgs.contains("--max-fps"))
    XCTAssertFalse(nativeArgs.contains("--no-audio"))
  }

  @MainActor func testScrcpyLauncherErrorMapping() {
    XCTAssertNil(ScrcpyLauncher.mapErrorMessage(stderr: "", exitCode: 0))
    XCTAssertTrue(ScrcpyLauncher.mapErrorMessage(stderr: "ERROR: Device is unauthorized", exitCode: 1)?.contains("Allow USB debugging") == true)
    XCTAssertTrue(ScrcpyLauncher.mapErrorMessage(stderr: "adb: device offline", exitCode: 1)?.contains("offline") == true)
    XCTAssertTrue(ScrcpyLauncher.mapErrorMessage(stderr: "WARN: Audio capture not supported before Android 11", exitCode: 1)?.contains("Android 11") == true)
    XCTAssertTrue(ScrcpyLauncher.mapErrorMessage(stderr: "ERROR: MediaCodec h265 encoder failed", exitCode: 1)?.contains("H.264") == true)
    XCTAssertTrue(ScrcpyLauncher.mapErrorMessage(stderr: "ERROR: Could not find any ADB device", exitCode: 1)?.contains("ADB") == true)
  }

  func testManagedToolchainDetectionAndRemoval() async throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("anice-toolchain-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

    let manager = AdbToolchainManager(managedDirectory: tempRoot)
    let empty = await manager.detectInstallation(searchSystemPaths: [])
    XCTAssertNil(empty)

    for binary in ["scrcpy", "adb"] {
      let url = tempRoot.appendingPathComponent(binary)
      try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    try Data([0x50, 0x4B]).write(to: tempRoot.appendingPathComponent("scrcpy-server"))
    let meta = AdbToolchainMetadata(tag: "v5.1", assetName: "scrcpy-macos-aarch64-v5.1.tar.gz", sha256: "abc", installedAt: Date())
    try JSONEncoder().encode(meta).write(to: tempRoot.appendingPathComponent("install-meta.json"))

    let detected = await manager.detectInstallation(searchSystemPaths: [])
    XCTAssertEqual(detected?.source, .managed)
    XCTAssertEqual(detected?.version, "v5.1")
    XCTAssertEqual(detected?.displayVersion, "v5.1")
    XCTAssertEqual(detected?.serverURL?.lastPathComponent, "scrcpy-server")

    try manager.removeManagedInstallation()
    let afterRemoval = await manager.detectInstallation(searchSystemPaths: [])
    XCTAssertNil(afterRemoval)
  }

  @MainActor func testAdvancedDestinationAndSettingsCategory() {
    XCTAssertEqual(MacSettingsCategory.category(for: "advanced"), .features)
    XCTAssertEqual(AppDestination.advanced.symbol, "wrench.and.screwdriver")
    XCTAssertFalse(AppDestination.primary.contains(.advanced))
    let navigation = ConnectionNavigation()
    navigation.select(.advanced)
    XCTAssertEqual(navigation.destination, .advanced)
    XCTAssertTrue(GuideTopicEntry.allEntries.contains(where: { $0.topic == .advancedScrcpy }))
  }

  func testRemoteScrcpyWireRoundTripAndBounds() throws {
    let messages: [RemoteScrcpyMessage] = [
      .capability(enabled: true),
      .capability(enabled: false),
      .query(deviceModel: "SM-A346E"),
      .status(state: .ready, transport: .usb, detail: ""),
      .status(state: .running, transport: .wireless, detail: ""),
      .status(state: .error, transport: .none, detail: "Tap Allow USB debugging on your phone."),
      .command(action: .start, deviceModel: "SM-A346E"),
      .command(action: .stop, deviceModel: "SM-A346E"),
    ]
    for message in messages {
      let encoded = try message.encode()
      let decoded = try RemoteScrcpyMessage.decode(encoded)
      XCTAssertEqual(decoded, message)
    }

    let longDetail = String(repeating: "x", count: 400)
    let encodedLong = try RemoteScrcpyMessage.status(state: .error, transport: .none, detail: longDetail).encode()
    if case .status(.error, .none, let decodedDetail, _) = try RemoteScrcpyMessage.decode(encodedLong) {
      XCTAssertEqual(decodedDetail.utf8.count, 256)
    } else {
      XCTFail("Expected truncated status decode")
    }

    let unrelated = try SessionCbor.encode(.array([.text("aniCe find device"), .integer(1), .integer(1), .array([])]))
    XCTAssertNil(try RemoteScrcpyMessage.decode(unrelated))
    XCTAssertNil(try RemoteScrcpyMessage.decode(Data([0xFF, 0xFE])))

    let badKind = try SessionCbor.encode(.array([.text(RemoteScrcpyMessage.tag), .integer(1), .integer(99), .array([])]))
    XCTAssertThrowsError(try RemoteScrcpyMessage.decode(badKind))
  }

  @MainActor func testRemoteScrcpyModelMatchingPrefersUsbAndRespectsOptIn() throws {
    let suite = "aniCe.RemoteScrcpyTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let usb = AdbDevice(serial: "RZCW916NELW", state: .ready, transport: .usb, model: "SM_A346E")
    let wifi = AdbDevice(serial: "adb-RZCW916NELW-abc._adb-tls-connect._tcp", state: .ready, transport: .wireless, model: "SM_A346E")
    let other = AdbDevice(serial: "PIXEL9", state: .ready, transport: .usb, model: "Pixel_9")

    XCTAssertTrue(usb.matchesAndroidModel("SM-A346E"))
    XCTAssertTrue(wifi.matchesAndroidModel("SM A346E"))
    XCTAssertFalse(other.matchesAndroidModel("SM-A346E"))

    let model = MacAdvancedModel(storage: defaults)
    XCTAssertFalse(model.advancedToolsEnabled)
    XCTAssertEqual(model.resolveMatchingDevice(forAndroidModel: "SM-A346E", in: [other, wifi, usb]), usb)
    XCTAssertEqual(model.resolveMatchingDevice(forAndroidModel: "SM-A346E", in: [other, wifi]), wifi)
    XCTAssertNil(model.resolveMatchingDevice(forAndroidModel: "SM-A346E", in: [other]))
  }

  func testAdbProcessRunnerDoesNotHangOnInheritedChildFD() async throws {
    let runner = AdbProcessRunner()
    let start = ContinuousClock.now
    let result = try await runner.run(
      executableURL: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "echo ok; echo warn >&2; (sleep 2) &"],
      timeout: .seconds(5)
    )
    let elapsed = ContinuousClock.now - start
    XCTAssertTrue(result.succeeded)
    XCTAssertFalse(result.timedOut)
    XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "ok")
    XCTAssertEqual(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines), "warn")
    XCTAssertLessThan(elapsed, .milliseconds(1500))
  }

  @MainActor func testEnsureToolchainCheckedForceRefreshesAfterManagedRemoval() async throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("anice-model-refresh-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

    for binary in ["scrcpy", "adb"] {
      let url = tempRoot.appendingPathComponent(binary)
      try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    try Data([0x50, 0x4B]).write(to: tempRoot.appendingPathComponent("scrcpy-server"))
    let meta = AdbToolchainMetadata(tag: "v9.9", assetName: "scrcpy.tar.gz", sha256: "abc", installedAt: Date())
    try JSONEncoder().encode(meta).write(to: tempRoot.appendingPathComponent("install-meta.json"))

    let suite = "aniCe.ToolchainRefresh.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let manager = AdbToolchainManager(managedDirectory: tempRoot)
    let model = MacAdvancedModel(toolchainManager: manager, storage: defaults)
    await model.ensureToolchainChecked()
    XCTAssertEqual(model.installation?.source, .managed)

    try manager.removeManagedInstallation()
    await model.ensureToolchainChecked(force: true)
    XCTAssertNotEqual(model.installation?.source, .managed)
  }

  func testToolchainDownloadBlocksUntrustedRedirect() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [UntrustedRedirectURLProtocol.self]
    let session = URLSession(configuration: config)
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("anice-redirect-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let manager = AdbToolchainManager(managedDirectory: tempRoot, urlSession: session)
    let release = try ScrcpyReleaseSelector.releaseInfo(forTag: "v3.3", archToken: "aarch64")

    do {
      _ = try await manager.downloadAndInstall(release: release) { _, _ in }
      XCTFail("Expected untrusted redirect to be rejected")
    } catch let error as AdbToolchainError {
      XCTAssertEqual(error, .untrustedDownloadHost("evil.example.com"))
    }
  }

  @MainActor func testRemoteScrcpyDualTransportRoundTripAndDeviceSelection() throws {
    let status = RemoteScrcpyMessage.status(state: .ready, transport: .usb, detail: "", availableTransports: 3)
    XCTAssertEqual(try RemoteScrcpyMessage.decode(try status.encode()), status)

    let command = RemoteScrcpyMessage.command(action: .start, deviceModel: "SM-A346E", preferredTransport: .wireless)
    XCTAssertEqual(try RemoteScrcpyMessage.decode(try command.encode()), command)

    let model = MacAdvancedModel()
    let usb = AdbDevice(serial: "RZCW916NELW", state: .ready, transport: .usb, model: "SM_A346E")
    let wifi = AdbDevice(serial: "192.168.1.42:5555", state: .ready, transport: .wireless, model: "SM_A346E")

    XCTAssertEqual(
      model.resolveMatchingDevice(forAndroidModel: "SM-A346E", preferredTransport: .wireless, in: [usb, wifi])?.serial,
      wifi.serial
    )
    XCTAssertEqual(
      model.resolveMatchingDevice(forAndroidModel: "SM-A346E", preferredTransport: .usb, in: [usb, wifi])?.serial,
      usb.serial
    )
  }

  func testTrackDevicesFrameParserHandlesFramesChunksEmptyAndDaemonBanner() {
    var parser = AdbTrackDevicesFrameParser()

    // Empty device list frame ("0000")
    XCTAssertEqual(parser.append(Data("0000".utf8)), 1)

    // Daemon startup banner lines followed by a length-prefixed frame split across chunks.
    let payload = "RZCW916NELW\tdevice\n"
    let frame = String(format: "%04x%@", payload.utf8.count, payload)
    let banner = "* daemon not running; starting now at tcp:5037\n* daemon started successfully\n"
    let combined = Data((banner + frame).utf8)
    let split = combined.count - 5

    XCTAssertEqual(parser.append(combined.prefix(split)), 0)
    XCTAssertEqual(parser.append(combined.dropFirst(split)), 1)

    // Two frames arriving in one chunk.
    let twoFrames = Data((frame + "0000").utf8)
    XCTAssertEqual(parser.append(twoFrames), 2)
  }

  @MainActor func testRemoteScrcpyAccessControlBlocksRemoteStartWhenDisabled() async throws {
    let suiteName = "AdvancedScrcpyTests.access.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.set(true, forKey: "ui.advancedToolsEnabled")
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("anice-remote-access-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    for binary in ["scrcpy", "adb"] {
      let url = tempRoot.appendingPathComponent(binary)
      try "#!/bin/sh\nif [ \"$1\" = \"devices\" ]; then echo \"List of devices attached\"; fi\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    let model = MacAdvancedModel(
      toolchainManager: AdbToolchainManager(managedDirectory: tempRoot),
      storage: defaults
    )
    model.allowRemoteScrcpy = false

    let features = FeatureDispatch()
    features.register(model)
    let peerJSON = """
    {
      "identitySchemaVersion": 1,
      "deviceId": "11111111-2222-4333-8444-555555555555",
      "deviceName": "Pixel 9",
      "platform": "android",
      "algorithm": "ECDSA_P256_SHA256",
      "publicKey": "AQID",
      "fingerprint": "\(String(repeating: "b", count: 64))"
    }
    """
    let peer = try JSONDecoder().decode(DeviceIdentity.self, from: Data(peerJSON.utf8))
    let descriptor = ChannelDescriptor(instance: "adv-lan", transport: "lan", peer: peer, maximumDataBytes: 65536)
    var sent = [RemoteScrcpyMessage]()
    features.available(descriptor) { bytes in
      if let msg = try? RemoteScrcpyMessage.decode(bytes) {
        sent.append(msg)
      }
    }
    try await Task.sleep(for: .milliseconds(20))

    let handling = await features.handle(
      try RemoteScrcpyMessage.command(action: .start, deviceModel: "Pixel 9").encode(),
      transport: "lan",
      instance: "adv-lan"
    )
    XCTAssertEqual(handling, .handled)
    for _ in 0..<40 {
      if sent.contains(where: { if case .status = $0 { return true }; return false }) { break }
      try await Task.sleep(for: .milliseconds(25))
    }

    let reply = try XCTUnwrap(sent.last { if case .status = $0 { return true }; return false })
    guard case .status(let state, _, let detail, _) = reply else {
      return XCTFail("Expected status reply")
    }
    XCTAssertEqual(state, .unavailable)
    XCTAssertTrue(detail.contains("disabled"))
  }

  @MainActor func testReadyScrcpyDevicesMatchesTargetPeerWithoutWrongDeviceFallback() async throws {
    let suiteName = "AdvancedScrcpyTests.peerMatch.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.set(true, forKey: "ui.advancedToolsEnabled")
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("anice-peer-match-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    let adbScript = """
    #!/bin/sh
    if [ "$1" = "devices" ]; then
      echo "List of devices attached"
      echo "SER_OTHER device usb:1-1 product:p9 model:Pixel_9 device:tokay transport_id:1"
      echo "SER_TARGET device usb:1-2 product:a34x model:SM_A346E device:a34x transport_id:2"
    fi
    exit 0
    """
    try adbScript.write(to: tempRoot.appendingPathComponent("adb"), atomically: true, encoding: .utf8)
    try "#!/bin/sh\nexit 0\n".write(to: tempRoot.appendingPathComponent("scrcpy"), atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempRoot.appendingPathComponent("adb").path)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempRoot.appendingPathComponent("scrcpy").path)
    try Data([0x50, 0x4B]).write(to: tempRoot.appendingPathComponent("scrcpy-server"))
    let meta = AdbToolchainMetadata(tag: "v5.1", assetName: "scrcpy-macos-aarch64-v5.1.tar.gz", sha256: "abc", installedAt: Date())
    try JSONEncoder().encode(meta).write(to: tempRoot.appendingPathComponent("install-meta.json"))

    let model = MacAdvancedModel(
      toolchainManager: AdbToolchainManager(managedDirectory: tempRoot),
      storage: defaults
    )
    await model.ensureToolchainChecked(force: true)
    await model.refreshDevices()
    XCTAssertEqual(model.devices.count, 2)

    let renamedTargetJSON = """
    {
      "identitySchemaVersion": 1,
      "deviceId": "11111111-2222-4333-8444-555555555555",
      "deviceName": "My Renamed Phone",
      "platform": "android",
      "algorithm": "ECDSA_P256_SHA256",
      "publicKey": "AQID",
      "fingerprint": "\(String(repeating: "c", count: 64))"
    }
    """
    let renamedTarget = try JSONDecoder().decode(DeviceIdentity.self, from: Data(renamedTargetJSON.utf8))

    // Renamed peer with no queried model must NOT fall back to the unrelated Pixel_9 device.
    let beforeQuery = model.readyScrcpyDevices(forPeer: renamedTarget)
    XCTAssertNil(beforeQuery.usb)
    XCTAssertNil(beforeQuery.wireless)

    // Standalone (peer == nil) with two distinct ready phones must not pick an arbitrary one.
    let ambiguous = model.readyScrcpyDevices(forPeer: nil)
    XCTAssertNil(ambiguous.usb)
    XCTAssertNil(ambiguous.wireless)

    // Once the renamed phone queries its Build.MODEL, readyScrcpyDevices resolves its exact ADB device.
    let features = FeatureDispatch()
    features.register(model)
    let descriptor = ChannelDescriptor(instance: "match-lan", transport: "lan", peer: renamedTarget, maximumDataBytes: 65536)
    features.available(descriptor) { _ in }
    try await Task.sleep(for: .milliseconds(20))
    _ = await features.handle(
      try RemoteScrcpyMessage.query(deviceModel: "SM-A346E").encode(),
      transport: "lan",
      instance: "match-lan"
    )
    let afterQuery = model.readyScrcpyDevices(forPeer: renamedTarget)
    XCTAssertEqual(afterQuery.usb?.serial, "SER_TARGET")
  }
}

private final class UntrustedRedirectURLProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else { return }
    let redirectTarget = URL(string: "https://evil.example.com/payload")!
    let response = HTTPURLResponse(
      url: url,
      statusCode: 302,
      httpVersion: "HTTP/1.1",
      headerFields: ["Location": redirectTarget.absoluteString]
    )!
    client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: redirectTarget), redirectResponse: response)
  }

  override func stopLoading() {}
}

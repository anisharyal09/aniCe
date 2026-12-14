// SPDX-License-Identifier: GPL-3.0-or-later
// Supervises separate native scrcpy windows launched from aniCe and maps failures to clear messages.
import Foundation

struct ScrcpySessionExit: Sendable, Equatable {
  let serial: String
  let exitCode: Int32
  let errorMessage: String?
}

@MainActor final class ScrcpyLauncher {
  private struct RunningSession {
    let process: Process
    let stderrPipe: Pipe
  }

  private var sessions: [String: RunningSession] = [:]
  var onSessionEnded: (ScrcpySessionExit) -> Void = { _ in }

  var runningSerials: Set<String> { Set(sessions.keys) }

  func isRunning(serial: String) -> Bool {
    sessions[serial] != nil
  }

  func launch(
    device: AdbDevice,
    installation: AdbToolchainInstallation,
    options: ScrcpyOptions
  ) throws {
    guard sessions[device.serial] == nil else { return }
    guard FileManager.default.isExecutableFile(atPath: installation.scrcpyURL.path) else {
      throw AdbProcessError.executableNotFound(installation.scrcpyURL.path)
    }

    let process = Process()
    process.executableURL = installation.scrcpyURL
    process.arguments = options.buildArguments(for: device)
    process.currentDirectoryURL = installation.installDirectory

    var environment = ProcessInfo.processInfo.environment
    environment["ADB"] = installation.adbURL.path
    if let serverURL = installation.serverURL {
      environment["SCRCPY_SERVER_PATH"] = serverURL.path
    }
    process.environment = environment

    let stderrPipe = Pipe()
    process.standardError = stderrPipe
    process.standardOutput = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice

    let collector = ScrcpyStderrCollector(limit: 64 * 1024)
    stderrPipe.fileHandleForReading.readabilityHandler = { handle in
      let data = handle.availableData
      if data.isEmpty {
        handle.readabilityHandler = nil
      } else {
        collector.append(data)
      }
    }

    let serial = device.serial
    let expectedStopFlag = StopIntentFlag()

    process.terminationHandler = { [weak self] terminated in
      stderrPipe.fileHandleForReading.readabilityHandler = nil
      if let rest = try? stderrPipe.fileHandleForReading.readToEnd(), !rest.isEmpty {
        collector.append(rest)
      }
      let stderrText = String(decoding: collector.snapshot(), as: UTF8.self)
      let status = terminated.terminationStatus
      let userStopped = expectedStopFlag.wasStopped
      let mappedError: String? = userStopped
        ? nil
        : Self.mapErrorMessage(stderr: stderrText, exitCode: status)

      Task { @MainActor [weak self] in
        guard let self else { return }
        // Only remove if this exact process still owns the slot.
        if self.sessions[serial]?.process === terminated {
          self.sessions.removeValue(forKey: serial)
        }
        self.onSessionEnded(ScrcpySessionExit(serial: serial, exitCode: status, errorMessage: mappedError))
      }
    }

    do {
      try process.run()
    } catch {
      stderrPipe.fileHandleForReading.readabilityHandler = nil
      throw AdbProcessError.launchFailed(error.localizedDescription)
    }

    stopFlags[serial] = expectedStopFlag
    sessions[serial] = RunningSession(process: process, stderrPipe: stderrPipe)
  }

  private var stopFlags: [String: StopIntentFlag] = [:]

  func stop(serial: String) {
    guard let session = sessions.removeValue(forKey: serial) else { return }
    stopFlags.removeValue(forKey: serial)?.markStopped()
    terminateProcess(session.process)
  }

  func stopAll() {
    let active = sessions
    sessions.removeAll()
    for flag in stopFlags.values {
      flag.markStopped()
    }
    stopFlags.removeAll()
    for session in active.values {
      terminateProcess(session.process)
    }
  }

  private func terminateProcess(_ process: Process) {
    guard process.isRunning else { return }
    let pid = process.processIdentifier
    process.terminate()
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6) {
      if process.isRunning {
        kill(pid, SIGKILL)
      }
    }
  }

  nonisolated static func mapErrorMessage(stderr: String, exitCode: Int32) -> String? {
    guard exitCode != 0 else { return nil }
    let lower = stderr.lowercased()
    if lower.contains("unauthorized") {
      return "USB debugging is unauthorized. Tap Allow USB debugging on your phone, then try again."
    }
    if lower.contains("device offline") || lower.contains("device '\n'") {
      return "This device went offline. Reconnect USB or Wireless ADB and refresh devices."
    }
    if lower.contains("audio capture") || lower.contains("android 11") || lower.contains("no audio") && lower.contains("error") {
      return "Phone audio forwarding requires Android 11 or newer. Turn off Forward phone audio and try again."
    }
    if lower.contains("h265") || lower.contains("hevc") || lower.contains("mediacodec") || lower.contains("encoder") {
      return "The phone rejected the selected video codec or encoder settings. Switch Video codec to H.264 or lower resolution and try again."
    }
    if lower.contains("could not find any adb device") || lower.contains("not found") && lower.contains("device") {
      return "ADB could not find this device. Check the cable or wireless connection and refresh."
    }
    if lower.contains("address already in use") || lower.contains("port") && lower.contains("failed") {
      return "Could not forward the ADB socket. Try stopping other scrcpy windows and retry."
    }
    let lines = stderr
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    if let errorLine = lines.last(where: { $0.localizedCaseInsensitiveContains("error:") }) {
      return errorLine
    }
    if let lastLine = lines.last {
      return "scrcpy exited unexpectedly: \(lastLine)"
    }
    return "scrcpy exited with status \(exitCode)."
  }
}

private final class ScrcpyStderrCollector: @unchecked Sendable {
  private let lock = NSLock()
  private let limit: Int
  private var buffer = Data()

  init(limit: Int) { self.limit = limit }

  func append(_ data: Data) {
    lock.lock()
    defer { lock.unlock() }
    let remaining = limit - buffer.count
    guard remaining > 0 else { return }
    buffer.append(data.prefix(remaining))
  }

  func snapshot() -> Data {
    lock.lock()
    defer { lock.unlock() }
    return buffer
  }
}

private final class StopIntentFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var stopped = false

  var wasStopped: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stopped
  }

  func markStopped() {
    lock.lock()
    stopped = true
    lock.unlock()
  }
}

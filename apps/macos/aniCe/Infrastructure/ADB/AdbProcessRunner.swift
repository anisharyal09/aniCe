// SPDX-License-Identifier: GPL-3.0-or-later
// Runs bounded child processes for ADB and toolchain management without shell interpolation.
import Darwin
import Foundation

struct AdbProcessOutput: Sendable, Equatable {
  let exitCode: Int32
  let stdout: String
  let stderr: String
  let timedOut: Bool

  var succeeded: Bool { !timedOut && exitCode == 0 }
}

enum AdbProcessError: LocalizedError, Equatable {
  case executableNotFound(String)
  case launchFailed(String)

  var errorDescription: String? {
    switch self {
    case .executableNotFound(let path): return "Executable not found at \(path)."
    case .launchFailed(let detail): return "Could not launch process: \(detail)"
    }
  }
}

protocol AdbProcessRunning: Sendable {
  func run(
    executableURL: URL,
    arguments: [String],
    environment: [String: String]?,
    timeout: Duration
  ) async throws -> AdbProcessOutput
}

extension AdbProcessRunning {
  func run(
    executableURL: URL,
    arguments: [String],
    environment: [String: String]? = nil,
    timeout: Duration = .seconds(15)
  ) async throws -> AdbProcessOutput {
    try await run(executableURL: executableURL, arguments: arguments, environment: environment, timeout: timeout)
  }
}

struct AdbProcessRunner: AdbProcessRunning {
  private static let maxCaptureBytes = 256 * 1024

  func run(
    executableURL: URL,
    arguments: [String],
    environment: [String: String]?,
    timeout: Duration
  ) async throws -> AdbProcessOutput {
    guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
      throw AdbProcessError.executableNotFound(executableURL.path)
    }

    let process = Process()
    process.executableURL = executableURL
    process.arguments = arguments
    if let environment {
      var merged = ProcessInfo.processInfo.environment
      for (key, value) in environment { merged[key] = value }
      process.environment = merged
    }

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    process.standardInput = FileHandle.nullDevice

    let stdoutCapture = PipeCapture(handle: stdoutPipe.fileHandleForReading, limit: Self.maxCaptureBytes)
    let stderrCapture = PipeCapture(handle: stderrPipe.fileHandleForReading, limit: Self.maxCaptureBytes)
    let state = ProcessWaitState()

    process.terminationHandler = { terminated in
      stdoutCapture.finish()
      stderrCapture.finish()
      state.complete(exitCode: terminated.terminationStatus)
    }

    do {
      try process.run()
    } catch {
      process.terminationHandler = nil
      stdoutCapture.finish()
      stderrCapture.finish()
      throw AdbProcessError.launchFailed(error.localizedDescription)
    }

    // Close parent write ends immediately so EOF reflects child-side writers only.
    try? stdoutPipe.fileHandleForWriting.close()
    try? stderrPipe.fileHandleForWriting.close()

    return await withTaskCancellationHandler {
      let exitCode: Int32 = await withCheckedContinuation { continuation in
        let timeoutTask = Task.detached {
          try? await Task.sleep(for: timeout)
          guard !Task.isCancelled, state.markTimedOutIfRunning() else { return }
          if process.isRunning {
            process.terminate()
            try? await Task.sleep(for: .milliseconds(400))
            if process.isRunning {
              kill(process.processIdentifier, SIGKILL)
            }
          }
          try? await Task.sleep(for: .milliseconds(200))
          stdoutCapture.finish()
          stderrCapture.finish()
          state.complete(exitCode: -1)
        }
        state.attach(continuation: continuation, timeoutTask: timeoutTask)
      }

      return AdbProcessOutput(
        exitCode: exitCode,
        stdout: String(decoding: stdoutCapture.snapshot(), as: UTF8.self),
        stderr: String(decoding: stderrCapture.snapshot(), as: UTF8.self),
        timedOut: state.didTimeOut
      )
    } onCancel: {
      if process.isRunning { process.terminate() }
    }
  }
}

/// Captures bounded non-blocking output from a Pipe read handle on a single serial queue so reads
/// and descriptor closure never race (and inherited daemon write FDs can never block process exit).
final class PipeCapture: @unchecked Sendable {
  private let queue = DispatchQueue(label: "anice.adb.pipe-capture", qos: .utility)
  private let handle: FileHandle
  private let limit: Int
  private var source: DispatchSourceRead?
  private var buffer = Data()
  private var closed = false

  init(handle: FileHandle, limit: Int) {
    self.handle = handle
    self.limit = limit
    let fd = handle.fileDescriptor
    guard fd >= 0 else {
      closed = true
      return
    }
    let flags = fcntl(fd, F_GETFL)
    if flags >= 0 {
      _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }
    let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    readSource.setEventHandler { [weak self] in
      self?.readAvailableLocked()
    }
    readSource.setCancelHandler { [handle] in
      try? handle.close()
    }
    source = readSource
    readSource.resume()
  }

  func finish() {
    queue.sync {
      guard !closed else { return }
      readAvailableLocked()
      closeLocked()
    }
  }

  func snapshot() -> Data {
    queue.sync { buffer }
  }

  private func readAvailableLocked() {
    guard !closed else { return }
    let fd = handle.fileDescriptor
    guard fd >= 0 else {
      closeLocked()
      return
    }
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = Darwin.read(fd, &chunk, chunk.count)
      if count > 0 {
        let remaining = limit - buffer.count
        if remaining > 0 {
          buffer.append(contentsOf: chunk[0..<min(count, remaining)])
        }
      } else if count == 0 {
        closeLocked()
        return
      } else {
        if errno == EINTR { continue }
        return
      }
    }
  }

  private func closeLocked() {
    guard !closed else { return }
    closed = true
    let active = source
    source = nil
    active?.cancel()
  }
}

private final class ProcessWaitState: @unchecked Sendable {
  private let lock = NSLock()
  private var finished = false
  private var timedOut = false
  private var pendingExitCode: Int32?
  private var continuation: CheckedContinuation<Int32, Never>?
  private var timeoutTask: Task<Void, Never>?

  var didTimeOut: Bool {
    lock.withLock { timedOut }
  }

  func attach(continuation: CheckedContinuation<Int32, Never>, timeoutTask: Task<Void, Never>) {
    var readyCode: Int32?
    lock.lock()
    if let code = pendingExitCode {
      readyCode = code
      timeoutTask.cancel()
    } else {
      self.continuation = continuation
      self.timeoutTask = timeoutTask
    }
    lock.unlock()
    if let readyCode {
      continuation.resume(returning: readyCode)
    }
  }

  func markTimedOutIfRunning() -> Bool {
    lock.withLock {
      guard !finished else { return false }
      timedOut = true
      return true
    }
  }

  func complete(exitCode: Int32) {
    var cont: CheckedContinuation<Int32, Never>?
    var timeout: Task<Void, Never>?
    lock.lock()
    if !finished {
      finished = true
      timeout = timeoutTask
      timeoutTask = nil
      if let attached = continuation {
        cont = attached
        continuation = nil
      } else {
        pendingExitCode = exitCode
      }
    }
    lock.unlock()
    timeout?.cancel()
    cont?.resume(returning: exitCode)
  }
}

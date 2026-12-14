// SPDX-License-Identifier: GPL-3.0-or-later
// Runs bounded child processes for ADB and toolchain management without shell interpolation.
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
    case .executableNotFound(let path):
      return "Executable not found at \(path)."
    case .launchFailed(let detail):
      return "Could not launch process: \(detail)"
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
    environment: [String: String]? = nil,
    timeout: Duration = .seconds(15)
  ) async throws -> AdbProcessOutput {
    guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
      throw AdbProcessError.executableNotFound(executableURL.path)
    }

    let process = Process()
    process.executableURL = executableURL
    process.arguments = arguments
    if let environment {
      var merged = ProcessInfo.processInfo.environment
      for (key, value) in environment {
        merged[key] = value
      }
      process.environment = merged
    }

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    process.standardInput = FileHandle.nullDevice

    let stdoutCollector = BoundedDataCollector(limit: Self.maxCaptureBytes)
    let stderrCollector = BoundedDataCollector(limit: Self.maxCaptureBytes)

    stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
      let chunk = handle.availableData
      if chunk.isEmpty {
        handle.readabilityHandler = nil
      } else {
        stdoutCollector.append(chunk)
      }
    }
    stderrPipe.fileHandleForReading.readabilityHandler = { handle in
      let chunk = handle.availableData
      if chunk.isEmpty {
        handle.readabilityHandler = nil
      } else {
        stderrCollector.append(chunk)
      }
    }

    do {
      try process.run()
    } catch {
      stdoutPipe.fileHandleForReading.readabilityHandler = nil
      stderrPipe.fileHandleForReading.readabilityHandler = nil
      throw AdbProcessError.launchFailed(error.localizedDescription)
    }

    let state = ProcessWaitState()

    return await withTaskCancellationHandler {
      let exitCode: Int32 = await withCheckedContinuation { continuation in
        process.terminationHandler = { terminated in
          stdoutPipe.fileHandleForReading.readabilityHandler = nil
          stderrPipe.fileHandleForReading.readabilityHandler = nil
          // Drain any trailing buffered bytes after process exit.
          if let restOut = try? stdoutPipe.fileHandleForReading.readToEnd(), !restOut.isEmpty {
            stdoutCollector.append(restOut)
          }
          if let restErr = try? stderrPipe.fileHandleForReading.readToEnd(), !restErr.isEmpty {
            stderrCollector.append(restErr)
          }
          state.finish(exitCode: terminated.terminationStatus, continuation: continuation)
        }

        // Enforce timeout without blocking threads.
        Task.detached {
          try? await Task.sleep(for: timeout)
          if state.markTimedOutIfRunning() {
            if process.isRunning {
              process.terminate()
              try? await Task.sleep(for: .milliseconds(400))
              if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
              }
            }
          }
        }
      }

      let stdout = String(decoding: stdoutCollector.snapshot(), as: UTF8.self)
      let stderr = String(decoding: stderrCollector.snapshot(), as: UTF8.self)
      return AdbProcessOutput(
        exitCode: exitCode,
        stdout: stdout,
        stderr: stderr,
        timedOut: state.didTimeOut
      )
    } onCancel: {
      if process.isRunning {
        process.terminate()
      }
    }
  }
}

private final class BoundedDataCollector: @unchecked Sendable {
  private let lock = NSLock()
  private let limit: Int
  private var buffer = Data()

  init(limit: Int) {
    self.limit = limit
  }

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

private final class ProcessWaitState: @unchecked Sendable {
  private let lock = NSLock()
  private var finished = false
  private var timedOut = false

  var didTimeOut: Bool {
    lock.lock()
    defer { lock.unlock() }
    return timedOut
  }

  func markTimedOutIfRunning() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !finished else { return false }
    timedOut = true
    return true
  }

  func finish(exitCode: Int32, continuation: CheckedContinuation<Int32, Never>) {
    lock.lock()
    let alreadyFinished = finished
    finished = true
    lock.unlock()
    if !alreadyFinished {
      continuation.resume(returning: exitCode)
    }
  }
}

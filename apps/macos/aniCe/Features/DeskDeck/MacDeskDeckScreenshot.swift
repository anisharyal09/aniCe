// SPDX-License-Identifier: GPL-3.0-or-later
// Runs bounded direct macOS screencapture commands with Screen Recording gating and process cleanup.
import CoreGraphics
import Foundation

protocol DeskDeckScreenshotProcessHandle: AnyObject, Sendable {
  var isRunning: Bool { get }
  var terminationStatus: Int32 { get }
  var onTermination: (@Sendable (Int32) -> Void)? { get set }
  func terminate()
}

protocol DeskDeckScreenshotBackend {
  var isAvailable: Bool { get }
  var hasScreenRecordingAccess: Bool { get }
  func requestScreenRecordingAccess() -> Bool
  func spawn(arguments: [String]) throws -> any DeskDeckScreenshotProcessHandle
}

private final class SystemScreenshotProcessHandle: DeskDeckScreenshotProcessHandle, @unchecked Sendable {
  private let lock = NSLock()
  private let process: Process
  private var callback: (@Sendable (Int32) -> Void)?

  var onTermination: (@Sendable (Int32) -> Void)? {
    get { lock.withLock { callback } }
    set { lock.withLock { callback = newValue } }
  }

  var isRunning: Bool { process.isRunning }
  var terminationStatus: Int32 { process.terminationStatus }

  init(process: Process) {
    self.process = process
    process.terminationHandler = { [weak self] child in
      let handler = self?.lock.withLock { self?.callback }
      handler?(child.terminationStatus)
    }
  }

  func terminate() {
    guard process.isRunning else { return }
    process.terminate()
    let pid = process.processIdentifier
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [weak self] in
      guard let self, self.process.isRunning, self.process.processIdentifier == pid, pid > 0 else { return }
      _ = kill(pid, SIGKILL)
    }
  }
}

struct SystemDeskDeckScreenshotBackend: DeskDeckScreenshotBackend {
  private static let executablePath = "/usr/sbin/screencapture"

  var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: Self.executablePath) }
  var hasScreenRecordingAccess: Bool { CGPreflightScreenCaptureAccess() }
  func requestScreenRecordingAccess() -> Bool { CGRequestScreenCaptureAccess() }

  func spawn(arguments: [String]) throws -> any DeskDeckScreenshotProcessHandle {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: Self.executablePath)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let handle = SystemScreenshotProcessHandle(process: process)
    try process.run()
    return handle
  }
}

@MainActor final class MacDeskDeckScreenshotRunner {
  private let backend: any DeskDeckScreenshotBackend
  private let startupCheckDelay: Duration
  private let interactiveMaxLifetime: Duration
  private let fullCaptureExtraTimeout: TimeInterval

  private var isCapturingFull = false
  private var activeFullHandle: (any DeskDeckScreenshotProcessHandle)?
  private var activeInteractive: (id: UInt64, handle: any DeskDeckScreenshotProcessHandle)?
  private var lastInteractiveExit: (id: UInt64, code: Int32)?
  private var interactiveGeneration: UInt64 = 0
  private var interactiveWatchdog: Task<Void, Never>?

  init(
    backend: any DeskDeckScreenshotBackend = SystemDeskDeckScreenshotBackend(),
    startupCheckDelay: Duration = .milliseconds(150),
    interactiveMaxLifetime: Duration = .seconds(180),
    fullCaptureExtraTimeout: TimeInterval = 8.0
  ) {
    self.backend = backend
    self.startupCheckDelay = startupCheckDelay
    self.interactiveMaxLifetime = interactiveMaxLifetime
    self.fullCaptureExtraTimeout = fullCaptureExtraTimeout
  }

  var isAvailable: Bool { backend.isAvailable }
  var hasScreenRecordingAccess: Bool { backend.hasScreenRecordingAccess }

  @discardableResult func requestScreenRecordingAccess() -> Bool {
    backend.requestScreenRecordingAccess()
  }

  static func arguments(target: String, destination: String, delay: Int64) -> [String]? {
    let destFlag: String
    switch destination {
    case "default": destFlag = "-p"
    case "clipboard": destFlag = "-c"
    default: return nil
    }
    switch target {
    case "full":
      guard delay == 0 || delay == 3 || delay == 5 else { return nil }
      return ["-T", String(delay), destFlag]
    case "selection":
      guard delay == 0 else { return nil }
      return ["-i", "-s", destFlag]
    default:
      return nil
    }
  }

  func run(target: String, destination: String, delay: Int64) async -> Int64 {
    if target == "cancel" {
      guard destination.isEmpty, delay == -1 else { return 2 }
      return cancelInteractive() ? 0 : 5
    }
    guard isAvailable else { return 2 }
    guard let args = Self.arguments(target: target, destination: destination, delay: delay) else { return 2 }

    if target == "full" {
      guard hasScreenRecordingAccess else { return 3 }
      guard !isCapturingFull, activeInteractive == nil else { return 6 }
      return await runFullCapture(arguments: args, delay: delay)
    }

    if target == "selection" {
      guard !isCapturingFull else { return 6 }
      return await startInteractiveSelection(arguments: args)
    }

    return 2
  }

  func shutdown() {
    activeFullHandle?.terminate()
    activeFullHandle = nil
    isCapturingFull = false
    _ = cancelInteractive()
  }

  private func cancelInteractive() -> Bool {
    interactiveWatchdog?.cancel()
    interactiveWatchdog = nil
    guard let current = activeInteractive else { return false }
    activeInteractive = nil
    current.handle.onTermination = nil
    current.handle.terminate()
    return true
  }

  private func runFullCapture(arguments: [String], delay: Int64) async -> Int64 {
    isCapturingFull = true
    defer {
      isCapturingFull = false
      activeFullHandle = nil
    }
    let handle: any DeskDeckScreenshotProcessHandle
    do { handle = try backend.spawn(arguments: arguments) }
    catch { return 7 }
    activeFullHandle = handle

    let budget = TimeInterval(delay) + fullCaptureExtraTimeout
    @MainActor final class Waiter {
      var resumed = false
      var timeoutTask: Task<Void, Never>?
      let continuation: CheckedContinuation<Int32, Never>
      let handle: any DeskDeckScreenshotProcessHandle
      init(continuation: CheckedContinuation<Int32, Never>, handle: any DeskDeckScreenshotProcessHandle) {
        self.continuation = continuation
        self.handle = handle
      }
      func finish(_ code: Int32) {
        guard !resumed else { return }
        resumed = true
        timeoutTask?.cancel()
        handle.onTermination = nil
        continuation.resume(returning: code)
      }
    }
    let status: Int32 = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let waiter = Waiter(continuation: continuation, handle: handle)
        handle.onTermination = { code in
          Task { @MainActor in waiter.finish(code) }
        }
        if !handle.isRunning {
          waiter.finish(handle.terminationStatus)
          return
        }
        waiter.timeoutTask = Task { @MainActor in
          try? await Task.sleep(for: .seconds(budget))
          guard !Task.isCancelled, !waiter.resumed else { return }
          handle.terminate()
          waiter.finish(-1)
        }
      }
    } onCancel: {
      handle.terminate()
    }
    return status == 0 ? 0 : 7
  }

  private func startInteractiveSelection(arguments: [String]) async -> Int64 {
    _ = cancelInteractive()
    interactiveGeneration &+= 1
    let generation = interactiveGeneration
    let handle: any DeskDeckScreenshotProcessHandle
    do { handle = try backend.spawn(arguments: arguments) }
    catch { return 7 }

    lastInteractiveExit = nil
    if !handle.isRunning {
      return handle.terminationStatus == 0 ? 0 : 7
    }
    activeInteractive = (generation, handle)
    handle.onTermination = { [weak self] code in
      Task { @MainActor [weak self] in
        guard let self, self.activeInteractive?.id == generation else { return }
        self.lastInteractiveExit = (generation, code)
        self.activeInteractive = nil
        self.interactiveWatchdog?.cancel()
        self.interactiveWatchdog = nil
      }
    }
    interactiveWatchdog = Task { @MainActor [weak self] in
      try? await Task.sleep(for: self?.interactiveMaxLifetime ?? .seconds(180))
      guard !Task.isCancelled, let self, self.activeInteractive?.id == generation else { return }
      _ = self.cancelInteractive()
    }

    try? await Task.sleep(for: startupCheckDelay)
    if Task.isCancelled {
      if activeInteractive?.id == generation { _ = cancelInteractive() }
      return 6
    }
    if let exit = lastInteractiveExit, exit.id == generation {
      return exit.code == 0 ? 0 : 7
    }
    if activeInteractive?.id == generation {
      return handle.isRunning || handle.terminationStatus == 0 ? 0 : 7
    }
    return 0
  }
}

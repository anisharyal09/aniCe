// SPDX-License-Identifier: GPL-3.0-or-later
// Delivers optional native macOS notifications for active built-in mirroring and scrcpy sessions.
import Foundation
import Observation
@preconcurrency import UserNotifications

@Observable @MainActor final class ScreenMirroringNotificationPreferences {
  private let storage: UserDefaults?
  static let storageKey = "screenMirroring.notificationsEnabled"

  var enabled: Bool {
    didSet {
      storage?.set(enabled, forKey: Self.storageKey)
      changed()
    }
  }

  @ObservationIgnored var changed: () -> Void = {}

  init(storage: UserDefaults? = .standard) {
    self.storage = storage
    enabled = storage?.object(forKey: Self.storageKey) as? Bool ?? true
  }
}

@MainActor protocol ScreenMirroringNotificationCenter: AnyObject {
  func add(_ request: UNNotificationRequest) async throws
  func removeDeliveredNotifications(withIdentifiers identifiers: [String])
  func removePendingNotificationRequests(withIdentifiers identifiers: [String])
  func authorizationStatus() async -> UNAuthorizationStatus
}

extension UNUserNotificationCenter: ScreenMirroringNotificationCenter {
  func authorizationStatus() async -> UNAuthorizationStatus {
    await notificationSettings().authorizationStatus
  }
}

@MainActor final class MacScreenMirroringNotifier {
  nonisolated static let builtInCategory = "anice.mirroring.active"
  nonisolated static let stopBuiltInAction = "anice.mirroring.stop"
  nonisolated static let scrcpyCategory = "anice.scrcpy.active"
  nonisolated static let stopScrcpyAction = "anice.scrcpy.stop"
  nonisolated static let scrcpySerialUserInfoKey = "anice.scrcpy.serial"

  private static let builtInIdentifier = "anice-mirroring-builtin"
  private static let scrcpyIdentifierPrefix = "anice-scrcpy-"

  private let preferences: ScreenMirroringNotificationPreferences
  private let center: any ScreenMirroringNotificationCenter
  // Tracks delivered per-serial scrcpy notification IDs so clearScrcpy(serial: nil) can dismiss all of them.
  private var postedScrcpyIdentifiers = Set<String>()
  // Fencing tokens prevent a suspended authorizationStatus() check from posting after a clear.
  private var postGenerations: [String: UInt64] = [:]
  private var postTasks: [String: Task<Void, Never>] = [:]

  var onStopBuiltIn: @MainActor () -> Void = {}
  var onStopScrcpy: @MainActor (String?) -> Void = { _ in }
  var onOpenBuiltIn: @MainActor () -> Void = {}
  var onOpenScrcpy: @MainActor () -> Void = {}

  init(
    preferences: ScreenMirroringNotificationPreferences,
    center: any ScreenMirroringNotificationCenter = UNUserNotificationCenter.current()
  ) {
    self.preferences = preferences
    self.center = center
  }

  static var notificationCategories: Set<UNNotificationCategory> {
    let builtIn = UNNotificationCategory(
      identifier: builtInCategory,
      actions: [
        UNNotificationAction(
          identifier: stopBuiltInAction,
          title: "Stop mirroring",
          options: [.destructive]
        )
      ],
      intentIdentifiers: [],
      options: []
    )
    let scrcpy = UNNotificationCategory(
      identifier: scrcpyCategory,
      actions: [
        UNNotificationAction(
          identifier: stopScrcpyAction,
          title: "Stop scrcpy",
          options: [.destructive]
        )
      ],
      intentIdentifiers: [],
      options: []
    )
    return [builtIn, scrcpy]
  }

  func notifyBuiltInStarted(peerName: String, streamID: String) {
    guard preferences.enabled else { return }
    let content = UNMutableNotificationContent()
    content.title = "Screen Mirroring active"
    content.body = "Mirroring \(peerName) over encrypted LAN."
    content.categoryIdentifier = Self.builtInCategory
    content.interruptionLevel = .passive
    content.userInfo = ["anice.mirroring.stream": streamID]
    post(identifier: Self.builtInIdentifier, content: content)
  }

  func clearBuiltIn() {
    _ = bumpGeneration(for: Self.builtInIdentifier)
    center.removePendingNotificationRequests(withIdentifiers: [Self.builtInIdentifier])
    center.removeDeliveredNotifications(withIdentifiers: [Self.builtInIdentifier])
  }

  func notifyScrcpyStarted(deviceName: String, serial: String, triggeredRemotely: Bool) {
    guard preferences.enabled else { return }
    let identifier = Self.scrcpyIdentifier(for: serial)
    postedScrcpyIdentifiers.insert(identifier)
    let content = UNMutableNotificationContent()
    content.title = triggeredRemotely ? "scrcpy started from phone" : "scrcpy mirroring active"
    content.body = "Mirroring \(deviceName) via ADB."
    content.categoryIdentifier = Self.scrcpyCategory
    content.interruptionLevel = .passive
    content.userInfo = [Self.scrcpySerialUserInfoKey: serial]
    post(identifier: identifier, content: content)
  }

  func clearScrcpy(serial: String? = nil) {
    if let serial {
      let identifier = Self.scrcpyIdentifier(for: serial)
      _ = bumpGeneration(for: identifier)
      postedScrcpyIdentifiers.remove(identifier)
      center.removePendingNotificationRequests(withIdentifiers: [identifier])
      center.removeDeliveredNotifications(withIdentifiers: [identifier])
      return
    }
    let ids = Array(postedScrcpyIdentifiers)
    postedScrcpyIdentifiers.removeAll()
    guard !ids.isEmpty else { return }
    for id in ids { _ = bumpGeneration(for: id) }
    center.removePendingNotificationRequests(withIdentifiers: ids)
    center.removeDeliveredNotifications(withIdentifiers: ids)
  }

  /// Routes notification Stop actions and default tap-to-open callbacks back to the app models.
  func handleAction(category: String, action: String, identifier: String, scrcpySerial: String? = nil) {
    if category == Self.builtInCategory {
      if action == Self.stopBuiltInAction {
        onStopBuiltIn()
        clearBuiltIn()
      } else if action == UNNotificationDefaultActionIdentifier {
        onOpenBuiltIn()
      }
    } else if category == Self.scrcpyCategory {
      if action == Self.stopScrcpyAction {
        onStopScrcpy(scrcpySerial)
        clearScrcpy(serial: scrcpySerial)
      } else if action == UNNotificationDefaultActionIdentifier {
        onOpenScrcpy()
      }
    }
  }

  func clearAll() {
    clearBuiltIn()
    clearScrcpy(serial: nil)
  }

  private static func scrcpyIdentifier(for serial: String) -> String {
    scrcpyIdentifierPrefix + serial
  }

  private func bumpGeneration(for identifier: String) -> UInt64 {
    postTasks.removeValue(forKey: identifier)?.cancel()
    let next = (postGenerations[identifier] ?? 0) &+ 1
    postGenerations[identifier] = next
    return next
  }

  private func post(identifier: String, content: UNMutableNotificationContent) {
    let token = bumpGeneration(for: identifier)
    let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    postTasks[identifier] = Task { @MainActor [weak self] in
      guard let self else { return }
      let status = await self.center.authorizationStatus()
      guard !Task.isCancelled, self.postGenerations[identifier] == token,
        status == .authorized || status == .provisional else { return }
      try? await self.center.add(request)
      if self.postGenerations[identifier] != token {
        self.center.removePendingNotificationRequests(withIdentifiers: [identifier])
        self.center.removeDeliveredNotifications(withIdentifiers: [identifier])
      }
    }
  }
}

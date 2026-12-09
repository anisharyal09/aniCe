// SPDX-License-Identifier: GPL-3.0-or-later
// Owns the Mac release check, install state and user-visible prompts.
import AppKit
import Foundation
import Observation
import SwiftUI
import Network
import UserNotifications

@MainActor @Observable final class MacUpdateModel {
  static let shared = MacUpdateModel()
  private let discovery: MacReleaseDiscovery
  private let automaticLifecycleEnabled: Bool
  private let clearNotification: @MainActor () -> Void
  private(set) var release: AvailableMacRelease?
  private(set) var status = ""
  private(set) var recoveryMessage: String?
  private(set) var recoveryBannerDismissed = false
  private(set) var checking = false
  private(set) var installing = false
  private(set) var progress = 0.0
  private(set) var installError: String?
  var installProblem: String? { MacUpdateInstall.problem() }
  private var installTask: Task<Void, Never>?
  private var refreshTask: Task<Void, Never>?
  private var terminating = false
  private var installLaunched = false
  var reviewing = false {
    didSet {
      if !reviewing {
        scheduleNextCheck()
      }
    }
  }
  private var checkAgain = false
  private var checkAgainUserInitiated = false
  private var checkTask: Task<MacDiscoveryResult, Never>?
  private var checkingAutomatically = false
  private var automaticStarted = false
  private var automaticGeneration = 0
  private var timer: Timer?
  private var network: NWPathMonitor?
  private var observations: [NSObjectProtocol] = []
  private var wakeObservation: NSObjectProtocol?
  var automaticMonitoringActive: Bool { network != nil }
  var scheduledAutomaticCheck: Date? { timer?.fireDate }
  static let notificationCategory = "ANICE_UPDATE"
  private static let notificationIdentifier = "anice.update"
  nonisolated static let notificationTagKey = "anice.update.tag"
  var automaticChecks: Bool {
    didSet {
      guard automaticChecks != oldValue else { return }
      discovery.automaticChecks = automaticChecks
      if automaticChecks { startAutomaticMonitoring() }
      else { stopAutomaticMonitoring(); clearNotification() }
    }
  }
  var includeBeta: Bool {
    didSet {
      discovery.includeBeta = includeBeta
      if !includeBeta { clearNotification() }
      if !includeBeta, release?.version.prerelease == true {
        release = nil; dismissReview(refreshAutomatic: false)
      }
      if automaticChecks && !terminating {
        Task { [weak self] in
          guard let self, self.automaticChecks, !self.terminating else { return }
          await self.check(force: true, userInitiated: false)
        }
      }
    }
  }
  init(discovery: MacReleaseDiscovery = MacReleaseDiscovery(),
    automaticLifecycleEnabled: Bool = !IdentityView.isTesting,
    clearNotification: @escaping @MainActor () -> Void = MacUpdateModel.removeUpdateNotification) {
    self.discovery = discovery
    self.automaticLifecycleEnabled = automaticLifecycleEnabled
    self.clearNotification = clearNotification
    self.includeBeta = discovery.includeBeta
    self.automaticChecks = discovery.automaticChecks
  }

  func startAutomaticChecks() {
    guard !terminating, !automaticStarted, automaticLifecycleEnabled else { return }
    automaticStarted = true
    restoreCachedRelease()
    if release == nil { clearNotification() }
    startAutomaticMonitoring()
  }

  private func startAutomaticMonitoring() {
    guard automaticStarted, automaticChecks, network == nil else { return }
    let network = NWPathMonitor()
    self.network = network
    let generation = automaticGeneration
    network.pathUpdateHandler = { [weak self] path in
      guard path.status == .satisfied else { return }
      Task { @MainActor in await self?.refreshAutomatic(generation: generation) }
    }
    network.start(queue: DispatchQueue(label: "aniCe.updates.network"))
    for name in [NSApplication.didBecomeActiveNotification, NSNotification.Name.NSSystemClockDidChange] {
      observations.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor in await self?.refreshAutomatic(generation: generation) }
      })
    }
    wakeObservation = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor in await self?.refreshAutomatic(generation: generation) }
      }
    scheduleNextCheck()
  }

  func stopAutomaticChecks() {
    automaticStarted = false
    refreshTask?.cancel(); refreshTask = nil
    stopAutomaticMonitoring()
  }

  /// Dismisses any presented review sheet and cancels unlaunched work before window teardown.
  func prepareForTermination() {
    terminating = true
    automaticStarted = false
    refreshTask?.cancel(); refreshTask = nil
    stopAutomaticMonitoring()
    checkAgain = false
    checkAgainUserInitiated = false
    checkTask?.cancel()
    if !installLaunched { installTask?.cancel() }
    dismissReview(refreshAutomatic: false)
  }

  private func stopAutomaticMonitoring() {
    automaticGeneration += 1
    timer?.invalidate(); timer = nil
    network?.cancel(); network = nil
    observations.forEach { NotificationCenter.default.removeObserver($0) }
    observations.removeAll()
    if let wakeObservation { NSWorkspace.shared.notificationCenter.removeObserver(wakeObservation) }
    wakeObservation = nil
    if checkingAutomatically { checkTask?.cancel() }
  }

  private func refreshAutomatic(generation: Int? = nil) async {
    guard !terminating, automaticStarted, automaticChecks,
      generation == nil || generation == automaticGeneration else { return }
    if network?.currentPath.status == .satisfied { await check() }
    else { scheduleNextCheck() }
  }

  private func scheduleNextCheck() {
    timer?.invalidate(); timer = nil
    guard !terminating, automaticStarted, automaticChecks, !checking, (!reviewing || release == nil) else { return }
    let now = Date()
    let next = installing ? UpdateSchedule.latestEvening(now).addingTimeInterval(UpdateSchedule.day)
      : discovery.nextAutomaticCheck(now: now)
    // An offline overdue check waits for a path event instead of repeatedly waking the app.
    if next <= now, network?.currentPath.status != .satisfied { return }
    let generation = automaticGeneration
    let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
      Task { @MainActor in await self?.refreshAutomatic(generation: generation) }
    }
    timer.tolerance = 30
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  func check(force: Bool = false, userInitiated: Bool? = nil) async {
    let userInitiated = userInitiated ?? force
    guard userInitiated || automaticChecks else { return }
    guard !checking else {
      if force {
        checkAgain = true
        checkAgainUserInitiated = checkAgainUserInitiated || userInitiated
      }
      return
    }
    guard !installing else { return }
    guard force || !reviewing || release == nil else { return }
    guard let name = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
      let current = UpdateVersion.parse("v\(name)") else { status = "Installed version is not supported for update checks."; return }
    checking = true; status = "Checking for updates…"
    checkingAutomatically = !userInitiated
    let task = Task { await discovery.check(current: current, force: force) }
    checkTask = task
    defer {
      checking = false
      checkingAutomatically = false
      checkTask = nil
      scheduleNextCheck()
      if checkAgain {
        let requestedByUser = checkAgainUserInitiated
        checkAgain = false; checkAgainUserInitiated = false
        Task { await check(force: true, userInitiated: requestedByUser) }
      }
    }
    let result = await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    guard !task.isCancelled else {
      status = release.map { "Update \($0.version.tag) is available." } ?? ""
      return
    }
    if !force, reviewing, let release {
      status = "Update \(release.version.tag) is available."
      if case .failed(let message) = result { status = message }
      return
    }
    switch result {
    case .available(let found):
      guard discovery.isEligible(found) else {
        release = nil; dismissReview(refreshAutomatic: false); status = ""; clearNotification(); return
      }
      release = found; status = "Update \(found.version.tag) is available."
      await notifyIfNeeded(found)
    case .upToDate:
      release = nil; dismissReview(refreshAutomatic: false); status = "You’re up to date."; clearNotification()
    case .deferred: status = ""
    case .failed(let message): status = message
    }
  }
  private func restoreCachedRelease() {
    guard release == nil,
      let name = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
      let current = UpdateVersion.parse("v\(name)"),
      let cached = try? discovery.cachedNotice(current: current) else { return }
    release = cached
    status = "Update \(cached.version.tag) is available."
  }

  @discardableResult
  func review(expectedTag: String? = nil) -> Bool {
    guard !terminating else { return false }
    restoreCachedRelease()
    guard let release, discovery.isEligible(release),
      expectedTag == nil || release.version.tag == expectedTag else { return false }
    refreshTask?.cancel(); refreshTask = nil
    reviewing = true
    clearNotification()
    return true
  }

  func dismissReview(refreshAutomatic shouldRefresh: Bool = true) {
    let wasReviewing = reviewing
    reviewing = false
    refreshTask?.cancel(); refreshTask = nil
    guard wasReviewing, shouldRefresh, !terminating, automaticStarted, automaticChecks, !installing, release != nil else { return }
    let generation = automaticGeneration
    refreshTask = Task { [weak self] in await self?.refreshAutomatic(generation: generation) }
  }

  func windowClosed() {
    dismissReview(refreshAutomatic: false)
  }

  func skip(_ version: UpdateVersion) {
    guard !installing, release?.version == version else { return }
    if let release { discovery.skip(release.version.tag) }
    release = nil; dismissReview(refreshAutomatic: false); status = ""; clearNotification()
  }

  private func notifyIfNeeded(_ found: AvailableMacRelease) async {
    guard !terminating, !IdentityView.isTesting, !MacAppStorage.isPreview, !NSApp.isActive, discovery.shouldNotify(found) else { return }
    let center = UNUserNotificationCenter.current()
    let settings = await center.notificationSettings()
    guard !terminating, settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional,
      settings.notificationCenterSetting == .enabled || settings.alertSetting == .enabled,
      !NSApp.isActive, release == found, discovery.shouldNotify(found) else { return }
    let content = UNMutableNotificationContent()
    content.title = "aniCe \(found.version.tag) is available"
    content.body = "Review release notes when you’re ready."
    content.categoryIdentifier = Self.notificationCategory
    content.userInfo = [Self.notificationTagKey: found.version.tag]
    content.interruptionLevel = .passive
    do {
      try await center.add(UNNotificationRequest(identifier: Self.notificationIdentifier, content: content, trigger: nil))
      discovery.markNotified(found)
      if terminating || !automaticChecks || release != found || (!includeBeta && found.version.prerelease) { clearNotification() }
    } catch {
      // The persistent in-app notice remains available when system notification delivery fails.
    }
  }

  private static func removeUpdateNotification() {
    guard !IdentityView.isTesting, !MacAppStorage.isPreview else { return }
    let center = UNUserNotificationCenter.current()
    center.removeDeliveredNotifications(withIdentifiers: [Self.notificationIdentifier])
    center.removePendingNotificationRequests(withIdentifiers: [Self.notificationIdentifier])
  }

  func confirmStartup() {
    guard !MacAppStorage.isPreview, !IdentityView.isTesting else { return }
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    showStartupRecovery(MacUpdateRecovery.confirmStartup(version: version))
  }

  func showStartupRecovery(_ message: String?) {
    guard let message else { return }
    recoveryMessage = message
    recoveryBannerDismissed = false
  }
  func dismissRecoveryBanner() { recoveryBannerDismissed = true }

  func install(_ version: UpdateVersion) {
    guard !terminating, installTask == nil, let release, release.version == version, !installing, !checking else { return }
    installing = true; installLaunched = false; installError = nil; progress = 0
    refreshTask?.cancel(); refreshTask = nil
    installTask = Task {
      defer {
        installing = false
        installTask = nil
        if !terminating { scheduleNextCheck() }
      }
      do {
        try await MacUpdateInstall.launch(release) { received, total in
          guard let total, total > 0 else { return }
          await MainActor.run { self.progress = min(1, Double(received) / Double(total)) }
        }
        await MainActor.run {
          self.installLaunched = true
          self.terminating = true
          self.dismissReview(refreshAutomatic: false)
          self.stopAutomaticMonitoring()
          NSApplication.shared.terminate(nil)
        }
        try? await Task.sleep(for: .milliseconds(200))
        exit(0)
      } catch is CancellationError {
        installError = "Update download cancelled."
      } catch {
        installError = error.localizedDescription
      }
    }
  }

  func cancelInstall() { installTask?.cancel() }
}

struct MacUpdateActions: View {
  @Binding var automaticChecks: Bool
  let checkDisabled: Bool
  let onCheck: () -> Void
  let onWhatsNew: (() -> Void)?
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @State private var expanded: Bool
  @Environment(\.colorScheme) private var scheme

  init(automaticChecks: Binding<Bool>, checkDisabled: Bool, onCheck: @escaping () -> Void,
    onWhatsNew: (() -> Void)?, expanded: Bool = false) {
    _automaticChecks = automaticChecks
    self.checkDisabled = checkDisabled
    self.onCheck = onCheck
    self.onWhatsNew = onWhatsNew
    _expanded = State(initialValue: expanded)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) {
          optionsButton
          Spacer(minLength: 0)
          checkButtons
        }
        VStack(alignment: .leading, spacing: 4) {
          optionsButton
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { checkButtons }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .trailing, spacing: 4) { checkButtons }
          }
          .frame(maxWidth: .infinity, alignment: .trailing)
        }
      }
      if expanded {
        Toggle("Check for updates automatically", isOn: $automaticChecks)
          .toggleStyle(AniCePreferenceToggleStyle(description:
            automaticChecks ? "Checks once daily and on launch when due." : "Manual checks remain available."))
      } else if !automaticChecks {
        Text("Automatic checks are off.")
          .font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(scheme))
      }
    }
  }

  private var optionsButton: some View {
    Button { expanded.toggle() } label: {
      HStack(spacing: 4) {
        Text("More options")
        Image(systemName: expanded ? "chevron.down" : "chevron.forward")
          .font(.system(size: 9 * fontScale, weight: .semibold))
          .accessibilityHidden(true)
      }
      .foregroundStyle(AniCePalette.secondaryText(scheme))
    }
    .buttonStyle(AniCeButtonStyle(quiet: true))
    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
  }

  @ViewBuilder private var checkButtons: some View {
    if let onWhatsNew {
      Button(action: onWhatsNew) {
        Text("What’s new").foregroundStyle(AniCePalette.secondaryText(scheme))
      }
      .buttonStyle(AniCeButtonStyle(quiet: true))
    }
    Button(action: onCheck) {
      Text("Check for updates")
        .foregroundStyle(AniCePalette.accent(scheme))
        .padding(.horizontal, 12)
    }
    .buttonStyle(AniCeButtonStyle(quiet: true))
    .disabled(checkDisabled)
  }
}

struct BetaUpdateConsent {
  private(set) var confirming = false

  mutating func request(_ requested: Bool, current: Bool) -> Bool? {
    if requested && !current {
      confirming = true
      return nil
    }
    confirming = false
    return requested
  }

  mutating func confirm() -> Bool {
    confirming = false
    return true
  }

  mutating func cancel() {
    confirming = false
  }
}

struct BetaUpdatePreference: View {
  @Binding var checked: Bool
  @State private var consent = BetaUpdateConsent()

  var body: some View {
    Toggle("Include beta releases", isOn: Binding(
      get: { checked },
      set: { requested in
        if let resolved = consent.request(requested, current: checked) { checked = resolved }
      }))
      .toggleStyle(AniCePreferenceToggleStyle(description:
        checked ? "Turning this off keeps your installed version." : "Get early builds and help test aniCe."))
      .accessibilityHint("Confirms before enabling beta updates")
    .alert("Try beta updates?", isPresented: Binding(
      get: { consent.confirming },
      set: { if !$0 { consent.cancel() } })) {
      Button("Enable beta updates") { if consent.confirm() { checked = true } }
      Button("Not now", role: .cancel) { consent.cancel() }
    } message: {
      Text("You’ll be helping test aniCe. Beta builds may have bugs, interrupt connections or file transfers, and occasionally need recovery or re-adding trusted devices. Normal updates are intended to keep your settings and pairings.")
    }
  }
}

struct MacUpdateNotice: View {
  @Bindable var model: MacUpdateModel
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    VStack(spacing: 0) {
      if let release = model.release {
        PendingRequestRow(title: "Update \(release.version.tag) available", detail: "Review release notes and install") {
          _ = model.review()
        }
      }
    }
    .sheet(isPresented: Binding(
      get: { model.reviewing && model.release != nil },
      set: { if !$0 { model.dismissReview() } }
    )) {
      if let release = model.release {
        MacUpdateReviewSheetContent(model: model, release: release)
          .preferredColorScheme(scheme)
      }
    }
  }
}

struct MacUpdateReviewSheetContent: View {
  @Bindable var model: MacUpdateModel
  let release: AvailableMacRelease

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Update \(release.version.tag)").font(.title3.weight(.semibold))
      ReleaseNotesPanel(notes: release.notes, version: release.version.tag)
      ViewThatFits(in: .horizontal) {
        HStack {
          Button("Skip version") { model.skip(release.version) }.buttonStyle(AniCeButtonStyle())
            .disabled(model.installing || model.checking)
          Spacer()
          Button("Later") { model.dismissReview() }.buttonStyle(AniCeButtonStyle())
            .keyboardShortcut(.cancelAction)
          Button("Open release on GitHub") { NSWorkspace.shared.open(release.pageURL) }
            .buttonStyle(AniCeButtonStyle())
          if model.installProblem != nil {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
              .buttonStyle(AniCeButtonStyle())
          }
          if model.installProblem == nil {
            Button("Install Update") { model.install(release.version) }
              .buttonStyle(AniCeButtonStyle(prominent: true))
              .keyboardShortcut(.defaultAction).disabled(model.installing || model.checking)
          }
        }
        VStack(alignment: .trailing, spacing: 8) {
          HStack {
            Button("Skip version") { model.skip(release.version) }.buttonStyle(AniCeButtonStyle())
              .disabled(model.installing || model.checking)
            Spacer()
            Button("Later") { model.dismissReview() }.buttonStyle(AniCeButtonStyle())
              .keyboardShortcut(.cancelAction)
          }
          HStack {
            Spacer()
            Button("Open release on GitHub") { NSWorkspace.shared.open(release.pageURL) }
              .buttonStyle(AniCeButtonStyle())
            if model.installProblem != nil {
              Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                .buttonStyle(AniCeButtonStyle())
            }
            if model.installProblem == nil {
              Button("Install Update") { model.install(release.version) }
                .buttonStyle(AniCeButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction).disabled(model.installing || model.checking)
            }
          }
        }
      }
      if model.installing {
        HStack {
          ProgressView(value: model.progress) { Text("Downloading…") }
          Button("Cancel") { model.cancelInstall() }.buttonStyle(AniCeButtonStyle())
        }
      }
      if let error = model.installError { Text(error).font(.caption).foregroundStyle(.red) }
      if let problem = model.installProblem { Text(problem).font(.caption).foregroundStyle(.secondary) }
    }
    .padding(24).frame(minWidth: 440, idealWidth: 520)
  }
}

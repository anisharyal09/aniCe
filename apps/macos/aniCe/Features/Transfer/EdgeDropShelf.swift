// SPDX-License-Identifier: GPL-3.0-or-later
// Reveals a native, non-activating file target during an active Finder drag.

import AppKit
import Observation
import SwiftUI

enum EdgeDropEdge: String, CaseIterable, Identifiable {
  case right, left, top

  var id: Self { self }
  var title: String { rawValue.capitalized }
}

@Observable @MainActor final class EdgeDropPreferences {
  private let storage: UserDefaults?
  private let enabledKey = "fileTransfer.edgeDrop.enabled"
  private let edgeKey = "fileTransfer.edgeDrop.edge"

  private(set) var enabled: Bool
  private(set) var edge: EdgeDropEdge

  init(storage: UserDefaults? = nil) {
    self.storage = storage
    enabled = storage?.object(forKey: enabledKey) as? Bool ?? true
    edge = storage?.string(forKey: edgeKey).flatMap(EdgeDropEdge.init(rawValue:)) ?? .right
  }

  func setEnabled(_ value: Bool) {
    if value, storage?.object(forKey: edgeKey) == nil {
      storage?.set(EdgeDropEdge.right.rawValue, forKey: edgeKey)
    }
    enabled = value
    storage?.set(value, forKey: enabledKey)
  }

  func setEdge(_ value: EdgeDropEdge) {
    edge = value
    storage?.set(value.rawValue, forKey: edgeKey)
  }
}

enum EdgeDropGeometry {
  static let edgeBand: CGFloat = 48
  static let shelfSize = NSSize(width: 360, height: 152)
  static let feedbackSize = NSSize(width: 320, height: 112)
  static let choiceSize = NSSize(width: 344, height: 112)

  static func qualifies(
    point: NSPoint, edge: EdgeDropEdge, screenFrame: NSRect, visibleFrame: NSRect,
    hasFreshFileDrag: Bool, leftMouseDown: Bool
  ) -> Bool {
    guard hasFreshFileDrag, leftMouseDown else { return false }
    let frame = edge == .top ? visibleFrame : screenFrame
    guard point.x >= frame.minX - 1, point.x <= frame.maxX + 1,
      point.y >= frame.minY - 1, point.y <= frame.maxY + 1 else { return false }
    return switch edge {
    case .right: point.x >= screenFrame.maxX - edgeBand
    case .left: point.x <= screenFrame.minX + edgeBand
    // visibleFrame places the top trigger below the menu bar and notch area.
    case .top: point.y >= visibleFrame.maxY - edgeBand
    }
  }

  static func shelfFrame(
    edge: EdgeDropEdge, point: NSPoint, screenFrame: NSRect, visibleFrame: NSRect,
    size: NSSize = shelfSize
  ) -> NSRect {
    let width = min(size.width, visibleFrame.width)
    let height = min(size.height, visibleFrame.height)
    switch edge {
    case .right:
      return NSRect(x: screenFrame.maxX - width,
        y: clamp(point.y - height / 2, visibleFrame.minY, visibleFrame.maxY - height),
        width: width, height: height)
    case .left:
      return NSRect(x: screenFrame.minX,
        y: clamp(point.y - height / 2, visibleFrame.minY, visibleFrame.maxY - height),
        width: width, height: height)
    case .top:
      return NSRect(x: clamp(point.x - width / 2, visibleFrame.minX, visibleFrame.maxX - width),
        y: visibleFrame.maxY - height, width: width, height: height)
    }
  }

  static func offscreenFrame(from frame: NSRect, edge: EdgeDropEdge) -> NSRect {
    switch edge {
    case .right: frame.offsetBy(dx: frame.width, dy: 0)
    case .left: frame.offsetBy(dx: -frame.width, dy: 0)
    case .top: frame.offsetBy(dx: 0, dy: frame.height)
    }
  }

  private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
    min(max(value, lower), upper)
  }
}

enum EdgeDropFeedbackPhase: Equatable {
  case preparing, waiting, sending, verifying, paused, ended
}

@Observable @MainActor final class MacEdgeDropController {
  struct PendingTargetChoice {
    let urls: [URL]
    let primaryName: String
    let guestName: String
    let point: NSPoint
  }

  let model: MacTransferModel
  let preferences: EdgeDropPreferences
  weak var guestTransfer: MacTransferModel?
  var monitorError: String?
  private(set) var draggedFileCount = 0
  private(set) var hasFileURLs = false
  private(set) var hasPromisedFiles = false
  private(set) var sentFeedback: TransferBatch?
  private(set) var acceptedDrop: (count: Int, peerName: String)?
  private(set) var pendingTargetChoice: PendingTargetChoice?

  @ObservationIgnored private var started = false
  @ObservationIgnored private var sleeping = false
  @ObservationIgnored private var globalMonitor: Any?
  @ObservationIgnored private var localMonitor: Any?
  @ObservationIgnored private var dragTimer: Timer?
  @ObservationIgnored private var dismissTimer: Timer?
  @ObservationIgnored private var expiryTimer: Timer?
  @ObservationIgnored private var workspaceTokens: [NSObjectProtocol] = []
  @ObservationIgnored private var applicationTokens: [NSObjectProtocol] = []
  @ObservationIgnored private var pasteboardBaseline = NSPasteboard(name: .drag).changeCount
  @ObservationIgnored private var observedPasteboardCount: Int?
  @ObservationIgnored private var candidateIsFresh = false
  @ObservationIgnored private var selectionHasUnsupportedItems = false
  @ObservationIgnored private var shelf: NSPanel?
  @ObservationIgnored private var shelfFrame: NSRect?
  @ObservationIgnored private(set) var pendingDropID: UUID?
  @ObservationIgnored private var feedbackPoint: NSPoint?
  @ObservationIgnored private weak var activeDropModel: MacTransferModel?

  init(model: MacTransferModel, preferences: EdgeDropPreferences = EdgeDropPreferences()) {
    self.model = model
    self.preferences = preferences
  }

  func start() {
    guard !started else { return }
    started = true
    if preferences.enabled { activate() }
  }

  private func activate() {
    guard workspaceTokens.isEmpty, applicationTokens.isEmpty else { return }
    let workspace = NSWorkspace.shared.notificationCenter
    workspaceTokens.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification,
      object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.suspendForSleep() } })
    workspaceTokens.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification,
      object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.resumeAfterSleep() } })
    applicationTokens.append(NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in Task { @MainActor in self?.displayConfigurationChanged() } })
    installMonitors()
  }

  func shutdown() {
    started = false
    pendingDropID = nil
    feedbackPoint = nil
    stopMonitoring()
    deactivate()
  }

  private func deactivate() {
    for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    for token in applicationTokens { NotificationCenter.default.removeObserver(token) }
    workspaceTokens.removeAll()
    applicationTokens.removeAll()
  }

  func setEnabled(_ enabled: Bool) {
    preferences.setEnabled(enabled)
    guard started else { return }
    if enabled { activate() } else { stopMonitoring(); deactivate() }
  }

  func setEdge(_ edge: EdgeDropEdge) {
    guard preferences.edge != edge else { return }
    preferences.setEdge(edge)
    dismissShelf()
    resetCandidate()
  }

  var canAcceptCurrentDrag: Bool {
    let primaryReady = model.connectedAndroidRecipient != nil && !model.isBusy
    let guestReady = guestTransfer?.connectedAndroidRecipient != nil && guestTransfer?.isBusy == false
    return candidateIsFresh && hasFileURLs && !hasPromisedFiles && !selectionHasUnsupportedItems &&
      (1...128).contains(draggedFileCount) &&
      (primaryReady || guestReady)
  }

  var shelfTitle: String {
    if let choice = pendingTargetChoice {
      return "Send \(choice.urls.count) file\(choice.urls.count == 1 ? "" : "s") to"
    }
    if let sentFeedback {
      return "Sent \(sentFeedback.files.count) file\(sentFeedback.files.count == 1 ? "" : "s") to"
    }
    if let acceptedDrop {
      let files = "\(acceptedDrop.count) file\(acceptedDrop.count == 1 ? "" : "s")"
      switch acceptedDropPhase {
      case .preparing: return "Preparing \(files) for"
      case .waiting: return "Waiting for approval from"
      case .sending: return "Sending \(files) to"
      case .verifying: return "Verifying \(files) with"
      case .paused: return "Transfer paused"
      case .ended: return "Transfer ended"
      }
    }
    if hasPromisedFiles { return "Save files before sending" }
    if selectionHasUnsupportedItems { return "Drop files only" }
    if !hasFileURLs { return "Drop a file to send" }
    if draggedFileCount > 128 { return "Choose 1–128 files" }
    let primaryReady = model.connectedAndroidRecipient != nil && !model.isBusy && !model.preparing
    let guestReady = guestTransfer?.connectedAndroidRecipient != nil && guestTransfer?.isBusy == false && guestTransfer?.preparing == false
    if !primaryReady && !guestReady {
      if model.preparing || guestTransfer?.preparing == true { return "Preparing transfer…" }
      if model.isBusy || guestTransfer?.isBusy == true { return "A transfer is already in progress" }
      return (model.peerConnected || guestTransfer?.peerConnected == true) ? "File transfer is unavailable" : "Connect an Android phone"
    }
    return "Send \(draggedFileCount) file\(draggedFileCount == 1 ? "" : "s") to"
  }

  var acceptedDropPhase: EdgeDropFeedbackPhase {
    // Presentation follows only the reservation that created this shelf, never another batch.
    let dropModel = activeDropModel ?? model
    guard pendingDropID != nil, dropModel.dropSourceID == pendingDropID, !dropModel.receiving else { return .ended }
    if dropModel.preparing { return .preparing }
    switch dropModel.state {
    case .idle: return .preparing
    case .waitingForPeerApproval: return .waiting
    case .transferring(let batch, _, _, _, _, let bytes, _):
      return bytes >= batch.totalBytes ? .verifying : .sending
    case .paused: return .paused
    case .incomingOffer, .completed, .rejected, .failed, .cancelled: return .ended
    }
  }

  var edgeHint: String {
    sentFeedback == nil && acceptedDrop == nil && pendingTargetChoice == nil
      ? "\(preferences.edge.title.uppercased()) EDGE · DROP HERE"
      : "Edge Drop"
  }

  var shelfDetail: String {
    if let choice = pendingTargetChoice {
      return "\(choice.primaryName) or \(choice.guestName)"
    }
    if let sentFeedback { return sentFeedback.peerName }
    if let acceptedDrop { return "\(acceptedDrop.peerName) · Follow progress in aniCe" }
    if hasPromisedFiles { return "Promised files aren’t supported." }
    if selectionHasUnsupportedItems { return "Every item in the drop must be a local file." }
    if !hasFileURLs { return "Drag saved files from Finder." }
    if draggedFileCount > 128 { return "Send at most 128 files in one batch." }
    let primaryRecipient = model.connectedAndroidRecipient
    let guestRecipient = guestTransfer?.connectedAndroidRecipient
    if let primaryRecipient, !model.isBusy, !model.preparing {
      if let guestRecipient, guestTransfer?.isBusy == false, guestTransfer?.preparing == false {
        return "\(primaryRecipient.displayName) or \(guestRecipient.displayName)"
      }
      return primaryRecipient.displayName
    }
    if let guestRecipient, guestTransfer?.isBusy == false, guestTransfer?.preparing == false {
      return "\(guestRecipient.displayName) (Temporary)"
    }
    if model.preparing || model.isBusy { return model.activeChannel?.descriptor.peer.displayName ?? "Wait for the current transfer to finish." }
    if guestTransfer?.preparing == true || guestTransfer?.isBusy == true {
      return guestTransfer?.activeChannel?.descriptor.peer.displayName ?? "Wait for the current transfer to finish."
    }
    return model.activeChannel?.descriptor.peer.displayName
      ?? guestTransfer?.activeChannel?.descriptor.peer.displayName
      ?? "Connect a compatible phone to aniCe."
  }

  var shelfSymbol: String {
    if pendingTargetChoice != nil { return "arrow.up.doc.fill" }
    if sentFeedback != nil { return "checkmark.circle" }
    if acceptedDrop != nil {
      switch acceptedDropPhase {
      case .preparing, .verifying: return "arrow.triangle.2.circlepath"
      case .sending: return "paperplane"
      case .waiting: return "hourglass"
      case .paused: return "pause.circle"
      case .ended: return "info.circle"
      }
    }
    if hasPromisedFiles || draggedFileCount > 128 { return "doc.badge.ellipsis" }
    let primaryReady = model.connectedAndroidRecipient != nil && !model.isBusy && !model.preparing
    let guestReady = guestTransfer?.connectedAndroidRecipient != nil && guestTransfer?.isBusy == false && guestTransfer?.preparing == false
    if !primaryReady && !guestReady {
      if model.preparing || guestTransfer?.preparing == true { return "arrow.triangle.2.circlepath" }
      if model.isBusy || guestTransfer?.isBusy == true { return "hourglass" }
      return "iphone.slash"
    }
    return "arrow.down.doc.fill"
  }

  var shelfColorScheme: ColorScheme { selectedColorScheme }
  var presentationSize: NSSize {
    if pendingTargetChoice != nil { return EdgeDropGeometry.choiceSize }
    return sentFeedback == nil && acceptedDrop == nil ? EdgeDropGeometry.shelfSize : EdgeDropGeometry.feedbackSize
  }

  func updateNativeDrag(_ pasteboard: NSPasteboard) -> NSDragOperation {
    sentFeedback = nil
    acceptedDrop = nil
    pendingTargetChoice = nil
    refreshCandidate(from: pasteboard)
    return canAcceptCurrentDrag ? .copy : []
  }

  func enterNativeDrag(_ pasteboard: NSPasteboard) -> NSDragOperation {
    expiryTimer?.invalidate(); expiryTimer = nil
    return updateNativeDrag(pasteboard)
  }

  func finishDrop(_ urls: [URL]) -> Bool {
    let point = shelfFrame.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
    let primaryReady = model.connectedAndroidRecipient != nil && !model.isBusy
    let guestReady = guestTransfer?.connectedAndroidRecipient != nil && guestTransfer?.isBusy == false
    if primaryReady && guestReady, let guest = guestTransfer {
      let pName = model.connectedAndroidRecipient?.displayName ?? "Primary"
      let gName = guest.connectedAndroidRecipient?.displayName ?? "Temporary"
      resetCandidate()
      sentFeedback = nil
      acceptedDrop = nil
      pendingTargetChoice = PendingTargetChoice(urls: urls, primaryName: pName, guestName: gName, point: point)
      if started, preferences.enabled, !sleeping,
         let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main {
        showShelf(on: screen, near: point)
      }
      return true
    }
    let targetModel = (!primaryReady && guestReady) ? (guestTransfer ?? model) : model
    return submitDrop(urls: urls, to: targetModel, point: point)
  }

  func selectPendingTarget(useGuest: Bool) {
    guard let choice = pendingTargetChoice else { return }
    pendingTargetChoice = nil
    let targetModel = (useGuest ? guestTransfer : nil) ?? model
    _ = submitDrop(urls: choice.urls, to: targetModel, point: choice.point)
  }

  func cancelPendingTarget() {
    guard pendingTargetChoice != nil else { return }
    pendingTargetChoice = nil
    dismissShelf()
  }

  private func submitDrop(urls: [URL], to targetModel: MacTransferModel, point: NSPoint) -> Bool {
    let recipient = targetModel.connectedAndroidRecipient
    let previousReservation = targetModel.dropReservation
    let accepted = TransferDropSubmission.receive(urls: urls, model: targetModel)
    let reserved = accepted && targetModel.dropReservation != nil && targetModel.dropReservation != previousReservation
    if reserved, let reservation = targetModel.dropReservation {
      activeDropModel = targetModel
      pendingDropID = reservation
      feedbackPoint = point
    }
    dismissShelf()
    resetCandidate()
    if reserved, let recipient, preferences.enabled, !sleeping {
      acceptedDrop = (urls.count, recipient.displayName)
      if started, let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main {
        showShelf(on: screen, near: point)
      }
    }
    return accepted
  }

  func handle(_ event: TransferEvent, from sourceModel: MacTransferModel? = nil) {
    let dropModel = sourceModel ?? activeDropModel ?? model
    guard dropModel === (activeDropModel ?? model) else { return }
    guard case .sentFromDrop(let reservation, let batch) = event,
      pendingDropID == reservation, !dropModel.receiving,
      case .completed(let batchId, let count, let bytes) = dropModel.state,
      batchId == batch.id, count == batch.files.count, bytes == batch.totalBytes else { return }
    pendingDropID = nil
    guard preferences.enabled, !sleeping else { return }
    sentFeedback = batch
    acceptedDrop = nil
    NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    guard started, let point = feedbackPoint,
      let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
    showShelf(on: screen, near: point)
  }

  func draggingExitedShelf() {
    scheduleDismiss(after: 0.18)
  }

  private var selectedColorScheme: ColorScheme {
    let system = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? ColorScheme.dark : .light
    let setting = UserDefaults.standard.string(forKey: "window.appearance") ?? WindowAppearance.system.rawValue
    return WindowAppearance.stored(setting).colorScheme(system: system)
  }

  private func installMonitors() {
    guard started, preferences.enabled, !sleeping, globalMonitor == nil, localMonitor == nil else { return }
    pasteboardBaseline = NSPasteboard(name: .drag).changeCount
    // These monitors only observe active mouse drags; the local callback returns the original event.
    let events: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
    globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
      MainActor.assumeIsolated { self?.observe(event) }
    }
    localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
      MainActor.assumeIsolated { self?.observe(event) }
      return event
    }
    monitorError = globalMonitor == nil
      ? "Edge Drop couldn’t observe Finder drags on this Mac. In-app file drops still work."
      : nil
  }

  private func stopMonitoring() {
    if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    globalMonitor = nil
    localMonitor = nil
    dragTimer?.invalidate(); dragTimer = nil
    dismissShelf()
    resetCandidate()
    monitorError = nil
  }

  private func suspendForSleep() {
    sleeping = true
    stopMonitoring()
  }

  private func resumeAfterSleep() {
    sleeping = false
    if started, preferences.enabled { installMonitors() }
  }

  private func displayConfigurationChanged() {
    dragTimer?.invalidate(); dragTimer = nil
    dismissShelf()
    resetCandidate()
    pasteboardBaseline = NSPasteboard(name: .drag).changeCount
  }

  private func observe(_ event: NSEvent) {
    if event.type == .leftMouseDown {
      if pendingTargetChoice != nil {
        if shelfFrame?.contains(NSEvent.mouseLocation) != true {
          cancelPendingTarget()
        }
        return
      }
      if sentFeedback != nil { dismissShelf() }
      // A drag pasteboard can retain its previous contents; snapshot it before the new gesture.
      pasteboardBaseline = NSPasteboard(name: .drag).changeCount
      observedPasteboardCount = nil
      resetCandidate()
    } else if event.type == .leftMouseUp {
      dragTimer?.invalidate(); dragTimer = nil
      scheduleDismiss(after: 0.22)
    } else if event.type == .leftMouseDragged {
      // Poll only after AppKit reports a real held drag, never during ordinary idle or clicks.
      if dragTimer == nil { beginDragTracking() }
      inspectDrag()
    }
  }

  private func beginDragTracking() {
    dragTimer?.invalidate()
    let deadline = ProcessInfo.processInfo.systemUptime + 30
    let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        guard self.preferences.enabled,
          ProcessInfo.processInfo.systemUptime < deadline,
          NSEvent.pressedMouseButtons & 1 != 0 else {
          self.dragTimer?.invalidate()
          self.dragTimer = nil
          self.scheduleDismiss(after: 0.22)
          return
        }
        self.inspectDrag()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    dragTimer = timer
  }

  private func inspectDrag() {
    guard preferences.enabled, NSEvent.pressedMouseButtons & 1 != 0 else { return }
    let pasteboard = NSPasteboard(name: .drag)
    guard refreshCandidate(from: pasteboard), candidateIsFresh else {
      if let shelfFrame, !shelfFrame.insetBy(dx: -24, dy: -24).contains(NSEvent.mouseLocation) {
        dismissShelf()
      }
      return
    }
    // Read only file URL metadata from the drag pasteboard. File bytes are opened after the user drops.
    let point = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }
    guard let screen,
      EdgeDropGeometry.qualifies(point: point, edge: preferences.edge, screenFrame: screen.frame,
        visibleFrame: screen.visibleFrame, hasFreshFileDrag: hasFileURLs || hasPromisedFiles,
        leftMouseDown: true) else {
      if let shelfFrame, !shelfFrame.insetBy(dx: -24, dy: -24).contains(point) { dismissShelf() }
      return
    }
    showShelf(on: screen, near: point)
  }

  @discardableResult private func refreshCandidate(from pasteboard: NSPasteboard) -> Bool {
    let count = pasteboard.changeCount
    if observedPasteboardCount == count { return candidateIsFresh }
    observedPasteboardCount = count
    candidateIsFresh = count != pasteboardBaseline
    guard candidateIsFresh else { resetCandidate(); return false }
    let types = pasteboard.types?.map(\.rawValue) ?? []
    hasPromisedFiles = TransferDropValidation.containsPromisedFile(types)
    hasFileURLs = pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    draggedFileCount = hasFileURLs ? Self.fileURLs(from: pasteboard).count : 0
    selectionHasUnsupportedItems = hasFileURLs &&
      (pasteboard.pasteboardItems?.count ?? draggedFileCount) != draggedFileCount
    return hasFileURLs || hasPromisedFiles
  }

  private func showShelf(on screen: NSScreen, near point: NSPoint) {
    let target = EdgeDropGeometry.shelfFrame(edge: preferences.edge, point: point,
      screenFrame: screen.frame, visibleFrame: screen.visibleFrame, size: presentationSize)
    dismissTimer?.invalidate(); dismissTimer = nil
    if let shelf {
      shelfFrame = target
      shelf.setFrame(target, display: true)
      scheduleExpiry()
      return
    }
    // A non-activating panel accepts the drag without taking keyboard focus from Finder or the current app.
    let panel = NSPanel(contentRect: target, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    // A system window shadow follows the rectangular panel, not the rounded shelf.
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    let surface = EdgeDropSurface(controller: self, frame: NSRect(origin: .zero, size: target.size))
    panel.contentView = surface
    shelf = panel
    shelfFrame = target

    let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if reducedMotion {
      panel.setFrame(target, display: false)
      panel.alphaValue = 1
    } else {
      panel.setFrame(EdgeDropGeometry.offscreenFrame(from: target, edge: preferences.edge), display: false)
      panel.alphaValue = 0
    }
    panel.orderFrontRegardless()
    if !reducedMotion {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.18
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().setFrame(target, display: true)
        panel.animator().alphaValue = 1
      }
    }
    scheduleExpiry()
  }

  private func scheduleExpiry() {
    expiryTimer?.invalidate()
    let timeout: TimeInterval = pendingTargetChoice != nil ? 12 : 5
    expiryTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.dismissShelf() }
    }
  }

  private func scheduleDismiss(after interval: TimeInterval) {
    guard sentFeedback == nil, acceptedDrop == nil, pendingTargetChoice == nil else { return }
    dismissTimer?.invalidate()
    dismissTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.dismissShelf() }
    }
  }

  private func dismissShelf() {
    expiryTimer?.invalidate(); expiryTimer = nil
    dismissTimer?.invalidate(); dismissTimer = nil
    shelf?.orderOut(nil)
    shelf?.close()
    shelf = nil
    shelfFrame = nil
    sentFeedback = nil
    acceptedDrop = nil
    pendingTargetChoice = nil
  }

  private func resetCandidate() {
    candidateIsFresh = false
    draggedFileCount = 0
    hasFileURLs = false
    hasPromisedFiles = false
    selectionHasUnsupportedItems = false
  }

  fileprivate static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
    let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? []
    return objects.compactMap { ($0 as? NSURL).map { $0 as URL } }
  }
}

@MainActor private final class EdgeDropSurface: NSHostingView<AnyView> {
  weak var controller: MacEdgeDropController?

  init(controller: MacEdgeDropController, frame: NSRect) {
    self.controller = controller
    super.init(rootView: AnyView(EdgeDropShelfView(controller: controller)
      .preferredColorScheme(controller.shelfColorScheme)))
    self.frame = frame
    registerForDraggedTypes([.fileURL])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is unsupported") }

  required init(rootView: AnyView) {
    super.init(rootView: rootView)
    registerForDraggedTypes([.fileURL])
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    let operation = controller?.enterNativeDrag(sender.draggingPasteboard) ?? []
    if operation == .copy {
      NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
    return operation
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    controller?.updateNativeDrag(sender.draggingPasteboard) ?? []
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    controller?.draggingExitedShelf()
  }

  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    controller?.updateNativeDrag(sender.draggingPasteboard) == .copy
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard let controller else { return false }
    let urls = MacEdgeDropController.fileURLs(from: sender.draggingPasteboard)
    let accepted = controller.finishDrop(urls)
    if accepted {
      NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }
    return accepted
  }
}

private struct EdgeDropShelfView: View {
  @Bindable var controller: MacEdgeDropController
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Group {
      if let choice = controller.pendingTargetChoice {
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 8) {
            Image(systemName: "arrow.up.doc.fill")
              .font(.system(size: 16, weight: .medium))
              .foregroundStyle(AniCePalette.accent(scheme))
              .accessibilityHidden(true)
            Text("Send \(choice.urls.count) file\(choice.urls.count == 1 ? "" : "s") to")
              .font(.system(size: 14, weight: .semibold))
              .foregroundStyle(AniCePalette.primaryText(scheme))
              .lineLimit(1)
            Spacer(minLength: 4)
            Button { controller.cancelPendingTarget() } label: {
              Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AniCePalette.secondaryText(scheme))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(AniCeHoverButtonStyle())
            .accessibilityLabel("Cancel Edge Drop")
          }
          HStack(spacing: 8) {
            Button {
              controller.selectPendingTarget(useGuest: false)
            } label: {
              Label(choice.primaryName, systemImage: "iphone")
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(AniCeButtonStyle(prominent: true, compact: true))

            Button {
              controller.selectPendingTarget(useGuest: true)
            } label: {
              Label("\(choice.guestName) (Temp)", systemImage: "clock")
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(AniCeButtonStyle(compact: true))
          }
        }
        .padding(.horizontal, 18)
      } else {
        HStack(spacing: 14) {
          Image(systemName: controller.shelfSymbol)
            .font(.system(size: 28, weight: .medium))
            .foregroundStyle(controller.sentFeedback != nil ? AniCePalette.success(scheme) :
              controller.canAcceptCurrentDrag || controller.acceptedDrop != nil
                ? AniCePalette.accent(scheme) : AniCePalette.warning(scheme))
            .frame(width: 38)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 6) {
            Text(controller.edgeHint)
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(AniCePalette.accent(scheme))
              .lineLimit(1)
            Text(controller.shelfTitle)
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(AniCePalette.primaryText(scheme))
              .lineLimit(2)
            Text(controller.shelfDetail)
              .font(.system(size: 13))
              .foregroundStyle(AniCePalette.secondaryText(scheme))
              .lineLimit(2)
          }
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
      }
    }
    .frame(width: controller.presentationSize.width, height: controller.presentationSize.height)
    .aniCeSurface(cornerRadius: 16)
    .environment(\.aniCeGlassButtons, true)
    .overlay {
      RoundedRectangle(cornerRadius: 16).stroke(AniCePalette.separator(scheme), lineWidth: 1)
    }
  }
}

struct EdgeDropSettingsView: View {
  let controller: MacEdgeDropController
  var showsPlacementPreview = false
  var settingsFontScale: Double? = nil
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Toggle("Edge Drop", isOn: Binding(
        get: { controller.preferences.enabled },
        set: { controller.setEnabled($0) }))
        .toggleStyle(AniCePreferenceToggleStyle())
        .frame(minHeight: 32, alignment: .leading)
      AniCePreferenceRow("Shelf edge", description: controller.preferences.enabled
        ? "Drag files to the selected edge and drop them on the shelf."
        : "Turn on to send files from Finder.", fontScale: settingsFontScale ?? 1) {
        Picker("Shelf edge", selection: Binding(
          get: { controller.preferences.edge },
          set: { controller.setEdge($0) })) {
          ForEach(EdgeDropEdge.allCases) { edge in Text(edge.title).tag(edge) }
        }
        .labelsHidden().pickerStyle(.menu).controlSize(.regular)
          .accessibilityLabel("Shelf edge")
          .aniCeControlFeedback()
      }
      if let error = controller.monitorError {
        Text(error).font(settingsFontScale.map { Font.system(size: 12 * $0) } ?? .caption).foregroundStyle(AniCePalette.error(scheme))
      }
      if showsPlacementPreview {
        EdgeDropPlacementPreview(edge: controller.preferences.edge, enabled: controller.preferences.enabled)
          .padding(.top, 4)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct EdgeDropPlacementPreview: View {
  let edge: EdgeDropEdge
  let enabled: Bool
  @Environment(\.colorScheme) private var scheme

  private var markerAlignment: Alignment {
    switch edge {
    case .left: .leading
    case .right: .trailing
    case .top: .top
    }
  }

  var body: some View {
    HStack(spacing: 12) {
      RoundedRectangle(cornerRadius: 8)
        .stroke(AniCePalette.separator(scheme), lineWidth: 1)
        .overlay(alignment: .top) {
          Capsule()
            .fill(AniCePalette.separator(scheme))
            .frame(width: 38, height: 3)
            .padding(.top, 6)
        }
        .overlay(alignment: markerAlignment) {
          RoundedRectangle(cornerRadius: 3)
            .fill(enabled ? AniCePalette.accent(scheme) : AniCePalette.secondaryText(scheme))
            .frame(width: edge == .top ? 36 : 9, height: edge == .top ? 8 : 22)
            .padding(.leading, edge == .left ? 6 : 0)
            .padding(.trailing, edge == .right ? 6 : 0)
            .padding(.top, edge == .top ? 14 : 0)
        }
        .frame(width: 148, height: 72)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 3) {
        Text("\(edge.title) edge")
          .font(.caption.weight(.medium))
          .foregroundStyle(AniCePalette.primaryText(scheme))
        Text(enabled ? "Shelf appears here." : "Turn on Edge Drop to use the shelf.")
          .font(.caption)
          .foregroundStyle(AniCePalette.secondaryText(scheme))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

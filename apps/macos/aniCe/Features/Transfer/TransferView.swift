// SPDX-License-Identifier: GPL-3.0-or-later
// Presents local file transfer controls, incoming batch approval and progress in the feature workspace and companion.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TransferNotificationControls: View {
  let preferences: TransferNotificationPreferences
  var settingsFontScale: Double? = nil
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Toggle("Background transfer notifications", isOn: Binding(get: { preferences.enabled }, set: { preferences.enabled = $0 }))
      Toggle("Play sound", isOn: Binding(get: { preferences.sound }, set: { preferences.sound = $0 }))
        .disabled(!preferences.enabled)
      Text("Shows incoming offers and successful receives while aniCe is in the background, including automatic receives.")
        .font(settingsFontScale.map { Font.system(size: 12 * $0) } ?? .caption).foregroundStyle(AniCePalette.secondaryText(scheme))
    }
    .toggleStyle(AniCePreferenceToggleStyle())
  }
}

struct TransferAutoReceiveSettings: View {
  let preferences: TransferAutoReceivePreferences
  let peers: [PeerTrustRecord]
  var compact = false
  var settingsFontScale: Double? = nil
  @Environment(\.colorScheme) private var scheme

  private var senders: [PeerTrustRecord] { peers.filter { $0.peer.platform == "android" } }

  var body: some View {
    VStack(alignment: .leading, spacing: compact ? 2 : 8) {
      Text("Automatically receive files")
        .font(settingsFontScale.map { Font.system(size: 13 * $0, weight: .medium) }
          ?? (compact ? .caption.weight(.medium) : .callout.weight(.medium)))
      if senders.isEmpty {
        Text("Pair an Android phone first.")
          .font(settingsFontScale.map { Font.system(size: 12 * $0) } ?? .caption).foregroundStyle(AniCePalette.secondaryText(scheme))
      } else {
        ForEach(senders) { record in
          Toggle("Android · \(label(for: record))", isOn: Binding(
            get: { preferences.enabled(for: record.peer) },
            set: { preferences.setEnabled($0, for: record.peer) }))
        }
        Text("Accepts incoming files without a prompt. Executable, installer, script, and configuration files still ask before saving.")
          .font(settingsFontScale.map { Font.system(size: 12 * $0) } ?? .caption).foregroundStyle(AniCePalette.secondaryText(scheme))
      }
    }
    .toggleStyle(AniCePreferenceToggleStyle())
  }

  private func label(for record: PeerTrustRecord) -> String {
    let name = record.peer.displayName
    let duplicates = senders.filter { $0.peer.displayName == name }
    return duplicates.count > 1 ? "\(name) · \(record.peer.fingerprint.suffix(8))" : name
  }
}

struct TransferReceiveDestinationControls: View {
  let model: MacTransferModel
  var settingsFontScale: Double? = nil
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Save received files to")
            .font(settingsFontScale.map { Font.system(size: 13 * $0, weight: .medium) } ?? .caption.weight(.medium))
          Text(model.receiveDestinationPreferences.summary)
            .font(settingsFontScale.map { Font.system(size: 12 * $0) } ?? .caption)
            .foregroundStyle(AniCePalette.secondaryText(scheme)).lineLimit(1).truncationMode(.middle)
        }
        Spacer(minLength: 8)
        Button("Choose…", action: chooseFolder)
          .buttonStyle(.bordered).aniCeControlFeedback().controlSize(settingsFontScale == nil ? .small : .regular)
        if model.receiveDestinationPreferences.hasCustomFolder {
          Button("Reset", action: resetFolder)
            .buttonStyle(.bordered).aniCeControlFeedback().controlSize(settingsFontScale == nil ? .small : .regular)
        }
      }
      if let error = model.receiveDestinationError {
        Text(error).font(settingsFontScale.map { Font.system(size: 12 * $0) } ?? .caption).foregroundStyle(AniCePalette.error(scheme))
      }
    }
  }

  @MainActor private func chooseFolder() {
    CompanionHost.currentHost?.isPickingFile = true
    defer {
      CompanionHost.currentHost?.isPickingFile = false
      CompanionHost.currentHost?.refocus()
    }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "Use Folder"
    if panel.runModal() == .OK, let url = panel.url {
      do {
        try model.receiveDestinationPreferences.save(folder: url)
        model.receiveDestinationError = nil
      } catch {
        model.receiveDestinationError = error.localizedDescription
      }
    }
  }

  private func resetFolder() {
    model.receiveDestinationPreferences.reset()
    model.receiveDestinationError = nil
  }
}

// Hoisted file picker helper shared between TransferView and CompanionView.
// Modal presentation is isolated to @MainActor; sends files only when selection is non-empty.
@MainActor func promptAndSendTransferFiles(model: MacTransferModel) {
  guard let reviewedPeer = model.activeChannel?.descriptor.peer else { return }
  let presentationScreen = NSApp.keyWindow?.screen ?? NSScreen.main
  _ = model.requestLanForSend()
  CompanionHost.currentHost?.isPickingFile = true
  defer {
    CompanionHost.currentHost?.isPickingFile = false
    CompanionHost.currentHost?.refocus()
  }
  let panel = NSOpenPanel()
  panel.allowsMultipleSelection = true
  panel.canChooseFiles = true
  panel.canChooseDirectories = false
  panel.prompt = "Review"
  panel.level = .floating
  panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
  if let screen = presentationScreen {
    let screenFrame = screen.visibleFrame
    let panelSize = panel.frame.size
    panel.setFrameOrigin(NSPoint(
      x: screenFrame.midX - panelSize.width / 2,
      y: screenFrame.midY - panelSize.height / 2
    ))
  }
  while true {
    panel.orderFrontRegardless()
    guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
    let urls = panel.urls
    if urls.count > 128 {
      let limit = NSAlert()
      limit.messageText = "Choose up to 128 files"
      limit.informativeText = "You selected \(urls.count) files. No files were sent."
      limit.addButton(withTitle: "Choose again")
      limit.addButton(withTitle: "Cancel")
      presentTransferAlert(limit, on: presentationScreen)
      guard limit.runModal() == .alertFirstButtonReturn else { return }
      continue
    }
    let names = urls.prefix(8).map(\.lastPathComponent).joined(separator: "\n")
    let additional = urls.count > 8 ? "\n… and \(urls.count - 8) more" : ""
    let review = NSAlert()
    review.messageText = "Send \(urls.count) file\(urls.count == 1 ? "" : "s") to \(reviewedPeer.displayName)?"
    review.informativeText = names + additional
    review.addButton(withTitle: "Send files")
    review.addButton(withTitle: "Cancel")
    presentTransferAlert(review, on: presentationScreen)
    guard review.runModal() == .alertFirstButtonReturn else { return }
    guard let currentPeer = model.activeChannel?.descriptor.peer,
      currentPeer.deviceId == reviewedPeer.deviceId, currentPeer.fingerprint == reviewedPeer.fingerprint else {
      let changed = NSAlert()
      changed.messageText = "Connection changed"
      changed.informativeText = "No files were sent. Choose the files again to review them for the current device."
      changed.addButton(withTitle: "OK")
      presentTransferAlert(changed, on: presentationScreen)
      changed.runModal()
      return
    }
    Task {
      await model.sendFiles(urls: urls, reviewedPeer: reviewedPeer,
        fileAccess: TransferFileAccessLease(urls: urls))
    }
    return
  }
}

@MainActor func presentTransferAlert(_ alert: NSAlert, on screen: NSScreen?) {
  // Alert layout must settle before positioning; ordering an unsized alert places it at a corner.
  alert.layout()
  let window = alert.window
  window.level = .floating
  window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
  if let screen {
    window.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - window.frame.width / 2,
      y: screen.visibleFrame.midY - window.frame.height / 2))
  } else {
    window.center()
  }
  window.orderFrontRegardless()
}

struct HomeTransferHeading: View {
  let open: () -> Void
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  var body: some View {
    Button(action: open) {
      HStack(spacing: 8) {
        Text("File transfer")
        Image(systemName: "chevron.forward").font(.caption).accessibilityHidden(true)
      }
      .font(.system(size: 14 * fontScale, weight: .medium)).contentShape(Rectangle())
    }
    .buttonStyle(AniCeHoverButtonStyle(feedbackPadding: 3))
    .accessibilityLabel("Open file transfer")
  }
}

private enum TransferDropFailure: LocalizedError {
  case fileCount
  case promisedFile
  case unavailableFile

  var errorDescription: String? {
    switch self {
    case .fileCount: "Choose 1 to 128 files. No files were sent."
    case .promisedFile: "Drop files already saved on this Mac. Promised files aren’t supported."
    case .unavailableFile: "Drop regular local files that are available now. No files were sent."
    }
  }
}

enum TransferDropValidation {
  static func containsPromisedFile(_ identifiers: [String]) -> Bool {
    !Set(identifiers).isDisjoint(with: NSFilePromiseReceiver.readableDraggedTypes)
  }

  static func validate(_ urls: [URL]) throws {
    guard (1...128).contains(urls.count) else { throw TransferDropFailure.fileCount }
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
      .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
    ]
    for url in urls {
      guard url.isFileURL else { throw TransferDropFailure.unavailableFile }
      let values = try url.resourceValues(forKeys: keys)
      guard values.isSymbolicLink != true, values.isDirectory != true, values.isRegularFile == true else {
        throw TransferDropFailure.unavailableFile
      }
      if values.isUbiquitousItem == true {
        guard let status = values.ubiquitousItemDownloadingStatus,
          status == .current || status == .downloaded else { throw TransferDropFailure.unavailableFile }
      }
    }
  }
}

@MainActor enum TransferDropSubmission {
  static func receive(_ providers: [NSItemProvider], model: MacTransferModel) -> Bool {
    guard !providers.isEmpty else { return false }
    guard let recipient = model.connectedAndroidRecipient else {
      model.dropStatus = model.peerConnected
        ? "File transfer is unavailable on this phone."
        : "Connect your Android phone to send files."
      return false
    }
    guard (1...128).contains(providers.count) else {
      model.dropStatus = TransferDropFailure.fileCount.localizedDescription
      return true
    }
    guard providers.allSatisfy({
      $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) &&
        !TransferDropValidation.containsPromisedFile($0.registeredTypeIdentifiers)
    }) else {
      model.dropStatus = TransferDropFailure.promisedFile.localizedDescription
      return true
    }
    guard let reservation = model.reserveDrop(for: recipient) else { return true }

    Task { @MainActor in
      do {
        var urls: [URL] = []
        for provider in providers { urls.append(try await loadURL(from: provider)) }
        await submit(urls, recipient: recipient, reservation: reservation, model: model)
      } catch {
        model.failDrop(reservation: reservation,
          message: (error as? LocalizedError)?.errorDescription ?? "Could not access one of the dropped files. No files were sent.")
      }
    }
    return true
  }

  static func receive(urls: [URL], model: MacTransferModel) -> Bool {
    guard !urls.isEmpty else { return false }
    guard let recipient = model.connectedAndroidRecipient else {
      model.dropStatus = model.peerConnected
        ? "File transfer is unavailable on this phone."
        : "Connect your Android phone to send files."
      return false
    }
    guard (1...128).contains(urls.count) else {
      model.dropStatus = TransferDropFailure.fileCount.localizedDescription
      return true
    }
    guard let reservation = model.reserveDrop(for: recipient) else { return true }
    Task { await submit(urls, recipient: recipient, reservation: reservation, model: model) }
    return true
  }

  private static func submit(
    _ urls: [URL], recipient: TransferRecipient, reservation: UUID, model: MacTransferModel
  ) async {
    let access = TransferFileAccessLease(urls: urls)
    do {
      try await Task.detached(priority: .utility) { try TransferDropValidation.validate(urls) }.value
      await model.sendFiles(urls: urls, recipient: recipient, transportPolicy: .preferLanWithChoice,
        dropReservation: reservation, fileAccess: access)
    } catch {
      model.failDrop(reservation: reservation,
        message: (error as? LocalizedError)?.errorDescription ?? "Could not access one of the dropped files. No files were sent.")
    }
  }

  private static func loadURL(from provider: NSItemProvider) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      provider.loadObject(ofClass: NSURL.self) { object, error in
        if let error {
          continuation.resume(throwing: error)
        } else if let url = object as? NSURL, url.isFileURL {
          continuation.resume(returning: url as URL)
        } else {
          continuation.resume(throwing: TransferDropFailure.unavailableFile)
        }
      }
    }
  }

}

private struct TransferFileDropTarget: ViewModifier {
  let model: MacTransferModel
  let cornerRadius: CGFloat
  @Environment(\.colorScheme) private var colorScheme
  @State private var isTargeted = false

  func body(content: Content) -> some View {
    content
      .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted) { providers in
        let accepted = TransferDropSubmission.receive(providers, model: model)
        if accepted {
          NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }
        return accepted
      }
      .onChange(of: isTargeted) { _, targeted in
        if targeted {
          NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
      }
      .overlay {
        if isTargeted, model.connectedAndroidRecipient != nil, !model.isBusy {
          RoundedRectangle(cornerRadius: cornerRadius)
            .fill(AniCePalette.accent(colorScheme).opacity(0.06))
            .overlay {
              RoundedRectangle(cornerRadius: cornerRadius)
                .stroke(AniCePalette.accent(colorScheme), lineWidth: 2)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
  }
}

extension View {
  func transferFileDropTarget(model: MacTransferModel, cornerRadius: CGFloat) -> some View {
    modifier(TransferFileDropTarget(model: model, cornerRadius: cornerRadius))
  }
}

struct TransferApprovalInfo: View {
  static let title = "Files that need approval"
  static let summary = "If any file has one of these extensions, the recipient must approve the whole batch, even with auto-receive on."
  static let details = TransferBatch.manualConfirmationExtensions.sorted().map { ".\($0)" }.joined(separator: ", ")
    + "\n\naniCe checks filenames only. It doesn’t inspect file contents or look inside archives."

  @Environment(\.colorScheme) private var scheme

  var body: some View {
    DisclosureGroup(Self.title) {
      Text(Self.summary + "\n\n" + Self.details)
        .font(.caption)
        .foregroundStyle(AniCePalette.secondaryText(scheme))
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct TransferView: View {
  let model: MacTransferModel
  var peers: [PeerTrustRecord] = []
  var edgeDrop: MacEdgeDropController? = nil
  var compact: Bool = false
  var overview: Bool = false
  var open: (() -> Void)? = nil
  @Environment(\.colorScheme) private var colorScheme
  @State private var controlsOpen = false

  var body: some View {
    VStack(alignment: .leading, spacing: compact || overview ? 8 : 12) {
      if let open {
        HomeTransferHeading(open: open)
      }
      if model.preparing {
        HStack {
          ProgressView().controlSize(.small)
          Text("Preparing files…").font(.caption)
          Spacer()
          Button("Cancel") { model.cancelTransfer() }
            .buttonStyle(AniCeButtonStyle(compact: compact))
        }
      }
      if model.pendingRouteSelection == nil, let dropStatus = model.dropStatus {
        Text(dropStatus).font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
      }
      if let error = model.receiveDestinationError {
        Text(error).font(.caption).foregroundStyle(AniCePalette.error(colorScheme))
      }
      if model.activeChannel?.descriptor.transport == "ble", model.isBusy, model.pendingOffer == nil {
        VStack(alignment: .leading, spacing: 4) {
          Text(model.routeNotice ?? "Using Bluetooth, which is slower. Connect LAN for faster transfer.")
            .font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
          Button("Connect LAN for speed", action: model.connectLanForTransfer)
            .buttonStyle(AniCeButtonStyle(compact: compact))
        }
      }
      if let selection = model.pendingRouteSelection {
        pendingRouteContent(selection)
      } else {
        switch model.state {
        case .idle:
          idleContent
        case .waitingForPeerApproval(let batch):
          waitingContent(batch: batch)
        case .incomingOffer(let batch):
          incomingOfferContent(batch: batch)
        case .transferring(let batch, let fileIndex, let fileName, let fileBytes, let fileSize, let totalBytes, let speedBps):
          transferringContent(batch: batch, fileIndex: fileIndex, fileName: fileName, fileBytes: fileBytes, fileSize: fileSize, totalBytes: totalBytes, speedBps: speedBps)
        case .paused(let batch, let fileIndex, let fileName, let fileBytes, let fileSize, let totalBytes, let reason, let canResumeOverBle):
          pausedContent(batch: batch, fileIndex: fileIndex, fileName: fileName, fileBytes: fileBytes, fileSize: fileSize, totalBytes: totalBytes, reason: reason, canResumeOverBle: canResumeOverBle)
        case .completed(let batchId, let fileCount, let totalBytes):
          completedContent(batchId: batchId, fileCount: fileCount, totalBytes: totalBytes)
        case .rejected:
          statusNotice(icon: "xmark.circle", message: "Transfer declined by your Android device.")
        case .failed(let reason):
          statusNotice(icon: "exclamationmark.triangle", message: "Transfer failed: \(reason)", isError: true)
        case .cancelled:
          statusNotice(icon: "slash.circle", message: "Transfer cancelled.")
        }
      }
      if !compact && !overview {
        TransferApprovalInfo()
        DisclosureGroup("More settings", isExpanded: $controlsOpen) {
          VStack(alignment: .leading, spacing: 8) {
            TransferNotificationControls(preferences: model.notificationPreferences)
            TransferAutoReceiveSettings(preferences: model.autoReceivePreferences, peers: peers, compact: true)
            TransferReceiveDestinationControls(model: model)
          }
          .padding(.top, 4)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(compact || overview ? 0 : 8)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(Color.clear)
  }

  @ViewBuilder
  private var idleContent: some View {
    if compact {
      HStack {
        Text("File transfer")
          .font(.subheadline.weight(.medium))
        Spacer()
        Button {
          promptAndSendFiles()
        } label: {
          Label("Send…", systemImage: "arrow.up.circle")
        }
        .buttonStyle(AniCeButtonStyle(compact: compact))
        .disabled(!model.peerConnected || !model.peerCompatible || model.preparing)
      }
      if !model.peerConnected {
        Text("Connect your phone to send files.").font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
      } else if !model.peerCompatible {
        Text("File transfer is unavailable on this device.").font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
      }
    } else {
      VStack(alignment: .leading, spacing: 8) {
        if let channel = model.activeChannel {
          Text(channel.descriptor.transport == "lan" ? "Using local network" : "Using Bluetooth")
            .font(.caption)
            .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        }
        if let edgeDrop {
          VStack(alignment: .leading, spacing: 12) {
            sendFilesTarget
            Divider().overlay(AniCePalette.separator(colorScheme))
            EdgeDropSettingsView(controller: edgeDrop, showsPlacementPreview: true)
          }
        } else {
          sendFilesTarget
        }
      }
    }
  }

  private var sendFilesTarget: some View {
    HStack(spacing: 14) {
      Image(systemName: "arrow.up.to.line")
        .font(.title3)
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        .frame(width: 24)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text("Send files").font(.callout.weight(.medium))
        Text(transferTargetDescription)
          .font(.caption)
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .lineLimit(2)
      }
      Spacer(minLength: 12)
      Button(action: promptAndSendFiles) {
        Text("Choose files")
      }
      .buttonStyle(AniCeButtonStyle())
      .disabled(!model.peerConnected || !model.peerCompatible || model.preparing)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 20)
    .frame(minHeight: 84)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay {
      RoundedRectangle(cornerRadius: 9)
        .stroke(AniCePalette.separator(colorScheme), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        .accessibilityHidden(true)
    }
    .transferFileDropTarget(model: model, cornerRadius: 9)
  }

  private func pendingRouteContent(_ selection: PendingTransferRouteSelection) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("Choose how to send", systemImage: "wifi.exclamationmark")
        .font(.callout.weight(.medium))
        .foregroundStyle(AniCePalette.primaryText(colorScheme))
      Text("\(selection.urls.count) file\(selection.urls.count == 1 ? "" : "s") selected for \(selection.recipient.displayName). \(model.pendingRouteStatus)")
        .font(.caption)
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        .fixedSize(horizontal: false, vertical: true)
      actionGroup { retryRouteButton; bluetoothRouteButton; cancelRouteButton }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(AniCePalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 10))
    .overlay {
      RoundedRectangle(cornerRadius: 10).stroke(AniCePalette.separator(colorScheme), lineWidth: 1)
    }
  }

  private var retryRouteButton: some View {
    Button("Retry") { Task { await model.retryPendingRouteSelection() } }
      .buttonStyle(AniCeButtonStyle(prominent: true, compact: compact))
  }

  private var bluetoothRouteButton: some View {
    Button("Send over Bluetooth") { Task { await model.sendPendingRouteOverBluetooth() } }
      .buttonStyle(AniCeButtonStyle(compact: compact))
      .disabled(!model.canSendPendingOverBluetooth)
  }

  private var cancelRouteButton: some View {
    Button("Cancel", role: .cancel) { model.cancelPendingRouteSelection() }
      .buttonStyle(AniCeButtonStyle(compact: compact))
  }

  private var transferTargetDescription: String {
    guard model.peerConnected else { return "Connect your phone to send files." }
    guard model.peerCompatible else { return "File transfer is unavailable on this device." }
    return "Drop files here, drag to your screen edge (Edge Drop), or pick from the menu bar."
  }

  @ViewBuilder
  private func waitingContent(batch: TransferBatch) -> some View {
    VStack(alignment: .leading, spacing: compact ? 8 : 10) {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text("Waiting for \(batch.peerName) to accept…").font(.callout.weight(.medium))
      }
      Text("\(batch.files.count) file\(batch.files.count == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: batch.totalBytes, countStyle: .file))")
        .font(.caption)
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))

      Button("Cancel", role: .cancel) {
        model.cancelTransfer(local: true)
      }
      .buttonStyle(AniCeButtonStyle(compact: compact))
    }
  }

  @ViewBuilder
  private func incomingOfferContent(batch: TransferBatch) -> some View {
    VStack(alignment: .leading, spacing: compact ? 8 : 10) {
      HStack {
        Text("Incoming files from \(batch.peerName)").font(.callout.weight(.medium))
        Spacer()
      }
      Text(batch.requiresManualConfirmation
        ? "Includes executable, installer, script, or configuration files — review before accepting."
        : "Review the file list and save location before accepting.")
        .font(.caption)
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
      Text("\(batch.files.count) file\(batch.files.count == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: batch.totalBytes, countStyle: .file))")
        .font(.caption)
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))

      TransferOfferFileList(files: batch.files, compact: compact)
        .id(batch.id)

      if !controlsOpen || compact {
        TransferReceiveDestinationControls(model: model)
      } else {
        Text("Save to: \(model.receiveDestinationPreferences.summary)")
          .font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
      }
      if model.receiveOfferBusy {
        Text("Working on this offer…")
          .font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
      }

      actionGroup {
        Button("Accept") {
          let operation = model.epoch
          Task {
            guard model.epoch == operation, model.pendingOffer?.id == batch.id else { return }
            await model.acceptIncomingOffer()
          }
        }
        .buttonStyle(AniCeButtonStyle(prominent: true, compact: compact))
        .disabled(model.receiveOfferBusy)

        Button("Decline", role: .cancel) {
          let operation = model.epoch
          Task {
            guard model.epoch == operation, model.pendingOffer?.id == batch.id else { return }
            await model.rejectIncomingOffer(reason: 0)
          }
        }
        .buttonStyle(AniCeButtonStyle(compact: compact))
        .disabled(model.receiveDecisionInProgress)
      }
    }
  }

  @ViewBuilder
  private func transferringContent(batch: TransferBatch, fileIndex: Int, fileName: String, fileBytes: Int64, fileSize: Int64, totalBytes: Int64, speedBps: Double) -> some View {
    let activity = model.receiving ? "Receiving" : "Sending"
    let target = model.receiving ? "from" : "to"
    let saving = model.finalizing && fileBytes >= fileSize
    let hasTotal = batch.totalBytes > 0
    VStack(alignment: .leading, spacing: compact ? 6 : 8) {
      HStack {
        Text("\(activity) \(fileName) \(target) \(batch.peerName)").font(.callout.weight(.medium))
          .lineLimit(1).truncationMode(.middle)
        Spacer()
        Text("\(fileIndex) of \(batch.files.count)").font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
      }
      if let channel = model.activeChannel {
        Text(channel.descriptor.transport == "lan" ? "Using local network" : "Using Bluetooth")
          .font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
      }

      if saving {
        ProgressView().progressViewStyle(.linear)
          .accessibilityLabel("Verifying and saving \(fileName)")
        Text("Verifying and saving…")
          .font(.caption)
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
      } else if hasTotal {
        ProgressView(value: Double(totalBytes), total: Double(batch.totalBytes))
          .accessibilityLabel("\(activity) \(fileName), \(Int(Double(totalBytes) / Double(batch.totalBytes) * 100)) percent")
      } else {
        ProgressView().progressViewStyle(.linear)
          .accessibilityLabel("\(activity) \(fileName)")
      }

      HStack {
        Text(hasTotal
          ? "\(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: batch.totalBytes, countStyle: .file))"
          : "\(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)) transferred")
          .font(.caption)
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        Spacer()
        Text(speedBps > 0 ? "\(ByteCountFormatter.string(fromByteCount: Int64(speedBps), countStyle: .file))/s" : "—")
          .font(.caption)
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
      }

      Button("Cancel", role: .cancel) {
        model.cancelTransfer(local: true)
      }
      .buttonStyle(AniCeButtonStyle(compact: compact))
    }
  }

  @ViewBuilder
  private func pausedContent(batch: TransferBatch, fileIndex: Int, fileName: String, fileBytes: Int64, fileSize: Int64, totalBytes: Int64, reason: String, canResumeOverBle: Bool) -> some View {
    let activity = model.receiving ? "Receiving" : "Sending"
    let hasTotal = batch.totalBytes > 0
    VStack(alignment: .leading, spacing: compact ? 6 : 8) {
      HStack {
        Image(systemName: "pause.circle.fill")
          .font(.subheadline)
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .accessibilityHidden(true)
        Text("\(activity) paused").font(.callout.weight(.medium))
        Spacer()
        Text("\(fileIndex) of \(batch.files.count)").font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
      }

      Text(reason)
        .font(.caption)
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))

      // Progress is frozen at the last verified offset until a channel resumes the batch.
      if hasTotal {
        ProgressView(value: Double(min(totalBytes, batch.totalBytes)), total: Double(batch.totalBytes))
          .accessibilityLabel("\(activity) paused at \(Int(Double(totalBytes) / Double(batch.totalBytes) * 100)) percent")
      } else {
        ProgressView(value: fileSize > 0 ? Double(fileBytes) / Double(fileSize) : 0)
          .accessibilityLabel("\(activity) paused")
      }

      Text(hasTotal
        ? "\(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: batch.totalBytes, countStyle: .file))"
        : "\(fileName) · \(ByteCountFormatter.string(fromByteCount: fileBytes, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))")
        .font(.caption)
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        .lineLimit(1)
        .truncationMode(.middle)

      Text(canResumeOverBle
        ? "Waiting for a connection, or continue over Bluetooth."
        : model.receiving
          ? "Waiting for the local network to reconnect. Receiving continues automatically."
          : "Waiting for \(batch.peerName) to reconnect.")
        .font(.caption)
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))

      actionGroup {
        if canResumeOverBle {
          Button("Continue over Bluetooth") {
            model.resumeOverBluetooth()
          }
          .buttonStyle(AniCeButtonStyle(prominent: true, compact: compact))
        }
        Button("Cancel", role: .cancel) {
          model.cancelTransfer(local: true)
        }
        .buttonStyle(AniCeButtonStyle(compact: compact))
      }
    }
  }

  @ViewBuilder
  private func completedContent(batchId: UUID, fileCount: Int, totalBytes: Int64) -> some View {
    let destName = model.receiveFolder?.lastPathComponent ?? model.receiveDestinationPreferences.summary
    VStack(alignment: .leading, spacing: compact ? 8 : 12) {
      HStack(spacing: 8) {
        Image(systemName: "checkmark.circle.fill")
          .font(.subheadline)
          .foregroundStyle(AniCePalette.success(colorScheme))
        Text(model.receiving ? "Files received" : "Files sent").font(.subheadline.weight(.medium))
      }
      Text(model.receiving
        ? "\(fileCount) file\(fileCount == 1 ? "" : "s") (\(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))) saved to \(destName)."
        : "\(fileCount) file\(fileCount == 1 ? "" : "s") (\(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))) sent to your Android device.")
        .font(.caption)
        .lineSpacing(2)
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))

      resultActions(dismissLabel: "Done", showsPublishedFiles: model.receiving)
    }
  }

  @ViewBuilder
  private func statusNotice(icon: String, message: String, isError: Bool = false) -> some View {
    VStack(alignment: .leading, spacing: compact ? 8 : 12) {
      HStack(spacing: 8) {
        Image(systemName: icon)
          .font(.subheadline)
          .foregroundStyle(isError ? AniCePalette.error(colorScheme) : AniCePalette.secondaryText(colorScheme))
        Text(message)
          .font(.subheadline.weight(.medium))
          .foregroundStyle(isError ? AniCePalette.error(colorScheme) : AniCePalette.primaryText(colorScheme))
      }
      resultActions(dismissLabel: "Dismiss")
    }
  }

  private func resultActions(dismissLabel: String, showsPublishedFiles: Bool = true) -> some View {
    actionGroup {
      if showsPublishedFiles && !model.publishedURLs.isEmpty {
        Button("Show in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting(model.publishedURLs)
        }
        .buttonStyle(AniCeButtonStyle(compact: compact))
      }
      if model.peerConnected && model.peerCompatible {
        Button(action: promptAndSendFiles) { Label("Send files…", systemImage: "arrow.up.circle") }
          .buttonStyle(AniCeButtonStyle(prominent: true, compact: compact))
          .disabled(model.preparing || model.isBusy)
      }
      Button(dismissLabel) { model.dismiss() }
        .buttonStyle(AniCeButtonStyle(compact: compact))
    }
  }

  private func actionGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8, content: content)
      VStack(alignment: .leading, spacing: 8, content: content)
    }
  }

  private func promptAndSendFiles() {
    promptAndSendTransferFiles(model: model)
  }
}

private struct TransferOfferFileList: View {
  let files: [TransferFile]
  let compact: Bool
  @State private var expanded = false
  @Environment(\.colorScheme) private var colorScheme

  private var orderedFiles: [TransferFile] {
    files.filter { TransferBatch.requiresManualConfirmation(fileName: $0.name) } +
      files.filter { !TransferBatch.requiresManualConfirmation(fileName: $0.name) }
  }

  var body: some View {
    let maxFiles = compact ? 2 : 4
    let ordered = orderedFiles
    let visible = expanded ? ordered : Array(ordered.prefix(maxFiles))
    VStack(alignment: .leading, spacing: 4) {
      if expanded && ordered.count > 6 {
        AniCeScrollView {
          rows(visible)
        }
        .frame(maxHeight: 180)
      } else {
        rows(visible)
      }
      if ordered.count > maxFiles {
        Button(expanded ? "Show fewer" : "Show all \(ordered.count) files") {
          expanded.toggle()
        }
        .buttonStyle(.plain)
        .font(.caption2.weight(.medium))
        .foregroundStyle(AniCePalette.accent(colorScheme))
      }
    }
    .padding(6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(AniCePalette.background(colorScheme), in: RoundedRectangle(cornerRadius: 6))
  }

  private func rows(_ items: [TransferFile]) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      ForEach(items) { f in
        HStack(spacing: 6) {
          Text(f.name)
            .font(.caption)
            .lineLimit(1)
            .truncationMode(.middle)
          if TransferBatch.requiresManualConfirmation(fileName: f.name) {
            Spacer(minLength: 4)
            Text("Review")
              .font(.caption2.weight(.medium))
              .foregroundStyle(AniCePalette.warning(colorScheme))
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

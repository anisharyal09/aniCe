// SPDX-License-Identifier: GPL-3.0-or-later
// Hosts the dedicated resizable NSWindow for live Android screen mirroring without SwiftUI frame churn.
import AppKit
import CoreVideo
import QuartzCore
import SwiftUI

@MainActor final class ScreenMirroringWindowController: NSWindowController, NSWindowDelegate {
  private let metalView = ScreenMirroringMetalView(frame: NSRect(x: 0, y: 0, width: 360, height: 600))
  private let waitingLabel = NSTextField(wrappingLabelWithString: "Waiting for the phone’s screen…")
  private let inputPad = MousePadNSView(frame: .zero)
  private let keyboardTrackpad: MacKeyboardTrackpadModel?
  private var controls: NSHostingView<ScreenMirroringControls>?
  private let measurePresentation: Bool
  var onWindowClosed: () -> Void = {}
  var onOpenControlSetup: (DeviceIdentity) -> Void = { _ in }
  private var lastAspectWidth: Int = 0
  private var lastAspectHeight: Int = 0
  private var suppressingCloseCallback = false
  var isAvailable: Bool { metalView.isAvailable }

  init(measurePresentation: Bool = false, keyboardTrackpad: MacKeyboardTrackpadModel? = nil) {
    self.measurePresentation = measurePresentation
    self.keyboardTrackpad = keyboardTrackpad
    let window = NSWindow(
      contentRect: metalView.frame,
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false)
    window.title = "Screen Mirroring"
    window.backgroundColor = .black
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: keyboardTrackpad == nil ? 240 : 260, height: 240)
    let content = NSView(frame: metalView.frame)
    metalView.autoresizingMask = [.width, .height]
    content.addSubview(metalView)
    waitingLabel.textColor = .white
    waitingLabel.alignment = .center
    waitingLabel.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(waitingLabel)
    NSLayoutConstraint.activate([
      waitingLabel.centerXAnchor.constraint(equalTo: content.centerXAnchor),
      waitingLabel.centerYAnchor.constraint(equalTo: content.centerYAnchor),
      waitingLabel.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 24),
      waitingLabel.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -24),
    ])
    window.contentView = content
    window.center()
    super.init(window: window)
    window.delegate = self
    waitForVideo()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func present(peer: DeviceIdentity) {
    if measurePresentation { metalView.presentationMeasurementStart = CACurrentMediaTime() }
    window?.title = "\(peer.displayName) — Screen Mirroring"
    if let keyboardTrackpad, let window, let content = window.contentView {
      inputPad.mirroredPeer = peer
      inputPad.allowedTouchTypes = [.indirect]
      inputPad.configure(model: keyboardTrackpad, presentationID: inputPad.presentationID, inputID: inputPad.inputID)
      inputPad.setAccessibilityLabel("Android screen control")
      metalView.inputOverlay = inputPad
      content.addSubview(inputPad)
      let hostingView = NSHostingView(rootView: ScreenMirroringControls(
        model: keyboardTrackpad, owner: inputPad.captureOwner, peer: peer,
        arm: { [weak inputPad] in inputPad?.armMirroringControl() },
        openSetup: { [weak self] in self?.onOpenControlSetup(peer) },
        canUseVideo: { [weak inputPad] in
          inputPad?.window?.isKeyWindow == true && inputPad?.isHidden == false
        }))
      let accessory = NSTitlebarAccessoryViewController()
      accessory.layoutAttribute = .bottom
      accessory.automaticallyAdjustsSize = false
      hostingView.frame = NSRect(x: 0, y: 0, width: 360, height: 62)
      accessory.fullScreenMinHeight = hostingView.frame.height
      accessory.view = hostingView
      window.addTitlebarAccessoryViewController(accessory)
      controls = hostingView
    }
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  func waitForVideo() {
    keyboardTrackpad?.leavePanel(id: inputPad.presentationID)
    inputPad.isHidden = true
    controls?.rootView.videoReady = false
    metalView.clear()
    metalView.onFirstPresentation = { [weak self] in
      guard let self else { return }
      self.waitingLabel.isHidden = true
      if let keyboardTrackpad = self.keyboardTrackpad, self.inputPad.mirroredPeer != nil {
        keyboardTrackpad.enterPanel(id: self.inputPad.presentationID, automaticallyConnect: false,
          refreshPairedDevices: !keyboardTrackpad.pairedDevicesChecked)
      }
      self.inputPad.isHidden = false
      self.controls?.rootView.videoReady = true
    }
  }

  func updateVideoGeometry(width: Int, height: Int, rotation: Int) {
    guard width > 0, height > 0, let window else { return }
    let effW = (rotation == 90 || rotation == 270) ? height : width
    let effH = (rotation == 90 || rotation == 270) ? width : height
    guard effW != lastAspectWidth || effH != lastAspectHeight else { return }
    lastAspectWidth = effW
    lastAspectHeight = effH
    // Fit orientation changes to the current display; manual resizing remains unconstrained.
    let currentSize = window.contentRect(forFrameRect: window.frame).size
    let currentLong = max(360, max(currentSize.width, currentSize.height))
    var scale = currentLong / CGFloat(max(effW, effH))
    if let visible = window.screen?.visibleFrame {
      let available = window.contentRect(forFrameRect: visible)
      scale = min(scale, available.width / CGFloat(effW), available.height / CGFloat(effH))
    }
    let target = NSSize(
      width: max(window.minSize.width, floor(CGFloat(effW) * scale)),
      height: max(window.minSize.height, floor(CGFloat(effH) * scale)))
    window.setContentSize(target)
  }

  func display(pixelBuffer: CVPixelBuffer, rotation: Int) {
    metalView.enqueue(pixelBuffer: pixelBuffer, rotation: rotation)
  }

  func windowDidChangeOcclusionState(_ notification: Notification) {
    if window?.occlusionState.contains(.visible) != true {
      keyboardTrackpad?.stopControl(owner: inputPad.captureOwner)
    }
    metalView.scheduleRender()
  }

  func dismiss() {
    keyboardTrackpad?.leavePanel(id: inputPad.presentationID)
    controls?.rootView.videoReady = false
    inputPad.isHidden = true
    metalView.onFirstPresentation = nil
    metalView.presentationMeasurementStart = nil
    metalView.clear()
    lastAspectWidth = 0
    lastAspectHeight = 0
    guard !suppressingCloseCallback else { return }
    suppressingCloseCallback = true
    window?.close()
    suppressingCloseCallback = false
  }

  func windowWillClose(_ notification: Notification) {
    guard !suppressingCloseCallback else { return }
    keyboardTrackpad?.leavePanel(id: inputPad.presentationID)
    suppressingCloseCallback = true
    onWindowClosed()
    suppressingCloseCallback = false
  }
}

private struct ScreenMirroringControls: View {
  let model: MacKeyboardTrackpadModel
  let owner: KeyboardTrackpadCaptureOwner
  let peer: DeviceIdentity
  let arm: () -> Void
  let openSetup: () -> Void
  let canUseVideo: () -> Bool
  var videoReady = false
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @Environment(\.colorScheme) private var colorScheme

  private var needsSetup: Bool { !model.targetsMirroredPeer(peer) || model.needsDeviceLink }
  private var capturing: Bool { model.isControlling(owner: owner) }
  private var connecting: Bool { model.isPending(owner: owner) }

  var body: some View {
    VStack(spacing: 4) {
      HStack(spacing: 6) {
        if capturing || connecting {
          Button(capturing ? "Stop control" : "Cancel control") { model.stopControl(owner: owner) }
        } else if needsSetup {
          Button("Set up control", action: openSetup)
        } else {
          Button("Control phone", action: arm)
            .disabled(!videoReady || model.phase == .suspended || model.phase == .disconnecting)
        }
        Spacer(minLength: 0)
        navigationButton("Back", symbol: "arrow.left", reportOnly: true) {
          model.sendNavigation(usage: 0x0224, owner: owner)
        }
        navigationButton("Home", symbol: "house", reportOnly: true) {
          model.sendNavigation(usage: 0x0223, owner: owner)
        }
        navigationButton("Recents", symbol: "rectangle.on.rectangle") { model.sendRecentApps(owner: owner) }
      }
      .buttonStyle(AniCeButtonStyle(compact: true))
      Text(status)
        .font(.system(size: 12 * fontScale))
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        .lineLimit(1)
        .help(status)
    }
    .padding(.horizontal, 8)
  }

  private var status: String {
    if capturing { return "Control active · Esc to stop" }
    if connecting { return "Connecting Bluetooth input…" }
    if needsSetup { return "Link this phone in Control Android" }
    if !videoReady { return "Waiting for video…" }
    if model.phase == .suspended { return "The phone paused Bluetooth input" }
    if model.phase == .failed { return model.failureMessage ?? "Bluetooth input disconnected" }
    return "Use the Android pointer to click"
  }

  private func navigationButton(_ title: String, symbol: String, reportOnly: Bool = false,
    action: @escaping () -> Void) -> some View {
    Button {
      guard canUseVideo() else { return }
      action()
    } label: {
      Image(systemName: symbol)
    }
    .accessibilityLabel("Android \(title)")
    .help("Android \(title)")
    .disabled(!videoReady || !model.canSendShortcut(for: owner) || (reportOnly && !model.reportProtocol))
  }
}

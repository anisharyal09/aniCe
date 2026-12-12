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
  var onToggleAudio: () -> Void = {}
  private var videoSize = NSSize.zero
  private var suppressingCloseCallback = false
  var isAvailable: Bool { metalView.isAvailable }
  var measuresPresentation: Bool { measurePresentation }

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
    window.contentMinSize = NSSize(width: keyboardTrackpad == nil ? 240 : 260, height: 168)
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
        stop: { [weak inputPad] in inputPad?.stopInput() },
        openSetup: { [weak self] in self?.onOpenControlSetup(peer) },
        toggleAudio: { [weak self] in self?.onToggleAudio() },
        canUseVideo: { [weak inputPad] in
          inputPad?.window?.isKeyWindow == true && inputPad?.isHidden == false
        }))
      let accessory = NSTitlebarAccessoryViewController()
      accessory.layoutAttribute = .bottom
      accessory.automaticallyAdjustsSize = false
      hostingView.frame = NSRect(x: 0, y: 0, width: 360, height: 40)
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
    guard width > 0, height > 0 else { return }
    let sideways = rotation == 90 || rotation == 270
    let size = NSSize(width: sideways ? height : width, height: sideways ? width : height)
    guard size != videoSize else { return }
    videoSize = size
    fitWindowToVideo()
  }

  private func fitWindowToVideo() {
    guard let window, videoSize.width > 0, !window.styleMask.contains(.fullScreen) else { return }
    let currentFrame = window.frame
    let currentSize = window.contentRect(forFrameRect: currentFrame).size
    let preferredScale = max(360, currentSize.width, currentSize.height) / max(videoSize.width, videoSize.height)
    let minimum = window.contentMinSize
    let minimumScale = max(minimum.width / videoSize.width, minimum.height / videoSize.height)
    let visible = (window.screen ?? NSScreen.main)?.visibleFrame
    let maximumScale = visible.map { frame in
      let available = window.contentRect(forFrameRect: frame).size
      return min(available.width / videoSize.width, available.height / videoSize.height)
    } ?? .infinity
    let scale = min(max(preferredScale, minimumScale), maximumScale)
    // An unusually narrow capture can be taller than the screen at the toolbar's minimum width.
    window.contentAspectRatio = minimumScale <= maximumScale ? videoSize : .zero
    let target = NSSize(width: max(minimum.width, videoSize.width * scale),
      height: max(minimum.height, videoSize.height * scale))
    var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: target))
    frame.origin = NSPoint(x: currentFrame.minX, y: currentFrame.maxY - frame.height)
    if let visible {
      frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
      frame.origin.y = max(visible.minY, min(frame.minY, visible.maxY - frame.height))
    }
    window.setFrame(frame, display: true)
  }

  func display(pixelBuffer: CVPixelBuffer, rotation: Int, presentationTime: CFTimeInterval? = nil) {
    metalView.enqueue(pixelBuffer: pixelBuffer, rotation: rotation, presentationTime: presentationTime)
  }

  func recordDecodeTime(_ duration: CFTimeInterval, succeeded: Bool) {
    metalView.recordDecodeTime(duration, succeeded: succeeded)
  }

  func updateAudio(available: Bool?, enabled: Bool, notice: String?) {
    guard let controls else { return }
    var view = controls.rootView
    view.audioAvailable = available
    view.audioEnabled = enabled
    view.audioNotice = notice
    controls.rootView = view
  }

  func windowDidChangeOcclusionState(_ notification: Notification) {
    if window?.occlusionState.contains(.visible) != true {
      inputPad.stopInput()
    }
    metalView.scheduleRender()
  }

  func windowWillEnterFullScreen(_ notification: Notification) {
    inputPad.stopInput()
  }

  func windowWillExitFullScreen(_ notification: Notification) {
    inputPad.stopInput()
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    fitWindowToVideo()
  }

  func windowDidChangeScreen(_ notification: Notification) {
    inputPad.stopInput()
    fitWindowToVideo()
  }

  func dismiss() {
    inputPad.stopInput()
    keyboardTrackpad?.leavePanel(id: inputPad.presentationID)
    controls?.rootView.videoReady = false
    inputPad.isHidden = true
    metalView.onFirstPresentation = nil
    metalView.presentationMeasurementStart = nil
    metalView.clear()
    videoSize = .zero
    guard !suppressingCloseCallback else { return }
    suppressingCloseCallback = true
    window?.close()
    suppressingCloseCallback = false
  }

  func windowWillClose(_ notification: Notification) {
    guard !suppressingCloseCallback else { return }
    inputPad.stopInput()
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
  let stop: () -> Void
  let openSetup: () -> Void
  let toggleAudio: () -> Void
  let canUseVideo: () -> Bool
  var videoReady = false
  var audioAvailable: Bool?
  var audioEnabled = false
  var audioNotice: String?
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @Environment(\.colorScheme) private var colorScheme

  private var needsSetup: Bool { !model.targetsMirroredPeer(peer) || model.needsDeviceLink }
  private var capturing: Bool { model.isControlling(owner: owner) }
  private var connecting: Bool { model.isPending(owner: owner) }

  var body: some View {
    HStack(spacing: audioAvailable == nil ? 8 : 4) {
      controlButton.buttonStyle(AniCeButtonStyle(compact: true))
      Spacer(minLength: 0)
      HStack(spacing: 4) {
        navigationButton("Back", symbol: "arrow.left", reportOnly: true) {
          model.sendNavigation(usage: 0x0224, owner: owner)
        }
        navigationButton("Home", symbol: "house", reportOnly: true) {
          model.sendNavigation(usage: 0x0223, owner: owner)
        }
        navigationButton("Recents", symbol: "rectangle.on.rectangle") { model.sendRecentApps(owner: owner) }
        if let audioAvailable {
          Button(action: toggleAudio) {
            controlIcon(audioEnabled ? "speaker.wave.2" : "speaker.slash")
          }
          .accessibilityLabel(audioAvailable ? (audioEnabled ? "Mute phone audio" : "Play phone audio") : "Phone audio unavailable")
          .help(audioNotice ?? (audioEnabled ? "Mute phone audio on this Mac" : "Play phone audio on this Mac"))
          .disabled(!audioAvailable || (!videoReady && !audioEnabled))
        }
      }
      .buttonStyle(AniCeHoverButtonStyle())
    }
    .padding(.horizontal, 8)
    .frame(maxHeight: .infinity)
  }

  @ViewBuilder private var controlButton: some View {
    if capturing {
      Button(audioAvailable == nil ? "Stop control · Esc" : "Stop · Esc", action: stop)
        .accessibilityLabel("Stop control")
        .help("Press Esc to return the pointer to your Mac")
    } else if connecting {
      Button("Cancel control", action: stop)
        .help("Cancel connecting Bluetooth input")
    } else if needsSetup {
      Button("Set up control", action: openSetup)
        .help("Link this phone in Control Android")
    } else if model.phase == .suspended {
      Button("Input paused", action: arm)
        .disabled(true)
        .help("The phone paused Bluetooth input")
    } else {
      Button(model.phase == .failed ? "Retry control" : "Control phone", action: arm)
        .disabled(!videoReady || model.phase == .disconnecting)
        .help(model.failureMessage ?? model.notice ?? "Click the video or choose Control phone to start")
    }
  }

  private func navigationButton(_ title: String, symbol: String, reportOnly: Bool = false,
    action: @escaping () -> Void) -> some View {
    Button {
      guard canUseVideo() else { return }
      action()
    } label: {
      controlIcon(symbol)
    }
    .accessibilityLabel("Android \(title)")
    .help("Android \(title)")
    .disabled(!videoReady || !model.canSendShortcut(for: owner) || (reportOnly && !model.reportProtocol))
  }

  private func controlIcon(_ symbol: String) -> some View {
    Image(systemName: symbol)
      .font(.system(size: 14 * fontScale, weight: .medium))
      .foregroundStyle(AniCePalette.secondaryText(colorScheme))
      .frame(width: 28, height: 28)
      .contentShape(Rectangle())
  }
}

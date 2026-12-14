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
  var onWindowClosed: () -> Void = {}
  var onOpenControlSetup: (DeviceIdentity) -> Void = { _ in }
  var onToggleAudio: () -> Void = {}
  private var videoSize = NSSize.zero
  private var suppressingCloseCallback = false
  private var panelLeft = false
  var isAvailable: Bool { metalView.isAvailable }

  init(keyboardTrackpad: MacKeyboardTrackpadModel? = nil) {
    self.keyboardTrackpad = keyboardTrackpad
    let window = NSWindow(
      contentRect: metalView.frame,
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false)
    window.title = "Screen Mirroring"
    window.backgroundColor = .black
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: keyboardTrackpad == nil ? 240 : 292, height: 168)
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
    panelLeft = false
    window?.title = "\(peer.displayName) — Screen Mirroring"
    if let keyboardTrackpad, let window, let content = window.contentView {
      inputPad.mirroredPeer = peer
      inputPad.automaticControl = true
      inputPad.onControlPauseChange = { [weak self] paused in self?.updateControlPaused(paused) }
      inputPad.allowedTouchTypes = [.indirect]
      inputPad.configure(model: keyboardTrackpad, presentationID: inputPad.presentationID, inputID: inputPad.inputID)
      inputPad.setAccessibilityLabel("Android screen control")
      metalView.inputOverlay = inputPad
      content.addSubview(inputPad)
      if !keyboardTrackpad.targetsMirroredPeer(peer),
        !keyboardTrackpad.isReady, keyboardTrackpad.phase != .connecting, keyboardTrackpad.phase != .disconnecting {
        keyboardTrackpad.selectMirroredPeer(peer)
      }
      keyboardTrackpad.enterPanel(id: inputPad.presentationID, automaticallyConnect: true,
        refreshPairedDevices: !keyboardTrackpad.pairedDevicesChecked)
      let hostingView = NSHostingView(rootView: ScreenMirroringControls(
        model: keyboardTrackpad, owner: inputPad.captureOwner, peer: peer,
        resume: { [weak inputPad] in inputPad?.resumeControl() },
        pause: { [weak inputPad] in inputPad?.pauseControl() },
        openSetup: { [weak self] in self?.onOpenControlSetup(peer) },
        showControlOptions: { [weak self] in self?.presentControlOptionsMenu(for: peer) },
        toggleAudio: { [weak self] in
          self?.onToggleAudio()
          self?.inputPad.refreshAutomaticControl()
        },
        canUseVideo: { [weak inputPad] in
          inputPad?.window?.isKeyWindow == true && inputPad?.isHidden == false
        }))
      let accessory = NSTitlebarAccessoryViewController()
      accessory.layoutAttribute = .bottom
      accessory.automaticallyAdjustsSize = false
      hostingView.frame = NSRect(x: 0, y: 0, width: 360, height: 30)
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
    waitingLabel.isHidden = false
    inputPad.isHidden = true
    controls?.rootView.videoReady = false
    metalView.clear()
    metalView.onFirstPresentation = { [weak self] in
      guard let self else { return }
      self.waitingLabel.isHidden = true
      self.inputPad.isHidden = false
      self.controls?.rootView.videoReady = true
      self.inputPad.refreshAutomaticControl()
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

  func display(pixelBuffer: CVPixelBuffer, rotation: Int) {
    metalView.enqueue(pixelBuffer: pixelBuffer, rotation: rotation)
  }

  func updateAudio(available: Bool?, enabled: Bool, notice: String?) {
    guard let controls else { return }
    var view = controls.rootView
    view.audioAvailable = available
    view.audioEnabled = enabled
    view.audioNotice = notice
    controls.rootView = view
  }

  private func updateControlPaused(_ paused: Bool) {
    guard let controls else { return }
    var view = controls.rootView
    view.controlPaused = paused
    controls.rootView = view
  }

  func windowDidChangeOcclusionState(_ notification: Notification) {
    let occluded = window?.occlusionState.contains(.visible) != true
    inputPad.isWindowOccluded = occluded
    if occluded {
      inputPad.stopInput()
    } else {
      inputPad.refreshAutomaticControl()
    }
    metalView.scheduleRender()
  }

  func windowWillEnterFullScreen(_ notification: Notification) {
    inputPad.stopInput()
  }

  func windowDidEnterFullScreen(_ notification: Notification) {
    inputPad.refreshAutomaticControl()
  }

  func windowWillExitFullScreen(_ notification: Notification) {
    inputPad.stopInput()
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    fitWindowToVideo()
    inputPad.refreshAutomaticControl()
  }

  func windowDidChangeScreen(_ notification: Notification) {
    inputPad.stopInput()
    fitWindowToVideo()
    inputPad.refreshAutomaticControl()
  }

  private func detachInputIfNeeded() {
    guard !panelLeft else { return }
    panelLeft = true
    inputPad.stopInput()
    keyboardTrackpad?.leavePanel(id: inputPad.presentationID)
  }

  func dismiss() {
    detachInputIfNeeded()
    controls?.rootView.videoReady = false
    inputPad.isHidden = true
    metalView.onFirstPresentation = nil
    metalView.clear()
    videoSize = .zero
    guard !suppressingCloseCallback else { return }
    suppressingCloseCallback = true
    window?.close()
    suppressingCloseCallback = false
  }

  func windowWillClose(_ notification: Notification) {
    guard !suppressingCloseCallback else { return }
    detachInputIfNeeded()
    suppressingCloseCallback = true
    onWindowClosed()
    suppressingCloseCallback = false
  }

  func presentControlOptionsMenu(for peer: DeviceIdentity) {
    guard let controls else { return }
    let menu = buildControlOptionsMenu(for: peer)
    let anchor: NSPoint
    if let event = NSApp.currentEvent, event.window === window {
      let point = controls.convert(event.locationInWindow, from: nil)
      let clampedX = min(max(8, point.x - 16), max(8, controls.bounds.maxX - 32))
      anchor = NSPoint(x: clampedX, y: 2)
    } else {
      anchor = NSPoint(x: max(8, controls.bounds.maxX - 32), y: 2)
    }
    menu.popUp(positioning: nil, at: anchor, in: controls)
  }

  func buildControlOptionsMenu(for peer: DeviceIdentity) -> NSMenu {
    let menu = NSMenu(title: "Control options")
    menu.autoenablesItems = false

    let needsSetup = keyboardTrackpad.map { !$0.targetsMirroredPeer(peer) || $0.needsDeviceLink } ?? true
    if !needsSetup, let keyboardTrackpad {
      let clipboardItem = NSMenuItem(title: "Type clipboard", action: #selector(menuTypeClipboard(_:)), keyEquivalent: "")
      clipboardItem.target = self
      clipboardItem.isEnabled = keyboardTrackpad.canTypeClipboard
      menu.addItem(clipboardItem)
      menu.addItem(.separator())
    }

    let pointerMenu = makeSpeedMenu(
      title: "Pointer speed",
      selected: keyboardTrackpad?.pointerSpeed,
      enabled: keyboardTrackpad != nil,
      action: #selector(menuSelectPointerSpeed(_:)))
    pointerMenu.addItem(.separator())
    let reverseItem = NSMenuItem(
      title: "Reverse vertical pointer",
      action: #selector(menuToggleReverseVerticalPointer(_:)),
      keyEquivalent: "")
    reverseItem.target = self
    reverseItem.state = keyboardTrackpad?.reverseVerticalPointer == true ? .on : .off
    reverseItem.isEnabled = keyboardTrackpad != nil
    pointerMenu.addItem(reverseItem)
    menu.addItem(submenuItem(title: "Pointer speed", submenu: pointerMenu, enabled: keyboardTrackpad != nil))

    let scrollEnabled = keyboardTrackpad?.reportProtocol == true
    let scrollMenu = makeSpeedMenu(
      title: "Scroll speed",
      selected: keyboardTrackpad?.scrollSpeed,
      enabled: scrollEnabled,
      action: #selector(menuSelectScrollSpeed(_:)))
    menu.addItem(submenuItem(title: "Scroll speed", submenu: scrollMenu, enabled: scrollEnabled))

    menu.addItem(.separator())
    let openItem = NSMenuItem(title: "Open Control Android…", action: #selector(menuOpenControlSetup(_:)), keyEquivalent: "")
    openItem.target = self
    openItem.representedObject = peer
    menu.addItem(openItem)

    return menu
  }

  private func makeSpeedMenu(
    title: String,
    selected: KeyboardTrackpadSpeed?,
    enabled: Bool,
    action: Selector
  ) -> NSMenu {
    let menu = NSMenu(title: title)
    menu.autoenablesItems = false
    for speed in KeyboardTrackpadSpeed.allCases {
      let item = NSMenuItem(title: "\(speed.title) · \(speed.scale.formatted())×", action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = speed.rawValue
      item.state = selected == speed ? .on : .off
      item.isEnabled = enabled
      menu.addItem(item)
    }
    return menu
  }

  private func submenuItem(title: String, submenu: NSMenu, enabled: Bool) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.submenu = submenu
    item.isEnabled = enabled
    return item
  }

  @objc private func menuTypeClipboard(_ sender: NSMenuItem) {
    keyboardTrackpad?.typeClipboard()
  }

  @objc private func menuSelectPointerSpeed(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
      let speed = KeyboardTrackpadSpeed(rawValue: raw) else { return }
    keyboardTrackpad?.pointerSpeed = speed
  }

  @objc private func menuToggleReverseVerticalPointer(_ sender: NSMenuItem) {
    keyboardTrackpad?.reverseVerticalPointer.toggle()
  }

  @objc private func menuSelectScrollSpeed(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
      let speed = KeyboardTrackpadSpeed(rawValue: raw) else { return }
    keyboardTrackpad?.scrollSpeed = speed
  }

  @objc private func menuOpenControlSetup(_ sender: NSMenuItem) {
    guard let peer = sender.representedObject as? DeviceIdentity else { return }
    onOpenControlSetup(peer)
  }
}

private struct ScreenMirroringControls: View {
  @Bindable var model: MacKeyboardTrackpadModel
  let owner: KeyboardTrackpadCaptureOwner
  let peer: DeviceIdentity
  let resume: () -> Void
  let pause: () -> Void
  let openSetup: () -> Void
  let showControlOptions: () -> Void
  let toggleAudio: () -> Void
  let canUseVideo: () -> Bool
  var videoReady = false
  var controlPaused = false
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
      controlButton.buttonStyle(AniCeHoverButtonStyle())
      Spacer(minLength: 0)
      HStack(spacing: 2) {
        navigationButton("Back", symbol: "arrow.left", reportOnly: true) {
          model.sendNavigation(usage: 0x0224, owner: owner, resumeActiveControl: true)
        }
        navigationButton("Home", symbol: "house", reportOnly: true) {
          model.sendNavigation(usage: 0x0223, owner: owner, resumeActiveControl: true)
        }
        navigationButton("Recents", symbol: "rectangle.on.rectangle") {
          model.sendRecentApps(owner: owner, resumeActiveControl: true)
        }
        if let audioAvailable {
          Button(action: toggleAudio) {
            controlIcon(audioEnabled ? "speaker.wave.2" : "speaker.slash")
          }
          .accessibilityLabel(audioAvailable ? (audioEnabled ? "Mute phone audio" : "Play phone audio") : "Phone audio unavailable")
          .help(audioNotice ?? (audioEnabled ? "Mute phone audio on this Mac" : "Play phone audio on this Mac"))
          .disabled(!audioAvailable || (!videoReady && !audioEnabled))
        }
        controlOptionsMenu
      }
      .buttonStyle(AniCeHoverButtonStyle())
    }
    .padding(.horizontal, 8)
    .frame(maxHeight: .infinity)
  }

  private var controlOptionsMenu: some View {
    Button(action: showControlOptions) {
      controlIcon("ellipsis.circle")
    }
    .accessibilityLabel("Control options")
    .help("Pointer, scroll, and clipboard options")
  }

  @ViewBuilder private var controlButton: some View {
    if capturing {
      Button(action: pause) {
        minimalControlLabel(audioAvailable == nil ? "Pause · ⌘⇧Esc" : "Pause", symbol: "pause.fill")
      }
      .accessibilityLabel("Pause control")
      .help("Control stays active while this window is focused. Press ⌘⇧Esc to pause.")
    } else if connecting {
      Button(action: pause) {
        minimalControlLabel("Cancel", symbol: "xmark")
      }
      .accessibilityLabel("Cancel control")
      .help("Cancel connecting Bluetooth input")
    } else if needsSetup {
      Button(action: openSetup) {
        minimalControlLabel("Set up control", symbol: "gearshape")
      }
      .help("Link this phone in Control Android")
    } else if model.phase == .suspended {
      Button(action: resume) {
        minimalControlLabel("Input paused", symbol: "pause.circle")
      }
      .disabled(true)
      .help("The phone paused Bluetooth input")
    } else if model.phase == .failed {
      Button(action: resume) {
        minimalControlLabel("Retry control", symbol: "arrow.clockwise")
      }
      .disabled(!videoReady || model.phase == .disconnecting)
      .help(model.failureMessage ?? model.notice ?? "Click to retry connecting Bluetooth input")
    } else if controlPaused {
      Button(action: resume) {
        minimalControlLabel("Resume", symbol: "play.fill")
      }
      .accessibilityLabel("Resume control")
      .disabled(!videoReady || model.phase == .disconnecting)
      .help("Resume controlling this phone while the window is focused")
    } else {
      Button(action: resume) {
        minimalControlLabel("Control", symbol: "cursorarrow.click")
      }
      .accessibilityLabel("Control phone")
      .disabled(!videoReady || model.phase == .disconnecting)
      .help(model.failureMessage ?? model.notice ?? "Control stays active while this window is focused")
    }
  }

  private func minimalControlLabel(_ title: String, symbol: String) -> some View {
    HStack(spacing: 4) {
      Image(systemName: symbol)
        .font(.system(size: 11 * fontScale, weight: .medium))
      Text(title)
        .font(.system(size: 12 * fontScale, weight: .medium))
    }
    .foregroundStyle(AniCePalette.secondaryText(colorScheme))
    .padding(.horizontal, 6)
    .frame(height: 24)
    .contentShape(Rectangle())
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
      .font(.system(size: 13 * fontScale, weight: .medium))
      .foregroundStyle(AniCePalette.secondaryText(colorScheme))
      .frame(width: 26, height: 26)
      .contentShape(Rectangle())
  }
}

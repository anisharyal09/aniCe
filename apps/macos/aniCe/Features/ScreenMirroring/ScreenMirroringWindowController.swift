// SPDX-License-Identifier: GPL-3.0-or-later
// Hosts the dedicated resizable NSWindow for live Android screen mirroring without SwiftUI frame churn.
import AppKit
import CoreVideo

@MainActor final class ScreenMirroringWindowController: NSWindowController, NSWindowDelegate {
  let metalView = ScreenMirroringMetalView(frame: NSRect(x: 0, y: 0, width: 360, height: 600))
  var onWindowClosed: () -> Void = {}
  private var lastAspectWidth: Int = 0
  private var lastAspectHeight: Int = 0
  private var suppressingCloseCallback = false
  var isAvailable: Bool { metalView.isAvailable }

  init() {
    let window = NSWindow(
      contentRect: metalView.frame,
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false)
    window.title = "Screen Mirroring"
    window.backgroundColor = .black
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: 240, height: 240)
    window.contentView = metalView
    window.center()
    super.init(window: window)
    window.delegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func present(peerName: String) {
    window?.title = "\(peerName) — Screen Mirroring"
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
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
    metalView.scheduleRender()
  }

  func dismiss() {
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
    suppressingCloseCallback = true
    onWindowClosed()
    suppressingCloseCallback = false
  }
}

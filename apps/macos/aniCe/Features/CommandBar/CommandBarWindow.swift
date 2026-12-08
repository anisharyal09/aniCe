// SPDX-License-Identifier: GPL-3.0-or-later
// Owns the non-activating Command Bar panel, positioning, and dismiss-on-blur lifecycle.
import AppKit
import SwiftUI

/// Non-activating panel that accepts keystrokes without deactivating the user's active host application.
@MainActor
final class CommandBarPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

/// Coordinates singleton lifecycle, screen positioning, and automatic dismissal for the Command Bar.
@MainActor
final class CommandBarController: NSObject, NSWindowDelegate {
  static let shared = CommandBarController()

  private var panel: CommandBarPanel?
  private var router: CommandRouter?
  private var outsideClickMonitor: Any?
  private var anchoredOriginX: CGFloat = 0
  private var anchoredTopY: CGFloat = 0
  private var hasCustomPosition = false
  private var isAdjustingFrame = false
  private var activeScreenFrame: NSRect = .zero
  private var shortcutLabel: () -> String = { "⌃⌘A" }
  /// Transparent margin around the rounded card so SwiftUI can draw its shadow without WindowServer's rectangular border.
  private let shadowInset: CGFloat = 20

  func setup(router: CommandRouter, shortcutLabel: @escaping () -> String = { "⌃⌘A" }) {
    self.router = router
    self.shortcutLabel = shortcutLabel
  }

  var isVisible: Bool {
    panel?.isVisible ?? false
  }

  func toggle() {
    if isVisible {
      hide()
    } else {
      show()
    }
  }

  func show() {
    guard let router else { return }

    CompanionHost.currentHost?.close()
    let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
    let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    activeScreenFrame = visibleFrame

    let cardWidth = max(360, min(CGFloat(620), visibleFrame.width - 48))
    let panelWidth = cardWidth + shadowInset * 2
    let initialHeight: CGFloat = 410 + shadowInset * 2
    if !hasCustomPosition {
      anchoredOriginX = visibleFrame.midX - (panelWidth / 2)
      anchoredTopY = visibleFrame.minY + visibleFrame.height * 0.78 + shadowInset
    }

    if panel == nil {
      let panel = CommandBarPanel(
        contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: initialHeight),
        styleMask: [.nonactivatingPanel, .borderless],
        backing: .buffered,
        defer: false
      )
      panel.level = .floating
      panel.isFloatingPanel = true
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      panel.isMovableByWindowBackground = true
      panel.isOpaque = false
      panel.backgroundColor = .clear
      // Disable WindowServer shadow on borderless panels (which draws a 1px rectangular rim on macOS 26); SwiftUI draws the shadow inside `shadowInset`.
      panel.hasShadow = false
      panel.delegate = self
      self.panel = panel
    }

    guard let panel else { return }
    let hostingView = NSHostingView(rootView: CommandBarView(
      router: router,
      width: cardWidth,
      shadowInset: shadowInset,
      shortcutLabel: shortcutLabel(),
      onDismiss: { [weak self] in self?.hide() },
      onHeightChange: { [weak self] height in
        self?.resizeKeepingTopEdge(width: panelWidth, height: height)
      }
    ))
    hostingView.wantsLayer = true
    hostingView.layer?.backgroundColor = NSColor.clear.cgColor
    hostingView.layer?.isOpaque = false
    panel.contentView = hostingView
    resizeKeepingTopEdge(width: panelWidth, height: initialHeight)

    panel.orderFront(nil)
    panel.makeKey()
    if outsideClickMonitor == nil {
      outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
        Task { @MainActor in self?.hide() }
      }
    }
  }

  /// Resizes the panel downward from `anchoredTopY` while preserving the user's dragged position when set.
  private func resizeKeepingTopEdge(width: CGFloat, height: CGFloat) {
    guard let panel else { return }
    let clampedHeight = min(height, max(120, activeScreenFrame.height - 32 + shadowInset * 2))
    let minX = activeScreenFrame.minX + 16 - shadowInset
    let maxX = max(minX, activeScreenFrame.maxX - width - 16 + shadowInset)
    let x = hasCustomPosition ? min(max(anchoredOriginX, minX), maxX) : (activeScreenFrame.midX - (width / 2))
    let maxTop = activeScreenFrame.maxY - 16 + shadowInset
    let topY = min(anchoredTopY, maxTop)
    let y = max(activeScreenFrame.minY + 16 - shadowInset, topY - clampedHeight)
    isAdjustingFrame = true
    panel.setFrame(NSRect(x: x, y: y, width: width, height: clampedHeight), display: true)
    isAdjustingFrame = false
  }

  func windowDidMove(_ notification: Notification) {
    // Ignore programmatic `setFrame` calls during dynamic height changes.
    guard !isAdjustingFrame, let panel, panel.isVisible else { return }
    hasCustomPosition = true
    anchoredOriginX = panel.frame.origin.x
    anchoredTopY = panel.frame.maxY
    if let screen = panel.screen ?? NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) }) {
      activeScreenFrame = screen.visibleFrame
    }
  }

  func hide() {
    if let outsideClickMonitor {
      NSEvent.removeMonitor(outsideClickMonitor)
      self.outsideClickMonitor = nil
    }
    panel?.orderOut(nil)
    panel?.contentView = nil
  }

  func windowDidResignKey(_ notification: Notification) {
    hide()
  }
}

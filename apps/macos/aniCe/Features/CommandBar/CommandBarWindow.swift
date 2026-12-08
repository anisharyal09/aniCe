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

    let width = max(360, min(CGFloat(620), visibleFrame.width - 48))
    let initialHeight: CGFloat = 410
    if !hasCustomPosition {
      anchoredOriginX = visibleFrame.midX - (width / 2)
      anchoredTopY = visibleFrame.minY + visibleFrame.height * 0.78
    }

    if panel == nil {
      let panel = CommandBarPanel(
        contentRect: NSRect(x: 0, y: 0, width: width, height: initialHeight),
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
      panel.hasShadow = true
      panel.delegate = self
      self.panel = panel
    }

    guard let panel else { return }
    let hostingView = NSHostingView(rootView: CommandBarView(
      router: router,
      width: width,
      shortcutLabel: shortcutLabel(),
      onDismiss: { [weak self] in self?.hide() },
      onHeightChange: { [weak self] height in
        self?.resizeKeepingTopEdge(width: width, height: height)
      }
    ))
    hostingView.wantsLayer = true
    hostingView.layer?.backgroundColor = NSColor.clear.cgColor
    hostingView.layer?.isOpaque = false
    panel.contentView = hostingView
    resizeKeepingTopEdge(width: width, height: initialHeight)

    panel.orderFront(nil)
    panel.makeKey()
    if outsideClickMonitor == nil {
      outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
        Task { @MainActor in self?.hide() }
      }
    }
  }

  private func resizeKeepingTopEdge(width: CGFloat, height: CGFloat) {
    guard let panel else { return }
    let clampedHeight = min(height, max(120, activeScreenFrame.height - 32))
    let minX = activeScreenFrame.minX + 16
    let maxX = max(minX, activeScreenFrame.maxX - width - 16)
    let x = hasCustomPosition ? min(max(anchoredOriginX, minX), maxX) : (activeScreenFrame.midX - (width / 2))
    let maxTop = activeScreenFrame.maxY - 16
    let topY = min(anchoredTopY, maxTop)
    let y = max(activeScreenFrame.minY + 16, topY - clampedHeight)
    isAdjustingFrame = true
    panel.setFrame(NSRect(x: x, y: y, width: width, height: clampedHeight), display: true)
    isAdjustingFrame = false
    panel.invalidateShadow()
  }

  func windowDidMove(_ notification: Notification) {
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

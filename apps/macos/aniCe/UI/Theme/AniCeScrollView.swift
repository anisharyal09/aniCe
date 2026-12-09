// SPDX-License-Identifier: GPL-3.0-or-later
// Draws compact scrollbar thumbs while AppKit owns scrolling and tracking.
import AppKit
import SwiftUI

struct AniCeScrollView<Content: View>: View {
  let axes: Axis.Set
  let content: Content

  init(_ axes: Axis.Set = .vertical, @ViewBuilder content: () -> Content) {
    self.axes = axes
    self.content = content()
  }

  var body: some View {
    ScrollView(axes) {
      content.background {
        ScrollerAppearanceAnchor().frame(width: 0, height: 0)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
    }
  }
}

private struct ScrollerAppearanceAnchor: NSViewRepresentable {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  func makeNSView(context: Context) -> AnchorView { AnchorView() }

  func updateNSView(_ view: AnchorView, context: Context) {
    let increasedContrast = contrast == .increased
    view.ink = increasedContrast
      ? NSColor(AniCePalette.primaryText(scheme))
      : NSColor(AniCePalette.secondaryText(scheme)).withAlphaComponent(0.85)
    view.thickness = increasedContrast ? 7 : 4
    view.configureAfterLayout()
  }

  final class AnchorView: NSView {
    var ink: NSColor = .secondaryLabelColor
    var thickness: CGFloat = 4

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil { configureAfterLayout() }
    }

    func configureAfterLayout() {
      // SwiftUI installs its scrollers when the hosted document joins the native scroll view.
      DispatchQueue.main.async { [weak self] in
        guard let self, window != nil, let scroll = enclosingScrollView else { return }
        for vertical in [true, false] {
          guard let existing = vertical ? scroll.verticalScroller : scroll.horizontalScroller else { continue }
          let custom = existing as? AniCeScroller ?? AniCeScroller(frame: existing.frame)
          if custom.ink != ink || custom.thickness != thickness {
            custom.ink = ink
            custom.thickness = thickness
            custom.needsDisplay = true
          }
          if custom !== existing {
            custom.controlSize = existing.controlSize
            if vertical { scroll.verticalScroller = custom }
            else { scroll.horizontalScroller = custom }
            scroll.reflectScrolledClipView(scroll.contentView)
          }
        }
      }
    }
  }
}

private final class AniCeScroller: NSScroller {
  var ink: NSColor = .secondaryLabelColor
  var thickness: CGFloat = 4

  override class var isCompatibleWithOverlayScrollers: Bool { self == AniCeScroller.self }

  override func drawKnob() {
    drawBar(in: rect(for: .knob), color: ink)
  }

  override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
    if scrollerStyle == .legacy || flag {
      drawBar(in: slotRect, color: ink.withAlphaComponent(flag ? 0.22 : 0.12))
    }
  }

  private func drawBar(in rect: NSRect, color: NSColor) {
    guard isEnabled, knobProportion > 0, knobProportion < 1, !rect.isEmpty else { return }
    // Narrow the painted cross-section, leaving the full native drag and click targets.
    let horizontal = bounds.width > bounds.height
    let inset = max(0, ((horizontal ? rect.height : rect.width) - thickness) / 2)
    let bar = rect.insetBy(dx: horizontal ? 0 : inset, dy: horizontal ? inset : 0)
    color.setFill()
    NSBezierPath(roundedRect: bar, xRadius: thickness / 2, yRadius: thickness / 2).fill()
  }
}

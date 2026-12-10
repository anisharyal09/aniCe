// SPDX-License-Identifier: GPL-3.0-or-later
// Presents curated highlights bundled with the installed Mac build.
import SwiftUI

struct BundledWhatsNew {
  let releaseTag: String?
  let headline: String
  let markdown: String
  let guideTopic: GuideTopic?

  static let current = Self(
    releaseTag: "v1.1.0",
    headline: "A quicker way around aniCe",
    markdown: """
    ## Fixed

    - **Mac Desk Deck:** The audio output list loads again on your phone.
    - **Updates & polish:** Stale update banners clear after upgrading, Command Bar `minimize` works reliably, and scrollbars are slimmer.

    ## New on Mac

    - **Command Bar:** Press **⌃⌘A** (default) anywhere or **⌘K** inside aniCe. Try `status`, `find`, or `open messages`.
    - **Navigate & shortcuts:** Use **⌘[** and **⌘]** (or **Navigate → Back / Forward**), **⌘1–⌘6** for sections, and **Esc** to close feature panels. Click any shortcut in Settings for its Guide topic.
    - **Check for Updates:** Start a check from the **aniCe** menu and view results—and these offline highlights—in **Settings → Updates**.
    """,
    guideTopic: .commandBar
  )

  private static let beta = Self(
    releaseTag: "v1.1.0-beta.1",
    headline: "A quicker way around aniCe",
    markdown: """
    ## Fixed

    - **Mac Desk Deck:** The audio output list loads again.

    ## New on Mac

    - **Command Bar:** Press **⌃⌘A** (default) while aniCe is running, or **⌘K** inside aniCe. Try `status`, `find`, or `open messages`.
    - **Keyboard navigation:** Press **⌘1–⌘6** to switch destinations, **⌃Tab** or **⌃⇧Tab** to cycle sections, and **Tab** or **Shift+Tab** to move focus. **Esc** closes an open feature panel.

    ## Also worth trying

    - **Send from Quick Settings:** In phone **Settings → Features → Clipboard**, add the **Send to Mac** tile (Android 13+) to send copied text from the notification shade.
    - **Sync Do Not Disturb:** In phone **Settings → Do Not Disturb**, allow access and turn on **Sync phone DND to Mac**. On Mac, choose the On and Off Shortcuts.
    - **See phone alerts on Mac:** In phone **Settings → Notification sync**, enable access and pick apps under **Select apps**. Use **Mirror incoming calls** for supported calls. Some alerts offer action buttons on Mac.
    """,
    guideTopic: .commandBar
  )

  static let installed: Self? = {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    #if DEBUG
    let developmentBuild = true
    #else
    let developmentBuild = false
    #endif
    return highlights(for: version, developmentBuild: developmentBuild)
  }()

  static func highlights(for version: String?, developmentBuild: Bool) -> Self? {
    if developmentBuild { return current }
    return [current, beta].first { $0.applies(to: version, developmentBuild: false) }
  }

  // A nil tag keeps unreleased changes visible only in development builds.
  func applies(to installedVersion: String?, developmentBuild: Bool) -> Bool {
    guard let releaseTag else { return developmentBuild }
    guard let installedVersion, UpdateVersion.parse(releaseTag) != nil else { return false }
    return releaseTag == "v\(installedVersion)"
  }

  var releaseURL: URL {
    let path = releaseTag.map { "/tag/\($0)" } ?? ""
    return URL(string: MacReleaseCatalog.root + path)!
  }

  func versionLabel(installedVersion: String?) -> String {
    if let releaseTag { return releaseTag }
    if let installedVersion, !installedVersion.isEmpty {
      return "v\(installedVersion) · Development build"
    }
    return "Development build"
  }
}

struct WhatsNewOverlay: View {
  let notes: BundledWhatsNew
  let onDismiss: () -> Void
  let openGuide: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    ZStack {
      Button(action: onDismiss) {
        AniCePalette.background(scheme).opacity(0.7).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .focusable(false)
      .accessibilityHidden(true)
      WhatsNewCard(notes: notes, onDismiss: onDismiss, openGuide: openGuide)
        .frame(maxWidth: 520)
        .padding(16)
    }
  }
}

struct WhatsNewCard: View {
  let notes: BundledWhatsNew
  let onDismiss: () -> Void
  let openGuide: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @AppStorage("ui.nativeGlass") private var nativeGlass = true
  @State private var highlightsHeight: CGFloat = 0

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 14)
    let translucent = nativeGlass && !reduceTransparency
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading, spacing: 6) {
          Text("What’s new").font(.system(size: 20 * fontScale, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
          Text(notes.versionLabel(installedVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String))
            .font(.system(size: 12 * fontScale, weight: .medium))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(AniCePalette.secondarySurface(scheme), in: RoundedRectangle(cornerRadius: 6))
        }
        Spacer()
        Button(action: onDismiss) {
          Image(systemName: "xmark").frame(width: 30, height: 30)
        }
        .buttonStyle(AniCeHoverButtonStyle())
        .accessibilityLabel("Close What’s new")
        .keyboardShortcut(.cancelAction)
      }
      .layoutPriority(1)
      AniCeScrollView {
        highlights
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.trailing, 8)
          .fixedSize(horizontal: false, vertical: true)
          .background {
            GeometryReader { proxy in
              Color.clear.preference(key: WhatsNewHeightKey.self, value: proxy.size.height)
            }
          }
      }
      .id(notes.releaseTag)
      .onPreferenceChange(WhatsNewHeightKey.self) { highlightsHeight = $0 }
      .frame(height: highlightsHeight > 0 ? min(highlightsHeight, 304) : 280)
      .scrollIndicators(.visible)
      Divider()
      HStack(spacing: 8) {
        Button("Open Guide") {
          onDismiss()
          openGuide()
        }
        Spacer(minLength: 8)
        Link("View on GitHub", destination: notes.releaseURL)
      }
      .buttonStyle(AniCeButtonStyle())
      .layoutPriority(1)
    }
    .foregroundStyle(AniCePalette.primaryText(scheme))
    .padding(24)
    .background {
      ZStack {
        if translucent { shape.fill(.regularMaterial) }
        shape.fill(AniCePalette.surface(scheme).opacity(translucent ? 0.82 : 1))
      }
    }
    .overlay {
      shape.strokeBorder(AniCePalette.separator(scheme)).allowsHitTesting(false)
    }
    .accessibilityAddTraits(.isModal)
  }

  private var highlights: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(notes.headline).font(.system(size: 15 * fontScale, weight: .semibold))
      ReleaseNotesView(notes: notes.markdown, version: notes.releaseTag)
    }
  }
}

private struct WhatsNewHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Presents curated highlights bundled with the installed Mac build.
import SwiftUI

struct BundledWhatsNew {
  let releaseTag: String?
  let headline: String
  let markdown: String
  let guideTopic: GuideTopic?

  static let current = Self(
    releaseTag: "v1.2.0",
    headline: "Screen Mirroring, scrcpy, and a cleaner workspace",
    markdown: """
    ## New

    - **scrcpy mirroring (Recommended):** Prefer scrcpy for smoother video, scrolling, and 1:1 control. Enable Advanced in Mac Settings → Features for USB and Wireless ADB mirroring (one-time Android Developer options setup), and start or stop it right from Android.
    - **Built-in Screen Mirroring (Beta):** Mirror your Android screen (with optional app audio) over encrypted local Wi-Fi into a native Mac window with optional Bluetooth mouse/keyboard control, live Stop rows, and notification Decline actions.
    - **Command Bar & quick actions:** Run `mirror`, `scrcpy`, `audio start`, or `msg` from Mac Command Bar (`⌃⌘A`), and stop active mirroring or scrcpy sessions from Home, Overview, or the menu-bar companion.

    ## Improved

    - **Navigation & UI:** Four-tab Android navigation (Home, Features, Devices, Settings), context-menu Quick access management, **Audio Sharing (Beta)** label, Material 3 segmented controls, Native Glass companion buttons, and refreshed Mac Dock and Android notification icons.
    - **Setup & fixes:** Smoother Android update-sheet scrolling, macOS 27.3 Event Posting (**System & App Protection Override**) guidance, direct Finder reveal from transfer notifications, plus tightened pairing, BLE teardown, session bounds, trust sync, and file transfer checks.
    """,
    guideTopic: .screenMirroring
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
    return current.applies(to: version, developmentBuild: false) ? current : nil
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
      .frame(
        idealHeight: highlightsHeight > 0 ? min(highlightsHeight, 304) : 280,
        maxHeight: highlightsHeight > 0 ? min(highlightsHeight, 304) : 304
      )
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

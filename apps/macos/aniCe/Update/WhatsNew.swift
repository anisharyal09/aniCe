// SPDX-License-Identifier: GPL-3.0-or-later
// Presents curated highlights bundled with the installed Mac build.
import SwiftUI

struct BundledWhatsNew {
  let releaseTag: String?
  let headline: String
  let markdown: String
  let guideTopic: GuideTopic?

  // A nil tag keeps unreleased changes visible only in development builds.
  static let current = Self(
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
    return current.applies(to: version, developmentBuild: developmentBuild) ? current : nil
  }()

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

struct WhatsNewSheet: View {
  let notes: BundledWhatsNew
  let openGuide: () -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @AppStorage("ui.fontScale") private var fontScale = 1.0

  var body: some View {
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
        Button { dismiss() } label: {
          Image(systemName: "xmark").frame(width: 30, height: 30)
        }
        .buttonStyle(AniCeHoverButtonStyle())
        .accessibilityLabel("Close What’s new")
        .keyboardShortcut(.cancelAction)
      }
      ViewThatFits(in: .vertical) {
        highlights.fixedSize(horizontal: false, vertical: true)
        ScrollView { highlights }.scrollIndicators(.visible)
      }
      .frame(maxHeight: 304)
      Divider()
      HStack(spacing: 8) {
        Button("Open Guide") {
          dismiss()
          openGuide()
        }
        Spacer(minLength: 8)
        Link("View on GitHub", destination: notes.releaseURL)
      }
      .buttonStyle(AniCeButtonStyle())
    }
    .foregroundStyle(AniCePalette.primaryText(scheme))
    .padding(24).frame(minWidth: 440, idealWidth: 520)
  }

  private var highlights: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(notes.headline).font(.system(size: 15 * fontScale, weight: .semibold))
      ReleaseNotesView(notes: notes.markdown, version: notes.releaseTag)
    }
  }
}

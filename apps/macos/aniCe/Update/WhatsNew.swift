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
    releaseTag: nil,
    headline: "A quicker way around aniCe",
    markdown: """
    - **Command Bar:** Press **⌃⌘A** (default) while aniCe is running, or **⌘K** inside aniCe. Try `status`, `find`, or `open messages`.
    - **Keyboard navigation:** Press **⌘1–⌘6** to switch destinations, **⌃Tab** or **⌃⇧Tab** to cycle sections, and **Tab** or **Shift+Tab** to move focus. **Esc** closes an open feature panel.

    ## Also worth trying

    - **Desk Deck screenshots:** Capture the Mac screen or select an area from your phone. Full-screen capture requires Screen Recording access on Mac.
    - **Audio Sharing (Experimental):** Listen to Mac audio on your phone or play eligible phone audio on your Mac over the local network.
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
      VStack(alignment: .leading, spacing: 4) {
        Text("What’s new").font(.system(size: 16 * fontScale, weight: .semibold))
          .accessibilityAddTraits(.isHeader)
        Text(notes.versionLabel(installedVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String))
          .font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(scheme))
        Text(notes.headline).font(.system(size: 14 * fontScale, weight: .medium)).padding(.top, 4)
      }
      ReleaseNotesPanel(notes: notes.markdown, version: notes.releaseTag)
      HStack(spacing: 8) {
        Button("Open Guide") {
          dismiss()
          openGuide()
        }
        Spacer(minLength: 8)
        Link("View on GitHub", destination: notes.releaseURL)
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .buttonStyle(AniCeButtonStyle())
    }
    .foregroundStyle(AniCePalette.primaryText(scheme))
    .padding(24).frame(minWidth: 440, idealWidth: 520)
  }
}

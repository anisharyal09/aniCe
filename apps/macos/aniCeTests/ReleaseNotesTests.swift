// SPDX-License-Identifier: GPL-3.0-or-later
// Checks display-only source cleanup, native Markdown styling and isolated release-note layouts.
import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import aniCe

final class ReleaseNotesTests: XCTestCase {
  func testBundledHighlightsAreReadableMarkdown() {
    guard let notes = BundledWhatsNew.highlights(for: "1.2.0-beta.1", developmentBuild: false) else {
      return XCTFail("Missing bundled highlights for 1.2.0-beta.1")
    }
    XCTAssertEqual(notes.releaseTag, "v1.2.0-beta.1")
    XCTAssertFalse(notes.headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    let blocks = ReleaseNotes.blocks(notes.markdown, version: notes.releaseTag)
    XCTAssertLessThan(blocks.count, ReleaseNotes.maxBlocks)
    XCTAssertGreaterThanOrEqual(blocks.filter { $0.marker == "•" }.count, 2)
    XCTAssertNil(BundledWhatsNew.highlights(for: "1.2.0", developmentBuild: false))
    XCTAssertNil(BundledWhatsNew.highlights(for: "1.2.1", developmentBuild: false))
    XCTAssertEqual(BundledWhatsNew.highlights(for: "1.2.1", developmentBuild: true)?.releaseTag, "v1.2.0-beta.1")
  }

  func testBundledHighlightsRequireTheExactInstalledReleaseTag() {
    for tag in ["v1.2.3", "v1.2.3-beta.2", "v1.2.3-rc.1"] {
      let notes = BundledWhatsNew(releaseTag: tag, headline: "", markdown: "", guideTopic: nil)
      XCTAssertTrue(notes.applies(to: String(tag.dropFirst()), developmentBuild: false))
      XCTAssertFalse(notes.applies(to: "1.2.2", developmentBuild: false))
      XCTAssertFalse(notes.applies(to: "1.2.4", developmentBuild: true))
      XCTAssertFalse(notes.applies(to: nil, developmentBuild: true))
      XCTAssertEqual(notes.releaseURL.absoluteString, "\(MacReleaseCatalog.root)/tag/\(tag)")
    }
    let beta = BundledWhatsNew(releaseTag: "v1.2.3-beta.2", headline: "", markdown: "", guideTopic: nil)
    XCTAssertFalse(beta.applies(to: "1.2.3", developmentBuild: false))
    let invalid = BundledWhatsNew(releaseTag: "v1.2.3-next.1", headline: "", markdown: "", guideTopic: nil)
    XCTAssertFalse(invalid.applies(to: "1.2.3-next.1", developmentBuild: true))
  }

  func testUntaggedHighlightsAreDevelopmentOnly() {
    let notes = BundledWhatsNew(releaseTag: nil, headline: "", markdown: "", guideTopic: nil)
    XCTAssertTrue(notes.applies(to: "1.0.0", developmentBuild: true))
    XCTAssertFalse(notes.applies(to: "1.0.0", developmentBuild: false))
    XCTAssertEqual(notes.releaseURL.absoluteString, MacReleaseCatalog.root)
    XCTAssertEqual(notes.versionLabel(installedVersion: "1.0.0"), "v1.0.0 · Development build")
    XCTAssertEqual(notes.versionLabel(installedVersion: nil), "Development build")
  }

  func testHeadingsAndIndentedListsDoNotExposeTheSourceMarker() {
    let raw = "<!-- anice-source:abcdef -->\r\n\r\n# Release\r\n## Changes\r\n- **Fixed** downloads\r\n  * Nested item\r\n1. First step"
    let blocks = ReleaseNotes.blocks(raw)
    XCTAssertEqual(blocks.count, 5)
    XCTAssertEqual(blocks.map(\.heading), [1, 2, 0, 0, 0])
    XCTAssertEqual(blocks[0].text, "Release")
    XCTAssertEqual(blocks[2].marker, "•")
    XCTAssertEqual(blocks[3].indent, 1)
    XCTAssertEqual(blocks[4].marker, "1.")
    XCTAssertFalse(blocks.contains { $0.text.contains("anice-source") })
    XCTAssertTrue(raw.contains("anice-source"))
  }

  func testHorizontalRulesBecomeDividersAndDuplicateVersionTitleIsSuppressed() {
    let raw = "# aniCe v0.9.0-beta.2\n\n## What’s changed\n- Fixed downloads\n---\n* More polish"
    let blocks = ReleaseNotes.blocks(raw, version: "v0.9.0-beta.2")
    XCTAssertEqual(blocks.map(\.heading), [2, 0, 0, 0])
    XCTAssertEqual(blocks.filter(\.divider).count, 1)
    XCTAssertEqual(blocks[1].marker, "•")
    XCTAssertEqual(blocks[3].marker, "•")
    XCTAssertEqual(ReleaseNotes.blocks(raw).first?.heading, 1)
    XCTAssertEqual(ReleaseNotes.blocks("# Other notes", version: "v0.9.0-beta.2").first?.text, "Other notes")
    XCTAssertEqual(
      ReleaseNotes.blocks("# aniCe v0.9.0-beta.2", version: "v0.9.0-beta.2").first?.text,
      "No release notes provided.")
  }

  func testNativeInlineBoldAndLinksDiscardUnsafeSchemes() {
    let value = ReleaseNotes.attributed("A **bold title** and [release](https://github.com/anisharyal09/aniCe).")
    XCTAssertEqual(String(value.characters), "A bold title and release.")
    XCTAssertTrue(value.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    XCTAssertEqual(value.runs.filter { $0.link != nil }.count, 1)
    let unsafe = ReleaseNotes.attributed("[Bad](javascript:alert)")
    XCTAssertTrue(unsafe.runs.allSatisfy { $0.link == nil })
  }

  func testEmptyTruncatedAndUnrecognizedNotesHaveReadableBoundedFallbacks() {
    XCTAssertEqual(ReleaseNotes.blocks("<!-- anice-source:only -->").first?.text, "No release notes provided.")
    XCTAssertEqual(ReleaseNotes.blocks("<!-- anice-source:truncated").first?.text, "No release notes provided.")
    XCTAssertEqual(ReleaseNotes.blocks("<b>Plain HTML</b>").first?.text, "<b>Plain HTML</b>")
    XCTAssertEqual(ReleaseNotes.blocks(String(repeating: "a", count: 32_769)).first?.text.count, 32_768)
    XCTAssertEqual(ReleaseNotes.blocks(String(repeating: " ", count: 100) + "- Deep item").first?.indent, 3)
  }

  func testFencedCodeRemainsLiteralInsteadOfBecomingHeadingsOrLists() {
    let raw = "```shell\n# not a heading\n- not a list\n**literal**\n```"
    let blocks = ReleaseNotes.blocks(raw)
    XCTAssertEqual(blocks.count, 1)
    XCTAssertTrue(blocks[0].literal)
    XCTAssertEqual(blocks[0].text, raw)
    XCTAssertEqual(blocks[0].heading, 0)
    XCTAssertNil(blocks[0].marker)
    XCTAssertEqual(ReleaseNotes.blocks("~~~\n# unfinished").first?.literal, true)
  }

  func testMarkdownBlockLineAndInlineSpanCapsBoundPathologicalInputs() {
    let manyItems = (1...300).map { "- Item \($0)" }.joined(separator: "\n")
    let cappedByBlocks = ReleaseNotes.blocks(manyItems)
    XCTAssertEqual(cappedByBlocks.count, ReleaseNotes.maxBlocks)
    XCTAssertEqual(cappedByBlocks.last?.text, "Release notes truncated. Open on GitHub for full notes.")

    let manyLines = (1...350).map { "Line \($0)" }.joined(separator: "\n")
    let cappedByLines = ReleaseNotes.blocks(manyLines)
    XCTAssertLessThanOrEqual(cappedByLines.count, ReleaseNotes.maxBlocks)
    XCTAssertEqual(cappedByLines.last?.text, "Release notes truncated. Open on GitHub for full notes.")

    let sourceFlood = "<!--" + String(repeating: " ", count: 20_000) + "still visible"
    XCTAssertEqual(ReleaseNotes.blocks(sourceFlood).first?.text, sourceFlood)

    let manySpans = (1...120).map { "**Bold\($0)**" }.joined(separator: " ")
    var budget = 500
    let styled = ReleaseNotes.attributed(manySpans, remainingSpans: &budget)
    let styledCount = styled.runs.filter { $0.inlinePresentationIntent != nil || $0.link != nil }.count
    XCTAssertLessThanOrEqual(styledCount, ReleaseNotes.maxInlineSpansPerBlock)
    XCTAssertEqual(budget, 500 - styledCount)

    let delimiterSpam = String(repeating: "[", count: 10_000)
    let plain = ReleaseNotes.attributed(delimiterSpam)
    XCTAssertEqual(String(plain.characters).count, 10_000)
    XCTAssertTrue(plain.runs.allSatisfy { $0.link == nil && $0.inlinePresentationIntent == nil })
  }

  @MainActor func testUpdateReviewSheetRendersAcrossThemesAndScalesWithoutClipping() throws {
    let name = "aniCe.ReleaseNotesSheetTests.\(UUID())", preferences = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { preferences.removePersistentDomain(forName: name) }
    let version = try XCTUnwrap(UpdateVersion.parse("v99.0.0"))
    let release = AvailableMacRelease(
      version: version,
      notes: """
      # aniCe v99.0.0
      ## What’s changed
      - **Bounded Markdown:** Caps blocks, lines and inline styling.
      ---
      - **Update review:** Stays tidy on window close and termination.
      """,
      assetURL: MacReleaseCatalog.assetURL(version),
      assetBytes: 50
    )
    let model = MacUpdateModel(discovery: MacReleaseDiscovery(defaults: preferences))
    var renders = 0
    for dark in [false, true] {
      for scale in [0.8, 1.2] {
        preferences.set(scale, forKey: "ui.fontScale")
        let scheme: ColorScheme = dark ? .dark : .light
        let sheet = MacUpdateReviewSheetContent(model: model, release: release)
          .frame(width: 440)
          .background(AniCePalette.surface(scheme))
          .environment(\.colorScheme, scheme).defaultAppStorage(preferences)
        let host = NSHostingView(rootView: sheet)
        let size = host.fittingSize
        XCTAssertGreaterThan(size.height, 360)
        XCTAssertLessThan(size.height, 560)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(data.count, 1000)
        if let path = ProcessInfo.processInfo.environment["ANICE_REVIEW_RENDER_DIR"] {
          let directory = URL(fileURLWithPath: path, isDirectory: true)
          try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
          try data.write(to: directory.appendingPathComponent("update-sheet-\(dark ? "dark" : "light")-\(Int(scale * 100)).png"))
        }
        renders += 1
      }
    }
    XCTAssertEqual(renders, 4)
  }

  @MainActor func testReleaseNotesRenderAtNarrowWidthsInBothThemesAndTextScales() throws {
    let name = "aniCe.ReleaseNotesTests.\(UUID())", preferences = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { preferences.removePersistentDomain(forName: name) }
    let notes = """
    <!-- anice-source:abcdef -->
    # aniCe v0.9.0-beta.2
    ## What’s changed
    - **Update review:** Read release notes while installation actions remain available.
    - **Scheduling:** Check at 7:30 PM Nepal time, or afterward when the network is available.
      - Your settings and trusted devices stay unchanged.
    ---
    [View the release](https://github.com/anisharyal09/aniCe/releases)
    """
    var renders = 0
    for dark in [false, true] {
      for scale in [0.8, 1.0, 1.2] {
        for width in [360.0, 520.0] {
          preferences.set(scale, forKey: "ui.fontScale")
          let scheme: ColorScheme = dark ? .dark : .light
          let view = ReleaseNotesView(notes: notes, version: "v0.9.0-beta.2").padding(24)
            .frame(width: width, alignment: .topLeading)
            .background(AniCePalette.surface(scheme))
            .environment(\.colorScheme, scheme).defaultAppStorage(preferences)
          let host = NSHostingView(rootView: view)
          let size = host.fittingSize
          XCTAssertGreaterThan(size.height, 100)
          XCTAssertLessThan(size.height, 640)
          host.frame = NSRect(origin: .zero, size: size)
          host.layoutSubtreeIfNeeded()
          let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
          host.cacheDisplay(in: host.bounds, to: bitmap)
          let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
          XCTAssertGreaterThan(data.count, 1000)
          if let path = ProcessInfo.processInfo.environment["ANICE_REVIEW_RENDER_DIR"] {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("release-notes-\(dark ? "dark" : "light")-\(Int(width))-\(Int(scale * 100)).png"))
          }
          renders += 1
        }
      }
    }
    XCTAssertEqual(renders, 12)
  }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Detects, downloads, verifies, and manages the optional scrcpy + adb toolchain outside the app bundle.
import CryptoKit
import Foundation

enum AdbToolchainSource: String, Codable, Sendable, Equatable {
  case managed
  case system

  var label: String {
    switch self {
    case .managed: return "Managed by aniCe"
    case .system: return "Installed on this Mac"
    }
  }
}

struct AdbToolchainInstallation: Sendable, Equatable {
  let source: AdbToolchainSource
  let scrcpyURL: URL
  let adbURL: URL
  let serverURL: URL?
  let version: String?
  let installDirectory: URL

  var displayVersion: String {
    if let version, !version.isEmpty {
      return version.hasPrefix("v") ? version : "v\(version)"
    }
    return "Installed"
  }
}

struct ScrcpyReleaseInfo: Sendable, Equatable {
  let tag: String
  let assetName: String
  let downloadURL: URL
  let checksumsURL: URL?
  let releasePageURL: URL
  let assetSizeBytes: Int64?
}

struct AdbToolchainMetadata: Codable, Sendable, Equatable {
  let tag: String
  let assetName: String
  let sha256: String
  let installedAt: Date
}

enum AdbToolchainError: LocalizedError, Equatable {
  case invalidReleaseMetadata(String)
  case unsupportedArchitecture
  case untrustedDownloadHost(String)
  case checksumMissing(String)
  case checksumMismatch
  case extractionFailed(String)
  case missingExtractedBinary(String)
  case downloadFailed(String)

  var errorDescription: String? {
    switch self {
    case .invalidReleaseMetadata(let detail):
      return "Could not read scrcpy release metadata (\(detail))."
    case .unsupportedArchitecture:
      return "No compatible macOS scrcpy package was found for this Mac."
    case .untrustedDownloadHost(let host):
      return "Blocked download from unexpected host \(host)."
    case .checksumMissing(let name):
      return "Release SHA256SUMS.txt did not contain a digest for \(name)."
    case .checksumMismatch:
      return "Downloaded scrcpy archive failed SHA-256 verification."
    case .extractionFailed(let detail):
      return "Could not extract scrcpy archive: \(detail)"
    case .missingExtractedBinary(let name):
      return "Downloaded package was missing required file '\(name)'."
    case .downloadFailed(let detail):
      return "Download failed: \(detail)"
    }
  }
}

enum ScrcpyReleaseSelector {
  struct GitHubAsset: Decodable, Sendable {
    let name: String
    let size: Int64?
    let browserDownloadURL: String

    enum CodingKeys: String, CodingKey {
      case name
      case size
      case browserDownloadURL = "browser_download_url"
    }
  }

  struct GitHubRelease: Decodable, Sendable {
    let tagName: String
    let htmlURL: String
    let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
      case tagName = "tag_name"
      case htmlURL = "html_url"
      case assets
    }
  }

  static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/Genymobile/scrcpy/releases/latest")!
  static let latestReleaseWebURL = URL(string: "https://github.com/Genymobile/scrcpy/releases/latest")!
  static let releasesPageURL = URL(string: "https://github.com/Genymobile/scrcpy/releases")!

  static var currentArchToken: String {
    #if arch(arm64)
    return "aarch64"
    #else
    return "x86_64"
    #endif
  }

  static func isAllowedHost(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
    return host == "github.com"
      || host == "api.github.com"
      || host == "objects.githubusercontent.com"
      || host == "release-assets.githubusercontent.com"
      || host == "github-releases.githubusercontent.com"
  }

  /// Extracts a release tag from a resolved GitHub release URL such as
  /// `https://github.com/Genymobile/scrcpy/releases/tag/v5.1`.
  static func tag(fromReleasePageURL url: URL) -> String? {
    guard isAllowedHost(url), url.host?.lowercased() == "github.com" else { return nil }
    let components = url.pathComponents.filter { $0 != "/" }
    guard components.count == 5,
          components[0].lowercased() == "genymobile",
          components[1].lowercased() == "scrcpy",
          components[2].lowercased() == "releases",
          components[3].lowercased() == "tag" else {
      return nil
    }
    let tag = components[4].trimmingCharacters(in: .whitespacesAndNewlines)
    guard !tag.isEmpty, !tag.contains(".."), !tag.contains("/") else { return nil }
    return tag
  }

  static func releaseInfo(forTag rawTag: String, archToken: String = currentArchToken) throws -> ScrcpyReleaseInfo {
    let tag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !tag.isEmpty, !tag.contains(".."), !tag.contains("/") else {
      throw AdbToolchainError.invalidReleaseMetadata("empty release tag")
    }
    guard archToken == "aarch64" || archToken == "x86_64" else {
      throw AdbToolchainError.unsupportedArchitecture
    }
    let assetName = "scrcpy-macos-\(archToken)-\(tag).tar.gz"
    let base = "https://github.com/Genymobile/scrcpy/releases/download/\(tag)"
    guard let downloadURL = URL(string: "\(base)/\(assetName)"),
          let checksumsURL = URL(string: "\(base)/SHA256SUMS.txt"),
          let pageURL = URL(string: "https://github.com/Genymobile/scrcpy/releases/tag/\(tag)") else {
      throw AdbToolchainError.invalidReleaseMetadata("malformed release URL")
    }
    guard isAllowedHost(downloadURL), isAllowedHost(checksumsURL), isAllowedHost(pageURL) else {
      throw AdbToolchainError.untrustedDownloadHost(downloadURL.host ?? "unknown")
    }
    return ScrcpyReleaseInfo(
      tag: tag,
      assetName: assetName,
      downloadURL: downloadURL,
      checksumsURL: checksumsURL,
      releasePageURL: pageURL,
      assetSizeBytes: nil
    )
  }

  static func select(from data: Data, archToken: String = currentArchToken) throws -> ScrcpyReleaseInfo {
    let release: GitHubRelease
    do {
      release = try JSONDecoder().decode(GitHubRelease.self, from: data)
    } catch {
      throw AdbToolchainError.invalidReleaseMetadata(error.localizedDescription)
    }
    let tag = release.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !tag.isEmpty else {
      throw AdbToolchainError.invalidReleaseMetadata("empty release tag")
    }
    let prefix = "scrcpy-macos-\(archToken)-"
    guard let asset = release.assets.first(where: { $0.name.hasPrefix(prefix) && $0.name.hasSuffix(".tar.gz") }) else {
      throw AdbToolchainError.unsupportedArchitecture
    }
    guard let downloadURL = URL(string: asset.browserDownloadURL) else {
      throw AdbToolchainError.invalidReleaseMetadata("malformed asset URL")
    }
    guard isAllowedHost(downloadURL) else {
      throw AdbToolchainError.untrustedDownloadHost(downloadURL.host ?? "unknown")
    }
    let checksumsURL: URL? = release.assets
      .first(where: { $0.name == "SHA256SUMS.txt" })
      .flatMap { URL(string: $0.browserDownloadURL) }
      .flatMap { isAllowedHost($0) ? $0 : nil }
    let pageURL = URL(string: release.htmlURL).flatMap { isAllowedHost($0) ? $0 : nil } ?? releasesPageURL
    return ScrcpyReleaseInfo(
      tag: tag,
      assetName: asset.name,
      downloadURL: downloadURL,
      checksumsURL: checksumsURL,
      releasePageURL: pageURL,
      assetSizeBytes: asset.size
    )
  }

  static func parseSha256Sums(_ text: String, filename: String) -> String? {
    for rawLine in text.split(whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty else { continue }
      let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
      guard parts.count == 2 else { continue }
      let hash = String(parts[0]).lowercased()
      var name = String(parts[1]).trimmingCharacters(in: .whitespaces)
      if name.hasPrefix("*") { name.removeFirst() }
      if name == filename, hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) {
        return hash
      }
    }
    return nil
  }

  /// Parses `scrcpy --version` output (first line like `scrcpy 5.1 <https://github.com/Genymobile/scrcpy>`).
  static func parseVersionOutput(_ output: String) -> String? {
    guard let firstLine = output.split(whereSeparator: \.isNewline).first else { return nil }
    let tokens = firstLine.split(whereSeparator: \.isWhitespace)
    guard tokens.count >= 2, tokens[0].lowercased() == "scrcpy" else { return nil }
    let version = String(tokens[1]).trimmingCharacters(in: .whitespaces)
    return version.isEmpty ? nil : version
  }

  static func normalizedVersion(_ value: String) -> [Int] {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let stripped = trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? String(trimmed.dropFirst()) : trimmed
    let core = stripped.split(separator: "-", maxSplits: 1).first.map(String.init) ?? stripped
    return core.split(separator: ".").compactMap { Int($0) }
  }

  static func isNewer(remoteTag: String, than installedVersion: String?) -> Bool {
    guard let installedVersion, !installedVersion.isEmpty else { return true }
    let remote = normalizedVersion(remoteTag)
    let local = normalizedVersion(installedVersion)
    guard !remote.isEmpty, !local.isEmpty else {
      return remoteTag.trimmingCharacters(in: .whitespacesAndNewlines) != installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let count = max(remote.count, local.count)
    for index in 0..<count {
      let r = index < remote.count ? remote[index] : 0
      let l = index < local.count ? local[index] : 0
      if r != l { return r > l }
    }
    return false
  }
}

final class AdbToolchainManager: @unchecked Sendable {
  let managedDirectory: URL
  private let runner: any AdbProcessRunning
  private let urlSession: URLSession

  init(
    managedDirectory: URL? = nil,
    runner: any AdbProcessRunning = AdbProcessRunner(),
    urlSession: URLSession = .shared
  ) {
    self.managedDirectory = managedDirectory
      ?? MacAppStorage.applicationSupport.appendingPathComponent("Tools/scrcpy", isDirectory: true)
    self.runner = runner
    self.urlSession = urlSession
  }

  var metadataURL: URL {
    managedDirectory.appendingPathComponent("install-meta.json")
  }

  func detectInstallation(searchSystemPaths: [String]? = nil) async -> AdbToolchainInstallation? {
    let fm = FileManager.default

    // 1. Prefer aniCe's managed installation in Application Support.
    let managedScrcpy = managedDirectory.appendingPathComponent("scrcpy")
    let managedAdb = managedDirectory.appendingPathComponent("adb")
    let managedServer = managedDirectory.appendingPathComponent("scrcpy-server")
    if fm.isExecutableFile(atPath: managedScrcpy.path),
       fm.isExecutableFile(atPath: managedAdb.path),
       fm.fileExists(atPath: managedServer.path) {
      let version = await resolveVersion(scrcpyURL: managedScrcpy, metadataURL: metadataURL)
      return AdbToolchainInstallation(
        source: .managed,
        scrcpyURL: managedScrcpy,
        adbURL: managedAdb,
        serverURL: managedServer,
        version: version,
        installDirectory: managedDirectory
      )
    }

    // 2. Fallback to existing Homebrew / Android SDK binaries on this Mac.
    let home = fm.homeDirectoryForCurrentUser.path
    let candidateDirs = searchSystemPaths ?? [
      "/opt/homebrew/bin",
      "/usr/local/bin",
      "\(home)/Library/Android/sdk/platform-tools",
      "/usr/bin"
    ]
    let systemScrcpy = candidateDirs
      .map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("scrcpy") }
      .first { fm.isExecutableFile(atPath: $0.path) }
    let systemAdb = candidateDirs
      .map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("adb") }
      .first { fm.isExecutableFile(atPath: $0.path) }

    if let systemScrcpy, let systemAdb {
      let version = await resolveVersion(scrcpyURL: systemScrcpy, metadataURL: nil)
      return AdbToolchainInstallation(
        source: .system,
        scrcpyURL: systemScrcpy,
        adbURL: systemAdb,
        serverURL: nil,
        version: version,
        installDirectory: systemScrcpy.deletingLastPathComponent()
      )
    }

    return nil
  }

  func fetchLatestRelease() async throws -> ScrcpyReleaseInfo {
    // Prefer GitHub's web redirect (/releases/latest -> /releases/tag/<tag>) to avoid
    // unauthenticated api.github.com HTTP 403 rate limits.
    if let resolved = try await fetchLatestReleaseViaRedirect() {
      return resolved
    }

    var request = URLRequest(url: ScrcpyReleaseSelector.latestReleaseAPIURL)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("aniCe-macOS", forHTTPHeaderField: "User-Agent")
    request.timeoutInterval = 20

    let (data, response) = try await urlSession.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw AdbToolchainError.invalidReleaseMetadata("no HTTP response")
    }
    if http.statusCode == 403 || http.statusCode == 429 {
      throw AdbToolchainError.downloadFailed("GitHub rate limit reached. Try again later or open Releases on GitHub.")
    }
    guard (200..<300).contains(http.statusCode) else {
      throw AdbToolchainError.invalidReleaseMetadata("HTTP \(http.statusCode)")
    }
    return try ScrcpyReleaseSelector.select(from: data)
  }

  private func fetchLatestReleaseViaRedirect() async throws -> ScrcpyReleaseInfo? {
    var request = URLRequest(url: ScrcpyReleaseSelector.latestReleaseWebURL)
    request.httpMethod = "HEAD"
    request.setValue("aniCe-macOS", forHTTPHeaderField: "User-Agent")
    request.timeoutInterval = 15

    let (_, response) = try await urlSession.data(for: request)
    guard let http = response as? HTTPURLResponse,
          (200..<400).contains(http.statusCode),
          let finalURL = http.url,
          let tag = ScrcpyReleaseSelector.tag(fromReleasePageURL: finalURL) else {
      return nil
    }
    return try ScrcpyReleaseSelector.releaseInfo(forTag: tag)
  }

  func downloadAndInstall(
    release: ScrcpyReleaseInfo,
    onProgress: @escaping @Sendable (Double, String) -> Void
  ) async throws -> AdbToolchainInstallation {
    guard ScrcpyReleaseSelector.isAllowedHost(release.downloadURL) else {
      throw AdbToolchainError.untrustedDownloadHost(release.downloadURL.host ?? "unknown")
    }

    // 1. Fetch official SHA256SUMS.txt first so we can verify integrity before extracting.
    guard let checksumsURL = release.checksumsURL else {
      throw AdbToolchainError.checksumMissing(release.assetName)
    }
    onProgress(0.05, "Fetching checksums for \(release.tag)…")
    var sumRequest = URLRequest(url: checksumsURL)
    sumRequest.setValue("aniCe-macOS", forHTTPHeaderField: "User-Agent")
    sumRequest.timeoutInterval = 20
    let (sumData, sumResponse) = try await urlSession.data(for: sumRequest)
    guard let sumHTTP = sumResponse as? HTTPURLResponse, (200..<300).contains(sumHTTP.statusCode) else {
      throw AdbToolchainError.downloadFailed("Could not download SHA256SUMS.txt.")
    }
    let sumsText = String(decoding: sumData, as: UTF8.self)
    guard let expectedHash = ScrcpyReleaseSelector.parseSha256Sums(sumsText, filename: release.assetName) else {
      throw AdbToolchainError.checksumMissing(release.assetName)
    }

    // 2. Stream download to a temporary file while reporting progress and hashing incrementally.
    onProgress(0.1, "Downloading scrcpy \(release.tag)…")
    let fm = FileManager.default
    let parentDir = managedDirectory.deletingLastPathComponent()
    try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

    let workDir = parentDir.appendingPathComponent(".scrcpy-install-\(UUID().uuidString)", isDirectory: true)
    let archiveURL = workDir.appendingPathComponent(release.assetName)
    let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
    try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: workDir) }

    var downloadRequest = URLRequest(url: release.downloadURL)
    downloadRequest.setValue("aniCe-macOS", forHTTPHeaderField: "User-Agent")
    downloadRequest.timeoutInterval = 120

    let (bytesStream, downloadResponse) = try await urlSession.bytes(for: downloadRequest)
    guard let downloadHTTP = downloadResponse as? HTTPURLResponse, (200..<300).contains(downloadHTTP.statusCode) else {
      throw AdbToolchainError.downloadFailed("GitHub returned an error while downloading \(release.assetName).")
    }
    if let finalURL = downloadHTTP.url, !ScrcpyReleaseSelector.isAllowedHost(finalURL) {
      throw AdbToolchainError.untrustedDownloadHost(finalURL.host ?? "unknown")
    }

    let expectedTotal = downloadHTTP.expectedContentLength > 0
      ? downloadHTTP.expectedContentLength
      : (release.assetSizeBytes ?? 0)

    fm.createFile(atPath: archiveURL.path, contents: nil)
    let fileHandle = try FileHandle(forWritingTo: archiveURL)
    defer { try? fileHandle.close() }

    var hasher = SHA256()
    var downloaded: Int64 = 0
    var chunk = Data()
    chunk.reserveCapacity(64 * 1024)
    var lastReportedBytes: Int64 = 0

    for try await byte in bytesStream {
      try Task.checkCancellation()
      chunk.append(byte)
      if chunk.count >= 64 * 1024 {
        try fileHandle.write(contentsOf: chunk)
        hasher.update(data: chunk)
        downloaded += Int64(chunk.count)
        chunk.removeAll(keepingCapacity: true)
        if downloaded - lastReportedBytes >= 256 * 1024 {
          lastReportedBytes = downloaded
          let fraction = expectedTotal > 0 ? min(1.0, Double(downloaded) / Double(expectedTotal)) : 0.5
          onProgress(0.1 + fraction * 0.72, "Downloading scrcpy \(release.tag)…")
        }
      }
    }
    if !chunk.isEmpty {
      try fileHandle.write(contentsOf: chunk)
      hasher.update(data: chunk)
      downloaded += Int64(chunk.count)
    }
    try fileHandle.close()

    // 3. Verify SHA-256 digest before touching tar.
    onProgress(0.85, "Verifying SHA-256 checksum…")
    let actualHash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    guard actualHash == expectedHash else {
      throw AdbToolchainError.checksumMismatch
    }

    // 4. Inspect archive entries to guard against path traversal, then extract.
    onProgress(0.9, "Extracting scrcpy \(release.tag)…")
    let listOut = try await runner.run(
      executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
      arguments: ["-tzf", archiveURL.path],
      environment: nil,
      timeout: .seconds(20)
    )
    guard listOut.succeeded else {
      throw AdbToolchainError.extractionFailed(listOut.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    for entry in listOut.stdout.split(whereSeparator: \.isNewline) {
      let path = String(entry)
      if path.hasPrefix("/") || path.split(separator: "/").contains("..") {
        throw AdbToolchainError.extractionFailed("Archive contained an unsafe path.")
      }
    }

    let extractOut = try await runner.run(
      executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
      arguments: ["-xzf", archiveURL.path, "--strip-components=1", "-C", extractDir.path],
      environment: nil,
      timeout: .seconds(30)
    )
    guard extractOut.succeeded else {
      throw AdbToolchainError.extractionFailed(extractOut.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // Ensure required binaries exist and have execute permissions.
    for required in ["scrcpy", "adb", "scrcpy-server"] {
      let fileURL = extractDir.appendingPathComponent(required)
      guard fm.fileExists(atPath: fileURL.path) else {
        throw AdbToolchainError.missingExtractedBinary(required)
      }
      if required != "scrcpy-server" {
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fileURL.path)
      }
    }

    // Best-effort quarantine cleanup on the newly extracted directory.
    _ = try? await runner.run(
      executableURL: URL(fileURLWithPath: "/usr/bin/xattr"),
      arguments: ["-dr", "com.apple.quarantine", extractDir.path],
      environment: nil,
      timeout: .seconds(5)
    )

    // Write install metadata.
    let meta = AdbToolchainMetadata(
      tag: release.tag,
      assetName: release.assetName,
      sha256: actualHash,
      installedAt: Date()
    )
    let metaData = try JSONEncoder().encode(meta)
    try metaData.write(to: extractDir.appendingPathComponent("install-meta.json"), options: .atomic)

    // 5. Atomically swap into managedDirectory.
    onProgress(0.96, "Finalizing installation…")
    if fm.fileExists(atPath: managedDirectory.path) {
      _ = try fm.replaceItemAt(managedDirectory, withItemAt: extractDir)
    } else {
      try fm.moveItem(at: extractDir, to: managedDirectory)
    }

    onProgress(1.0, "Installed scrcpy \(release.tag)")
    return AdbToolchainInstallation(
      source: .managed,
      scrcpyURL: managedDirectory.appendingPathComponent("scrcpy"),
      adbURL: managedDirectory.appendingPathComponent("adb"),
      serverURL: managedDirectory.appendingPathComponent("scrcpy-server"),
      version: release.tag,
      installDirectory: managedDirectory
    )
  }

  func removeManagedInstallation() throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: managedDirectory.path) {
      try fm.removeItem(at: managedDirectory)
    }
  }

  private func resolveVersion(scrcpyURL: URL, metadataURL: URL?) async -> String? {
    if let metadataURL,
       let data = try? Data(contentsOf: metadataURL),
       let meta = try? JSONDecoder().decode(AdbToolchainMetadata.self, from: data),
       !meta.tag.isEmpty {
      return meta.tag
    }
    if let output = try? await runner.run(
      executableURL: scrcpyURL,
      arguments: ["--version"],
      environment: nil,
      timeout: .seconds(5)
    ), output.succeeded {
      return ScrcpyReleaseSelector.parseVersionOutput(output.stdout)
    }
    return nil
  }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Detects, downloads, verifies, and manages the optional scrcpy + adb toolchain outside the app bundle.
import CryptoKit
import Foundation

enum AdbToolchainSource: String, Sendable, Equatable {
  case managed
  case system

  var label: String {
    self == .managed ? "Managed by aniCe" : "Installed on this Mac"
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
    guard let version, !version.isEmpty else { return "Installed" }
    return version.hasPrefix("v") ? version : "v\(version)"
  }
}

struct ScrcpyReleaseInfo: Sendable, Equatable {
  let tag: String
  let assetName: String
  let downloadURL: URL
  let checksumsURL: URL?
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
    case .invalidReleaseMetadata(let detail): return "Could not read scrcpy release metadata (\(detail))."
    case .unsupportedArchitecture: return "No compatible macOS scrcpy package was found for this Mac."
    case .untrustedDownloadHost(let host): return "Blocked download from unexpected host \(host)."
    case .checksumMissing(let name): return "Release SHA256SUMS.txt did not contain a digest for \(name)."
    case .checksumMismatch: return "Downloaded scrcpy archive failed SHA-256 verification."
    case .extractionFailed(let detail): return "Could not extract scrcpy archive: \(detail)"
    case .missingExtractedBinary(let name): return "Downloaded package was missing required file '\(name)'."
    case .downloadFailed(let detail): return "Download failed: \(detail)"
    }
  }
}

enum ScrcpyReleaseSelector {
  struct GitHubAsset: Decodable, Sendable {
    let name: String
    let size: Int64?
    let browserDownloadUrl: String
  }

  struct GitHubRelease: Decodable, Sendable {
    let tagName: String
    let assets: [GitHubAsset]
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

  private static let allowedHosts: Set<String> = [
    "github.com",
    "api.github.com",
    "objects.githubusercontent.com",
    "release-assets.githubusercontent.com",
    "github-releases.githubusercontent.com"
  ]

  static func isAllowedHost(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
    return allowedHosts.contains(host)
  }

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
          let checksumsURL = URL(string: "\(base)/SHA256SUMS.txt") else {
      throw AdbToolchainError.invalidReleaseMetadata("malformed release URL")
    }
    guard isAllowedHost(downloadURL), isAllowedHost(checksumsURL) else {
      throw AdbToolchainError.untrustedDownloadHost(downloadURL.host ?? "unknown")
    }
    return ScrcpyReleaseInfo(
      tag: tag,
      assetName: assetName,
      downloadURL: downloadURL,
      checksumsURL: checksumsURL,
      assetSizeBytes: nil
    )
  }

  static func select(from data: Data, archToken: String = currentArchToken) throws -> ScrcpyReleaseInfo {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let release: GitHubRelease
    do {
      release = try decoder.decode(GitHubRelease.self, from: data)
    } catch {
      throw AdbToolchainError.invalidReleaseMetadata(error.localizedDescription)
    }
    let tag = release.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !tag.isEmpty else { throw AdbToolchainError.invalidReleaseMetadata("empty release tag") }
    let prefix = "scrcpy-macos-\(archToken)-"
    guard let asset = release.assets.first(where: { $0.name.hasPrefix(prefix) && $0.name.hasSuffix(".tar.gz") }) else {
      throw AdbToolchainError.unsupportedArchitecture
    }
    guard let downloadURL = URL(string: asset.browserDownloadUrl) else {
      throw AdbToolchainError.invalidReleaseMetadata("malformed asset URL")
    }
    guard isAllowedHost(downloadURL) else {
      throw AdbToolchainError.untrustedDownloadHost(downloadURL.host ?? "unknown")
    }
    let checksumsURL = release.assets
      .first(where: { $0.name == "SHA256SUMS.txt" })
      .flatMap { URL(string: $0.browserDownloadUrl) }
      .flatMap { isAllowedHost($0) ? $0 : nil }
    return ScrcpyReleaseInfo(
      tag: tag,
      assetName: asset.name,
      downloadURL: downloadURL,
      checksumsURL: checksumsURL,
      assetSizeBytes: asset.size
    )
  }

  static func parseSha256Sums(_ text: String, filename: String) -> String? {
    for rawLine in text.split(whereSeparator: \.isNewline) {
      let parts = rawLine.trimmingCharacters(in: .whitespaces)
        .split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
      guard parts.count == 2 else { continue }
      let hash = String(parts[0]).lowercased()
      var name = String(parts[1]).trimmingCharacters(in: .whitespaces)
      if name.hasPrefix("*") { name.removeFirst() }
      if name == filename, hash.count == 64, hash.allSatisfy(\.isHexDigit) {
        return hash
      }
    }
    return nil
  }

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
    for index in 0..<max(remote.count, local.count) {
      let r = index < remote.count ? remote[index] : 0
      let l = index < local.count ? local[index] : 0
      if r != l { return r > l }
    }
    return false
  }
}

/// Validates redirect hosts before URLSession follows them and forwards OS-buffered download progress.
private final class AllowedHostTransferDelegate: NSObject, URLSessionTaskDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var blockedHost: String?
  private let expectedTotalFallback: Int64
  private let onFraction: (@Sendable (Double) -> Void)?

  init(expectedTotalFallback: Int64 = 0, onFraction: (@Sendable (Double) -> Void)? = nil) {
    self.expectedTotalFallback = expectedTotalFallback
    self.onFraction = onFraction
  }

  var rejectedHost: String? { lock.withLock { blockedHost } }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard let url = request.url, ScrcpyReleaseSelector.isAllowedHost(url) else {
      lock.withLock { blockedHost = request.url?.host ?? "unknown" }
      task.cancel()
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64,
    totalBytesExpectedToWrite: Int64
  ) {
    guard let onFraction else { return }
    let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedTotalFallback
    let fraction = total > 0 ? min(1.0, Double(totalBytesWritten) / Double(total)) : 0.5
    onFraction(fraction)
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

struct AdbToolchainManager: Sendable {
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

  var metadataURL: URL { managedDirectory.appendingPathComponent("install-meta.json") }

  func detectInstallation(searchSystemPaths: [String]? = nil) async -> AdbToolchainInstallation? {
    let fm = FileManager.default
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
    if let resolved = try await fetchLatestReleaseViaRedirect() {
      return resolved
    }
    var request = makeRequest(url: ScrcpyReleaseSelector.latestReleaseAPIURL, timeout: 20)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let (data, http) = try await fetchDataValidated(request)
    if http.statusCode == 403 || http.statusCode == 429 {
      throw AdbToolchainError.downloadFailed("GitHub rate limit reached. Try again later or open Releases on GitHub.")
    }
    guard (200..<300).contains(http.statusCode) else {
      throw AdbToolchainError.invalidReleaseMetadata("HTTP \(http.statusCode)")
    }
    return try ScrcpyReleaseSelector.select(from: data)
  }

  private func fetchLatestReleaseViaRedirect() async throws -> ScrcpyReleaseInfo? {
    var request = makeRequest(url: ScrcpyReleaseSelector.latestReleaseWebURL, timeout: 15)
    request.httpMethod = "HEAD"
    let (_, http) = try await fetchDataValidated(request)
    guard (200..<400).contains(http.statusCode),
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
    guard let checksumsURL = release.checksumsURL, ScrcpyReleaseSelector.isAllowedHost(checksumsURL) else {
      throw AdbToolchainError.checksumMissing(release.assetName)
    }

    onProgress(0.05, "Fetching checksums for \(release.tag)…")
    let (sumData, sumHTTP) = try await fetchDataValidated(makeRequest(url: checksumsURL, timeout: 20))
    guard (200..<300).contains(sumHTTP.statusCode) else {
      throw AdbToolchainError.downloadFailed("Could not download SHA256SUMS.txt.")
    }
    let sumsText = String(decoding: sumData, as: UTF8.self)
    guard let expectedHash = ScrcpyReleaseSelector.parseSha256Sums(sumsText, filename: release.assetName) else {
      throw AdbToolchainError.checksumMissing(release.assetName)
    }

    onProgress(0.1, "Downloading scrcpy \(release.tag)…")
    let fm = FileManager.default
    let parentDir = managedDirectory.deletingLastPathComponent()
    try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

    let workDir = parentDir.appendingPathComponent(".scrcpy-install-\(UUID().uuidString)", isDirectory: true)
    let archiveURL = workDir.appendingPathComponent(release.assetName)
    let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
    try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: workDir) }

    let delegate = AllowedHostTransferDelegate(expectedTotalFallback: release.assetSizeBytes ?? 0) { fraction in
      onProgress(0.1 + fraction * 0.72, "Downloading scrcpy \(release.tag)…")
    }
    let downloadedTempURL: URL
    let downloadResponse: URLResponse
    do {
      (downloadedTempURL, downloadResponse) = try await urlSession.download(
        for: makeRequest(url: release.downloadURL, timeout: 120),
        delegate: delegate
      )
    } catch {
      if let host = delegate.rejectedHost {
        throw AdbToolchainError.untrustedDownloadHost(host)
      }
      throw error
    }
    guard let downloadHTTP = downloadResponse as? HTTPURLResponse, (200..<300).contains(downloadHTTP.statusCode) else {
      try? fm.removeItem(at: downloadedTempURL)
      throw AdbToolchainError.downloadFailed("GitHub returned an error while downloading \(release.assetName).")
    }
    if let finalURL = downloadHTTP.url, !ScrcpyReleaseSelector.isAllowedHost(finalURL) {
      try? fm.removeItem(at: downloadedTempURL)
      throw AdbToolchainError.untrustedDownloadHost(finalURL.host ?? "unknown")
    }
    try fm.moveItem(at: downloadedTempURL, to: archiveURL)

    onProgress(0.85, "Verifying SHA-256 checksum…")
    let actualHash = try Self.sha256Hex(ofFileAt: archiveURL)
    guard actualHash == expectedHash else {
      throw AdbToolchainError.checksumMismatch
    }

    onProgress(0.9, "Extracting scrcpy \(release.tag)…")
    let listOut = try await runner.run(
      executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
      arguments: ["-tzf", archiveURL.path],
      timeout: .seconds(20)
    )
    guard listOut.succeeded else {
      throw AdbToolchainError.extractionFailed(Self.processFailureMessage(listOut, fallback: "listing archive timed out"))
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
      timeout: .seconds(30)
    )
    guard extractOut.succeeded else {
      throw AdbToolchainError.extractionFailed(Self.processFailureMessage(extractOut, fallback: "extraction timed out"))
    }

    for required in ["scrcpy", "adb", "scrcpy-server"] {
      let fileURL = extractDir.appendingPathComponent(required)
      guard fm.fileExists(atPath: fileURL.path) else {
        throw AdbToolchainError.missingExtractedBinary(required)
      }
      if required != "scrcpy-server" {
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fileURL.path)
      }
    }

    _ = try? await runner.run(
      executableURL: URL(fileURLWithPath: "/usr/bin/xattr"),
      arguments: ["-dr", "com.apple.quarantine", extractDir.path],
      timeout: .seconds(5)
    )

    let meta = AdbToolchainMetadata(tag: release.tag, assetName: release.assetName, sha256: actualHash, installedAt: Date())
    try JSONEncoder().encode(meta).write(to: extractDir.appendingPathComponent("install-meta.json"), options: .atomic)

    onProgress(0.96, "Finalizing installation…")
    if fm.fileExists(atPath: managedDirectory.path) {
      _ = try fm.replaceItemAt(managedDirectory, withItemAt: extractDir)
    } else {
      try fm.moveItem(at: extractDir, to: managedDirectory)
    }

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
    if FileManager.default.fileExists(atPath: managedDirectory.path) {
      try FileManager.default.removeItem(at: managedDirectory)
    }
  }

  private func makeRequest(url: URL, timeout: TimeInterval) -> URLRequest {
    var request = URLRequest(url: url)
    request.setValue("aniCe-macOS", forHTTPHeaderField: "User-Agent")
    request.timeoutInterval = timeout
    return request
  }

  private func fetchDataValidated(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let delegate = AllowedHostTransferDelegate()
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await urlSession.data(for: request, delegate: delegate)
    } catch {
      if let host = delegate.rejectedHost {
        throw AdbToolchainError.untrustedDownloadHost(host)
      }
      throw error
    }
    guard let http = response as? HTTPURLResponse else {
      throw AdbToolchainError.invalidReleaseMetadata("no HTTP response")
    }
    if let finalURL = http.url, !ScrcpyReleaseSelector.isAllowedHost(finalURL) {
      throw AdbToolchainError.untrustedDownloadHost(finalURL.host ?? "unknown")
    }
    return (data, http)
  }

  private static func sha256Hex(ofFileAt url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
      try Task.checkCancellation()
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private static func processFailureMessage(_ output: AdbProcessOutput, fallback: String) -> String {
    let stderr = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    if !stderr.isEmpty { return stderr }
    return output.timedOut ? fallback : "exit status \(output.exitCode)"
  }

  private func resolveVersion(scrcpyURL: URL, metadataURL: URL?) async -> String? {
    if let metadataURL,
       let data = try? Data(contentsOf: metadataURL),
       let meta = try? JSONDecoder().decode(AdbToolchainMetadata.self, from: data),
       !meta.tag.isEmpty {
      return meta.tag
    }
    if let output = try? await runner.run(executableURL: scrcpyURL, arguments: ["--version"], timeout: .seconds(5)),
       output.succeeded {
      return ScrcpyReleaseSelector.parseVersionOutput(output.stdout)
    }
    return nil
  }
}

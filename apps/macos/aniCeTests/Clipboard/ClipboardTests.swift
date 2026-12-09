// SPDX-License-Identifier: GPL-3.0-or-later
// Exercises independent clipboard vectors, native failure isolation and cross-transport idempotency without the real pasteboard.
import XCTest
import CryptoKit
import SwiftUI
@testable import aniCe

@MainActor final class ClipboardNativeFake: NativeClipboard {
  var automaticAccessAllowed = true
  var sample: ClipboardSample? = ClipboardSample(text: "local", token: "1")
  var fail = false
  var writes = 0
  var observer: (@MainActor () -> Void)?
  func read() -> ClipboardSample? { sample }
  func token() -> String? { sample?.token ?? "empty" }
  func write(_ text: String, sensitive: Bool) -> Bool {
    guard !fail else { return false }
    writes += 1; sample = ClipboardSample(text: text, sensitive: sensitive, excluded: true, token: "write-\(writes)"); observer?(); return true
  }
  func observe(_ enabled: Bool, changed: @escaping @MainActor () -> Void) { observer = enabled ? changed : nil }
}
@MainActor private final class ClipboardChannel: SecuredChannel {
  let descriptor: ChannelDescriptor
  var sent: [ClipboardMessage] = []
  var blocked = false
  var fail = false
  var attempts = 0
  init(_ transport: String = "lan") {
    descriptor = ChannelDescriptor(instance: UUID().uuidString, transport: transport, peer: try! DeviceIdentity(deviceId: "01234567-89ab-4cde-8fab-0123456789ab", deviceName: "Device", publicKey: P256.Signing.PrivateKey(rawRepresentation: Data(repeating: 1, count: 32)).publicKey.x963Representation))
  }
  func sendData(_ bytes: Data) async throws {
    attempts += 1
    if blocked { throw SessionBackpressure() }; if fail { throw SessionFailure.cancelled }
    sent.append(try XCTUnwrap(ClipboardMessage.decode(bytes)))
  }
}
@MainActor private final class ClipboardClock {
  private(set) var time: TimeInterval = 0
  private var sleepers: [UUID: (TimeInterval, CheckedContinuation<Void, Error>)] = [:]
  func wait(_ duration: TimeInterval) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
        else { sleepers[id] = (time + duration, continuation) }
      }
    } onCancel: {
      Task { @MainActor in self.sleepers.removeValue(forKey: id)?.1.resume(throwing: CancellationError()) }
    }
  }
  func waitingAt(_ deadline: TimeInterval) -> Bool { sleepers.values.contains { abs($0.0 - deadline) < 0.000001 } }
  func advance(_ duration: TimeInterval) {
    time += duration
    let due = sleepers.filter { $0.value.0 <= time }
    for id in due.keys { sleepers.removeValue(forKey: id) }
    for (_, value) in due { value.1.resume() }
  }
}
@MainActor private final class ClipboardHarness {
  let clock = ClipboardClock()
  var time: TimeInterval {
    get { clock.time }
    set { clock.advance(newValue - clock.time) }
  }
  let native = ClipboardNativeFake()
  var openedURLs: [URL] = []
  var openResult = true
  lazy var owner = MacClipboardModel(native: native, now: { [clock] in clock.time }, wait: { [clock] in try await clock.wait($0) }, openURL: { [weak self] url in
    self?.openedURLs.append(url)
    return self?.openResult ?? false
  })
  let epoch = UUID().uuidString.lowercased()
  func ready(_ c: ClipboardChannel) async throws {
    owner.available(c)
    _ = await owner.handle(try ClipboardMessage(kind: 1, fields: [.text(epoch), .integer(65536), .integer(3072)]).encode(), on: c.descriptor)
    _ = await owner.handle(try ClipboardMessage(kind: 2, fields: [.integer(1), .bool(true)]).encode(), on: c.descriptor)
    for _ in 0..<10 { await Task.yield() }
  }
  @discardableResult func receive(_ c: ClipboardChannel, text: String = "hello", revision: Int64 = 1, id: String = UUID().uuidString.lowercased(), mode: Int64 = 0, sensitive: Bool = false) async throws -> ClipboardMessage {
    let data = Data(text.utf8)
    let begin = ClipboardMessage(kind: 3, fields: [.text(epoch), .integer(revision), .text(id), .integer(mode), .bool(sensitive), .integer(Int64(data.count)), .integer(Int64((data.count + 3071) / 3072)), .bytes(Data(SHA256.hash(data: data)))])
    _ = await owner.handle(try begin.encode(), on: c.descriptor)
    for index in 0..<Int(begin.number(6)) {
      let start = index * 3072
      _ = await owner.handle(try ClipboardMessage(kind: 4, fields: [.text(id), .integer(Int64(index)), .bytes(data.subdata(in: start..<min(start + 3072, data.count)))]).encode(), on: c.descriptor)
    }
    _ = await owner.handle(try ClipboardMessage.id(5, id).encode(), on: c.descriptor)
    return begin
  }
}
private struct FailedHistoryStorage: ClipboardHistoryStorage {
  let entry = ClipboardHistoryEntry(id: UUID().uuidString.lowercased(), text: "preserved", origin: "phone", timestamp: Date(), credential: nil)
  func load() throws -> ClipboardHistoryState? { ClipboardHistoryState(entries: [entry]) }
  func save(_ entries: [ClipboardHistoryEntry], enabled: Bool, capacity: Int) throws { throw CocoaError(.fileWriteNoPermission) }
  func delete() throws { throw CocoaError(.fileWriteNoPermission) }
}
final class ClipboardTests: XCTestCase {
  @MainActor func testCompactSettingsRetainCapacityPickerWithCollectionOff() async throws {
    let name = "aniCe.ClipboardCapacityLayout.\(UUID())"
    let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { preferences.removePersistentDomain(forName: name) }
    let history = ClipboardHistory()
    let native = ClipboardNativeFake()
    let model = MacClipboardModel(native: native, history: history)
    defer { model.invalidate() }
    for capacity in [20, 50, 100] {
      history.setCapacity(capacity)
      try await until { history.capacity == capacity }
      for scheme in [ColorScheme.light, .dark] {
        for scale in [0.8, 1.2] {
          preferences.set(scale, forKey: "ui.fontScale")
          let picker = NSHostingView(rootView: ClipboardHistoryCapacityPicker(history: history, fontScale: scale)
            .frame(width: 270).environment(\.colorScheme, scheme))
          picker.frame.size = picker.fittingSize
          picker.layoutSubtreeIfNeeded()
          XCTAssertEqual(picker.bounds.width, 270, accuracy: 1)
          XCTAssertGreaterThanOrEqual(picker.bounds.height, 32)
          let bitmap = try XCTUnwrap(picker.bitmapImageRepForCachingDisplay(in: picker.bounds))
          picker.cacheDisplay(in: picker.bounds, to: bitmap)
          XCTAssertGreaterThan(try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).count, 300)

          let settings = NSHostingView(rootView: ClipboardSettingsView(model: model, peers: [], compactSettings: true)
            .padding(14).frame(width: 300).environment(\.colorScheme, scheme).defaultAppStorage(preferences))
          settings.frame.size = settings.fittingSize
          settings.layoutSubtreeIfNeeded()
          XCTAssertGreaterThan(settings.bounds.height, 140, "Compact settings must retain the capacity row even before opt-in")
          XCTAssertFalse(history.enabled, "Changing or displaying capacity is not consent to collect text")
          XCTAssertEqual(history.capacity, capacity)
        }
      }
    }
    XCTAssertEqual(native.writes, 0)
    XCTAssertNil(native.observer)
  }

  @MainActor func testCompactClipboardPauseRowRendersAtLargeTextInBothThemes() async throws {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("anice-clipboard-refinement-renders", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let suite = "aniCe.ClipboardPauseLayout.\(UUID())"
    let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let history = ClipboardHistory(preferences: preferences)
    history.setEnabled(true)
    try await until { history.enabled }
    let native = ClipboardNativeFake()
    let model = MacClipboardModel(native: native, history: history)
    defer { model.invalidate(); history.resumeCollection() }
    var renders = 0
    for paused in [false, true] {
      if paused { history.pauseCollection(seconds: nil) } else { history.resumeCollection() }
      for scheme in [ColorScheme.light, .dark] {
        for width in [300.0, 600.0] {
          preferences.set(1.2, forKey: "ui.fontScale")
          let view = ClipboardSettingsView(model: model, peers: [], compactSettings: true)
            .padding(14).frame(width: width)
            .background(AniCePalette.surface(scheme))
            .environment(\.colorScheme, scheme).defaultAppStorage(preferences)
          let host = NSHostingView(rootView: view)
          host.frame.size = host.fittingSize
          host.layoutSubtreeIfNeeded()
          XCTAssertEqual(host.bounds.width, width, accuracy: 1)
          XCTAssertLessThan(host.bounds.height, 320)
          let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
          host.cacheDisplay(in: host.bounds, to: bitmap)
          try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: directory.appendingPathComponent("clipboard-\(paused)-\(scheme)-\(Int(width)).png"))
          renders += 1
        }
      }
    }
    XCTAssertEqual(renders, 8)
    XCTAssertEqual(native.writes, 0)
    print("Clipboard pause layout renders: \(directory.path)")
  }

  @MainActor func testHistoryPauseSurvivesRestartAndExpiryWithoutChangingConsent() async throws {
    let name = "aniCe.HistoryPause.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let history = ClipboardHistory(preferences: defaults)
    history.pauseCollection(seconds: nil)
    let restored = ClipboardHistory(preferences: defaults)
    XCTAssertTrue(restored.collectionPaused)
    restored.resumeCollection()
    defaults.set(true, forKey: "clipboard.historyPaused")
    defaults.set(Date(timeIntervalSinceNow: -10), forKey: "clipboard.historyPauseDeadline")
    let expired = ClipboardHistory(preferences: defaults)
    for _ in 0..<30 { await Task.yield() }
    expired.reconcilePause()
    XCTAssertFalse(expired.collectionPaused)
    XCTAssertFalse(expired.enabled)
    history.resumeCollection()
  }

  @MainActor func testUndoAndRedoRespectHistoryLimitsAfterNewCaptures() async throws {
    for capacity in [20, 100] {
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let file = ClipboardHistoryFile(url: directory.appendingPathComponent("history.json"))
      let history = ClipboardHistory(storage: file, capacity: capacity)
      history.setEnabled(true); try await until { history.enabled }
      for index in 0..<capacity {
        history.record(ClipboardSample(text: "old-\(index)"), origin: "mac")
      }
      try await until { history.entries.count == capacity }
      history.clear(); try await until { history.entries.isEmpty }
      history.record(ClipboardSample(text: "new"), origin: "mac")
      try await until { history.entries.count == 1 }
      history.undo(); try await until { history.canRedo || history.error != nil }
      XCTAssertNil(history.error)
      XCTAssertEqual(history.entries.count, capacity)
      XCTAssertEqual(history.entries.first?.text, "new")
      XCTAssertFalse(history.entries.contains { $0.text == "old-0" })
      XCTAssertNotNil(history.editStatus)
      XCTAssertEqual(try file.load()?.entries, history.entries)
      history.redo(); try await until { !history.canRedo }
      XCTAssertEqual(history.entries.map(\.text), ["new"])
      history.undo(); try await until { history.canRedo }
      XCTAssertEqual(history.entries.count, capacity)
      XCTAssertEqual(try file.load()?.entries, history.entries)
    }
  }

  @MainActor func testUndoPinChangesAndCapacityReductionKeepPinsAndCurrentLimit() async throws {
    let history = ClipboardHistory(capacity: 50)
    history.setEnabled(true); try await until { history.enabled }
    for index in 0..<50 { history.record(ClipboardSample(text: "old-\(index)"), origin: "mac") }
    try await until { history.entries.count == 50 }
    let pinned = try XCTUnwrap(history.entries.last)
    history.togglePin(pinned.id); try await until { history.entries.last?.pinned == true }
    history.clear(); try await until { history.entries.count == 1 }
    history.setCapacity(20); try await until { history.capacity == 20 }
    history.undo(); try await until { history.canRedo }
    XCTAssertEqual(history.entries.count, 21)
    XCTAssertEqual(history.entries.filter(\.pinned).map(\.id), [pinned.id])
    XCTAssertEqual(history.entries.filter { !$0.pinned }.count, 20)
    history.undo(); try await until { !history.entries.contains(where: \.pinned) }
    XCTAssertEqual(history.entries.count, 20, "Unpinning through Undo also obeys the current capacity")
    history.redo(); try await until { history.entries.contains(where: \.pinned) }
    XCTAssertEqual(history.entries.count, 21)
    XCTAssertEqual(history.entries.filter(\.pinned).map(\.id), [pinned.id])
  }

  @MainActor func testUndoRestoresOnlyPinsThatFitBesideNewCaptures() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = ClipboardHistoryFile(url: directory.appendingPathComponent("history.json"))
    let pins = (0..<100).map { index in
      ClipboardHistoryEntry(id: UUID().uuidString.lowercased(), text: "pin-\(index)", origin: "mac",
        timestamp: Date(timeIntervalSince1970: Double(100 - index)), credential: nil, pinned: true)
    }
    try file.save(pins, capacity: 100)
    let history = ClipboardHistory(storage: file)
    try await until { history.entries.count == 100 }
    history.delete(Set(pins.map(\.id)), fromPinned: true)
    try await until { history.entries.isEmpty }
    history.record(ClipboardSample(text: "new capture"), origin: "mac")
    try await until { history.entries.count == 1 }
    history.undo(); try await until { history.canRedo }
    XCTAssertEqual(history.entries.count, 100)
    XCTAssertEqual(history.entries.first?.text, "new capture")
    XCTAssertEqual(history.entries.filter(\.pinned).count, 99)
    XCTAssertFalse(history.entries.contains { $0.id == pins.last?.id })
    XCTAssertNotNil(history.editStatus)
    XCTAssertEqual(try file.load()?.entries, history.entries)
    history.redo(); try await until { !history.canRedo }
    XCTAssertEqual(history.entries.map(\.text), ["new capture"])
  }

  @MainActor func testFailedUndoPreservesStorageAndCanBeRetried() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let backup = directory.appendingPathExtension("backup")
    defer {
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.removeItem(at: backup)
    }
    let file = ClipboardHistoryFile(url: directory.appendingPathComponent("history.json"))
    let history = ClipboardHistory(storage: file)
    history.setEnabled(true); try await until { history.enabled }
    history.record(ClipboardSample(text: "restore me"), origin: "mac")
    try await until { history.entries.count == 1 }
    history.clear(); try await until { history.entries.isEmpty }
    let durable = try Data(contentsOf: file.url)
    try FileManager.default.moveItem(at: directory, to: backup)
    try Data("blocked directory".utf8).write(to: directory)
    history.undo(); try await until { history.error != nil }
    XCTAssertTrue(history.entries.isEmpty)
    XCTAssertTrue(history.canUndo)
    XCTAssertFalse(history.canRedo)
    XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("history.json")), durable)
    try FileManager.default.removeItem(at: directory)
    try FileManager.default.moveItem(at: backup, to: directory)
    history.undo(); try await until { history.canRedo }
    XCTAssertNil(history.error)
    XCTAssertEqual(history.entries.map(\.text), ["restore me"])
    XCTAssertEqual(try file.load()?.entries, history.entries)
  }

  @MainActor func testUndoPreservesNewlyCollectedClips() async throws {
    let history = ClipboardHistory()
    history.setEnabled(true); try await until { history.enabled }
    history.record(ClipboardSample(text: "first"), origin: "mac")
    try await until { history.entries.count == 1 }
    let first = history.entries[0]
    history.delete(first.id); try await until { history.entries.isEmpty }
    history.record(ClipboardSample(text: "later"), origin: "mac")
    try await until { history.entries.count == 1 }
    history.undo(); try await until { history.entries.count == 2 }
    XCTAssertEqual(Set(history.entries.map(\.text)), ["first", "later"])
    history.redo(); try await until { history.entries.count == 1 }
    XCTAssertEqual(history.entries[0].text, "later")
  }

  @MainActor func testProtectedPinsUndoAndHistoryOnlyPause() async throws {
    let history = ClipboardHistory()
    history.setEnabled(true)
    try await until { history.enabled }
    history.record(ClipboardSample(text: "pinned"), origin: "mac")
    try await until { history.entries.count == 1 }
    let id = history.entries[0].id
    history.togglePin(id)
    try await until { history.entries[0].pinned }
    history.delete(id)
    for _ in 0..<15 { await Task.yield() }
    XCTAssertEqual(history.entries.count, 1)
    history.pauseCollection(seconds: nil)
    history.record(ClipboardSample(text: "during pause"), origin: "mac")
    XCTAssertFalse(history.collecting)
    XCTAssertTrue(history.enabled)
    history.resumeCollection()
    history.delete(id, fromPinned: true)
    try await until { history.entries.isEmpty }
    history.undo()
    try await until { history.entries.count == 1 }
    XCTAssertTrue(history.entries[0].pinned)
    history.redo()
    try await until { history.entries.isEmpty }
  }

  @MainActor func testTrayHistoryRequiresCurrentExplicitConsent() async throws {
    let history = ClipboardHistory()
    let consent = PasteTrayHistoryConsent()
    consent.confirm(history: history)
    consent.request()
    XCTAssertTrue(consent.isPresented)
    XCTAssertFalse(history.enabled)
    consent.cancel()
    consent.confirm(history: history)
    for _ in 0..<10 { await Task.yield() }
    XCTAssertFalse(history.enabled)
    consent.request()
    consent.confirm(history: history)
    XCTAssertFalse(consent.isPresented)
    try await until { history.enabled }
    history.setEnabled(false)
    try await until { !history.enabled }
    consent.confirm(history: history)
    for _ in 0..<10 { await Task.yield() }
    XCTAssertFalse(history.enabled, "A dismissed confirmation cannot grant collection again")
  }

  @MainActor func testTrayHistoryConsentFailureKeepsSavedRowsAndAllowsRetry() async throws {
    let storage = FailedHistoryStorage()
    let history = ClipboardHistory(storage: storage)
    try await until { !history.entries.isEmpty }
    history.setEnabled(false)
    let consent = PasteTrayHistoryConsent()
    consent.request()
    consent.confirm(history: history)
    try await until { history.error != nil }
    XCTAssertFalse(history.enabled)
    XCTAssertEqual(history.entries, [storage.entry])
    XCTAssertFalse(consent.isPresented)
    consent.request()
    XCTAssertTrue(consent.isPresented)
    consent.cancel()
    XCTAssertFalse(history.enabled)
  }

  @MainActor func testTrayHistoryConsentFitsBothThemesAndNarrowWidths() throws {
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ANICE_REVIEW_RENDER_DIR"]
      ?? NSTemporaryDirectory(), isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let history = ClipboardHistory()
    let consent = PasteTrayHistoryConsent()
    consent.request()
    var renders = 0
    for scheme in [ColorScheme.light, .dark] {
      for width: CGFloat in [280, 360, 760] {
        let host = NSHostingView(rootView:
          PasteTrayHistoryConsentView(consent: consent, history: history)
            .padding(16).frame(width: width)
            .background(AniCePalette.surface(scheme))
            .environment(\.colorScheme, scheme))
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, width)
        XCTAssertLessThanOrEqual(host.bounds.height, width <= 650 ? 318 : 292)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
          .write(to: folder.appendingPathComponent("tray-consent-\(Int(width))-\(scheme).png"))
        renders += 1
      }
    }
    XCTAssertEqual(renders, 6)
    XCTAssertFalse(history.enabled, "Rendering consent must not enable storage")
  }

  func testIndependentCanonicalBytesAndInvalidInventory() throws {
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "clipboard-vectors", withExtension: "json"))
    let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let good = try XCTUnwrap(root["valid"] as? [[String: Any]]), bad = try XCTUnwrap(root["invalid"] as? [[String: Any]])
    XCTAssertGreaterThanOrEqual(good.count, 20); XCTAssertGreaterThanOrEqual(bad.count, 35)
    for row in good { let data = try SessionFixtures().b(row, "bytes"); XCTAssertEqual(try XCTUnwrap(ClipboardMessage.decode(data)).encode(), data) }
    for row in bad { XCTAssertThrowsError(try ClipboardMessage.decode(SessionFixtures().b(row, "bytes")), row["name"] as? String ?? "") }
    XCTAssertNil(try ClipboardMessage.decode(SessionCbor.encode(.array([.text("other")]))))
  }

  func testClipboardLinkAcceptsOnlyOneHTTPURL() {
    XCTAssertEqual(ClipboardLink.url(" https://example.com/path?q=1 ")?.absoluteString, "https://example.com/path?q=1")
    XCTAssertEqual(ClipboardLink.url("HTTP://example.com")?.scheme?.lowercased(), "http")
    for text in ["notes https://example.com", "https://example.com path", "https:example.com", "file:///etc/passwd", "javascript:alert(1)"] {
      XCTAssertNil(ClipboardLink.url(text), text)
    }
  }

  @MainActor func testOpenLinkUsesDefaultBrowserWithoutChangingClipboardAndDeduplicates() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    h.owner.history.setEnabled(true); try await until { h.owner.history.enabled && c.sent.contains { $0.kind == 8 } }
    let wrongDirection = await h.owner.handle(try ClipboardMessage(kind: 8, fields: []).encode(), on: c.descriptor)
    XCTAssertEqual(wrongDirection, .discarded)
    let begin = try await h.receive(c, text: "https://example.com/article", mode: 2)
    XCTAssertEqual(h.openedURLs.map(\.absoluteString), ["https://example.com/article"])
    XCTAssertEqual(h.native.writes, 0); XCTAssertNil(h.owner.recent); XCTAssertEqual(h.owner.status, "Opened link")
    let ble = ClipboardChannel("ble"); try await h.ready(ble)
    _ = await h.owner.handle(try begin.encode(), on: ble.descriptor)
    _ = await h.owner.handle(try ClipboardMessage.id(5, begin.text(2)).encode(), on: ble.descriptor)
    XCTAssertEqual(h.openedURLs.count, 1)

    let invalid = try await h.receive(c, text: "file:///etc/passwd", revision: 2, mode: 2)
    try await until { c.sent.contains { $0.kind == 6 && $0.text(0) == invalid.text(2) } }
    XCTAssertEqual(h.openedURLs.count, 1)
    XCTAssertEqual(c.sent.last { $0.kind == 6 && $0.text(0) == invalid.text(2) }?.number(1), 6)
    let sensitive = try await h.receive(c, text: "https://example.com/secret", revision: 3, mode: 2, sensitive: true)
    try await until { c.sent.contains { $0.kind == 6 && $0.text(0) == sensitive.text(2) } }
    XCTAssertEqual(c.sent.last { $0.kind == 6 && $0.text(0) == sensitive.text(2) }?.number(1), 6)
    XCTAssertEqual(h.openedURLs.count, 1)
    h.openResult = false
    let failed = try await h.receive(c, text: "https://example.com/failure", revision: 4, mode: 2)
    try await until { c.sent.contains { $0.kind == 6 && $0.text(0) == failed.text(2) } }
    XCTAssertEqual(c.sent.last { $0.kind == 6 && $0.text(0) == failed.text(2) }?.number(1), 5)
    XCTAssertEqual(h.owner.status, "Could not open link")
    XCTAssertEqual(h.native.sample?.text, "local"); XCTAssertEqual(h.native.writes, 0)
    XCTAssertTrue(h.owner.history.entries.isEmpty); XCTAssertNil(h.owner.recent)
    h.owner.invalidate()
  }

  @MainActor func testDamagedOrCancelledLinkRequestsNeverOpen() async throws {
    for cancelled in [false, true] {
      let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
      let id = UUID().uuidString.lowercased(), data = Data("https://example.com/a".utf8)
      let begin = ClipboardMessage(kind: 3, fields: [.text(h.epoch), .integer(1), .text(id), .integer(2), .bool(false), .integer(Int64(data.count)), .integer(1), .bytes(Data(SHA256.hash(data: data)))])
      _ = await h.owner.handle(try begin.encode(), on: c.descriptor)
      if cancelled { _ = await h.owner.handle(try ClipboardMessage.id(7, id).encode(), on: c.descriptor) }
      let fragment = ClipboardMessage(kind: 4, fields: [.text(id), .integer(0), .bytes(Data("https://example.com/b".utf8))])
      _ = await h.owner.handle(try fragment.encode(), on: c.descriptor)
      _ = await h.owner.handle(try ClipboardMessage.id(5, id).encode(), on: c.descriptor)
      try await until { c.sent.contains { $0.kind == 6 } }
      XCTAssertEqual(c.sent.last { $0.kind == 6 }?.number(1), cancelled ? 7 : 6)
      XCTAssertTrue(h.openedURLs.isEmpty); XCTAssertEqual(h.native.writes, 0)
      h.owner.invalidate()
    }
  }
  private func savedCollectionEnabled(_ url: URL) -> Bool? {
    guard let data = try? Data(contentsOf: url), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return root["enabled"] as? Bool
  }
  @MainActor private func until(_ test: @escaping @MainActor () -> Bool) async throws {
    for _ in 0..<2000 { if test() { return }; try await Task.sleep(for: .milliseconds(1)) }
    XCTFail("Clipboard condition did not resolve")
  }
  @MainActor func testDuplicateAcrossTransportsAndOlderRevisionNeverOverwrite() async throws {
    let h = ClipboardHarness(), lan = ClipboardChannel(), ble = ClipboardChannel("ble"); try await h.ready(lan); try await h.ready(ble)
    let begin = try await h.receive(lan); XCTAssertEqual(h.native.writes, 1)
    _ = await h.owner.handle(try begin.encode(), on: ble.descriptor)
    _ = await h.owner.handle(try ClipboardMessage.id(5, begin.text(2)).encode(), on: ble.descriptor)
    XCTAssertEqual(h.native.writes, 1)
    try await h.receive(ble, text: "new", revision: 2); try await h.receive(lan, text: "old", revision: 1)
    XCTAssertEqual(h.native.sample?.text, "new"); XCTAssertEqual(h.native.writes, 2); h.owner.invalidate()
  }
  @MainActor func testAutomaticDisabledRejectsAutomaticButAcceptsManual() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    try await h.receive(c, mode: 1); XCTAssertEqual(h.native.writes, 0)
    try await h.receive(c, revision: 2); XCTAssertEqual(h.native.writes, 1); h.owner.invalidate()
  }
  @MainActor func testConflictBaselineSurvivesRetry() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(), ble = ClipboardChannel("ble"); try await h.ready(c); try await h.ready(ble)
    let original = try await h.receive(c)
    var fields = original.fields; fields[1] = .integer(2); fields[2] = .text(UUID().uuidString.lowercased())
    let begin = ClipboardMessage(kind: 3, fields: fields)
    _ = await h.owner.handle(try begin.encode(), on: c.descriptor)
    h.native.sample = ClipboardSample(text: "new local", token: "new")
    _ = await h.owner.handle(try begin.encode(), on: ble.descriptor)
    _ = await h.owner.handle(try ClipboardMessage(kind: 4, fields: [.text(begin.text(2)), .integer(0), .bytes(Data("hello".utf8))]).encode(), on: ble.descriptor)
    _ = await h.owner.handle(try ClipboardMessage.id(5, begin.text(2)).encode(), on: ble.descriptor)
    XCTAssertEqual(h.native.sample?.text, "new local"); XCTAssertEqual(h.native.writes, 1); h.owner.invalidate()
  }
  @MainActor func testCacheSaturationDoesNotEvictUnexpiredResults() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    let first = try await h.receive(c)
    for r in 2...32 { try await h.receive(c, revision: Int64(r)) }
    try await h.receive(c, revision: 33); XCTAssertEqual(h.native.writes, 32)
    _ = await h.owner.handle(try first.encode(), on: c.descriptor); XCTAssertEqual(h.native.writes, 32)
    h.time = 60; h.owner.expire(); try await h.receive(c, revision: 34); XCTAssertEqual(h.native.writes, 33); h.owner.invalidate()
  }
  @MainActor func testMaximumUnicodeAndNativeWriteFailure() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    h.owner.send(pasted: String(repeating: "é", count: 32769))
    XCTAssertFalse(h.owner.busy); XCTAssertFalse(c.sent.contains { $0.kind == 3 })
    let text = String(repeating: "x", count: 3071) + "👋" + String(repeating: "a", count: 65536 - 3075)
    try await h.receive(c, text: text); XCTAssertEqual(h.native.sample?.text, text)
    h.native.fail = true; try await h.receive(c, text: "failed", revision: 2)
    XCTAssertEqual(h.native.writes, 1)
    try await until { c.sent.filter { $0.kind == 6 }.count == 2 }
    XCTAssertEqual(c.sent.last { $0.kind == 6 }?.number(1), 5)
    h.owner.invalidate()
  }
  @MainActor func testIncompleteExpiryAndStaleChannel() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    let first = try await h.receive(c)
    var fields = first.fields; fields[1] = .integer(2); fields[2] = .text(UUID().uuidString.lowercased())
    let begin = ClipboardMessage(kind: 3, fields: fields)
    _ = await h.owner.handle(try begin.encode(), on: c.descriptor); h.time = 30; h.owner.expire()
    _ = await h.owner.handle(try ClipboardMessage.id(5, begin.text(2)).encode(), on: c.descriptor)
    XCTAssertEqual(h.native.writes, 1); h.owner.retired(c.descriptor)
    let result = await h.owner.handle(try first.encode(), on: c.descriptor)
    XCTAssertEqual(result, .discarded); h.owner.invalidate()
  }
  @MainActor func testLanFailureRetriesSameLogicalItemOnceOnBle() async throws {
    let h = ClipboardHarness(), lan = ClipboardChannel(), ble = ClipboardChannel("ble"); try await h.ready(lan); try await h.ready(ble)
    h.owner.send(pasted: "outgoing")
    try await until { lan.sent.contains { $0.kind == 5 } }
    let first = try XCTUnwrap(lan.sent.first { $0.kind == 3 }); h.owner.retired(lan.descriptor)
    try await until { ble.sent.contains { $0.kind == 5 } }
    XCTAssertEqual(first, ble.sent.first { $0.kind == 3 })
    _ = await h.owner.handle(try ClipboardMessage.result(first.text(2), 0).encode(), on: ble.descriptor)
    try await until { !h.owner.busy }; XCTAssertEqual(h.owner.status, "Clipboard delivered"); h.owner.invalidate()
  }
  @MainActor func testBlockedSendWaitsForCapacityAndCancellationOrDeadlinePreventsLateSubmission() async throws {
    for expire in [false, true] {
      let h = ClipboardHarness(), c = ClipboardChannel("ble"); try await h.ready(c); c.blocked = true
      h.owner.send(pasted: "blocked"); try await until { c.attempts > 2 && h.clock.waitingAt(30) }; XCTAssertTrue(h.owner.busy)
      let count = c.attempts; for _ in 0..<10 { await Task.yield() }; XCTAssertEqual(c.attempts, count)
      if expire {
        h.clock.advance(29.999); await Task.yield(); XCTAssertTrue(h.owner.busy)
        h.clock.advance(0.001); try await until { !h.owner.busy }
        XCTAssertEqual(h.owner.status, "Delivery unconfirmed")
      } else { h.owner.cancel() }
      XCTAssertFalse(h.owner.busy); c.blocked = false; h.owner.capacityAvailable(c.descriptor)
      for _ in 0..<10 { await Task.yield() }; XCTAssertFalse(c.sent.contains { $0.kind == 3 }); h.owner.invalidate()
      try await until { !h.clock.waitingAt(30) }
    }
  }
  @MainActor func testAccessDenialSensitiveAndGeneratedClipsDoNotAutoSend() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    h.native.automaticAccessAllowed = false; h.owner.setAutomatic(true)
    XCTAssertNil(h.native.observer); XCTAssertFalse(h.owner.busy)
    h.native.automaticAccessAllowed = true; h.native.sample = ClipboardSample(text: "secret", sensitive: true, token: "2")
    h.owner.refreshAccess(); h.native.observer?(); XCTAssertFalse(h.owner.busy)
    h.native.sample = ClipboardSample(text: "remote", excluded: true, token: "3"); h.native.observer?(); XCTAssertFalse(h.owner.busy)
    h.owner.invalidate()
  }
  @MainActor func testPreferencesIsolateFingerprintAndPruneOnlyRemovedPeer() throws {
    let storage = try XCTUnwrap(UserDefaults(suiteName: "clipboard.tests." + UUID().uuidString))
    defer { storage.removeObject(forKey: "clipboard.automatic") }
    let prefs = ClipboardPreferences(storage: storage); let a = ClipboardChannel().descriptor.peer
    let b = try! DeviceIdentity(deviceId: a.deviceId, deviceName: a.deviceName, publicKey: P256.Signing.PrivateKey().publicKey.x963Representation)
    XCTAssertFalse(prefs.enabled(a)); prefs.set(a, true); XCTAssertTrue(ClipboardPreferences(storage: storage).enabled(a)); XCTAssertFalse(prefs.enabled(b))
    prefs.set(b, true); prefs.prune([b]); XCTAssertFalse(prefs.enabled(a)); XCTAssertTrue(prefs.enabled(b)); prefs.clear(); XCTAssertFalse(prefs.enabled(b))
  }
  @MainActor func testMissingAcknowledgementRetriesExactlyOnce() async throws {
    let h = ClipboardHarness(), lan = ClipboardChannel(), ble = ClipboardChannel("ble"); try await h.ready(lan); try await h.ready(ble)
    h.owner.send(pasted: "lost ack")
    try await until { h.clock.waitingAt(2) }
    h.clock.advance(1.999); await Task.yield(); XCTAssertFalse(ble.sent.contains { $0.kind == 3 }); XCTAssertTrue(h.owner.busy)
    h.clock.advance(0.001)
    try await until { ble.sent.contains { $0.kind == 5 } && h.clock.waitingAt(4) }
    h.clock.advance(2); try await until { !h.owner.busy }
    XCTAssertEqual(lan.sent.filter { $0.kind == 3 }.count, 1); XCTAssertEqual(ble.sent.filter { $0.kind == 3 }.count, 1)
    XCTAssertEqual(h.owner.status, "Delivery unconfirmed")
    h.owner.invalidate()
  }
  @MainActor func testManualPreparationSurvivesAutomaticCopiesAndLatestPendingFollows() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    h.native.sample = ClipboardSample(text: "remote", excluded: true, token: "remote"); h.owner.setAutomatic(true)
    h.owner.send(pasted: "manual")
    h.native.sample = ClipboardSample(text: "discarded", token: "2"); h.native.observer?()
    h.native.sample = ClipboardSample(text: "latest", token: "3"); h.native.observer?()
    try await until { c.sent.contains { $0.kind == 5 } }
    let first = try XCTUnwrap(c.sent.first { $0.kind == 3 }); XCTAssertEqual(first.number(3), 0)
    _ = await h.owner.handle(try ClipboardMessage.result(first.text(2), 0).encode(), on: c.descriptor)
    try await until { c.sent.filter { $0.kind == 5 }.count == 2 }
    XCTAssertEqual(c.sent.filter { $0.kind == 4 }.compactMap { String(data: $0.bytes(2), encoding: .utf8) }, ["manual", "latest"])
    h.owner.invalidate()
  }
  @MainActor func testCacheSurvivesAllChannelsRetiringAndRejectsConflictingUuid() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    let begin = try await h.receive(c)
    var fields = begin.fields; fields[4] = .bool(true)
    let result = await h.owner.handle(try ClipboardMessage(kind: 3, fields: fields).encode(), on: c.descriptor)
    XCTAssertEqual(result, .discarded)
    h.owner.retired(c.descriptor); let next = ClipboardChannel(); try await h.ready(next)
    _ = await h.owner.handle(try begin.encode(), on: next.descriptor)
    _ = await h.owner.handle(try ClipboardMessage.id(5, begin.text(2)).encode(), on: next.descriptor)
    XCTAssertEqual(h.native.writes, 1); h.owner.invalidate()
  }
  @MainActor func testInvalidUtf8AndNulNeverWrite() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    for (index, data) in [Data([0xff]), Data([0])].enumerated() {
      let id = UUID().uuidString.lowercased()
      let begin = ClipboardMessage(kind: 3, fields: [.text(h.epoch), .integer(Int64(index + 1)), .text(id), .integer(0), .bool(false), .integer(1), .integer(1), .bytes(Data(SHA256.hash(data: data)))])
      _ = await h.owner.handle(try begin.encode(), on: c.descriptor)
      _ = await h.owner.handle(try ClipboardMessage(kind: 4, fields: [.text(id), .integer(0), .bytes(data)]).encode(), on: c.descriptor)
      _ = await h.owner.handle(try ClipboardMessage.id(5, id).encode(), on: c.descriptor)
    }
    XCTAssertEqual(h.native.writes, 0); h.owner.invalidate()
  }

  @MainActor func testDisablingAutomaticDuringPreparationReleasesSendAndManualStillWorks() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    h.owner.setAutomatic(true); XCTAssertTrue(h.owner.busy)
    h.owner.setAutomatic(false); XCTAssertFalse(h.owner.busy)
    h.owner.send(pasted: "manual after disabling")
    try await until { c.sent.contains { $0.kind == 5 } }
    XCTAssertEqual(c.sent.filter { $0.kind == 4 }.compactMap { String(data: $0.bytes(2), encoding: .utf8) }, ["manual after disabling"])
    h.owner.invalidate()
  }

  @MainActor func testValidMessagesInInvalidStatesNeverWriteOrPoisonNextItem() async throws {
    let scenarios = ["commit-before-begin", "fragment-before-begin", "incomplete-commit", "index-outside-item", "out-of-order", "conflicting-fragment", "digest-mismatch", "cancelled-item"]
    XCTAssertEqual(scenarios.count, 8)
    for scenario in scenarios {
      let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
      let id = UUID().uuidString.lowercased(), text = scenario == "out-of-order" ? String(repeating: "x", count: 3073) : "hello"
      let data = Data(text.utf8)
      let begin = ClipboardMessage(kind: 3, fields: [.text(h.epoch), .integer(1), .text(id), .integer(0), .bool(false), .integer(Int64(data.count)), .integer(Int64((data.count + 3071) / 3072)), .bytes(Data(SHA256.hash(data: data)))])
      func feed(_ m: ClipboardMessage) async throws -> DataHandling { await h.owner.handle(try m.encode(), on: c.descriptor) }
      func fragment(_ index: Int64, _ text: String) -> ClipboardMessage { ClipboardMessage(kind: 4, fields: [.text(id), .integer(index), .bytes(Data(text.utf8))]) }
      if scenario.hasSuffix("before-begin") {
        let result = try await feed(scenario.hasPrefix("commit") ? .id(5, id) : fragment(0, "hello"))
        XCTAssertEqual(result, .discarded, scenario)
      } else {
        _ = try await feed(begin)
        switch scenario {
        case "index-outside-item": _ = try await feed(fragment(1, "hello"))
        case "out-of-order": _ = try await feed(fragment(1, "x"))
        case "conflicting-fragment": _ = try await feed(fragment(0, "hello")); _ = try await feed(fragment(0, "world"))
        case "digest-mismatch": _ = try await feed(fragment(0, "world"))
        case "cancelled-item": _ = try await feed(.id(7, id)); _ = try await feed(fragment(0, "hello"))
        default: break
        }
        _ = try await feed(.id(5, id))
        try await until { c.sent.contains { $0.kind == 6 } }
        XCTAssertEqual(c.sent.last { $0.kind == 6 }?.number(1), scenario == "cancelled-item" ? 7 : 6, scenario)
      }
      XCTAssertEqual(h.native.writes, 0, scenario); XCTAssertEqual(h.native.sample?.text, "local", scenario)
      try await h.receive(c, text: "fresh after rejection", revision: 2)
      XCTAssertEqual(h.native.sample?.text, "fresh after rejection", scenario); XCTAssertEqual(h.native.writes, 1, scenario)
      h.owner.invalidate()
    }
  }
  @MainActor func testUnknownUnattemptedStaleAndCancelledResultsCannotFinishAnotherSend() async throws {
    let h = ClipboardHarness(), lan = ClipboardChannel(), ble = ClipboardChannel("ble"); try await h.ready(lan); try await h.ready(ble)
    h.owner.send(pasted: "first"); try await until { lan.sent.contains { $0.kind == 5 } }
    let first = try XCTUnwrap(lan.sent.first { $0.kind == 3 }).text(2)
    let applied = try ClipboardMessage.result(first, 0).encode()
    let unknown = await h.owner.handle(try ClipboardMessage.result(UUID().uuidString.lowercased(), 0).encode(), on: lan.descriptor)
    let unattempted = await h.owner.handle(applied, on: ble.descriptor)
    let stale = await h.owner.handle(applied, on: ChannelDescriptor(instance: "stale", transport: "lan", peer: lan.descriptor.peer))
    XCTAssertEqual(unknown, .discarded); XCTAssertEqual(unattempted, .discarded); XCTAssertEqual(stale, .discarded); XCTAssertTrue(h.owner.busy)
    h.owner.cancel()
    let cancelled = await h.owner.handle(applied, on: lan.descriptor); XCTAssertEqual(cancelled, .discarded)
    h.owner.send(pasted: "second"); try await until { lan.sent.filter { $0.kind == 5 }.count == 2 }
    let old = await h.owner.handle(applied, on: lan.descriptor); XCTAssertEqual(old, .discarded); XCTAssertTrue(h.owner.busy)
    let current = try XCTUnwrap(lan.sent.last { $0.kind == 3 }).text(2)
    _ = await h.owner.handle(try ClipboardMessage.result(current, 0).encode(), on: lan.descriptor)
    try await until { !h.owner.busy }; XCTAssertEqual(h.owner.status, "Clipboard delivered"); h.owner.invalidate()
  }

  @MainActor func testHistoryPersistenceBoundsExclusionsAndPruning() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = ClipboardHistoryFile(url: directory.appendingPathComponent("history.json"))
    let history = ClipboardHistory(storage: file)
    history.record(ClipboardSample(text: "disabled"), origin: "mac")
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
    history.setEnabled(true); try await until { history.enabled }
    for i in 0..<25 { history.record(ClipboardSample(text: "item-\(i)"), origin: i % 2 == 0 ? "phone" : "mac", credential: i % 2 == 0 ? "peer" : nil) }
    try await until { history.entries.first?.text == "item-24" }; XCTAssertEqual(history.entries.count, 20)
    history.record(ClipboardSample(text: "item-24"), origin: "phone", credential: "peer")
    history.record(ClipboardSample(text: "secret", sensitive: true), origin: "mac")
    history.record(ClipboardSample(text: "generated", excluded: true), origin: "mac")
    history.record(ClipboardSample(text: String(repeating: "é", count: 32769)), origin: "mac")
    history.delete(history.entries.last!.id); try await until { history.entries.count == 19 }
    let reload = ClipboardHistory(storage: file); try await until { reload.enabled }
    XCTAssertEqual(reload.entries.count, 19); XCTAssertEqual(reload.entries.first?.text, "item-24")
    XCTAssertFalse(reload.entries.contains { $0.text == "secret" || $0.text == "generated" })
    let saved = history.entries
    history.setEnabled(false)
    try await until { self.savedCollectionEnabled(file.url) == false }
    XCTAssertEqual(history.entries, saved)
    history.record(ClipboardSample(text: "ignored while paused"), origin: "mac")
    let paused = ClipboardHistory(storage: file)
    try await until { !paused.entries.isEmpty }
    XCTAssertFalse(paused.enabled); XCTAssertEqual(paused.entries, saved)
    paused.delete(saved[0].id); try await until { paused.entries.count == saved.count - 1 }
    paused.clear(); try await until { paused.entries.isEmpty }
    XCTAssertFalse(try XCTUnwrap(file.load()).enabled)
  }
  @MainActor func testHistoryCorruptStorageAndWriteFailureRemainVisible() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("history.json")
    try Data("invalid".utf8).write(to: url)
    let history = ClipboardHistory(storage: ClipboardHistoryFile(url: url))
    try await until { history.error != nil }; XCTAssertFalse(history.enabled)
    history.clear(); try await until { history.error == nil }; XCTAssertTrue(try XCTUnwrap(ClipboardHistoryFile(url: url).load()).entries.isEmpty)
    try Data().write(to: directory.appendingPathComponent("blocked"))
    let blocked = ClipboardHistory(storage: ClipboardHistoryFile(url: directory.appendingPathComponent("blocked/history.json")))
    blocked.setEnabled(true); try await until { blocked.error != nil }; XCTAssertFalse(blocked.enabled)
  }
  @MainActor func testHistoryOnlyObservationAndCopyDoNotSend() async throws {
    let native = ClipboardNativeFake(), history = ClipboardHistory()
    let owner = MacClipboardModel(native: native, history: history)
    history.setEnabled(true); try await until { history.enabled }
    XCTAssertNotNil(native.observer); XCTAssertFalse(owner.automatic)
    native.observer?(); try await until { history.entries.count == 1 }
    owner.copyHistory(history.entries[0]); native.observer?()
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(history.entries.count, 1); XCTAssertFalse(owner.busy)
    native.automaticAccessAllowed = false; owner.refreshAccess(); XCTAssertNil(native.observer)
    owner.invalidate(); history.setEnabled(false)
  }

  @MainActor func testIncomingHistoryOnlyRecordsAppliedItemsAndRetainsOriginOnCopy() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    h.owner.history.setEnabled(true); try await until { h.owner.history.enabled }
    let begin = try await h.receive(c, text: "from phone")
    try await until { h.owner.history.entries.count == 1 }
    XCTAssertEqual(h.owner.history.entries[0].origin, "phone")
    h.owner.copyHistory(h.owner.history.entries[0]); XCTAssertEqual(h.owner.history.entries[0].origin, "phone")
    _ = await h.owner.handle(try begin.encode(), on: c.descriptor)
    _ = await h.owner.handle(try ClipboardMessage.id(5, begin.text(2)).encode(), on: c.descriptor)
    h.native.fail = true; try await h.receive(c, text: "failed", revision: 2)
    XCTAssertEqual(h.owner.history.entries.map(\.text), ["from phone"])
    h.owner.prune([]); for _ in 0..<10 { await Task.yield() }; XCTAssertEqual(h.owner.history.entries.count, 1)
    h.owner.prune([], confirmedTrust: true); h.owner.invalidate(); XCTAssertEqual(h.owner.history.entries.count, 1)
    h.owner.invalidate()
  }
  @MainActor func testHistoryFailedWriteAndDeletePreserveRowsAndReportFailure() async throws {
    let history = ClipboardHistory(storage: FailedHistoryStorage())
    try await until { history.enabled }
    history.record(ClipboardSample(text: "new"), origin: "mac")
    try await until { history.error != nil }; XCTAssertEqual(history.entries.map(\.text), ["preserved"])
    history.setEnabled(false)
    try await until { history.error != nil }; XCTAssertFalse(history.enabled); XCTAssertEqual(history.entries.map(\.text), ["preserved"])
  }

  @MainActor func testRecentActivityDoesNotRefreshOnDuplicateAndCopyCannotTargetReplacement() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    let text = String(repeating: "x", count: 239) + "👋" + "full copy suffix"
    let begin = try await h.receive(c, text: text)
    let first = try XCTUnwrap(h.owner.recent)
    XCTAssertTrue(first.received); XCTAssertFalse(h.owner.history.enabled)
    XCTAssertEqual(first.textPreview, String(repeating: "x", count: 239) + "👋")
    h.time = 1
    _ = await h.owner.handle(try begin.encode(), on: c.descriptor)
    _ = await h.owner.handle(try ClipboardMessage.id(5, begin.text(2)).encode(), on: c.descriptor)
    XCTAssertEqual(h.owner.recent?.id, first.id)
    h.owner.setAutomatic(true)
    XCTAssertTrue(h.owner.copyActivity(first.id)); XCTAssertEqual(h.native.sample?.text, text)
    XCTAssertTrue(h.owner.history.entries.isEmpty); XCTAssertFalse(h.owner.busy)
    try await h.receive(c, text: "replacement", revision: 2)
    let second = try XCTUnwrap(h.owner.recent)
    XCTAssertFalse(h.owner.copyActivity(first.id))
    h.owner.dismissActivity(first.id); XCTAssertEqual(h.owner.recent?.id, second.id)
    h.native.fail = true
    XCTAssertFalse(h.owner.copyActivity(second.id)); XCTAssertEqual(h.owner.recent?.id, second.id)
    h.time = 301; h.owner.expire()
    XCTAssertNil(h.owner.recent); XCTAssertFalse(h.owner.copyActivity(second.id)); h.owner.invalidate()
  }

  @MainActor func testRecentOutgoingRequiresAppliedResultAndSuppressesMarkedContent() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    h.owner.send(pasted: "failed"); try await until { c.sent.contains { $0.kind == 5 } }
    XCTAssertNil(h.owner.recent)
    let failed = try XCTUnwrap(c.sent.first { $0.kind == 3 })
    _ = await h.owner.handle(try ClipboardMessage.result(failed.text(2), 5).encode(), on: c.descriptor)
    try await until { !h.owner.busy }; XCTAssertNil(h.owner.recent)
    h.owner.sendConfirmed(ClipboardSample(text: "secret", sensitive: true))
    try await until { c.sent.filter { $0.kind == 5 }.count == 2 }
    let sensitive = try XCTUnwrap(c.sent.last { $0.kind == 3 })
    _ = await h.owner.handle(try ClipboardMessage.result(sensitive.text(2), 0).encode(), on: c.descriptor)
    try await until { !h.owner.busy }
    XCTAssertNil(h.owner.recent?.sample); XCTAssertNil(h.owner.recent?.textPreview)
    XCTAssertFalse(try XCTUnwrap(h.owner.recent).received)
    try await h.receive(c)
    XCTAssertNotNil(h.owner.recent?.sample)
    h.owner.prune([], confirmedTrust: true); XCTAssertNil(h.owner.recent)
    h.owner.invalidate()
  }

  @MainActor func testRecentClipboardNativeLayouts() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel(); try await h.ready(c)
    try await h.receive(c, text: "A long clipboard preview with 👋 Unicode that wraps naturally and keeps its native Copy action accessible.")
    let folder = URL(fileURLWithPath: "/tmp/anice-clipboard-quiet-renders", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var rendered = 0
    for compact in [false, true] {
      for scheme in [ColorScheme.light, .dark] {
        let content = VStack(alignment: .leading, spacing: 16) {
          ClipboardActivityView(model: h.owner, compact: compact, open: {})
          ClipboardSendButton(model: h.owner)
        }.padding(16).frame(width: compact ? 350 : 620).background(AniCePalette.surface(scheme)).environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: content)
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent("clipboard-\(compact)-\(scheme).png"))
        XCTAssertGreaterThan(host.bounds.height, 100); rendered += 1
      }
    }
    XCTAssertEqual(rendered, 4); h.owner.invalidate()
  }

  @MainActor func testClipboardHistoryAndPreferencesRenderInBothAppearances() async throws {
    let folder = URL(fileURLWithPath: "/tmp/anice-clipboard-history-renders", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = ClipboardHistoryFile(url: folder.appendingPathComponent("fixture-\(UUID().uuidString).json"))
    defer { try? file.delete() }
    let date = Date()
    try file.save([
      ClipboardHistoryEntry(id: UUID().uuidString.lowercased(), text: "A project update copied on the phone, with enough text to wrap onto another line.", origin: "phone", timestamp: date, credential: nil),
      ClipboardHistoryEntry(id: UUID().uuidString.lowercased(), text: "https://example.com/notes", origin: "mac", timestamp: date.addingTimeInterval(-60), credential: nil),
      ClipboardHistoryEntry(id: UUID().uuidString.lowercased(), text: "Earlier notes 👋", origin: "phone", timestamp: date.addingTimeInterval(-86400), credential: nil)
    ])
    let history = ClipboardHistory(storage: file)
    try await until { history.enabled }
    let peer = ClipboardChannel().descriptor.peer
    let preferences = ClipboardPreferences(); preferences.set(peer, true)
    let model = MacClipboardModel(native: ClipboardNativeFake(), history: history, preferences: preferences)
    model.select(peer)
    let record = PeerTrustRecord(peer: peer, localFingerprint: "fixture", method: .qr, pairedAt: date,
      transcriptHash: Data(repeating: 0, count: 32), active: true)
    var renders = 0
    for scheme in [ColorScheme.light, .dark] {
      for width: CGFloat in [350, 620] {
        let content = VStack(alignment: .leading, spacing: 20) {
          ClipboardSettingsView(model: model, peers: [record], showHistory: false)
          Divider()
          ClipboardHistoryView(model: model)
        }.padding(20).frame(width: width).background(AniCePalette.surface(scheme))
          .environment(\.colorScheme, scheme).tint(AniCePalette.primaryText(scheme))
        let host = NSHostingView(rootView: content)
        host.frame.size = host.fittingSize; host.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("history-\(Int(width))-\(scheme).png"))
        XCTAssertGreaterThan(host.bounds.height, 200); XCTAssertFalse(model.busy); renders += 1
      }
    }
    XCTAssertEqual(renders, 4); model.invalidate()
  }

  @MainActor func testClipboardHistoryCapacityPinningAndClearing() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = ClipboardHistoryFile(url: directory.appendingPathComponent("history.json"))
    let history = ClipboardHistory(storage: file, capacity: 20)
    history.setEnabled(true); try await until { history.enabled }

    for i in 0..<5 { history.record(ClipboardSample(text: "item-\(i)"), origin: "mac") }
    try await until { history.entries.count == 5 }

    let item2 = try XCTUnwrap(history.entries.first { $0.text == "item-2" })
    history.togglePin(item2.id)
    try await until { history.entries.first { $0.text == "item-2" }?.pinned == true }

    for i in 10..<35 { history.record(ClipboardSample(text: "overflow-\(i)"), origin: "mac") }
    try await until { history.entries.first?.text == "overflow-34" }

    XCTAssertTrue(history.entries.contains { $0.text == "item-2" && $0.pinned })
    XCTAssertEqual(history.entries.count, 21)

    history.setCapacity(50)
    try await until { history.capacity == 50 }

    history.clear()
    try await until { history.entries.count == 1 }
    XCTAssertEqual(history.entries.first?.text, "item-2")
    XCTAssertTrue(history.entries.first?.pinned == true)

    history.delete(Set(history.entries.map(\.id)), fromPinned: true)
    try await until { history.entries.isEmpty }
  }

  @MainActor func testClipboardHistorySearchAndSmartPreviewDetection() async throws {
    let entryUrl = ClipboardHistoryEntry(id: UUID().uuidString.lowercased(), text: "https://anice.local/docs", origin: "mac", timestamp: Date(), credential: nil)
    XCTAssertTrue(entryUrl.isUrl)
    XCTAssertNil(entryUrl.hexColorValue)

    let entryColor = ClipboardHistoryEntry(id: UUID().uuidString.lowercased(), text: "#355B70", origin: "phone", timestamp: Date(), credential: nil)
    XCTAssertFalse(entryColor.isUrl)
    XCTAssertEqual(entryColor.hexColorValue, "#355B70")

    let entryText = ClipboardHistoryEntry(id: UUID().uuidString.lowercased(), text: "let greeting = \"Hello World\";", origin: "mac", timestamp: Date(), credential: nil)
    XCTAssertFalse(entryText.isUrl)
    XCTAssertNil(entryText.hexColorValue)

    let history = ClipboardHistory(capacity: 20)
    history.setEnabled(true); try await until { history.enabled }
    history.record(ClipboardSample(text: "Quick brown fox"), origin: "mac")
    history.record(ClipboardSample(text: "Lazy dog jumps"), origin: "phone")
    history.record(ClipboardSample(text: "FOX in socks"), origin: "mac")
    try await until { history.entries.count == 3 }

    let results = history.search(query: "fox")
    XCTAssertEqual(results.count, 2)
    XCTAssertTrue(results.allSatisfy { $0.text.localizedCaseInsensitiveContains("fox") })

    let emptySearch = history.search(query: "")
    XCTAssertEqual(emptySearch.count, 3)
  }

  func testTrayTypingNeverConsumesArrowOrFunctionKeyCharacters() {
    for code in 0xF700...0xF8FF {
      let scalar = UnicodeScalar(code)!
      XCTAssertFalse(PasteTrayKeyboard.searchCharacters.contains(scalar), "AppKit key \(code) must reach navigation")
    }
    for text in ["a", "Z", "1", "/", "?", "é", "क", "🙂"] {
      XCTAssertTrue(text.unicodeScalars.allSatisfy(PasteTrayKeyboard.searchCharacters.contains), text)
    }
    for scalar in "\t\r\n\u{7F}".unicodeScalars {
      XCTAssertFalse(PasteTrayKeyboard.searchCharacters.contains(scalar))
    }
  }

  func testTrayFiltersKeepPinnedOrderAndRejectNonmatchingOrigins() {
    let rows = (0..<6).map { index in
      ClipboardHistoryEntry(id: "row-\(index)", text: index == 4 ? "Other text" : "Hello 👋 \(index)",
        origin: index.isMultiple(of: 2) ? "mac" : "phone", timestamp: Date(), credential: nil,
        pinned: index == 2 || index == 3)
    }
    XCTAssertEqual(PasteTrayFilter.all.entries(in: rows, query: "  HELLO  ").map(\.id), ["row-2", "row-3", "row-0", "row-1", "row-5"])
    XCTAssertEqual(PasteTrayFilter.pinned.entries(in: rows, query: "").map(\.id), ["row-2", "row-3"])
    XCTAssertEqual(PasteTrayFilter.mac.entries(in: rows, query: "hello").map(\.id), ["row-2", "row-0"])
    XCTAssertEqual(PasteTrayFilter.phone.entries(in: rows, query: "👋").map(\.id), ["row-3", "row-1", "row-5"])
    XCTAssertTrue(PasteTrayFilter.all.entries(in: rows, query: "missing").isEmpty)
    XCTAssertTrue(PasteTrayFilter.all.entries(in: [], query: "").isEmpty)
  }

  func testTraySearchAndFilterKeepTheSelectedItemsThatStillMatch() {
    let retained = PasteTraySelection.reconcile(["a", "b"], pivotID: "b", entryIDs: ["b", "c"])
    XCTAssertEqual(retained.ids, ["b"])
    XCTAssertEqual(retained.pivot, "b")

    let movedPivot = PasteTraySelection.reconcile(["a", "b"], pivotID: "a", entryIDs: ["b", "c"])
    XCTAssertEqual(movedPivot.ids, ["b"])
    XCTAssertEqual(movedPivot.pivot, "b")

    let noMatches = PasteTraySelection.reconcile(["a"], pivotID: "a", entryIDs: [])
    XCTAssertTrue(noMatches.ids.isEmpty)
    XCTAssertNil(noMatches.pivot)

    let newResults = PasteTraySelection.reconcile([], pivotID: nil, entryIDs: ["c", "b"])
    XCTAssertEqual(newResults.ids, ["c"])
    XCTAssertEqual(newResults.pivot, "c")
  }

  @MainActor func testHistoryCopyFailurePreservesClipboardAndDoesNotSend() async throws {
    let h = ClipboardHarness(), channel = ClipboardChannel(); try await h.ready(channel)
    let entry = ClipboardHistoryEntry(id: "copy", text: "Saved item", origin: "mac", timestamp: Date(), credential: nil)
    let count = channel.sent.count
    h.native.fail = true
    XCTAssertFalse(h.owner.copyHistory(entry))
    XCTAssertEqual(h.native.sample?.text, "local")
    XCTAssertEqual(h.owner.status, "Could not copy text")
    h.native.fail = false
    XCTAssertTrue(h.owner.copyHistory(entry))
    XCTAssertEqual(h.native.sample?.text, "Saved item")
    XCTAssertEqual(channel.sent.count, count)
    h.owner.invalidate()
  }

  @MainActor func testTrayNativeRendersInBothThemesAndNarrowWidths() async throws {
    let folder = URL(fileURLWithPath: "/tmp/anice-tray-renders", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let history = ClipboardHistory()
    history.setEnabled(true); try await until { history.enabled }
    for text in ["A long note with Unicode 👋 and several lines\nSecond line\nThird line\nFourth line", "https://example.com/a/long/path", "#355B70", "func copy() { return true; }"] {
      history.record(ClipboardSample(text: text), origin: "mac")
    }
    try await until { history.entries.count == 4 }
    let model = MacClipboardModel(native: ClipboardNativeFake(), history: history)
    for collecting in [true, false] {
      history.setEnabled(collecting); try await until { history.enabled == collecting }
      for scheme in [ColorScheme.light, .dark] {
        for width: CGFloat in [360, 560, 760] {
          let content = PasteTrayView(model: model, width: width, onDismiss: {}, onSelect: { _ in false })
            .environment(\.colorScheme, scheme)
          let host = NSHostingView(rootView: content)
          host.frame.size = host.fittingSize; host.layoutSubtreeIfNeeded()
          XCTAssertEqual(host.bounds.width, width); XCTAssertEqual(host.bounds.height, width <= 650 ? 318 : 292)
          let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
          host.cacheDisplay(in: host.bounds, to: image)
          try XCTUnwrap(image.representation(using: .png, properties: [:]))
            .write(to: folder.appendingPathComponent("tray-\(Int(width))-\(scheme)-\(collecting).png"))
        }
      }
    }
    for scheme: ColorScheme in [.light, .dark] {
      let host = NSHostingView(rootView: PasteTrayCopyToast().environment(\.colorScheme, scheme))
      host.frame.size = host.fittingSize; host.layoutSubtreeIfNeeded()
      XCTAssertEqual(host.bounds.width, 260); XCTAssertEqual(host.bounds.height, 42)
      let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: image)
      try XCTUnwrap(image.representation(using: .png, properties: [:]))
        .write(to: folder.appendingPathComponent("tray-copy-toast-\(scheme).png"))
    }
    model.invalidate()
  }

  @MainActor func testTrayArrowMovesSelectionAndScrollsWithoutHighlightingTheFilters() async throws {
    let history = ClipboardHistory()
    history.setEnabled(true); try await until { history.enabled }
    for ordinal in (1...12).reversed() {
      history.record(ClipboardSample(text: "Sample clip \(ordinal)"), origin: "mac")
    }
    try await until { history.entries.count == 12 }
    let model = MacClipboardModel(native: ClipboardNativeFake(), history: history)
    defer { model.invalidate() }
    let suite = "aniCe.TrayKeyboard.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(false, forKey: "ui.nativeGlass")
    defaults.set("Light", forKey: "window.appearance")
    var selections: [String] = []
    let host = NSHostingView(rootView: PasteTrayView(model: model, onDismiss: {}, onSelect: {
      selections.append($0.text)
      return false
    }).defaultAppStorage(defaults))
    let window = PasteTrayTestWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 292),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    defer { window.contentView = nil; window.close() }

    func render() async throws -> NSBitmapImageRep {
      try await Task.sleep(for: .milliseconds(200))
      host.layoutSubtreeIfNeeded()
      host.displayIfNeeded()
      let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: image)
      return image
    }
    func press(_ character: String, code: UInt16) throws {
      let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
      NSApplication.shared.sendEvent(event)
    }
    func scrollView(in view: NSView) -> NSScrollView? {
      view as? NSScrollView ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    _ = try await render()
    let focusVisibility = KeyboardFocusVisibility.shared
    try press("\u{1b}", code: 53)
    let initial = try await render()
    let scroll = try XCTUnwrap(scrollView(in: host))
    let offset = scroll.contentView.bounds.minY
    try press("\u{f701}", code: 125)
    let moved = try await render()
    XCTAssertTrue(focusVisibility.isActive)
    XCTAssertGreaterThan(scroll.contentView.bounds.minY, offset, "Arrow selection scrolls to the next row")
    try press("\r", code: 36)
    XCTAssertEqual(selections, ["Sample clip 4"])
    let scale = CGFloat(moved.pixelsWide) / moved.size.width
    let filterArea = CGRect(x: 15, y: 52, width: 730, height: 24)
    var changedPixels = 0
    for y in Int(filterArea.minY * scale)..<Int(filterArea.maxY * scale) {
      for x in Int(filterArea.minX * scale)..<Int(filterArea.maxX * scale) {
        if initial.colorAt(x: x, y: y) != moved.colorAt(x: x, y: y) { changedPixels += 1 }
      }
    }
    XCTAssertEqual(changedPixels, 0, "Moving tray selection must not draw focus rings on the filter buttons")
    if let path = ProcessInfo.processInfo.environment["ANICE_REVIEW_RENDER_DIR"] {
      let folder = URL(fileURLWithPath: path, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      for (name, image) in [("initial", initial), ("arrow", moved)] {
        try XCTUnwrap(image.representation(using: .png, properties: [:]))
          .write(to: folder.appendingPathComponent("tray-keyboard-\(name).png"))
      }
    }
    try press("\u{1b}", code: 53)
  }

  @MainActor func testPinnedItemSurvivesAbsoluteHistoryLimit() async throws {
    let history = ClipboardHistory(capacity: 100)
    history.setEnabled(true); try await until { history.enabled }
    history.record(ClipboardSample(text: "Keep this"), origin: "mac")
    try await until { history.entries.count == 1 }
    let id = try XCTUnwrap(history.entries.first?.id)
    history.togglePin(id); try await until { history.entries.first?.pinned == true }
    for index in 0..<100 { history.record(ClipboardSample(text: "New item \(index)"), origin: "mac") }
    try await until { history.entries.first?.text == "New item 99" }
    XCTAssertEqual(history.entries.count, 100)
    XCTAssertTrue(history.entries.contains { $0.id == id && $0.pinned })
  }

  @MainActor func testPausedCapacityAndLegacyHistoryRoundTrip() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = ClipboardHistoryFile(url: directory.appendingPathComponent("history.json"))
    let history = ClipboardHistory(storage: file)
    history.setCapacity(100); try await until { history.capacity == 100 }
    history.setEnabled(true); try await until { history.enabled }
    for index in 0..<105 { history.record(ClipboardSample(text: "row-\(index)"), origin: "mac") }
    try await until { history.entries.first?.text == "row-104" }
    XCTAssertEqual(history.entries.count, 100)
    history.setEnabled(false); try await until { self.savedCollectionEnabled(file.url) == false }
    let paused = ClipboardHistory(storage: file)
    try await until { paused.entries.count == 100 }
    XCTAssertFalse(paused.enabled); XCTAssertEqual(paused.capacity, 100)
    paused.setCapacity(50); try await until { paused.capacity == 50 }
    XCTAssertEqual(paused.entries.count, 50); XCTAssertEqual(paused.entries.first?.text, "row-104")
    paused.setCapacity(0); paused.setCapacity(101); XCTAssertEqual(paused.capacity, 50)
    var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file.url)) as? [String: Any])
    legacy.removeValue(forKey: "enabled"); legacy.removeValue(forKey: "capacity")
    try JSONSerialization.data(withJSONObject: legacy).write(to: file.url)
    XCTAssertTrue(try XCTUnwrap(file.load()).enabled)
    legacy["capacity"] = 101
    try JSONSerialization.data(withJSONObject: legacy).write(to: file.url)
    XCTAssertThrowsError(try file.load())
  }

  @MainActor func testPausingDuringDelayedLoadKeepsSavedItemsAndConsentOff() async throws {
    struct DelayedStorage: ClipboardHistoryStorage {
      let file: ClipboardHistoryFile
      let entered: DispatchSemaphore
      let release: DispatchSemaphore
      func load() throws -> ClipboardHistoryState? {
        entered.signal()
        guard release.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileReadUnknown) }
        return try file.load()
      }
      func save(_ entries: [ClipboardHistoryEntry], enabled: Bool, capacity: Int) throws { try file.save(entries, enabled: enabled, capacity: capacity) }
      func delete() throws { try file.delete() }
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = ClipboardHistoryFile(url: directory.appendingPathComponent("history.json"))
    try file.save([ClipboardHistoryEntry(id: UUID().uuidString.lowercased(), text: "Keep", origin: "mac", timestamp: Date(), credential: nil)])
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    let history = ClipboardHistory(storage: DelayedStorage(file: file, entered: entered, release: release))
    try await until { entered.wait(timeout: .now()) == .success }
    history.setEnabled(false); release.signal()
    try await until { self.savedCollectionEnabled(file.url) == false }
    XCTAssertFalse(history.enabled); XCTAssertEqual(history.entries.map(\.text), ["Keep"])
  }

  @MainActor func testFullTrayPreviewKeepsLongUnicodeTextScrollableInBothThemes() throws {
    let folder = URL(fileURLWithPath: "/tmp/anice-tray-preview-renders", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let text = String(repeating: "Full clipboard text 👋\nA second line with https://example.com and code { }\n", count: 150)
    let entry = ClipboardHistoryEntry(id: UUID().uuidString.lowercased(), text: text, origin: "phone", timestamp: Date(), credential: nil)
    for scheme in [ColorScheme.light, .dark] {
      for width: CGFloat in [560, 760] {
        let content = PasteTrayExpandedPreview(entry: entry).padding(16)
          .frame(width: width, height: 320)
          .background(AniCePalette.surface(scheme))
          .foregroundStyle(AniCePalette.primaryText(scheme))
          .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: content)
        host.frame.size = host.fittingSize; host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, width); XCTAssertEqual(host.bounds.height, 320)
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        try XCTUnwrap(image.representation(using: .png, properties: [:]))
          .write(to: folder.appendingPathComponent("preview-\(Int(width))-\(scheme).png"))
      }
    }
  }

  @MainActor func testClipboardPauseAndResume() async throws {
    let native = ClipboardNativeFake(), history = ClipboardHistory()
    let model = MacClipboardModel(native: native, history: history)
    XCTAssertFalse(model.isPaused)
    XCTAssertNil(model.pauseDeadline)
    XCTAssertNil(model.pauseStatusText)

    model.pause(for: .untilTurnedOn)
    XCTAssertTrue(model.isPaused)
    XCTAssertNil(model.pauseDeadline)
    XCTAssertEqual(model.pauseStatusText, "Paused until turned on")

    model.pause(for: .minutes11)
    XCTAssertTrue(model.isPaused)
    XCTAssertNotNil(model.pauseDeadline)
    XCTAssertEqual(model.pauseStatusText, "Paused (11m)")

    model.pause(for: .hours3)
    XCTAssertTrue(model.isPaused)
    XCTAssertEqual(model.pauseStatusText, "Paused (3h)")

    model.resume()
    XCTAssertFalse(model.isPaused)
    XCTAssertNil(model.pauseDeadline)
    XCTAssertNil(model.pauseStatusText)
    model.invalidate()
  }

  @MainActor func testPauseFencesAutomaticPreparationAndBlockedDelivery() async throws {
    for blocked in [false, true] {
      let h = ClipboardHarness(), c = ClipboardChannel()
      try await h.ready(c)
      defer { h.owner.invalidate() }
      c.blocked = blocked
      let attempts = c.attempts
      h.owner.setAutomatic(true)
      XCTAssertTrue(h.owner.busy)
      if blocked { try await until { c.attempts > attempts } }
      h.owner.pause(for: .untilTurnedOn)
      XCTAssertFalse(h.owner.busy)
      XCTAssertNil(h.native.observer)
      c.blocked = false; h.owner.capacityAvailable(c.descriptor)
      try await Task.sleep(for: .milliseconds(20))
      XCTAssertFalse(c.sent.contains { $0.kind == 3 })
      h.owner.resume()
      h.native.observer?()
      XCTAssertFalse(h.owner.busy)
      XCTAssertFalse(c.sent.contains { $0.kind == 3 })
    }
  }

  @MainActor func testPausingAutomaticSendingKeepsLocalHistoryRunning() async throws {
    let h = ClipboardHarness(), channel = ClipboardChannel()
    try await h.ready(channel)
    defer { h.owner.invalidate() }
    h.owner.history.setEnabled(true)
    try await until { h.owner.history.collecting }
    h.native.sample = ClipboardSample(text: "baseline", excluded: true, token: "1")
    h.owner.setAutomatic(true)
    h.owner.pause(for: .minutes11)

    h.native.sample = ClipboardSample(text: "only in history", token: "2")
    try XCTUnwrap(h.native.observer)()
    try await until { h.owner.history.entries.first?.text == "only in history" }
    XCTAssertFalse(h.owner.busy)
    h.owner.resume()
    try XCTUnwrap(h.native.observer)()
    XCTAssertFalse(h.owner.busy)
    XCTAssertFalse(channel.sent.contains { $0.kind == 3 })
  }

  @MainActor func testHistorySendFeedbackStaysBoundToTheOriginalRow() async throws {
    let h = ClipboardHarness(), channel = ClipboardChannel()
    try await h.ready(channel)
    defer { h.owner.invalidate() }
    let first = ClipboardHistoryEntry(id: "first", text: "one", origin: "mac", timestamp: Date(), credential: nil)
    let second = ClipboardHistoryEntry(id: "second", text: "two", origin: "mac", timestamp: Date(), credential: nil)
    h.owner.sendHistory(first)
    try await until { channel.sent.contains { $0.kind == 5 } }
    h.owner.sendHistory(second)
    XCTAssertEqual(h.owner.historySendFeedback?.entryID, first.id)
    XCTAssertNil(h.owner.historySendFeedback?.result)
    h.owner.retired(channel.descriptor)
    XCTAssertEqual(h.owner.historySendFeedback?.entryID, first.id)
    XCTAssertEqual(h.owner.historySendFeedback?.result, "Delivery unconfirmed")
  }

  func testTrayNavigationMatchesItsLayoutAtTheNarrowBreakpoint() {
    for width in [540.0, 541.0, 650.0] { XCTAssertEqual(PasteTrayLayout.columns(width), 1) }
    XCTAssertEqual(PasteTrayLayout.columns(651), 3)
  }

  @MainActor func testPauseDropsQueuedAutomaticCopyButPreservesManualSend() async throws {
    let h = ClipboardHarness(), c = ClipboardChannel()
    try await h.ready(c)
    defer { h.owner.invalidate() }
    h.native.sample = ClipboardSample(text: "excluded", excluded: true, token: "1")
    h.owner.setAutomatic(true)
    h.owner.send(pasted: "manual")
    try await until { c.sent.contains { $0.kind == 5 } }
    let begin = try XCTUnwrap(c.sent.first { $0.kind == 3 })
    h.native.sample = ClipboardSample(text: "queued", token: "2"); h.native.observer?()
    h.owner.pause(for: .untilTurnedOn)
    XCTAssertTrue(h.owner.busy)
    _ = await h.owner.handle(try ClipboardMessage.result(begin.text(2), 0).encode(), on: c.descriptor)
    try await until { !h.owner.busy }
    XCTAssertEqual(h.owner.status, "Clipboard delivered")
    XCTAssertEqual(c.sent.filter { $0.kind == 3 }.count, 1)

    h.owner.send(pasted: "explicit while paused")
    try await until { c.sent.filter { $0.kind == 5 }.count == 2 }
    XCTAssertEqual(c.sent.last { $0.kind == 3 }?.number(3), 0)
    let manual = try XCTUnwrap(c.sent.last { $0.kind == 3 })
    _ = await h.owner.handle(try ClipboardMessage.result(manual.text(2), 0).encode(), on: c.descriptor)
    try await until { !h.owner.busy }
    h.native.sample = ClipboardSample(text: "copied during pause", token: "3")
    h.owner.resume(); h.native.observer?()
    XCTAssertFalse(h.owner.busy)
    h.native.sample = ClipboardSample(text: "fresh copy", token: "4"); h.native.observer?()
    try await until { c.sent.filter { $0.kind == 5 }.count == 3 }
    XCTAssertEqual(c.sent.last { $0.kind == 3 }?.number(3), 1)
    XCTAssertEqual(c.sent.filter { $0.kind == 3 }.count, 3)
  }

  @MainActor func testMultiDeleteAndCopyText() async throws {
    let native = ClipboardNativeFake(), history = ClipboardHistory()
    history.setEnabled(true); try await until { history.enabled }
    for i in 1...5 {
      history.record(ClipboardSample(text: "Item \(i)"), origin: "mac")
    }
    try await until { history.entries.count == 5 }
    let model = MacClipboardModel(native: native, history: history)

    // Test copyText functionality
    XCTAssertTrue(model.copyText("Combined text\nItem 2"))
    XCTAssertEqual(native.sample?.text, "Combined text\nItem 2")
    XCTAssertEqual(model.status, "Copied")

    let toDelete = Set([history.entries[1].id, history.entries[3].id])
    history.delete(toDelete)
    try await until { history.entries.count == 3 }
    let remainingTexts = history.entries.map(\.text)
    XCTAssertFalse(remainingTexts.contains("Item 2"))
    XCTAssertFalse(remainingTexts.contains("Item 4"))
    XCTAssertTrue(remainingTexts.contains("Item 5"))
    XCTAssertTrue(remainingTexts.contains("Item 3"))
    XCTAssertTrue(remainingTexts.contains("Item 1"))

    model.invalidate()
  }

  func testClipboardTimestampLabelIncludesDateForCurrentAndPriorYears() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    let locale = Locale(identifier: "en_US_POSIX")
    let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 15, minute: 30)))
    let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 9, minute: 15)))
    let olderSameYear = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 14, minute: 5)))
    let priorYear = try XCTUnwrap(calendar.date(from: DateComponents(year: 2025, month: 11, day: 18, hour: 14, minute: 5)))

    let todayLabel = clipboardTimestampLabel(today, now: now, calendar: calendar, locale: locale)
    XCTAssertTrue(todayLabel.contains("Dec"))
    XCTAssertTrue(todayLabel.contains("2"))
    XCTAssertFalse(todayLabel.contains("2026"))

    let olderLabel = clipboardTimestampLabel(olderSameYear, now: now, calendar: calendar, locale: locale)
    XCTAssertTrue(olderLabel.contains("Nov"))
    XCTAssertTrue(olderLabel.contains("18"))
    XCTAssertFalse(olderLabel.contains("2026"))

    let priorLabel = clipboardTimestampLabel(priorYear, now: now, calendar: calendar, locale: locale)
    XCTAssertTrue(priorLabel.contains("Nov"))
    XCTAssertTrue(priorLabel.contains("18"))
    XCTAssertTrue(priorLabel.contains("2025"))
  }

}

@MainActor private final class PasteTrayTestWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var isKeyWindow: Bool { true }
}

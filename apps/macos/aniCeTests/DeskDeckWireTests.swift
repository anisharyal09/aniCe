// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies shared Desk Deck and device-power fixtures against the Mac codecs.
import Foundation
import XCTest
import Darwin
@testable import aniCe

@MainActor
final class DeskDeckWireTests: XCTestCase {
  func testFullBatteryStillReportsBatteryPowerWhenUnplugged() {
    XCTAssertEqual(DeskDeckPower.chargeState(charging: false, percent: 100, external: false), 2)
    XCTAssertEqual(DeskDeckPower.chargeState(charging: false, percent: 100, external: true), 4)
    XCTAssertEqual(DeskDeckPower.chargeState(charging: false, percent: 80, external: true), 5)
    XCTAssertEqual(DeskDeckPower.chargeState(charging: true, percent: 80, external: true), 3)
  }

  func testMacPowerPublishesCapabilityAndCurrentReportOnSecuredChannel() async throws {
    let model = MacPhonePowerModel()
    let channel = MockSecuredChannel()
    defer { model.retired(channel.descriptor); model.shutdown() }
    model.available(channel)
    for _ in 0..<50 where channel.sentData.count < 2 {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(channel.sentData.count, 2)
    XCTAssertEqual(try MacDevicePowerMessage.decode(channel.sentData[0])?.kind, 1)
    XCTAssertEqual(try MacDevicePowerMessage.decode(channel.sentData[1])?.kind, 2)
    let capability = try MacDevicePowerMessage(kind: 1, state: 0, percent: -1, source: 0).encode()
    let report = try MacDevicePowerMessage(kind: 2, state: 3, percent: 80, source: 2).encode()
    if case .discarded = await model.handle(report, on: channel.descriptor) {} else { XCTFail("Report accepted before capability") }
    if case .handled = await model.handle(capability, on: channel.descriptor) {} else { XCTFail("Capability rejected") }
    if case .handled = await model.handle(report, on: channel.descriptor) {} else { XCTFail("Report rejected") }
    XCTAssertEqual(model.summary(for: channel.descriptor.peer), "Charging · 80% · AC power")
    model.retired(channel.descriptor)
    XCTAssertEqual(model.summary(for: channel.descriptor.peer), "Phone power unavailable")
    let sent = channel.sentData.count
    model.capacityAvailable(channel.descriptor)
    await Task.yield()
    XCTAssertEqual(channel.sentData.count, sent)
  }

  func testFocusShortcutListParserExtractsOpaqueIdentifiers() {
    let shortcut = MacDeskDeckShortcutRunner.parseList("Toggle Do Not Disturb (00000000-0000-0000-0000-000000000001)\ninvalid entry")
    XCTAssertEqual(shortcut, [MacDeskDeckSystemShortcut(identifier: "00000000-0000-0000-0000-000000000001", name: "Toggle Do Not Disturb")])
  }

  func testSharedDeskDeckFixturesRoundTripAndRejectMalformedRecords() throws {
    let root = try SessionFixtures().root("desk-deck-vectors")
    let valid = try XCTUnwrap(root["valid"] as? [[String: Any]])
    let invalid = try XCTUnwrap(root["invalid"] as? [[String: Any]])
    XCTAssertGreaterThanOrEqual(valid.count, 24)
    XCTAssertGreaterThanOrEqual(invalid.count, 19)

    var versions = Set<Int64>()
    for row in valid {
      let bytes = try SessionFixtures().b(row, "bytes")
      let message = try XCTUnwrap(MacDeskDeckMessage.decode(bytes), row["name"] as? String ?? "")
      XCTAssertEqual(try message.encode(), bytes)
      versions.insert(message.version)
    }
    XCTAssertEqual(versions, Set([1, 2, 3, 4, 5, 6, 7]))

    for row in invalid {
      let bytes = try SessionFixtures().b(row, "bytes")
      XCTAssertThrowsError(try MacDeskDeckMessage.decode(bytes), row["name"] as? String ?? "")
    }
  }

  func testMemoryAccountingSeparatesAnonymousAppsFromFileCache() {
    var counters = vm_statistics64()
    counters.active_count = 100
    counters.internal_page_count = 200
    counters.purgeable_count = 20
    counters.external_page_count = 50
    counters.wire_count = 30
    counters.compressor_page_count = 40
    counters.free_count = 10
    let sample = DeskDeckMemory(statistics: counters, total: 400 * 4096, pageSize: 4096, swap: 8192)
    XCTAssertEqual(sample.app, 180 * 4096)
    XCTAssertEqual(sample.used, 320 * 4096)
    XCTAssertEqual(sample.used - sample.app - sample.wired - sample.compressed, 70 * 4096)
    XCTAssertEqual(sample.cached, 70 * 4096)
    XCTAssertEqual(sample.free, 10 * 4096)
    XCTAssertEqual(sample.swap, 8192)
  }

  func testCPUCounterRolloverUsesNativeWidthAndAllCores() {
    XCTAssertEqual(DeskDeckCPU.percentage(previous: [0, 0, 0, 0, 0, 0, 0, 0],
      current: [20, 30, 50, 0, 10, 0, 90, 0]), 30)
    XCTAssertEqual(DeskDeckCPU.percentage(previous: [UInt32.max - 10, 0, 0, 0], current: [9, 0, 10, 0]), 67)
    XCTAssertEqual(DeskDeckCPU.percentage(previous: [1, 2, 3, 4], current: [1, 2, 3, 4]), -1)
    XCTAssertEqual(DeskDeckCPU.percentage(previous: [], current: [1, 2, 3, 4]), -1)
  }

  func testOutputCatalogPagesAndInvalidationsUseTheActiveSubscriptionVersion() async throws {
    for version in Int64(5)...7 {
      let channel = MockSecuredChannel(instance: "desk-deck-output-\(version)", transport: "lan")
      var outputs = [DeskDeckNativeOutput(device: 1, uid: "speaker", name: "Speakers")]
      let model = MacDeskDeckModel(availableOutputs: { outputs })
      let descriptor = channel.descriptor
      defer {
        model.shutdown()
        UserDefaults.standard.removeObject(forKey: "desk-deck.apps.\(descriptor.peer.fingerprint)")
      }
      let subscription = UUID().uuidString.lowercased()
      model.available(channel)
      let subscribe = MacDeskDeckMessage(version: version, kind: 2, fields: [.text(subscription)])
      if case .handled = await model.handle(try subscribe.encode(), on: descriptor) {} else {
        XCTFail("Desk Deck v\(version) subscription rejected")
      }
      let request = MacDeskDeckMessage(version: version, kind: 11, fields: [.text(subscription), .integer(0)])
      if case .handled = await model.handle(try request.encode(), on: descriptor) {} else {
        XCTFail("Output catalog request rejected")
      }
      func catalogMessages(_ kind: Int64) throws -> [MacDeskDeckMessage] {
        try channel.sentData.compactMap(MacDeskDeckMessage.decode)
          .filter { $0.kind == kind && $0.string(0) == subscription }
      }
      var pages = try catalogMessages(12)
      for _ in 0..<50 where pages.isEmpty {
        try await Task.sleep(for: .milliseconds(10))
        pages = try catalogMessages(12)
      }
      let initial = try XCTUnwrap(pages.first)
      XCTAssertEqual(initial.version, version)
      XCTAssertEqual(initial.number(2), 1)

      outputs = []
      if case .handled = await model.handle(try request.encode(), on: descriptor) {} else {
        XCTFail("Output catalog refresh rejected")
      }
      var invalidations = try catalogMessages(13).filter { $0.string(1) != initial.string(3) }
      for _ in 0..<50 where invalidations.isEmpty || pages.count < 2 {
        try await Task.sleep(for: .milliseconds(10))
        invalidations = try catalogMessages(13).filter { $0.string(1) != initial.string(3) }
        pages = try catalogMessages(12)
      }
      let invalidation = try XCTUnwrap(invalidations.last)
      let refreshed = try XCTUnwrap(pages.last)
      XCTAssertEqual(pages.count, 2)
      XCTAssertEqual(invalidation.version, version)
      XCTAssertEqual(refreshed.version, version)
      XCTAssertNotEqual(refreshed.string(3), initial.string(3))
      XCTAssertEqual(refreshed.string(3), invalidation.string(1))
      XCTAssertEqual(refreshed.fields[4], .array([]))

      let stop = MacDeskDeckMessage(version: version, kind: 6, fields: [.text(subscription)])
      _ = await model.handle(try stop.encode(), on: descriptor)
      if case .discarded = await model.handle(try request.encode(), on: descriptor) {} else {
        XCTFail("Stopped subscription accepted an output catalog request")
      }
    }
  }

  func testSharedDevicePowerFixturesPreserveUnknownPercentage() throws {
    let root = try SessionFixtures().root("device-power-vectors")
    let valid = try XCTUnwrap(root["valid"] as? [[String: Any]])
    let invalid = try XCTUnwrap(root["invalid"] as? [[String: Any]])
    for row in valid {
      let bytes = try SessionFixtures().b(row, "bytes")
      let message = try XCTUnwrap(MacDevicePowerMessage.decode(bytes), row["name"] as? String ?? "")
      XCTAssertEqual(try message.encode(), bytes)
      if row["name"] as? String == "battery-percent-unknown" { XCTAssertEqual(message.percent, -1) }
      XCTAssertNil(try MacDeskDeckMessage.decode(bytes))
    }
    for row in invalid {
      XCTAssertThrowsError(try MacDevicePowerMessage.decode(SessionFixtures().b(row, "bytes")), row["name"] as? String ?? "")
    }
    let capability = try MacDevicePowerMessage(kind: 1, state: 0, percent: -1, source: 0).encode()
    XCTAssertEqual(try MacDevicePowerMessage.decode(capability)?.kind, 1)
    for source in Int64(1)...5 {
      let report = try MacDevicePowerMessage(kind: 2, state: 3, percent: 80, source: source).encode()
      XCTAssertEqual(try MacDevicePowerMessage.decode(report)?.source, source)
    }
    XCTAssertThrowsError(try MacDevicePowerMessage(kind: 2, state: 3, percent: 80, source: 6).encode())
  }

  func testRevokedShortcutCannotLaunchFromAnEarlierCatalog() async throws {
    let channel = MockSecuredChannel(instance: "desk-deck-revocation", transport: "lan")
    let peer = channel.descriptor.peer
    let defaultsKey = "desk-deck.apps.\(peer.fingerprint)"
    let model = MacDeskDeckModel()
    let appURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("DeskDeckApproval-\(UUID().uuidString).app", isDirectory: true)
    defer {
      model.shutdown()
      UserDefaults.standard.removeObject(forKey: defaultsKey)
      try? FileManager.default.removeItem(at: appURL)
    }

    let executableName = "deskdeck-test-app"
    let executableURL = appURL.appendingPathComponent("Contents/MacOS/\(executableName)")
    let identifier = "io.github.anisharyal09.anice.test.\(UUID().uuidString.lowercased())"
    try FileManager.default.createDirectory(at: executableURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executableURL)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)
    let info: [String: Any] = [
      "CFBundleExecutable": executableName,
      "CFBundleIdentifier": identifier,
      "CFBundleName": "Desk Deck Test App",
      "CFBundlePackageType": "APPL",
    ]
    let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try FileManager.default.createDirectory(at: appURL.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try plist.write(to: appURL.appendingPathComponent("Contents/Info.plist"))

    XCTAssertTrue(model.addApprovedApp(at: appURL, for: peer))
    let approved = try XCTUnwrap(model.approvedApps(for: peer).first { $0.bundleIdentifier == identifier })
    model.available(channel)
    let subscription = UUID().uuidString.lowercased()
    let descriptor = channel.descriptor
    let subscribe = MacDeskDeckMessage(version: 2, kind: 2, fields: [.text(subscription)])
    let subscribeHandling = await model.handle(try subscribe.encode(), on: descriptor)
    if case .handled = subscribeHandling {} else { XCTFail("Subscription was not accepted") }

    let requestPage = MacDeskDeckMessage(version: 2, kind: 8, fields: [.text(subscription), .integer(0)])
    let pageHandling = await model.handle(try requestPage.encode(), on: descriptor)
    if case .handled = pageHandling {} else { XCTFail("Catalog request was not accepted") }
    var oldCatalogPage: MacDeskDeckMessage?
    for _ in 0..<100 where oldCatalogPage == nil {
      await Task.yield()
      oldCatalogPage = try channel.sentData.compactMap(MacDeskDeckMessage.decode)
        .last { $0.kind == 9 && $0.string(0) == subscription }
    }
    let catalogRevision = try XCTUnwrap(oldCatalogPage?.string(3))
    let pageContainsApproval = oldCatalogPage.map { page in
      guard page.fields.indices.contains(4), case .array(let entries) = page.fields[4] else { return false }
      return entries.contains { entry in
        guard case .array(let pair) = entry, pair.count == 2, case .text(let id) = pair[0] else { return false }
        return id == approved.id
      }
    } ?? false
    XCTAssertTrue(pageContainsApproval)

    model.removeApprovedApp(id: approved.id, for: peer)
    var invalidation: MacDeskDeckMessage?
    for _ in 0..<100 where invalidation == nil {
      await Task.yield()
      invalidation = try channel.sentData.compactMap(MacDeskDeckMessage.decode)
        .last { $0.kind == 10 && $0.string(0) == subscription }
    }
    XCTAssertNotNil(invalidation, "A live approved-app catalog edit must invalidate the phone's cached pages")
    XCTAssertNotEqual(invalidation?.string(1), catalogRevision)
    let launch = MacDeskDeckMessage(version: 2, kind: 4, fields: [
      .text(subscription), .integer(1), .integer(8), .text(approved.id), .text(catalogRevision), .integer(-1),
    ])
    let launchHandling = await model.handle(try launch.encode(), on: descriptor)
    if case .handled = launchHandling {} else { XCTFail("Shortcut command was not accepted") }
    var result: MacDeskDeckMessage?
    for _ in 0..<100 where result == nil {
      await Task.yield()
      result = try channel.sentData.compactMap(MacDeskDeckMessage.decode)
        .last { $0.kind == 5 && $0.string(0) == subscription }
    }
    XCTAssertEqual(result?.number(2), 1, "A revoked or stale catalog entry must not launch")
  }

  func testBackpressureKeepsOnlyLatestSampleAndRetiringStopsTheTicker() async throws {
    let channel = MockSecuredChannel(instance: "desk-deck-backpressure", transport: "lan")
    let model = MacDeskDeckModel()
    var delayFirstSample = true
    channel.onSendData = { bytes in
      guard delayFirstSample else { return }
      let decoded: MacDeskDeckMessage?
      do { decoded = try MacDeskDeckMessage.decode(bytes) } catch { return }
      guard decoded?.kind == 3 else { return }
      delayFirstSample = false
      try await Task.sleep(for: .seconds(2.2))
    }
    defer { model.shutdown() }
    model.available(channel)
    let subscription = UUID().uuidString.lowercased()
    let descriptor = channel.descriptor
    let subscribe = MacDeskDeckMessage(version: 2, kind: 2, fields: [.text(subscription)])
    let handling = await model.handle(try subscribe.encode(), on: descriptor)
    if case .handled = handling {} else { XCTFail("Subscription was not accepted") }

    try await Task.sleep(for: .seconds(2.6))
    let samples = try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter { $0.kind == 3 }
    XCTAssertEqual(samples.count, 2, "One in-flight sample and the latest queued sample should be sent")
    func sequence(_ sample: MacDeskDeckMessage) -> Int64 {
      guard sample.fields.indices.contains(1), case .integer(let value) = sample.fields[1] else { return -1 }
      return value
    }
    XCTAssertGreaterThan(samples.last.map(sequence) ?? 0, (samples.first.map(sequence) ?? 0) + 1,
      "Intermediate samples should be coalesced while transport submission is blocked")

    model.retired(descriptor)
    try await Task.sleep(for: .seconds(1.2))
    let afterRetirement = try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter { $0.kind == 3 }
    XCTAssertEqual(afterRetirement.count, samples.count, "A retired channel must not be sampled again")
  }

  func testDeskDeckLeaseExpiryStopsSampling() async throws {
    let channel = MockSecuredChannel(instance: "desk-deck-lease", transport: "lan")
    let model = MacDeskDeckModel()
    defer { model.shutdown() }
    model.available(channel)
    let subscription = UUID().uuidString.lowercased()
    let descriptor = channel.descriptor
    let subscribe = MacDeskDeckMessage(version: 2, kind: 2, fields: [.text(subscription)])
    let handling = await model.handle(try subscribe.encode(), on: descriptor)
    if case .handled = handling {} else { XCTFail("Subscription was not accepted") }

    try await Task.sleep(for: .seconds(16.5))
    await Task.yield()
    let afterExpiry = try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter { $0.kind == 3 }.count
    XCTAssertGreaterThan(afterExpiry, 1)
    try await Task.sleep(for: .seconds(1.2))
    let afterQuietPeriod = try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter { $0.kind == 3 }.count
    XCTAssertEqual(afterQuietPeriod, afterExpiry, "Expired subscriptions must stop the sampling ticker")
  }

  func testScreenshotArgumentsEnforceAllowlistAndRejectPathsOrWindowMode() {
    XCTAssertEqual(MacDeskDeckScreenshotRunner.arguments(target: "full", destination: "default", delay: 0), ["-T", "0", "-p"])
    XCTAssertEqual(MacDeskDeckScreenshotRunner.arguments(target: "full", destination: "clipboard", delay: 3), ["-T", "3", "-c"])
    XCTAssertEqual(MacDeskDeckScreenshotRunner.arguments(target: "full", destination: "default", delay: 5), ["-T", "5", "-p"])
    XCTAssertEqual(MacDeskDeckScreenshotRunner.arguments(target: "selection", destination: "default", delay: 0), ["-i", "-s", "-p"])
    XCTAssertEqual(MacDeskDeckScreenshotRunner.arguments(target: "selection", destination: "clipboard", delay: 0), ["-i", "-s", "-c"])

    XCTAssertNil(MacDeskDeckScreenshotRunner.arguments(target: "window", destination: "default", delay: 0))
    XCTAssertNil(MacDeskDeckScreenshotRunner.arguments(target: "full", destination: "/tmp/out.png", delay: 0))
    XCTAssertNil(MacDeskDeckScreenshotRunner.arguments(target: "full", destination: "default", delay: 2))
    XCTAssertNil(MacDeskDeckScreenshotRunner.arguments(target: "selection", destination: "default", delay: 3))
    XCTAssertNil(MacDeskDeckScreenshotRunner.arguments(target: "cancel", destination: "default", delay: 0))
  }

  func testScreenshotRunnerGatingBusyCancelTimeoutAndShutdown() async throws {
    let backend = FakeScreenshotBackend()
    let runner = MacDeskDeckScreenshotRunner(
      backend: backend,
      startupCheckDelay: .milliseconds(20),
      interactiveMaxLifetime: .seconds(10),
      fullCaptureExtraTimeout: 0.1
    )
    defer { runner.shutdown() }

    backend.available = false
    let unavailable = await runner.run(target: "full", destination: "default", delay: 0)
    XCTAssertEqual(unavailable, 2)
    backend.available = true

    backend.screenRecording = false
    let needsPermission = await runner.run(target: "full", destination: "default", delay: 0)
    XCTAssertEqual(needsPermission, 3)

    let idleCancel = await runner.run(target: "cancel", destination: "", delay: -1)
    XCTAssertEqual(idleCancel, 5)

    let firstSelection = FakeScreenshotHandle(initialRunning: true)
    backend.nextHandle = firstSelection
    let selectionResult = await runner.run(target: "selection", destination: "clipboard", delay: 0)
    XCTAssertEqual(selectionResult, 0)
    XCTAssertEqual(backend.spawnedArguments.last, ["-i", "-s", "-c"])

    backend.screenRecording = true
    let busyFull = await runner.run(target: "full", destination: "default", delay: 0)
    XCTAssertEqual(busyFull, 6)

    let secondSelection = FakeScreenshotHandle(initialRunning: true)
    backend.nextHandle = secondSelection
    let busySelection = await runner.run(target: "selection", destination: "default", delay: 0)
    XCTAssertEqual(busySelection, 6)
    XCTAssertFalse(firstSelection.terminated)
    XCTAssertEqual(backend.spawnedArguments.count, 1)

    let cancelled = await runner.run(target: "cancel", destination: "", delay: -1)
    XCTAssertEqual(cancelled, 0)
    XCTAssertTrue(firstSelection.terminated)

    let immediateCrash = FakeScreenshotHandle(initialRunning: false, status: 1)
    backend.nextHandle = immediateCrash
    let crashResult = await runner.run(target: "selection", destination: "default", delay: 0)
    XCTAssertEqual(crashResult, 7)

    backend.nextHandle = FakeScreenshotHandle(initialRunning: false, status: 0)
    let alreadyEnded = await runner.run(target: "selection", destination: "default", delay: 0)
    XCTAssertEqual(alreadyEnded, 1)

    let fullSuccess = FakeScreenshotHandle(initialRunning: false, status: 0)
    backend.nextHandle = fullSuccess
    let fullOk = await runner.run(target: "full", destination: "default", delay: 0)
    XCTAssertEqual(fullOk, 0)

    let hungFull = FakeScreenshotHandle(initialRunning: true)
    backend.nextHandle = hungFull
    let timedOut = await runner.run(target: "full", destination: "default", delay: 0)
    XCTAssertEqual(timedOut, 7)
    XCTAssertTrue(hungFull.terminated)
  }

  func testDeskDeckModelAdvertisesVersionSixScreenshotCapabilitiesAndMasksLegacyPeers() async throws {
    let backend = FakeScreenshotBackend()
    backend.available = true
    backend.screenRecording = false
    let runner = MacDeskDeckScreenshotRunner(backend: backend, startupCheckDelay: .milliseconds(10))
    let model = MacDeskDeckModel(screenshotRunner: runner)
    let channel = MockSecuredChannel(instance: "desk-deck-v6", transport: "lan")
    defer { model.retired(channel.descriptor); model.shutdown() }

    model.available(channel)
    for _ in 0..<50 where channel.sentData.count < 7 {
      try await Task.sleep(for: .milliseconds(10))
    }
    let capabilities = try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter { $0.kind == 1 }
    let v7Cap = try XCTUnwrap(capabilities.first { $0.version == 7 })
    let v6Cap = try XCTUnwrap(capabilities.first { $0.version == 6 })
    let v5Cap = try XCTUnwrap(capabilities.first { $0.version == 5 })
    XCTAssertEqual(v7Cap.number(0), v6Cap.number(0))
    XCTAssertEqual(v6Cap.number(0) & 64, 64)
    XCTAssertEqual(v6Cap.number(0) & 128, 0)
    XCTAssertLessThanOrEqual(v5Cap.number(0), 63)

    backend.screenRecording = true
    model.refreshCapabilities()
    for _ in 0..<50 where try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter({ $0.kind == 1 && $0.version == 6 }).count < 2 {
      try await Task.sleep(for: .milliseconds(10))
    }
    let refreshedV6 = try XCTUnwrap(channel.sentData.compactMap(MacDeskDeckMessage.decode).last { $0.kind == 1 && $0.version == 6 })
    XCTAssertEqual(refreshedV6.number(0) & 192, 192)
  }

  func testDeskDeckModelCancelsInteractiveScreenshotOnStopAndDisconnect() async throws {
    let backend = FakeScreenshotBackend()
    backend.available = true
    let runner = MacDeskDeckScreenshotRunner(backend: backend, startupCheckDelay: .milliseconds(10))
    let model = MacDeskDeckModel(screenshotRunner: runner)
    let channel = MockSecuredChannel(instance: "desk-deck-cancel-owner", transport: "lan")
    defer { model.retired(channel.descriptor); model.shutdown() }

    model.available(channel)
    let sub = UUID().uuidString.lowercased()
    _ = await model.handle(try MacDeskDeckMessage(version: 6, kind: 2, fields: [.text(sub)]).encode(), on: channel.descriptor)

    let firstSelection = FakeScreenshotHandle(initialRunning: true)
    backend.nextHandle = firstSelection
    _ = await model.handle(
      try MacDeskDeckMessage(version: 6, kind: 4, fields: [
        .text(sub), .integer(1), .integer(11), .text("selection"), .text("default"), .integer(0),
      ]).encode(),
      on: channel.descriptor
    )
    for _ in 0..<50 {
      let messages = try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter { $0.string(0) == sub }
      if messages.contains(where: { $0.kind == 5 }), messages.filter({ $0.kind == 3 }).count >= 2 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let legacy = try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter { $0.string(0) == sub }
    XCTAssertEqual(legacy.first(where: { $0.kind == 5 })?.number(2), 0)
    let legacySamples = legacy.filter { $0.kind == 3 }
    XCTAssertGreaterThanOrEqual(legacySamples.count, 2)
    XCTAssertTrue(legacySamples.allSatisfy { $0.version == 6 && $0.number(8) <= 255 })
    XCTAssertFalse(firstSelection.terminated)

    // Stopping the owning subscription cancels the active interactive capture.
    _ = await model.handle(try MacDeskDeckMessage(version: 6, kind: 6, fields: [.text(sub)]).encode(), on: channel.descriptor)
    XCTAssertTrue(firstSelection.terminated)

    // Starting again on a new subscription publishes bit 256, rejects overlapping starts with Busy (6),
    // and clears bit 256 when the Mac selection exits locally.
    let sub2 = UUID().uuidString.lowercased()
    _ = await model.handle(try MacDeskDeckMessage(version: 7, kind: 2, fields: [.text(sub2)]).encode(), on: channel.descriptor)
    let secondSelection = FakeScreenshotHandle(initialRunning: true)
    backend.nextHandle = secondSelection
    _ = await model.handle(
      try MacDeskDeckMessage(version: 7, kind: 4, fields: [
        .text(sub2), .integer(1), .integer(11), .text("selection"), .text("clipboard"), .integer(0),
      ]).encode(),
      on: channel.descriptor
    )
    for _ in 0..<50 {
      let samples = try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter { $0.kind == 3 && $0.string(0) == sub2 }
      if samples.contains(where: { ($0.number(8) & 256) != 0 }) { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let activeSamples = try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter { $0.kind == 3 && $0.string(0) == sub2 }
    XCTAssertTrue(activeSamples.contains { ($0.number(8) & 256) != 0 })
    XCTAssertFalse(secondSelection.terminated)

    // Overlapping selection start returns Busy (6) without replacing the active handle.
    let thirdSelection = FakeScreenshotHandle(initialRunning: true)
    backend.nextHandle = thirdSelection
    _ = await model.handle(
      try MacDeskDeckMessage(version: 7, kind: 4, fields: [
        .text(sub2), .integer(2), .integer(11), .text("selection"), .text("default"), .integer(0),
      ]).encode(),
      on: channel.descriptor
    )
    for _ in 0..<50 {
      let acks = try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter { $0.kind == 5 && $0.number(1) == 2 }
      if !acks.isEmpty { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let overlapAck = try XCTUnwrap(
      channel.sentData.compactMap(MacDeskDeckMessage.decode).last { $0.kind == 5 && $0.number(1) == 2 }
    )
    XCTAssertEqual(overlapAck.number(2), 6)
    XCTAssertFalse(secondSelection.terminated)

    // A non-owning cancel on a different channel does not cancel the owner's selection.
    let otherChannel = MockSecuredChannel(instance: "desk-deck-other", transport: "ble")
    let otherSub = UUID().uuidString.lowercased()
    model.available(otherChannel)
    _ = await model.handle(try MacDeskDeckMessage(version: 6, kind: 2, fields: [.text(otherSub)]).encode(), on: otherChannel.descriptor)
    _ = await model.handle(
      try MacDeskDeckMessage(version: 6, kind: 4, fields: [
        .text(otherSub), .integer(1), .integer(11), .text("cancel"), .text(""), .integer(-1),
      ]).encode(),
      on: otherChannel.descriptor
    )
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertFalse(secondSelection.terminated)
    let otherAck = try otherChannel.sentData.compactMap(MacDeskDeckMessage.decode).last { $0.kind == 5 }
    XCTAssertEqual(otherAck?.number(2), 5)

    // Cancel requires empty revision and value == -1 on the owning channel too.
    let badCancelBytes = try SessionCbor.encode(.array([
      .text("aniCe desk deck"), .integer(7), .integer(4),
      .array([.text(sub2), .integer(9), .integer(11), .text("cancel"), .text("default"), .integer(-1)]),
    ]))
    let badCancelResult = await model.handle(badCancelBytes, on: channel.descriptor)
    XCTAssertEqual(badCancelResult, .discarded)
    XCTAssertFalse(secondSelection.terminated)

    // Local Mac completion publishes a v7 sample with bit 256 cleared.
    let sampleCountBeforeExit = try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter { $0.kind == 3 }.count
    secondSelection.isRunning = false
    secondSelection.terminationStatus = 0
    secondSelection.onTermination?(0)
    for _ in 0..<50 {
      let samples = try channel.sentData.compactMap(MacDeskDeckMessage.decode).filter { $0.kind == 3 }
      if samples.count > sampleCountBeforeExit, (samples.last?.number(8) ?? 256) & 256 == 0 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let lastSample = try XCTUnwrap(channel.sentData.compactMap(MacDeskDeckMessage.decode).last { $0.kind == 3 })
    XCTAssertEqual(lastSample.number(8) & 256, 0)

    model.retired(channel.descriptor)
  }

  func testScreenshotRunnerShutdownForceKillsUnresponsiveChild() async throws {
    let backend = FakeScreenshotBackend()
    backend.available = true
    backend.screenRecording = true
    let runner = MacDeskDeckScreenshotRunner(backend: backend, startupCheckDelay: .milliseconds(10), fullCaptureExtraTimeout: 0.05)
    let stub = FakeScreenshotHandle(initialRunning: true)
    stub.ignoreTerminate = true
    backend.nextHandle = stub

    let result = await runner.run(target: "selection", destination: "default", delay: 0)
    XCTAssertEqual(result, 0)
    XCTAssertTrue(stub.isRunning)

    // Cancel first, then immediately shut down; the runner must still track and force-kill the child.
    let cancelled = await runner.run(target: "cancel", destination: "", delay: -1)
    XCTAssertEqual(cancelled, 0)
    XCTAssertTrue(stub.terminated)
    XCTAssertTrue(stub.isRunning)

    runner.shutdown(terminationGracePeriod: 0.05)
    XCTAssertTrue(stub.forceKilled)
    XCTAssertFalse(stub.isRunning)

    // A timed-out full-screen child that ignores SIGTERM is also tracked and force-killed on shutdown.
    let hungFull = FakeScreenshotHandle(initialRunning: true)
    hungFull.ignoreTerminate = true
    backend.nextHandle = hungFull
    let timedOut = await runner.run(target: "full", destination: "default", delay: 0)
    XCTAssertEqual(timedOut, 7)
    XCTAssertTrue(hungFull.terminated)
    XCTAssertTrue(hungFull.isRunning)

    runner.shutdown(terminationGracePeriod: 0.05)
    XCTAssertTrue(hungFull.forceKilled)
    XCTAssertFalse(hungFull.isRunning)
  }
}

private final class FakeScreenshotHandle: DeskDeckScreenshotProcessHandle, @unchecked Sendable {
  var isRunning: Bool
  var terminationStatus: Int32
  var onTermination: (@Sendable (Int32) -> Void)?
  var terminated = false
  var forceKilled = false
  var ignoreTerminate = false

  init(initialRunning: Bool, status: Int32 = 0) {
    self.isRunning = initialRunning
    self.terminationStatus = status
  }

  func terminate() {
    terminated = true
    guard !ignoreTerminate else { return }
    isRunning = false
    terminationStatus = 15
    onTermination?(15)
  }

  func forceKill() {
    forceKilled = true
    isRunning = false
    terminationStatus = 9
    onTermination?(9)
  }
}

private final class FakeScreenshotBackend: DeskDeckScreenshotBackend {
  var available = true
  var screenRecording = true
  var spawnedArguments: [[String]] = []
  var nextHandle: FakeScreenshotHandle?

  var isAvailable: Bool { available }
  var hasScreenRecordingAccess: Bool { screenRecording }
  func requestScreenRecordingAccess() -> Bool { screenRecording }

  func spawn(arguments: [String]) throws -> any DeskDeckScreenshotProcessHandle {
    spawnedArguments.append(arguments)
    return nextHandle ?? FakeScreenshotHandle(initialRunning: false, status: 0)
  }
}

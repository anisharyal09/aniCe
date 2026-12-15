// SPDX-License-Identifier: GPL-3.0-or-later
// Exercises trusted-phone selection, native input capture, HID report behavior and clipboard typing.
import CryptoKit
import AppKit
import Foundation
import XCTest
import Observation
import SwiftUI

@testable import aniCe

@MainActor final class FakeKeyboardTrackpadTransport: KeyboardTrackpadTransport {
  enum Write: Equatable {
    case keyboard(UInt8, [UInt8])
    case mouse(UInt8, Int, Int, Int)
    case navigation(UInt16, Bool)
  }

  var stateChanged: (@MainActor @Sendable (KeyboardTrackpadTransportEvent) -> Void)?
  var devices: [PairedBluetoothDevice] = []
  var deferPairingRefresh = false
  var pendingPairingRefreshes: [KeyboardTrackpadDevicesCompletion] = []
  var deferConnect = false
  var connectResult: KeyboardTrackpadTransportResult = .success
  var pendingConnect: KeyboardTrackpadResultCompletion?
  var completeWrites = true
  var pendingWrites: [KeyboardTrackpadResultCompletion] = []
  var writes: [Write] = []
  var connectedAddresses: [String] = []
  var connectedGenerations: [UInt64] = []
  var disconnectCount = 0
  var didShutdown = false

  func pairedDevices(_ completion: @escaping KeyboardTrackpadDevicesCompletion) {
    if deferPairingRefresh { pendingPairingRefreshes.append(completion) }
    else { completion(devices) }
  }
  func connect(address: String, generation: UInt64, completion: @escaping KeyboardTrackpadResultCompletion) {
    connectedAddresses.append(address)
    connectedGenerations.append(generation)
    if deferConnect { pendingConnect = completion } else { completion(connectResult) }
  }
  func keyboard(modifiers: UInt8, usages: [UInt8], completion: @escaping KeyboardTrackpadResultCompletion) {
    writes.append(.keyboard(modifiers, usages))
    complete(completion)
  }
  func mouse(buttons: UInt8, deltaX: Int, deltaY: Int, wheel: Int, completion: @escaping KeyboardTrackpadResultCompletion) {
    writes.append(.mouse(buttons, deltaX, deltaY, wheel))
    complete(completion)
  }
  func navigation(usage: UInt16, pressed: Bool, completion: @escaping KeyboardTrackpadResultCompletion) {
    writes.append(.navigation(usage, pressed))
    complete(completion)
  }
  func disconnect(completion: @escaping KeyboardTrackpadVoidCompletion) { disconnectCount += 1; completion() }
  func shutdown() { didShutdown = true }

  func finishConnect(_ result: KeyboardTrackpadTransportResult = .success) {
    let completion = pendingConnect
    pendingConnect = nil
    completion?(result)
  }
  func finishWrite(_ result: KeyboardTrackpadTransportResult = .success) {
    guard !pendingWrites.isEmpty else { return }
    pendingWrites.removeFirst()(result)
  }

  private func complete(_ completion: @escaping KeyboardTrackpadResultCompletion) {
    if completeWrites { completion(.success) }
    else { pendingWrites.append(completion) }
  }
}

final class KeyboardTrackpadTests: XCTestCase {
  @MainActor func testVerticalScrollMomentumContinuesButCannotResumeAfterCaptureLoss() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.scrollSpeed = .standard
    model.requestControl(on: .pad)
    model.scrollGesture(deltaX: 0, deltaY: 24, phase: .began, precise: true, momentum: false)
    model.scrollGesture(deltaX: 0, deltaY: 0, phase: .ended, precise: true, momentum: false)
    try await Task.sleep(for: .milliseconds(40))
    let before = transport.writes.count
    model.scrollGesture(deltaX: 0, deltaY: 24, phase: [], precise: true, momentum: true)
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertGreaterThan(transport.writes.count, before)
    model.stopControlling()
    model.requestControl(on: .pad)
    let stopped = transport.writes.count
    model.scrollGesture(deltaX: 0, deltaY: 24, phase: [], precise: true, momentum: true)
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertEqual(transport.writes.count, stopped)
  }

  @MainActor func testCombinedPadAcceptsTypingAndModeChangeReleasesCapture() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let preferences = testDefaults()
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: preferences)
    defer { model.shutdown() }
    model.updateTargets([peer], connectedPeerIDs: [peer.deviceId], peerContextID: nil)
    model.refreshPairedDevices()
    XCTAssertTrue(model.link(paired(peer)))
    model.connect()
    model.requestControl(on: .pad)
    XCTAssertTrue(model.combinedInput)
    model.keyDown(usage: 4, modifiers: 2)
    model.pointerButtonDown()
    XCTAssertTrue(transport.writes.contains(.keyboard(2, [4])))
    XCTAssertTrue(transport.writes.contains(.mouse(1, 0, 0, 0)))
    model.combinedInput = false
    XCTAssertFalse(model.isControlling)
    XCTAssertFalse(preferences.bool(forKey: "keyboardTrackpad.combinedInput"))
    model.requestControl(on: .pad)
    let count = transport.writes.count
    model.keyDown(usage: 5, modifiers: 0)
    XCTAssertEqual(transport.writes.count, count)
  }

  @MainActor func testActiveBlePhoneIsTheAutomaticDefaultWithoutReroutingLiveInput() throws {
    let a = try phone("A"), b = try phone("B")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(a)]
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: testDefaults())
    defer { model.shutdown() }
    model.updateTargets([a, b], connectedPeerIDs: [a.deviceId, b.deviceId], peerContextID: b.deviceId, connectedBLEPeerID: a.deviceId)
    XCTAssertEqual(model.targetPeer, a)
    model.refreshPairedDevices()
    XCTAssertTrue(model.link(paired(a)))
    model.connect()
    model.requestControl(on: .keyboard)
    model.updateTargets([a, b], connectedPeerIDs: [a.deviceId, b.deviceId], peerContextID: nil, connectedBLEPeerID: b.deviceId)
    XCTAssertEqual(model.targetPeer, a)
    XCTAssertTrue(model.isControlling)
    model.disconnect()
    model.updateTargets([a, b], connectedPeerIDs: [a.deviceId, b.deviceId], peerContextID: nil, connectedBLEPeerID: b.deviceId)
    XCTAssertEqual(model.targetPeer, b)
    model.selectTarget(a)
    model.updateTargets([a, b], connectedPeerIDs: [a.deviceId, b.deviceId], peerContextID: nil, connectedBLEPeerID: b.deviceId)
    XCTAssertEqual(model.targetPeer, a, "Other devices remains a deliberate override.")
  }

  @MainActor func testInitialEmptyTrustSnapshotPreservesSavedLinkUntilTrustLoads() throws {
    let peer = try phone("Phone")
    let preferences = testDefaults()
    let associations = KeyboardTrackpadAssociations(storage: preferences)
    XCTAssertTrue(associations.associate(paired(peer).address, with: peer))
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: preferences)
    defer { model.shutdown() }
    model.updateTargets([], connectedPeerIDs: [], peerContextID: nil)
    model.enterPanel()
    XCTAssertNil(model.targetPeer)
    XCTAssertTrue(transport.connectedAddresses.isEmpty)
    XCTAssertEqual(KeyboardTrackpadAssociations(storage: preferences).address(for: peer), paired(peer).address)
    model.updateTargets([peer], connectedPeerIDs: [peer.deviceId], peerContextID: nil, connectedBLEPeerID: peer.deviceId)
    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertEqual(transport.connectedAddresses, [paired(peer).address])
    XCTAssertFalse(model.isControlling)
    model.trustWasRemoved(retaining: [])
    XCTAssertNil(KeyboardTrackpadAssociations(storage: preferences).address(for: peer))
    XCTAssertNil(model.targetPeer)
  }

  @MainActor func testSelectionRequiresTrustedPeerAndDoesNotChooseAnUnconnectedPhone() throws {
    let phoneA = try phone("Phone A")
    let phoneB = try phone("Phone B")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(phoneA)]
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: testDefaults())
    defer { model.shutdown() }

    model.updateTargets([phoneA, phoneB], connectedPeerIDs: [], peerContextID: nil)
    XCTAssertNil(model.targetPeer)

    model.updateTargets([phoneA, phoneB], connectedPeerIDs: [phoneA.deviceId], peerContextID: nil)
    XCTAssertEqual(model.targetPeer, phoneA)

    model.selectTarget(phoneB)
    XCTAssertEqual(model.targetPeer, phoneB)
    XCTAssertTrue(model.needsDeviceLink)
  }

  @MainActor func testExplicitContextAndLastDeliberateSelectionAreStable() throws {
    let phoneA = try phone("Phone")
    let phoneB = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: testDefaults())
    defer { model.shutdown() }

    model.updateTargets([phoneA, phoneB], connectedPeerIDs: [phoneA.deviceId, phoneB.deviceId], peerContextID: phoneB.deviceId)
    XCTAssertEqual(model.targetPeer, phoneB)

    model.selectTarget(phoneA)
    model.updateTargets([phoneA, phoneB], connectedPeerIDs: [phoneA.deviceId, phoneB.deviceId], peerContextID: nil)
    XCTAssertEqual(model.targetPeer, phoneA)
  }

  @MainActor func testDuplicateNamesOnlySuggestCandidatesAndLinkIsExplicit() throws {
    let phone = try self.phone("Galaxy A34")
    let transport = FakeKeyboardTrackpadTransport()
    let candidateA = PairedBluetoothDevice(address: "10:20:30:40:50:60", name: "Galaxy A34")
    let candidateB = PairedBluetoothDevice(address: "AA:BB:CC:DD:EE:FF", name: "Galaxy A34")
    transport.devices = [candidateA, candidateB]
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: testDefaults())
    defer { model.shutdown() }

    model.updateTargets([phone], connectedPeerIDs: [phone.deviceId], peerContextID: nil)
    model.refreshPairedDevices()
    XCTAssertEqual(model.matchingPairedDevices.map(\.address), [candidateA.address, candidateB.address])
    XCTAssertNil(model.targetAddress, "A matching system name must never link by itself.")
    XCTAssertTrue(model.link(candidateB))
    XCTAssertEqual(model.targetAddress, candidateB.address)
    XCTAssertTrue(model.canConnect)
  }

  @MainActor func testLinkConfirmationRejectsChangedPhoneWithoutWritingAssociation() throws {
    let a = try phone("Same name"), b = try phone("Same name")
    let preferences = testDefaults()
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(a)]
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: preferences)
    defer { model.shutdown() }
    model.updateTargets([a, b], connectedPeerIDs: [a.deviceId], peerContextID: nil, connectedBLEPeerID: a.deviceId)
    model.refreshPairedDevices()
    let confirmedKey = try XCTUnwrap(model.targetKey)
    model.updateTargets([a, b], connectedPeerIDs: [b.deviceId], peerContextID: nil, connectedBLEPeerID: b.deviceId)
    XCTAssertEqual(model.targetPeer, b)
    XCTAssertFalse(model.link(paired(a), expectedPeerKey: confirmedKey))
    let saved = KeyboardTrackpadAssociations(storage: preferences)
    XCTAssertNil(saved.address(for: a))
    XCTAssertNil(saved.address(for: b))
    XCTAssertTrue(transport.connectedAddresses.isEmpty)
    XCTAssertTrue(model.link(paired(b), expectedPeerKey: KeyboardTrackpadAssociations.peerKey(b)))
  }

  @MainActor func testOlderPairingRefreshCannotOverwriteNewerDevices() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.deferPairingRefresh = true
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: testDefaults())
    defer { model.shutdown() }
    model.updateTargets([peer], connectedPeerIDs: [peer.deviceId], peerContextID: nil)
    model.refreshPairedDevices()
    model.refreshPairedDevices()
    XCTAssertEqual(transport.pendingPairingRefreshes.count, 2)
    transport.pendingPairingRefreshes[1]([paired(peer)])
    XCTAssertTrue(model.link(paired(peer)))
    model.connect()
    model.requestControl(on: .keyboard)
    transport.pendingPairingRefreshes[0]([])
    XCTAssertEqual(model.pairedDevices, [paired(peer)])
    XCTAssertTrue(model.isControlling)
    XCTAssertEqual(transport.disconnectCount, 0)
    model.shutdown()
    transport.pendingPairingRefreshes[1]([])
    XCTAssertEqual(model.pairedDevices, [paired(peer)])
  }

  @MainActor func testExplicitDisconnectDoesNotAutomaticallyReconnectDuringFeatureVisit() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.enterPanel()
    model.disconnect()
    model.refreshPairedDevices()
    XCTAssertEqual(model.phase, .disconnected)
    XCTAssertEqual(transport.connectedAddresses.count, 1)
    model.leavePanel()
    model.enterPanel()
    XCTAssertEqual(transport.connectedAddresses.count, 2)
    XCTAssertEqual(model.phase, .connectedIdle)
  }

  @MainActor func testPairingListDeduplicatesNormalizedAddressesAndPreservesDistinctDevices() throws {
    let peer = try phone("Galaxy A34")
    let first = PairedBluetoothDevice(address: "AA:BB:CC:DD:EE:FF", name: "Galaxy A34")
    let second = PairedBluetoothDevice(address: "10:20:30:40:50:60", name: "Galaxy A34")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [first,
      PairedBluetoothDevice(address: "aa-bb-cc-dd-ee-ff", name: "Galaxy A34"),
      second, first, PairedBluetoothDevice(address: "invalid", name: "Galaxy A34")]
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: testDefaults())
    defer { model.shutdown() }
    model.updateTargets([peer], connectedPeerIDs: [peer.deviceId], peerContextID: nil)
    model.refreshPairedDevices()
    XCTAssertEqual(model.pairedDevices, [first, second])
    XCTAssertEqual(model.matchingPairedDevices, [first, second])
    model.refreshPairedDevices()
    XCTAssertEqual(model.pairedDevices, [first, second])
  }

  @MainActor func testLinkAndFeatureEntryConnectAutomaticallyWithoutArmingInput() throws {
    let peer = try phone("Galaxy A34")
    let candidate = paired(peer)
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [candidate]
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: testDefaults())
    defer { model.shutdown() }

    model.updateTargets([peer], connectedPeerIDs: [peer.deviceId], peerContextID: nil)
    model.enterPanel()
    XCTAssertTrue(model.link(candidate))
    XCTAssertEqual(transport.connectedAddresses, [candidate.address])
    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertFalse(model.isControlling, "Automatic connection must not capture keyboard input.")

    model.disconnect()
    XCTAssertEqual(model.phase, .disconnected)
    model.refreshPairedDevices()
    XCTAssertEqual(transport.connectedAddresses.count, 1, "A manual disconnect must not trigger an automatic reconnect in the same visit.")

    model.leavePanel()
    model.enterPanel()
    XCTAssertEqual(transport.connectedAddresses, [candidate.address, candidate.address])
    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertFalse(model.isControlling)
  }

  @MainActor func testSavedAssociationReconnectsOncePerFeatureVisitAndRetriesNextVisit() throws {
    let peer = try phone("Galaxy")
    let candidate = paired(peer)
    let preferences = testDefaults()
    XCTAssertTrue(KeyboardTrackpadAssociations(storage: preferences).associate(candidate.address, with: peer))
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [candidate]
    transport.connectResult = .failure("Bluetooth is temporarily unavailable.")
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: preferences)
    defer { model.shutdown() }
    model.updateTargets([peer], connectedPeerIDs: [peer.deviceId], peerContextID: nil)

    model.enterPanel()
    XCTAssertEqual(transport.connectedAddresses, [candidate.address])
    XCTAssertEqual(model.phase, .failed)
    model.refreshPairedDevices()
    model.refreshPairedDevices()
    XCTAssertEqual(transport.connectedAddresses.count, 1, "A failure must not cause a refresh-driven retry loop.")

    transport.connectResult = .success
    model.leavePanel()
    model.enterPanel()
    XCTAssertEqual(transport.connectedAddresses, [candidate.address, candidate.address])
    XCTAssertEqual(model.phase, .connectedIdle)
  }

  @MainActor func testChangingTrustedPhoneConnectsOnlyTheSelectedTarget() throws {
    let phoneA = try phone("Phone A")
    let phoneB = try phone("Phone B")
    let deviceA = paired(phoneA)
    let deviceB = PairedBluetoothDevice(address: "10:20:30:40:50:60", name: phoneB.deviceName)
    let preferences = testDefaults()
    let associations = KeyboardTrackpadAssociations(storage: preferences)
    XCTAssertTrue(associations.associate(deviceA.address, with: phoneA))
    XCTAssertTrue(associations.associate(deviceB.address, with: phoneB))
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [deviceA, deviceB]
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: preferences)
    defer { model.shutdown() }
    model.updateTargets([phoneA, phoneB], connectedPeerIDs: [phoneA.deviceId], peerContextID: phoneA.deviceId)
    model.enterPanel()
    XCTAssertEqual(transport.connectedAddresses, [deviceA.address])

    model.selectTarget(phoneB)
    XCTAssertEqual(transport.connectedAddresses, [deviceA.address, deviceB.address])
    XCTAssertEqual(model.targetPeer, phoneB)

    model.selectTarget(phoneA)
    XCTAssertEqual(transport.connectedAddresses, [deviceA.address, deviceB.address, deviceA.address])
    XCTAssertEqual(model.targetPeer, phoneA)
    XCTAssertEqual(model.phase, .connectedIdle)
  }

  @MainActor func testExplicitReassignmentMovesAddressToTheNewTrustedPeer() throws {
    let phoneA = try phone("Galaxy")
    let phoneB = try phone("Galaxy")
    let candidate = PairedBluetoothDevice(address: "AA:BB:CC:DD:EE:FF", name: "Galaxy")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [candidate]
    let preferences = testDefaults()
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: preferences)
    defer { model.shutdown() }

    model.updateTargets([phoneA, phoneB], connectedPeerIDs: [phoneA.deviceId], peerContextID: nil)
    model.refreshPairedDevices()
    XCTAssertTrue(model.link(candidate))
    XCTAssertEqual(KeyboardTrackpadAssociations(storage: preferences).address(for: phoneA), candidate.address)

    model.selectTarget(phoneB)
    XCTAssertTrue(model.link(candidate))
    XCTAssertNil(KeyboardTrackpadAssociations(storage: preferences).address(for: phoneA))
    XCTAssertEqual(KeyboardTrackpadAssociations(storage: preferences).address(for: phoneB), candidate.address)
  }

  @MainActor func testExplicitRelinkCanReplaceTheCurrentPhoneAssociation() throws {
    let peer = try phone("Galaxy")
    let first = PairedBluetoothDevice(address: "AA:BB:CC:DD:EE:FF", name: "Galaxy")
    let second = PairedBluetoothDevice(address: "10:20:30:40:50:60", name: "Galaxy")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [first, second]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }

    XCTAssertEqual(model.targetAddress, first.address)
    model.relinkBluetoothDevice()
    XCTAssertTrue(model.needsDeviceLink)
    XCTAssertTrue(model.link(second))
    XCTAssertEqual(model.targetAddress, second.address)
  }

  @MainActor func testMissingPairingAndInvalidSavedAddressReturnToSetup() throws {
    let peer = try phone("Phone")
    let preferences = testDefaults()
    let key = KeyboardTrackpadAssociations.peerKey(peer)
    preferences.set([key: "not-a-bluetooth-address"], forKey: "keyboardTrackpad.bluetoothAssociations")
    let associations = KeyboardTrackpadAssociations(storage: preferences)
    XCTAssertNil(associations.address(for: peer))
    XCTAssertNil(preferences.dictionary(forKey: "keyboardTrackpad.bluetoothAssociations")?[key])

    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: preferences)
    defer { model.shutdown() }
    model.updateTargets([peer], connectedPeerIDs: [peer.deviceId], peerContextID: nil)
    model.refreshPairedDevices()
    XCTAssertTrue(model.link(paired(peer)))
    XCTAssertTrue(model.canConnect)

    transport.devices = []
    model.refreshPairedDevices()
    XCTAssertTrue(model.needsDeviceLink)
    XCTAssertFalse(model.canConnect)
    XCTAssertEqual(model.phase, .setupNeeded)
  }

  @MainActor func testTrustRemovalAndIdentityResetClearAssociationsWithoutFallback() throws {
    let phoneA = try phone("Phone A")
    let phoneB = try phone("Phone B")
    let candidate = paired(phoneA)
    let preferences = testDefaults()
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [candidate]
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: preferences)
    defer { model.shutdown() }

    model.updateTargets([phoneA, phoneB], connectedPeerIDs: [phoneA.deviceId], peerContextID: nil)
    model.refreshPairedDevices()
    XCTAssertTrue(model.link(candidate))
    XCTAssertEqual(KeyboardTrackpadAssociations(storage: preferences).address(for: phoneA), candidate.address)
    model.trustWasRemoved(retaining: [phoneB])
    XCTAssertNil(KeyboardTrackpadAssociations(storage: preferences).address(for: phoneA))
    XCTAssertNil(model.targetPeer, "Trust removal must not fall through to a different phone.")
    XCTAssertFalse(model.connectedPeerIDs.contains(phoneA.deviceId))

    model.selectTarget(phoneB)
    XCTAssertEqual(model.targetPeer, phoneB)
    XCTAssertTrue(model.link(candidate))
    XCTAssertEqual(KeyboardTrackpadAssociations(storage: preferences).address(for: phoneB), candidate.address)
    model.identityWasReset()
    XCTAssertNil(KeyboardTrackpadAssociations(storage: preferences).address(for: phoneB))
    XCTAssertNil(model.targetPeer)
    XCTAssertEqual(model.phase, .setupNeeded)
  }

  @MainActor func testCancelledConnectCannotArmAfterFocusWasLost() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    transport.deferConnect = true
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }

    model.requestControl(on: .keyboard)
    XCTAssertEqual(model.phase, .connecting)
    model.surfaceLost(.keyboard)
    model.disconnect()
    transport.finishConnect()
    XCTAssertEqual(model.phase, .disconnected)
    XCTAssertFalse(model.isControlling)
  }

  @MainActor func testCaptureLossAndPresentationRemovalCannotStopANewerOwner() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    let oldPresentation = UUID(), newPresentation = UUID()
    let oldOwner = KeyboardTrackpadCaptureOwner(presentationID: oldPresentation, inputID: UUID(), surface: .keyboard)
    let newOwner = KeyboardTrackpadCaptureOwner(presentationID: newPresentation, inputID: UUID(), surface: .pad)
    model.enterPanel(id: oldPresentation, automaticallyConnect: false, refreshPairedDevices: false)
    model.enterPanel(id: newPresentation, automaticallyConnect: false, refreshPairedDevices: false)
    model.connect()
    model.requestControl(owner: oldOwner)
    model.requestControl(owner: newOwner)
    XCTAssertTrue(model.isControlling(owner: newOwner))

    model.surfaceLost(owner: oldOwner)
    model.leavePanel(id: oldPresentation)
    model.stopControl(presentationID: oldPresentation)

    XCTAssertTrue(model.isControlling(owner: newOwner), "A stale focus or close callback must not stop the current presentation.")
    XCTAssertEqual(model.currentSurface, .pad)
  }

  @MainActor func testRemovedFloatingOwnerCannotActivateWhenConnectionCompletes() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    transport.deferConnect = true
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    let presentationID = UUID()
    let owner = KeyboardTrackpadCaptureOwner(presentationID: presentationID, inputID: UUID(), surface: .keyboard)
    model.enterPanel(id: presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    model.requestControl(owner: owner)
    XCTAssertTrue(model.isPending(owner: owner))

    model.leavePanel(id: presentationID)
    transport.finishConnect()

    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertFalse(model.isControlling)
    XCTAssertFalse(model.isPending(owner: owner))
  }

  @MainActor func testFloatingWidgetRestoresCollapsedAndIdleAndHideClearsPreference() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let preferences = testDefaults()
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    preferences.set(true, forKey: "keyboardTrackpad.floatingVisible")
    let controller = FloatingKeyboardController(model: model, preferences: preferences)
    defer { controller.shutdown() }

    controller.restoreIfNeeded()
    XCTAssertTrue(controller.isVisible)
    XCTAssertFalse(controller.isExpanded)
    XCTAssertEqual(transport.connectedAddresses, [], "Restoring the widget must not connect automatically.")
    controller.expand()
    XCTAssertTrue(controller.isExpanded)
    controller.collapse()
    XCTAssertFalse(controller.isExpanded)
    controller.hide()
    XCTAssertFalse(controller.isVisible)
    XCTAssertFalse(preferences.bool(forKey: "keyboardTrackpad.floatingVisible"))
  }

  @MainActor func testOpenInAppCollapsesFloatingControlsBeforeCallback() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    let controller = FloatingKeyboardController(model: model, preferences: testDefaults())
    defer { controller.shutdown() }
    controller.show(restoring: true)
    controller.expand()
    XCTAssertTrue(controller.isExpanded)
    var opened = false
    controller.onOpenApp = { [weak controller] in
      XCTAssertEqual(controller?.isExpanded, false)
      opened = true
    }
    controller.openInApp()
    XCTAssertTrue(opened)
    XCTAssertTrue(controller.isVisible)
    XCTAssertFalse(model.isControlling)
  }

  @MainActor func testFloatingPositionSurvivesHidingExpandedControls() throws {
    let visible = try XCTUnwrap(NSScreen.main).visibleFrame
    let saved = NSRect(x: visible.maxX - 68, y: visible.minY + 20, width: 48, height: 48)
    let preferences = testDefaults()
    preferences.set(true, forKey: "keyboardTrackpad.floatingVisible")
    preferences.set(NSStringFromRect(saved), forKey: "keyboardTrackpad.floatingPosition")
    let model = MacKeyboardTrackpadModel(transport: FakeKeyboardTrackpadTransport(), preferences: preferences)
    let controller = FloatingKeyboardController(model: model, preferences: preferences)
    defer { controller.shutdown(); model.shutdown() }
    let existingWindows = Set(NSApp.windows.map { ObjectIdentifier($0) })
    controller.restoreIfNeeded()
    let panel = try XCTUnwrap(NSApp.windows.first { !existingWindows.contains(ObjectIdentifier($0)) })
    XCTAssertEqual(panel.frame, saved)

    for _ in 0..<3 {
      controller.expand()
      controller.hide()
      controller.show(restoring: true)
      XCTAssertEqual(panel.frame, saved, "Resizing a hidden expanded panel must not replace the compact position.")
      controller.expand()
      controller.collapse()
      XCTAssertEqual(panel.frame, saved)
    }
  }

  @MainActor func testFloatingPanelPositionIsClampedToVisibleDisplay() {
    let visible = NSRect(x: 0, y: 0, width: 1000, height: 800)
    let offscreen = NSRect(x: 970, y: -20, width: 80, height: 70)
    XCTAssertEqual(FloatingKeyboardController.clamp(offscreen, into: visible),
      NSRect(x: 920, y: 0, width: 80, height: 70))
  }

  @MainActor func testFloatingButtonSeparatesClickFromDragAndRightClick() throws {
    let view = KeyboardInputNSView(frame: NSRect(x: 0, y: 0, width: 48, height: 48))
    view.floatingToggleEnabled = true
    var clicks = 0, contextMenus = 0
    view.onFloatingClick = { clicks += 1 }
    view.onFloatingRightClick = { contextMenus += 1 }
    let window = KeyboardTrackpadTestWindow(contentRect: NSRect(x: 100, y: 100, width: 48, height: 48),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    defer { window.orderOut(nil); window.contentView = nil }

    func event(_ type: NSEvent.EventType, at point: NSPoint, number: Int) throws -> NSEvent {
      let screenPoint = window.convertPoint(toScreen: point)
      return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: screenPoint,
        modifierFlags: [], timestamp: TimeInterval(number), windowNumber: window.windowNumber,
        context: nil, eventNumber: number, clickCount: 1, pressure: 1))
    }

    view.mouseDown(with: try event(.leftMouseDown, at: NSPoint(x: 20, y: 20), number: 1))
    view.mouseUp(with: try event(.leftMouseUp, at: NSPoint(x: 20, y: 20), number: 2))
    XCTAssertEqual(clicks, 1)

    let originalOrigin = window.frame.origin
    view.mouseDown(with: try event(.leftMouseDown, at: NSPoint(x: 20, y: 20), number: 3))
    view.mouseDragged(with: try event(.leftMouseDragged, at: NSPoint(x: 38, y: 36), number: 4))
    view.mouseUp(with: try event(.leftMouseUp, at: NSPoint(x: 38, y: 36), number: 5))
    XCTAssertEqual(clicks, 1, "Dragging the floating control must not toggle typing.")
    XCTAssertNotEqual(window.frame.origin, originalOrigin, "Dragging moves the compact panel.")

    view.rightMouseDown(with: try event(.rightMouseDown, at: NSPoint(x: 20, y: 20), number: 6))
    XCTAssertEqual(contextMenus, 1)
  }

  @MainActor func testEndingAnIdleKeyboardCaptureSendsNeutralReleaseAndKeepsLinkOpen() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }

    model.connect()
    model.requestControl(on: .keyboard)
    XCTAssertTrue(model.isControlling)
    model.stopControlling()
    XCTAssertEqual(transport.writes, [.keyboard(0, [])])
    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertEqual(transport.disconnectCount, 0)
  }

  @MainActor func testIdleNavigationUsesTheSelectedPhoneWithoutArmingCapture() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }

    model.connect()
    model.sendNavigation(usage: 0x0224)
    XCTAssertEqual(transport.writes, [.navigation(0x0224, true)])
    XCTAssertEqual(model.canTypeClipboard, false, "The matching release must finish before another idle action can start.")
    model.applicationWasInterrupted()
    XCTAssertEqual(transport.writes, [.navigation(0x0224, true), .navigation(0x0224, false)])
    XCTAssertFalse(model.isControlling)
    XCTAssertEqual(model.phase, .connectedIdle)
  }

  @MainActor func testMirroringControlRequiresTheMatchedCredentialAndReleasesHeldInput() throws {
    let peer = try phone("Phone"), other = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.combinedInput = false
    let presentation = UUID()
    model.enterPanel(id: presentation, automaticallyConnect: false, refreshPairedDevices: false)
    let wrongOwner = KeyboardTrackpadCaptureOwner(presentationID: presentation, inputID: UUID(),
      surface: .pad, mirroredPeer: other)
    model.requestControl(owner: wrongOwner)
    model.sendNavigation(usage: 0x0224, owner: wrongOwner)
    model.sendRecentApps(owner: wrongOwner)
    XCTAssertFalse(model.isControlling)
    XCTAssertTrue(transport.writes.isEmpty)

    let owner = KeyboardTrackpadCaptureOwner(presentationID: presentation, inputID: UUID(),
      surface: .pad, mirroredPeer: peer)
    model.requestControl(owner: owner)
    XCTAssertTrue(model.isControlling(owner: owner))
    model.keyDown(usage: 4, modifiers: 2, owner: owner)
    model.pointerButtonDown(owner: owner)
    model.leavePanel(id: presentation)
    XCTAssertEqual(transport.writes, [.keyboard(2, [4]), .mouse(1, 0, 0, 0), .keyboard(0, []), .mouse(0, 0, 0, 0)])
    model.requestControl(owner: owner)
    model.sendRecentApps(owner: owner)
    XCTAssertEqual(transport.writes.count, 4)
    XCTAssertEqual(model.phase, .connectedIdle)
  }

  @MainActor func testViewerFocusLossCancelsNavigationBeforeItsQueuedPress() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    let presentation = UUID()
    model.enterPanel(id: presentation, automaticallyConnect: false, refreshPairedDevices: false)
    let owner = KeyboardTrackpadCaptureOwner(presentationID: presentation, inputID: UUID(),
      surface: .pad, mirroredPeer: peer)
    transport.completeWrites = false
    model.requestControl(owner: owner)
    model.pointerButtonDown(owner: owner)
    model.sendNavigation(usage: 0x0224, owner: owner)
    model.surfaceLost(owner: owner)
    transport.finishWrite()
    transport.finishWrite()
    transport.finishWrite()
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .keyboard(0, []), .mouse(0, 0, 0, 0)])
    XCTAssertTrue(model.canSendShortcut)
  }

  @MainActor func testViewerTeardownReleasesAKeyWithAnUnsentKeyUp() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    let presentation = UUID()
    model.enterPanel(id: presentation, automaticallyConnect: false, refreshPairedDevices: false)
    let owner = KeyboardTrackpadCaptureOwner(presentationID: presentation, inputID: UUID(),
      surface: .pad, mirroredPeer: peer)
    transport.completeWrites = false
    model.requestControl(owner: owner)
    model.keyDown(usage: 4, modifiers: 0, owner: owner)
    model.keyUp(usage: 4, modifiers: 0, owner: owner)
    model.leavePanel(id: presentation)
    transport.finishWrite()
    XCTAssertEqual(transport.writes, [.keyboard(0, [4]), .keyboard(0, [])])
  }

  @MainActor func testViewerClickRearmsControlWithoutSendingAClickAndKeepsMacShortcutsLocal() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    let frame = NSRect(x: 0, y: 0, width: 260, height: 400)
    let pad = MousePadNSView(frame: frame)
    pad.mirroredPeer = peer
    pad.model = model
    model.enterPanel(id: pad.presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    let window = KeyboardTrackpadTestWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = pad
    defer { window.contentView = nil }
    func mouse(_ type: NSEvent.EventType, at point: NSPoint = NSPoint(x: 130, y: 200)) throws -> NSEvent {
      try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
    }
    let down = try mouse(.leftMouseDown)
    let up = try mouse(.leftMouseUp)
    XCTAssertFalse(pad.acceptsFirstMouse(for: down))
    pad.mouseDown(with: try mouse(.leftMouseDown, at: NSPoint(x: -10, y: 200)))
    XCTAssertFalse(model.isControlling)

    pad.mouseDown(with: down)
    pad.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: 160, y: 200)))
    pad.mouseUp(with: up)
    XCTAssertTrue(window.firstResponder === pad)
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))
    XCTAssertTrue(transport.writes.isEmpty)

    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    XCTAssertFalse(model.isControlling)
    XCTAssertEqual(transport.writes, [.keyboard(0, []), .mouse(0, 0, 0, 0)])
    transport.writes.removeAll()

    pad.mouseMoved(with: try mouse(.mouseMoved))
    pad.mouseDown(with: down)
    pad.mouseUp(with: up)
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))
    XCTAssertTrue(transport.writes.isEmpty, "The click that restores control must stay local.")
    pad.mouseDown(with: down)
    pad.mouseUp(with: up)
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .mouse(0, 0, 0, 0)])
    transport.writes.removeAll()

    let close = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "w", charactersIgnoringModifiers: "w",
      isARepeat: false, keyCode: 13))
    XCTAssertFalse(pad.performKeyEquivalent(with: close))
    XCTAssertTrue(transport.writes.isEmpty)

    let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
      isARepeat: false, keyCode: 53))
    pad.keyDown(with: escape)
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))
    XCTAssertEqual(transport.writes, [.keyboard(0, [0x29])])
    transport.writes.removeAll()

    let pauseEscape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
      isARepeat: false, keyCode: 53))
    pad.keyDown(with: pauseEscape)
    XCTAssertFalse(model.isControlling)
    XCTAssertEqual(transport.writes, [.keyboard(0, []), .mouse(0, 0, 0, 0)])

    transport.writes.removeAll()
    pad.mouseDown(with: down)
    pad.mouseUp(with: up)
    pad.mouseDown(with: down)
    pad.isHidden = true
    XCTAssertFalse(model.isControlling)
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .keyboard(0, []), .mouse(0, 0, 0, 0)])
  }

  @MainActor func testViewerSendsRelativeMotionAndKeepsControlOnMouseExit() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.pointerSpeed = .fast
    let frame = NSRect(x: 0, y: 0, width: 260, height: 400)
    let pad = MousePadNSView(frame: frame)
    pad.mirroredPeer = peer
    pad.model = model
    model.enterPanel(id: pad.presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    let window = KeyboardTrackpadTestWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = pad
    defer { window.contentView = nil }
    func move(deltaX x: Int64, deltaY y: Int64) throws -> NSEvent {
      let event = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: 100, y: 200),
        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 0, pressure: 0))
      let cgEvent = try XCTUnwrap(event.cgEvent)
      cgEvent.setIntegerValueField(.mouseEventDeltaX, value: x)
      cgEvent.setIntegerValueField(.mouseEventDeltaY, value: y)
      return try XCTUnwrap(NSEvent(cgEvent: cgEvent))
    }
    pad.armMirroringControl()
    pad.mouseMoved(with: try move(deltaX: 8, deltaY: -4))
    XCTAssertEqual(transport.writes, [.mouse(0, 13, -6, 0)])
    transport.writes.removeAll()

    let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 100, y: 200),
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      eventNumber: 0, clickCount: 1, pressure: 1))
    let outsideUp = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10, y: 200),
      modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil,
      eventNumber: 1, clickCount: 1, pressure: 0))
    pad.mouseDown(with: down)
    pad.mouseUp(with: outsideUp)
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .mouse(0, 0, 0, 0)])

    pad.mouseExited(with: try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseExited, location: NSPoint(x: -10, y: 200),
      modifierFlags: [], timestamp: 2, windowNumber: window.windowNumber, context: nil,
      eventNumber: 2, trackingNumber: 0, userData: nil)))
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))
  }

  @MainActor func testViewerAutomaticControlStaysActiveWhileFocusedAndAcrossNavigation() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport, lifecycleCenter: NotificationCenter())
    defer { model.shutdown() }
    model.connect()
    let frame = NSRect(x: 0, y: 0, width: 260, height: 400)
    let pad = MousePadNSView(frame: frame)
    pad.mirroredPeer = peer
    pad.automaticControl = true
    pad.model = model
    model.enterPanel(id: pad.presentationID, automaticallyConnect: true, refreshPairedDevices: false)
    let window = KeyboardTrackpadTestWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = pad
    defer { window.contentView = nil }

    pad.refreshAutomaticControl()
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))

    let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 130, y: 200),
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      eventNumber: 0, clickCount: 1, pressure: 1))
    let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: 130, y: 200),
      modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil,
      eventNumber: 1, clickCount: 1, pressure: 0))
    pad.mouseDown(with: down)
    pad.mouseUp(with: up)
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .mouse(0, 0, 0, 0)])
    transport.writes.removeAll()

    // Navigation temporarily releases capture and automatically re-arms once complete.
    model.sendNavigation(usage: 0x0224, owner: pad.captureOwner)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))

    // ⌘⇧Esc pauses control until explicitly resumed.
    pad.pauseControl()
    XCTAssertTrue(pad.controlPausedByUser)
    XCTAssertFalse(model.isControlling)
    pad.refreshAutomaticControl()
    XCTAssertFalse(model.isControlling)
    pad.resumeControl()
    XCTAssertFalse(pad.controlPausedByUser)
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))

    // Window focus loss stops control until focus returns.
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    XCTAssertFalse(model.isControlling)
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))

    // Unfocused click activates the window without forwarding a click to the phone.
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    transport.writes.removeAll()
    window.keyOverride = false
    pad.mouseDown(with: down)
    XCTAssertTrue(transport.writes.isEmpty)
    pad.mouseUp(with: up)
    XCTAssertTrue(transport.writes.isEmpty)
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))

    // Popover/sheet interruption pauses control and closing/ending re-arms it.
    model.applicationWasInterrupted()
    XCTAssertTrue(model.inputInterrupted)
    XCTAssertFalse(model.isControlling)
    NotificationCenter.default.post(name: NSPopover.didCloseNotification, object: nil)
    XCTAssertFalse(model.inputInterrupted)
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))

    model.applicationWasInterrupted()
    XCTAssertFalse(model.isControlling)
    NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: nil)
    XCTAssertFalse(model.inputInterrupted)
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))

    // Mid-session HID disconnect to .failed waits for explicit Resume instead of auto-reconnecting.
    let connectCountBeforeFailure = transport.connectedAddresses.count
    transport.stateChanged?(.changed(generation: 1, ready: false, suspended: false, reportProtocol: true, message: "Dropped"))
    XCTAssertEqual(model.phase, .failed)
    pad.refreshAutomaticControl()
    XCTAssertEqual(transport.connectedAddresses.count, connectCountBeforeFailure)
    pad.resumeControl()
    XCTAssertEqual(transport.connectedAddresses.count, connectCountBeforeFailure + 1)
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))
  }

  @MainActor func testViewerIsolatesMacCommandModifierWithoutLeakingControlToAndroid() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport, lifecycleCenter: NotificationCenter())
    defer { model.shutdown() }
    model.connect()
    let frame = NSRect(x: 0, y: 0, width: 260, height: 400)
    let pad = MousePadNSView(frame: frame)
    pad.mirroredPeer = peer
    pad.model = model
    model.enterPanel(id: pad.presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    let window = KeyboardTrackpadTestWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = pad
    defer { window.contentView = nil }

    pad.armMirroringControl()
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))

    let cmdFlags = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .command,
      timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
      isARepeat: false, keyCode: 55))
    pad.flagsChanged(with: cmdFlags)
    let cmdWDown = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
      timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "w", charactersIgnoringModifiers: "w",
      isARepeat: false, keyCode: 13))
    XCTAssertFalse(pad.performKeyEquivalent(with: cmdWDown))
    let cmdWUp = try XCTUnwrap(NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: .command,
      timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "w", charactersIgnoringModifiers: "w",
      isARepeat: false, keyCode: 13))
    pad.keyUp(with: cmdWUp)
    XCTAssertTrue(transport.writes.isEmpty)

    let ctrlFlags = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .control,
      timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
      isARepeat: false, keyCode: 59))
    pad.flagsChanged(with: ctrlFlags)
    XCTAssertEqual(transport.writes, [.keyboard(1, [])])
  }

  @MainActor func testResumeActiveControlForNavigationAndShortcuts() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport, lifecycleCenter: NotificationCenter())
    defer { model.shutdown() }
    model.connect()
    let owner = KeyboardTrackpadCaptureOwner(presentationID: UUID(), inputID: UUID(), surface: .pad)
    model.enterPanel(id: owner.presentationID, automaticallyConnect: false, refreshPairedDevices: false)

    // From idle, resumeActiveControl leaves the model idle.
    model.sendNavigation(usage: 0x0224, resumeActiveControl: true)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertFalse(model.isControlling)

    // From active control, Back, Recents, and Tap resume the same active owner.
    model.requestControl(owner: owner)
    XCTAssertTrue(model.isControlling(owner: owner))
    model.sendNavigation(usage: 0x0224, resumeActiveControl: true)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertTrue(model.isControlling(owner: owner))

    model.sendRecentApps(resumeActiveControl: true)
    try await Task.sleep(for: .milliseconds(160))
    XCTAssertTrue(model.isControlling(owner: owner))

    model.sendTap(usage: 0x28, resumeActiveControl: true)
    try await Task.sleep(for: .milliseconds(140))
    XCTAssertTrue(model.isControlling(owner: owner))

    // Interruption or focus loss during the action suppresses resume.
    model.sendNavigation(usage: 0x0223, resumeActiveControl: true)
    model.applicationWasInterrupted()
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertFalse(model.isControlling)
    XCTAssertEqual(model.phase, .connectedIdle)

    model.clearInputInterruption()
    model.requestControl(owner: owner)
    model.sendNavigation(usage: 0x0223, resumeActiveControl: true)
    model.stopControl(owner: owner)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertFalse(model.isControlling)
  }

  @MainActor func testHardwareMouseButtonsTriggerNavigationAndResumeActiveControl() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport, lifecycleCenter: NotificationCenter())
    defer { model.shutdown() }
    model.connect()
    let frame = NSRect(x: 0, y: 0, width: 260, height: 400)
    let pad = MousePadNSView(frame: frame)
    pad.model = model
    model.enterPanel(id: pad.presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    let window = KeyboardTrackpadTestWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = pad
    defer { window.contentView = nil }

    func otherMouseDown(button: Int64) throws -> NSEvent {
      let event = try XCTUnwrap(NSEvent.mouseEvent(with: .otherMouseDown, location: NSPoint(x: 130, y: 200),
        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1))
      let cgEvent = try XCTUnwrap(event.cgEvent)
      cgEvent.setIntegerValueField(.mouseEventButtonNumber, value: button)
      return try XCTUnwrap(NSEvent(cgEvent: cgEvent))
    }

    model.requestControl(owner: pad.captureOwner)
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))

    pad.otherMouseDown(with: try otherMouseDown(button: 3))
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(Array(transport.writes.suffix(2)), [.navigation(0x0224, true), .navigation(0x0224, false)])
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))

    transport.writes.removeAll()
    pad.otherMouseDown(with: try otherMouseDown(button: 2))
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(Array(transport.writes.suffix(2)), [.navigation(0x0223, true), .navigation(0x0223, false)])
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))

    transport.writes.removeAll()
    pad.otherMouseDown(with: try otherMouseDown(button: 4))
    try await Task.sleep(for: .milliseconds(160))
    XCTAssertEqual(Array(transport.writes.suffix(5)),
      [.keyboard(0, []), .keyboard(8, []), .keyboard(8, [0x2B]), .keyboard(8, []), .keyboard(0, [])])
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))
  }

  @MainActor func testViewerHorizontalSwipeDragsWhileDiagonalScrollUsesViewerWheelRatio() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.pointerSpeed = .standard
    model.scrollSpeed = .standard
    model.connect()
    let owner = KeyboardTrackpadCaptureOwner(presentationID: UUID(), inputID: UUID(),
      surface: .pad, mirroredPeer: peer)
    model.enterPanel(id: owner.presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    model.requestControl(owner: owner)

    // Diagonal vertical scrolling (|x| <= 1.15 * |y|) stays a wheel scroll using viewer's calibrated 22 pt/tick at Standard.
    model.scrollGesture(deltaX: 24, deltaY: 22, phase: .began, precise: true, momentum: false, owner: owner)
    model.scrollGesture(deltaX: 0, deltaY: 0, phase: .ended, precise: true, momentum: false, owner: owner)
    XCTAssertEqual(transport.writes, [.mouse(0, 0, 0, 1)])
    transport.writes.removeAll()

    // Clear 2-finger horizontal flick (|x| > 1.15 * |y|) performs a scaled primary-button drag (2.8x) + crisp fling before release.
    model.scrollGesture(deltaX: 20, deltaY: 4, phase: .began, precise: true, momentum: false, owner: owner)
    model.scrollGesture(deltaX: 0, deltaY: 0, phase: .ended, precise: true, momentum: false, owner: owner)
    // 20 * 2.8 = 56, plus fling (20 * 2.8 * 1.1 = 61.6) -> 117.
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .mouse(1, 117, 0, 0), .mouse(0, 0, 0, 0)])
    transport.writes.removeAll()

    // A slow horizontal drag that settles before lifting releases cleanly without adding a fling impulse.
    model.scrollGesture(deltaX: 10, deltaY: 0, phase: .began, precise: true, momentum: false, owner: owner)
    model.scrollGesture(deltaX: 2, deltaY: 0, phase: .changed, precise: true, momentum: false, owner: owner)
    model.scrollGesture(deltaX: 1, deltaY: 0, phase: .changed, precise: true, momentum: false, owner: owner)
    model.scrollGesture(deltaX: 0, deltaY: 0, phase: .ended, precise: true, momentum: false, owner: owner)
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .mouse(1, 36, 0, 0), .mouse(0, 0, 0, 0)])
  }

  @MainActor func testViewerPreciseScrollPacesAtOneTickStopsSubtleMomentumAndClearsOppositeRemainder() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.scrollSpeed = .standard
    model.connect()
    let owner = KeyboardTrackpadCaptureOwner(presentationID: UUID(), inputID: UUID(),
      surface: .pad, mirroredPeer: peer)
    model.enterPanel(id: owner.presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    model.requestControl(owner: owner)

    // A large precise scroll burst in the viewer paces at +/-1 tick per report (~25 ticks/s ceiling).
    model.scrollGesture(deltaX: 0, deltaY: 64, phase: .began, precise: true, momentum: false, owner: owner)
    XCTAssertEqual(transport.writes, [.mouse(0, 0, 0, 1)])
    transport.writes.removeAll()

    // Reversing scroll direction immediately drops any leftover positive remainder instead of fighting the reversal.
    model.scrollGesture(deltaX: 0, deltaY: -48, phase: .changed, precise: true, momentum: false, owner: owner)
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(transport.writes, [.mouse(0, 0, 0, -1)])
    transport.writes.removeAll()

    // Ending scroll stops subtle momentum (< 4 pt) cleanly instead of creeping lists after fingers lift.
    model.scrollGesture(deltaX: 0, deltaY: 0, phase: .ended, precise: true, momentum: false, owner: owner)
    model.scrollGesture(deltaX: 0, deltaY: -3.5, phase: [], precise: true, momentum: true,
      momentumPhase: .changed, owner: owner)
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertTrue(transport.writes.isEmpty)
  }

  func testViewerPointerScaleUsesBalancedAccelerationWithoutOverScaling() {
    XCTAssertEqual(MacKeyboardTrackpadModel.viewerPointerScale(dragging: false), 0.85, accuracy: 0.001)
    XCTAssertEqual(MacKeyboardTrackpadModel.viewerPointerScale(dragging: true), 1.15, accuracy: 0.001)
    XCTAssertEqual(MacKeyboardTrackpadModel.viewerHorizontalSwipeScale, 2.8, accuracy: 0.001)
  }

  @MainActor func testStandaloneControlRetainsQueuedVerticalWheelOnScrollEnd() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.scrollSpeed = .standard
    model.connect()
    let owner = KeyboardTrackpadCaptureOwner(presentationID: UUID(), inputID: UUID(), surface: .pad)
    model.enterPanel(id: owner.presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    model.requestControl(owner: owner)
    transport.writes.removeAll()

    // First report fires immediately; second queues within the 60 Hz motion interval right before .ended.
    model.scrollGesture(deltaX: 0, deltaY: 12, phase: .began, precise: true, momentum: false, owner: owner)
    model.scrollGesture(deltaX: 0, deltaY: 12, phase: .changed, precise: true, momentum: false, owner: owner)
    model.scrollGesture(deltaX: 0, deltaY: 0, phase: .ended, precise: true, momentum: false, owner: owner)
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertEqual(transport.writes.filter { if case .mouse(_, 0, 0, let w) = $0 { return w > 0 }; return false }.count, 2)
  }

  @MainActor func testViewerControlOnlyStaysArmedWhileFocusRemains() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    transport.deferConnect = true
    let model = readyModel(peer: peer, transport: transport, lifecycleCenter: NotificationCenter())
    defer { model.shutdown() }
    let frame = NSRect(x: 0, y: 0, width: 260, height: 400)
    let pad = MousePadNSView(frame: frame)
    pad.mirroredPeer = peer
    pad.model = model
    model.enterPanel(id: pad.presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    let window = KeyboardTrackpadTestWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = pad
    defer { window.contentView = nil }

    pad.armMirroringControl()
    XCTAssertTrue(model.isPending(owner: pad.captureOwner))
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    XCTAssertFalse(model.isPending(owner: pad.captureOwner))
    transport.finishConnect()
    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertFalse(model.isControlling)

    model.disconnect()
    pad.armMirroringControl()
    XCTAssertTrue(model.isPending(owner: pad.captureOwner))
    transport.finishConnect()
    XCTAssertTrue(model.isControlling(owner: pad.captureOwner))

    model.applicationWasInterrupted()
    XCTAssertFalse(model.isControlling)
  }

  @MainActor func testViewerFastMotionSplitsWithoutTruncationBeforeClick() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport, lifecycleCenter: NotificationCenter())
    defer { model.shutdown() }
    model.pointerSpeed = .standard
    model.connect()
    let owner = KeyboardTrackpadCaptureOwner(presentationID: UUID(), inputID: UUID(),
      surface: .pad, mirroredPeer: peer)
    model.enterPanel(id: owner.presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    model.requestControl(owner: owner)
    transport.completeWrites = false

    model.pointerMoved(deltaX: 8, deltaY: 0, owner: owner)
    model.pointerMoved(deltaX: 400, deltaY: 0, owner: owner)
    model.pointerButtonDown(owner: owner)
    model.pointerButtonUp(owner: owner)

    // Viewer scaling (0.85x) turns 8 -> 6 and 400 -> 340 (drained as 127 + 127 + 86 without waiting for the motion timer).
    transport.finishWrite()
    XCTAssertEqual(transport.writes, [.mouse(0, 6, 0, 0), .mouse(0, 127, 0, 0)])
    transport.finishWrite()
    XCTAssertEqual(transport.writes, [.mouse(0, 6, 0, 0), .mouse(0, 127, 0, 0), .mouse(0, 127, 0, 0)])
    transport.finishWrite()
    XCTAssertEqual(transport.writes, [.mouse(0, 6, 0, 0), .mouse(0, 127, 0, 0), .mouse(0, 127, 0, 0), .mouse(0, 86, 0, 0)])
    transport.finishWrite()
    transport.finishWrite()
    XCTAssertEqual(Array(transport.writes.suffix(2)), [.mouse(1, 0, 0, 0), .mouse(0, 0, 0, 0)])
    XCTAssertTrue(model.isControlling(owner: owner))
  }

  @MainActor func testViewerOneFingerDragContinuesBeyondPadBounds() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport, lifecycleCenter: NotificationCenter())
    defer { model.shutdown() }
    model.pointerSpeed = .standard
    model.connect()
    let frame = NSRect(x: 0, y: 0, width: 260, height: 400)
    let pad = MousePadNSView(frame: frame)
    pad.mirroredPeer = peer
    pad.model = model
    model.enterPanel(id: pad.presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    let window = KeyboardTrackpadTestWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = pad
    defer { window.contentView = nil }
    pad.armMirroringControl()

    func dragEvent(at point: NSPoint, dx: Int64, dy: Int64) throws -> NSEvent {
      let base = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDragged, location: point, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      let cg = try XCTUnwrap(base.cgEvent)
      cg.setIntegerValueField(.mouseEventDeltaX, value: dx)
      cg.setIntegerValueField(.mouseEventDeltaY, value: dy)
      return try XCTUnwrap(NSEvent(cgEvent: cg))
    }

    pad.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 130, y: 200),
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    // Drag outside the view bounds (-40, 200) while window remains key; drag uses 1.15x scale -> 20 -> 23.
    pad.mouseDragged(with: try dragEvent(at: NSPoint(x: -40, y: 200), dx: 20, dy: 0))
    pad.mouseUp(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -40, y: 200),
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .mouse(1, 23, 0, 0), .mouse(0, 0, 0, 0)])
  }

  @MainActor func testNavigationCancellationWaitsForPressThenSendsOneRelease() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    transport.completeWrites = false
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()

    model.sendNavigation(usage: 0x0224)
    model.applicationWasInterrupted()
    XCTAssertEqual(transport.writes, [.navigation(0x0224, true)])
    transport.finishWrite()
    XCTAssertEqual(transport.writes, [.navigation(0x0224, true), .navigation(0x0224, false)])
    XCTAssertFalse(model.canTypeClipboard)
    transport.finishWrite()
    XCTAssertTrue(model.canTypeClipboard)
  }

  @MainActor func testDeviceWideDisconnectClosesOnlyTheSelectedPhoneHID() throws {
    let phoneA = try phone("Phone A")
    let phoneB = try phone("Phone B")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(phoneA)]
    let model = readyModel(peer: phoneA, transport: transport)
    defer { model.shutdown() }

    model.deviceWasDisconnected(phoneB)
    XCTAssertEqual(transport.disconnectCount, 0)
    model.deviceWasDisconnected(phoneA)
    XCTAssertEqual(transport.disconnectCount, 1)
    XCTAssertEqual(model.phase, .disconnected)
  }

  @MainActor func testQueueOverflowReleasesInputAndFailedWriteDoesNotRetry() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    transport.completeWrites = false
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }

    model.connect()
    model.requestControl(on: .keyboard)
    model.keyDown(usage: 0x04, modifiers: 0)
    for _ in 0..<70 {
      model.keyUp(usage: 0x04, modifiers: 0)
      model.keyDown(usage: 0x04, modifiers: 0)
    }
    XCTAssertFalse(model.isControlling)
    XCTAssertEqual(model.phase, .connectedIdle)
    transport.finishWrite()
    XCTAssertEqual(transport.pendingWrites.count, 1, "Overflow should send one neutral keyboard report after the in-flight write.")

    transport.finishWrite(.failure("simulated write failure"))
    XCTAssertEqual(model.phase, .failed)
    XCTAssertEqual(transport.connectedAddresses.count, 1, "A failed write must not retry or replay input.")
  }

  @MainActor func testClipboardPrevalidationAndCancellationBetweenReports() throws {
    XCTAssertEqual(MacKeyboardTrackpadModel.clipboardKeyStrokes(""), .failure(.empty))
    XCTAssertEqual(MacKeyboardTrackpadModel.clipboardKeyStrokes(String(repeating: "a", count: 1_025)), .failure(.tooLong))
    XCTAssertEqual(MacKeyboardTrackpadModel.clipboardKeyStrokes("a\r\nb"), .success([
      KeyboardTrackpadKeyStroke(usage: 0x04, modifiers: 0),
      KeyboardTrackpadKeyStroke(usage: 0x28, modifiers: 0),
      KeyboardTrackpadKeyStroke(usage: 0x05, modifiers: 0)
    ]))
    for text in ["é", "\u{0000}", "\u{000B}", "\u{007F}"] {
      guard case .failure(.unsupported) = MacKeyboardTrackpadModel.clipboardKeyStrokes(text) else {
        return XCTFail("Expected unsupported content to be rejected before any report.")
      }
    }
    XCTAssertEqual(MacKeyboardTrackpadModel.clipboardKeyStrokes(String(repeating: "a", count: 1_024)).getOrNil()?.count, 1_024)
    XCTAssertEqual(MacKeyboardTrackpadModel.clipboardKeyStrokes(String(repeating: "\r\n", count: 1_024)).getOrNil()?.count, 1_024)
    XCTAssertEqual(MacKeyboardTrackpadModel.clipboardKeyStrokes(String(repeating: "a", count: 1_000_000)), .failure(.tooLong))

    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.typeClipboardSnapshot("a")
    XCTAssertEqual(transport.writes, [.keyboard(0, [0x04])])
    model.stopTyping()
    XCTAssertEqual(transport.writes, [.keyboard(0, [0x04]), .keyboard(0, [])])
    XCTAssertFalse(model.isTypingClipboard)
    XCTAssertEqual(model.phase, .connectedIdle)
  }

  @MainActor func testPairingRefreshPreservesLiveCaptureAndRetiresMissingPairing() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.refreshPairedDevices()
    XCTAssertEqual(model.phase, .connectedIdle)
    model.requestControl(on: .keyboard)
    model.refreshPairedDevices()
    XCTAssertTrue(model.isControlling)
    transport.devices = []
    model.refreshPairedDevices()
    XCTAssertEqual(model.phase, .setupNeeded)
    XCTAssertEqual(transport.disconnectCount, 1)
  }

  @MainActor func testFractionalMotionDoesNotBlockMouseRelease() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.requestControl(on: .pad)
    model.pointerButtonDown()
    model.pointerMoved(deltaX: 0.25, deltaY: 0)
    model.pointerButtonUp()
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .mouse(0, 0, 0, 0)])
  }

  @MainActor func testDragRemainderPrecedesMouseRelease() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    transport.completeWrites = false
    let model = readyModel(peer: peer, transport: transport, lifecycleCenter: NotificationCenter())
    defer { model.shutdown() }
    model.connect()
    model.requestControl(on: .pad)
    model.pointerButtonDown()
    model.pointerMoved(deltaX: 300, deltaY: 0)
    model.pointerButtonUp()
    for _ in 0..<8 {
      transport.finishWrite()
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .mouse(1, 127, 0, 0),
      .mouse(1, 127, 0, 0), .mouse(1, 46, 0, 0), .mouse(0, 0, 0, 0)])
  }

  @MainActor func testLifecycleCenterIsIsolatedAndStillReleasesInterruptedInput() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let center = NotificationCenter()
    let model = readyModel(peer: peer, transport: transport, lifecycleCenter: center)
    defer { model.shutdown() }
    model.connect()
    model.requestControl(on: .pad)
    model.pointerButtonDown()
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
    XCTAssertTrue(model.isControlling)
    center.post(name: NSApplication.didResignActiveNotification, object: nil)
    XCTAssertFalse(model.isControlling)
    XCTAssertEqual(transport.writes.last, .mouse(0, 0, 0, 0))
  }

  @MainActor func testOldTransportEventsCannotReviveOrChangeANewConnection() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    let old = try XCTUnwrap(transport.connectedGenerations.last)
    model.disconnect()
    transport.stateChanged?(.changed(generation: old, ready: true, suspended: false, reportProtocol: false, message: nil))
    XCTAssertEqual(model.phase, .disconnected)
    model.connect()
    transport.stateChanged?(.changed(generation: old, ready: false, suspended: false, reportProtocol: false, message: "old failure"))
    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertTrue(model.reportProtocol)
  }

  @MainActor func testSuspendCancelsCaptureWithoutSendingAndResumeDoesNotRearm() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.requestControl(on: .keyboard)
    transport.completeWrites = false
    model.keyDown(usage: 4, modifiers: 0)
    let generation = try XCTUnwrap(transport.connectedGenerations.last)
    transport.stateChanged?(.changed(generation: generation, ready: true, suspended: true, reportProtocol: true, message: nil))
    XCTAssertEqual(model.phase, .suspended)
    transport.finishWrite(.failure("suspended"))
    XCTAssertEqual(model.phase, .suspended)
    XCTAssertEqual(transport.writes, [.keyboard(0, [4])])
    transport.stateChanged?(.changed(generation: generation, ready: true, suspended: false, reportProtocol: true, message: nil))
    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertFalse(model.isControlling)
  }

  @MainActor func testExplicitLinkAllowsDifferentSystemName() throws {
    let peer = try phone("My phone")
    let transport = FakeKeyboardTrackpadTransport()
    let candidate = PairedBluetoothDevice(address: "AA:BB:CC:DD:EE:FF", name: "Galaxy A34")
    transport.devices = [candidate]
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: testDefaults())
    defer { model.shutdown() }
    model.updateTargets([peer], connectedPeerIDs: [peer.deviceId], peerContextID: nil)
    model.refreshPairedDevices()
    XCTAssertTrue(model.matchingPairedDevices.isEmpty)
    XCTAssertNil(model.targetAddress)
    XCTAssertTrue(model.link(candidate))
    XCTAssertEqual(model.targetAddress, candidate.address)
    transport.connectResult = .failure("old failure")
    model.connect()
    XCTAssertEqual(model.failureMessage, "old failure")
    XCTAssertTrue(model.link(candidate))
    XCTAssertNil(model.failureMessage)
    model.relinkBluetoothDevice()
    XCTAssertFalse(model.canConnect)
    let attempts = transport.connectedAddresses.count
    model.connect()
    XCTAssertEqual(transport.connectedAddresses.count, attempts)
  }

  @MainActor func testRecentAppsUsesAniKeyChordInOrder() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.sendRecentApps()
    for _ in 0..<100 {
      if model.canTypeClipboard { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(transport.writes, [.keyboard(0, []), .keyboard(8, []),
      .keyboard(8, [0x2B]), .keyboard(8, []), .keyboard(0, [])])
    XCTAssertTrue(model.canTypeClipboard)
  }

  @MainActor func testSidewaysGestureReleasesAndDoesNotOverridePhysicalDrag() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.requestControl(on: .pad)
    model.scrollGesture(deltaX: 4, deltaY: 0, phase: .began, precise: true, momentum: false)
    XCTAssertTrue(transport.writes.isEmpty)
    model.scrollGesture(deltaX: 8, deltaY: 0, phase: .changed, precise: true, momentum: false)
    model.scrollGesture(deltaX: 0, deltaY: 0, phase: .ended, precise: true, momentum: false)
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .mouse(1, 12, 0, 0), .mouse(0, 0, 0, 0)])
    model.pointerButtonDown()
    let count = transport.writes.count
    model.scrollGesture(deltaX: 20, deltaY: 0, phase: .began, precise: true, momentum: false)
    model.cancelScrollGesture()
    XCTAssertEqual(transport.writes.count, count)
    model.pointerButtonUp()

    // Standalone pad keeps its original abs(scrollX) > abs(scrollY) horizontal drag threshold.
    transport.writes.removeAll()
    model.scrollGesture(deltaX: 12, deltaY: 8, phase: .began, precise: true, momentum: false)
    model.scrollGesture(deltaX: 0, deltaY: 0, phase: .ended, precise: true, momentum: false)
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .mouse(1, 12, 0, 0), .mouse(0, 0, 0, 0)])
  }

  @MainActor func testMomentumEndsDragAndAllowsPointerMovement() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.requestControl(on: .pad)
    model.scrollGesture(deltaX: 12, deltaY: 0, phase: .began, precise: true, momentum: false)
    XCTAssertTrue(model.isScrolling)
    model.scrollGesture(deltaX: 2, deltaY: 0, phase: [], precise: true, momentum: true)
    XCTAssertFalse(model.isScrolling)
    XCTAssertEqual(transport.writes.last, .mouse(0, 0, 0, 0))
    model.pointerMoved(deltaX: 4, deltaY: 0)
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertEqual(transport.writes.last, .mouse(0, 4, 0, 0))
  }

  @MainActor func testPadConsumesArmingMouseDownThroughMouseUp() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    let view = MousePadNSView()
    view.model = model
    let presentationID = UUID()
    view.presentationID = presentationID
    model.enterPanel(id: presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero,
      modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: .zero,
      modifierFlags: [], timestamp: 1, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
    view.mouseDown(with: down)
    view.mouseDragged(with: down)
    view.mouseUp(with: up)
    XCTAssertTrue(model.isControlling)
    XCTAssertTrue(transport.writes.isEmpty)
    view.mouseDown(with: down)
    view.mouseUp(with: up)
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .mouse(0, 0, 0, 0)])
  }

  @MainActor func testSurfaceSwitchKeepsNeutralReleaseAheadOfNewInput() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    transport.completeWrites = false
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.requestControl(on: .keyboard)
    model.keyDown(usage: 4, modifiers: 0)
    model.stopControlling()
    model.requestControl(on: .pad)
    model.pointerButtonDown()
    transport.finishWrite()
    XCTAssertEqual(transport.writes, [.keyboard(0, [4]), .keyboard(0, [])])
    transport.finishWrite()
    XCTAssertEqual(transport.writes.last, .mouse(1, 0, 0, 0))
  }

  @MainActor func testRecentAppsCancellationReleasesModifierWithoutSendingTab() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    transport.completeWrites = false
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.sendRecentApps()
    transport.finishWrite()
    for _ in 0..<100 {
      if transport.writes.count == 2 { break }
      try await Task.sleep(for: .milliseconds(1))
    }
    XCTAssertEqual(transport.writes, [.keyboard(0, []), .keyboard(8, [])])
    model.applicationWasInterrupted()
    transport.finishWrite()
    transport.finishWrite()
    XCTAssertEqual(transport.writes, [.keyboard(0, []), .keyboard(8, []), .keyboard(0, [])])
    XCTAssertTrue(model.canTypeClipboard)
  }

  @MainActor private func readyModel(
    peer: DeviceIdentity,
    transport: FakeKeyboardTrackpadTransport,
    lifecycleCenter: NotificationCenter = .default
  ) -> MacKeyboardTrackpadModel {
    let model = MacKeyboardTrackpadModel(transport: transport, preferences: testDefaults(), lifecycleCenter: lifecycleCenter)
    model.updateTargets([peer], connectedPeerIDs: [peer.deviceId], peerContextID: nil)
    model.refreshPairedDevices()
    XCTAssertTrue(model.link(paired(peer)))
    return model
  }

  @MainActor func testPresetReleasesHeldInputBeforeTapAndReturnsToIdle() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.requestControl(on: .keyboard)
    model.keyDown(usage: 4, modifiers: 2)
    XCTAssertTrue(model.canSendShortcut)
    transport.completeWrites = false
    model.sendTap(usage: 0x29)
    XCTAssertEqual(transport.writes, [.keyboard(2, [4]), .keyboard(0, [])])
    XCTAssertEqual(model.phase, .connectedIdle)
    transport.finishWrite()
    XCTAssertEqual(transport.writes.last, .keyboard(0, [0x29]))
    transport.finishWrite()
    try await Task.sleep(for: .milliseconds(70))
    XCTAssertEqual(transport.writes.last, .keyboard(0, []))
    transport.finishWrite()
    try await Task.sleep(for: .milliseconds(70))
    XCTAssertTrue(model.canSendShortcut)
    XCTAssertTrue(model.canTypeClipboard)
    XCTAssertEqual(transport.writes, [.keyboard(2, [4]), .keyboard(0, []), .keyboard(0, [0x29]), .keyboard(0, [])])
    transport.completeWrites = true
    model.requestControl(on: .pad)
    model.pointerButtonDown()
    XCTAssertTrue(model.canSendShortcut)
    model.sendNavigation(usage: 0x0223)
    XCTAssertEqual(Array(transport.writes.suffix(3)), [.mouse(1, 0, 0, 0), .mouse(0, 0, 0, 0), .navigation(0x0223, true)])
  }

  @MainActor func testNativeInputSurfacesReleaseHeldInputWhenFocusMoves() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    let keyboard = KeyboardInputNSView()
    keyboard.model = model
    let keyboardPresentationID = UUID()
    keyboard.presentationID = keyboardPresentationID
    model.enterPanel(id: keyboardPresentationID, automaticallyConnect: false, refreshPairedDevices: false)
    model.requestControl(owner: keyboard.captureOwner)
    model.keyDown(usage: 4, modifiers: 2, owner: keyboard.captureOwner)
    XCTAssertTrue(keyboard.resignFirstResponder())
    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertEqual(transport.writes.last, .keyboard(0, []))
    let pad = MousePadNSView()
    pad.model = model
    let padPresentationID = UUID()
    pad.presentationID = padPresentationID
    model.enterPanel(id: padPresentationID, automaticallyConnect: false, refreshPairedDevices: false)
    model.requestControl(owner: pad.captureOwner)
    model.pointerButtonDown(owner: pad.captureOwner)
    XCTAssertTrue(pad.resignFirstResponder())
    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertEqual(transport.writes.last, .mouse(0, 0, 0, 0))
  }

  @MainActor func testButtonAvailabilityPublishesJobCompletionAndHeldInputChanges() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    let started = expectation(description: "Shortcut availability changes when a job starts")
    withObservationTracking { _ = model.canSendShortcut; _ = model.canTypeClipboard } onChange: { started.fulfill() }
    model.sendTap(usage: 0x28)
    await fulfillment(of: [started], timeout: 1)
    XCTAssertFalse(model.canSendShortcut)
    let finished = expectation(description: "Shortcut availability changes when a job completes")
    withObservationTracking { _ = model.canSendShortcut; _ = model.canTypeClipboard } onChange: { finished.fulfill() }
    await fulfillment(of: [finished], timeout: 1)
    try await Task.sleep(for: .milliseconds(130))
    XCTAssertTrue(model.canSendShortcut)
    XCTAssertTrue(model.canTypeClipboard)

  }

  @MainActor func testEveryVirtualKeyAndNavigationActionRestoresAvailability() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    for usage: UInt8 in [0x2B, 0x29, 0x2A, 0x28] {
      XCTAssertTrue(model.canSendShortcut)
      transport.writes.removeAll()
      model.sendTap(usage: usage)
      try await Task.sleep(for: .milliseconds(140))
      XCTAssertEqual(transport.writes, [.keyboard(0, [usage]), .keyboard(0, [])])
      XCTAssertTrue(model.canSendShortcut)
      XCTAssertTrue(model.canTypeClipboard)
    }
    for usage: UInt16 in [0x0224, 0x0223] {
      transport.writes.removeAll()
      model.sendNavigation(usage: usage)
      try await Task.sleep(for: .milliseconds(80))
      XCTAssertEqual(transport.writes, [.navigation(usage, true), .navigation(usage, false)])
      XCTAssertTrue(model.canSendShortcut)
    }
    transport.writes.removeAll()
    model.sendRecentApps()
    try await Task.sleep(for: .milliseconds(170))
    XCTAssertEqual(transport.writes, [.keyboard(0, []), .keyboard(8, []), .keyboard(8, [0x2B]), .keyboard(8, []), .keyboard(0, [])])
    XCTAssertTrue(model.canSendShortcut)
    XCTAssertTrue(model.canTypeClipboard)
  }

  @MainActor func testClickDuringAutomaticConnectionArmsOnlyWhileSurfaceKeepsFocus() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    transport.deferConnect = true
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.enterPanel()
    XCTAssertEqual(model.phase, .connecting)
    model.requestControl(on: .keyboard)
    transport.finishConnect()
    XCTAssertTrue(model.isControlling)
    XCTAssertEqual(model.currentSurface, .keyboard)
    XCTAssertTrue(transport.writes.isEmpty)
    model.disconnect()
    model.connect()
    model.requestControl(on: .keyboard)
    model.surfaceLost(.keyboard)
    transport.finishConnect()
    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertFalse(model.isControlling)
  }

  @MainActor func testHostedKeyboardSurfaceReceivesClickFocusAndNativeKeyEvents() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    model.combinedInput = false
    defer { model.shutdown() }
    let host = NSHostingView(rootView: MacKeyboardTrackpadView(model: model).frame(width: 700, height: 760))
    let window = KeyboardTrackpadTestWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    try await Task.sleep(for: .milliseconds(80))
    host.layoutSubtreeIfNeeded()
    func keyboardViews(_ view: NSView) -> [KeyboardInputNSView] {
      (view as? KeyboardInputNSView).map { [$0] } ?? view.subviews.flatMap(keyboardViews)
    }
    let candidates = keyboardViews(host)
    XCTAssertFalse(candidates.isEmpty)
    let geometry = candidates.map { view in
      let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: host.superview)
      return "frame=\(view.frame) bounds=\(view.bounds) hidden=\(view.isHiddenOrHasHiddenAncestor) host=\(host.frame) point=\(point) hit=\(String(describing: host.hitTest(point)))"
    }.joined(separator: "; ")
    let keyboard = try XCTUnwrap(candidates.first { view in
      let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
      return view.bounds.width > 100 && view.bounds.height > 20 && host.hitTest(view.convert(center, to: host.superview)) === view
    }, "The visible keyboard surface must receive hit tests through SwiftUI: " + geometry)
    let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    keyboard.mouseDown(with: click)
    XCTAssertTrue(window.firstResponder === keyboard)
    XCTAssertTrue(model.isControlling)
    try await Task.sleep(for: .milliseconds(80))
    host.layoutSubtreeIfNeeded()
    XCTAssertTrue(window.firstResponder === keyboard, "SwiftUI state updates must preserve native keyboard focus")
    XCTAssertTrue(model.isControlling)
    transport.completeWrites = false
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
      NSApplication.shared.sendEvent(event)
      try await Task.sleep(for: .milliseconds(80))
      host.layoutSubtreeIfNeeded()
      XCTAssertTrue(window.firstResponder === keyboard, "UI changes during a key press must preserve the capturing responder")
      XCTAssertTrue(model.isControlling)
      transport.finishWrite()
      try await Task.sleep(for: .milliseconds(30))
    }
    XCTAssertTrue(model.canSendShortcut)
    XCTAssertEqual(transport.writes, [.keyboard(0, [4]), .keyboard(0, [])])
    transport.completeWrites = true
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "b", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11))
      if type == .keyDown { keyboard.keyDown(with: event) }
      else { keyboard.keyUp(with: event) }
    }
    XCTAssertEqual(Array(transport.writes.suffix(2)), [.keyboard(0, [5]), .keyboard(0, [])])
    let count = transport.writes.count
    model.surfaceLost(owner: keyboard.captureOwner)
    let releasedCount = transport.writes.count
    XCTAssertGreaterThanOrEqual(releasedCount, count)
    let offline = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
    keyboard.keyDown(with: offline)
    XCTAssertEqual(transport.writes.count, releasedCount)
    window.contentView = nil
  }

  @MainActor func testResponsiveLayoutKeepsCapturingResponderAcrossWidths() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    model.combinedInput = false
    defer { model.shutdown() }
    let host = NSHostingView(rootView: ScrollView { MacKeyboardTrackpadView(model: model).padding(24) })
    let window = KeyboardTrackpadTestWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await Task.sleep(for: .milliseconds(80))
    host.layoutSubtreeIfNeeded()
    func keyboards(_ view: NSView) -> [KeyboardInputNSView] {
      (view as? KeyboardInputNSView).map { [$0] } ?? view.subviews.flatMap(keyboards)
    }
    let keyboard = try XCTUnwrap(keyboards(host).first { !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 100 })
    window.makeFirstResponder(keyboard)
    model.requestControl(on: .keyboard)
    for width in [480.0, 800.0] {
      window.setContentSize(NSSize(width: width, height: 800))
      try await Task.sleep(for: .milliseconds(80))
      host.layoutSubtreeIfNeeded()
      XCTAssertTrue(window.firstResponder === keyboard, "Changing columns must retain the input responder")
      XCTAssertTrue(model.isControlling)
      XCTAssertEqual(keyboards(host).count, 1, "Only one keyboard surface may own event capture")
    }
  }

  @MainActor func testCombinedLayoutHidesKeyboardAndRestoresItWhenDisabled() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    let host = NSHostingView(rootView: MacKeyboardTrackpadView(model: model).frame(width: 700, height: 760))
    let window = KeyboardTrackpadTestWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 760),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    func keyboards(_ view: NSView) -> [KeyboardInputNSView] {
      (view as? KeyboardInputNSView).map { [$0] } ?? view.subviews.flatMap(keyboards)
    }
    try await Task.sleep(for: .milliseconds(80))
    host.layoutSubtreeIfNeeded()
    XCTAssertTrue(model.combinedInput)
    XCTAssertTrue(keyboards(host).isEmpty)
    model.combinedInput = false
    try await Task.sleep(for: .milliseconds(80))
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(keyboards(host).count, 1)
  }

  @MainActor func testFailedWriteAfterCaptureEndsStopsPendingShortcut() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.requestControl(on: .keyboard)
    transport.completeWrites = false
    model.keyDown(usage: 4, modifiers: 0)
    model.sendTap(usage: 0x28)
    transport.finishWrite(.failure("Link failed"))
    XCTAssertEqual(model.phase, .failed)
    XCTAssertEqual(model.failureMessage, "Link failed")
    XCTAssertEqual(transport.writes, [.keyboard(0, [4])], "A failed connection must not send the queued shortcut")
    XCTAssertFalse(model.canSendShortcut)
  }

  @MainActor func testCombinedPadCapsLockUsesEachActivationClickAsItsBaseline() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    let pad = MousePadNSView()
    pad.model = model
    model.enterPanel(id: pad.presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    let window = KeyboardTrackpadTestWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = pad
    defer { window.contentView = nil }
    for initial: NSEvent.ModifierFlags in [[.capsLock], [], [.capsLock]] {
      model.stopControl(owner: pad.captureOwner)
      let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero,
        modifierFlags: initial, timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1))
      pad.mouseDown(with: click)
      XCTAssertTrue(model.isControlling(owner: pad.captureOwner))
      transport.writes.removeAll()
      let next: NSEvent.ModifierFlags = initial.isEmpty ? [.capsLock] : []
      let event = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero,
        modifierFlags: next, timestamp: 0, windowNumber: window.windowNumber, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0x39))
      pad.flagsChanged(with: event)
      pad.flagsChanged(with: event)
      XCTAssertEqual(transport.writes, [.keyboard(0, [0x39]), .keyboard(0, [])])
      model.stopControl(owner: pad.captureOwner)
      transport.writes.removeAll()
      pad.flagsChanged(with: event)
      XCTAssertTrue(transport.writes.isEmpty)
    }
  }

  @MainActor func testCapsLockChangesSendOneTapAndPreserveHeldKeys() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    let keyboard = KeyboardInputNSView()
    keyboard.model = model
    let presentationID = UUID()
    keyboard.presentationID = presentationID
    model.enterPanel(id: presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    let window = KeyboardTrackpadTestWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = keyboard
    defer { window.contentView = nil }
    window.makeFirstResponder(keyboard)
    model.requestControl(owner: keyboard.captureOwner)
    model.keyDown(usage: 4, modifiers: 2, owner: keyboard.captureOwner)
    transport.writes.removeAll()
    for flags: NSEvent.ModifierFlags in [[.capsLock, .shift], [.capsLock, .shift], [.shift]] {
      let event = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0x39))
      keyboard.flagsChanged(with: event)
    }
    XCTAssertEqual(transport.writes, [.keyboard(2, [4, 0x39]), .keyboard(2, [4]), .keyboard(2, [4, 0x39]), .keyboard(2, [4])])
    model.surfaceLost(owner: keyboard.captureOwner)
    let stoppedCount = transport.writes.count
    let event = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [.capsLock], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0x39))
    keyboard.flagsChanged(with: event)
    XCTAssertEqual(transport.writes.count, stoppedCount)
  }

  @MainActor func testFractionalPointerAndWheelRemaindersSurviveWholeReports() async throws {
    for direction in [1.0, -1.0] {
      let peer = try phone("Phone")
      let transport = FakeKeyboardTrackpadTransport()
      transport.devices = [paired(peer)]
      let model = readyModel(peer: peer, transport: transport)
      defer { model.shutdown() }
      model.connect()
      model.requestControl(on: .pad)
      model.scrollSpeed = .standard
      for _ in 0..<4 {
        model.pointerMoved(deltaX: direction * 1.5, deltaY: -direction * 1.5)
        model.scroll(deltaY: direction * 18, precise: true)
        try await Task.sleep(for: .milliseconds(40))
      }
      var x = 0, y = 0, wheel = 0
      for write in transport.writes {
        guard case .mouse(let buttons, let dx, let dy, let wh) = write else { return XCTFail("Unexpected keyboard report") }
        XCTAssertEqual(buttons, 0)
        XCTAssertLessThanOrEqual(abs(dx), 127)
        XCTAssertLessThanOrEqual(abs(wh), 8)
        x += dx; y += dy; wheel += wh
      }
      XCTAssertEqual(x, Int(direction * 6))
      XCTAssertEqual(y, Int(-direction * 6))
      XCTAssertEqual(wheel, Int(direction * 6))
      model.stopControlling()
      let stopped = transport.writes.count
      try await Task.sleep(for: .milliseconds(40))
      XCTAssertEqual(transport.writes.count, stopped, "Stopping must not leave scheduled motion")
    }
  }

  @MainActor func testClipboardActionReleasesActiveInputWithoutAnExtraStopClick() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.requestControl(on: .keyboard)
    model.keyDown(usage: 5, modifiers: 2)
    XCTAssertTrue(model.canTypeClipboard)
    model.typeClipboardSnapshot("é")
    XCTAssertTrue(model.isControlling, "Invalid clipboard text must not disturb direct typing")
    XCTAssertEqual(transport.writes, [.keyboard(2, [5])])
    model.typeClipboardSnapshot("a")
    XCTAssertEqual(model.phase, .connectedIdle)
    XCTAssertEqual(Array(transport.writes.suffix(2)), [.keyboard(0, []), .keyboard(0, [4])])
    XCTAssertFalse(model.canTypeClipboard)
    try await Task.sleep(for: .milliseconds(130))
    XCTAssertEqual(transport.writes.last, .keyboard(0, []))
    XCTAssertTrue(model.canTypeClipboard)
    model.disconnect()
    let disconnected = transport.writes.count
    model.typeClipboardSnapshot("a")
    XCTAssertFalse(model.canTypeClipboard)
    XCTAssertEqual(transport.writes.count, disconnected)
  }

  @MainActor func testInterruptionReleasesSynchronouslyAndCannotCancelNewCapture() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.requestControl(on: .keyboard)
    model.keyDown(usage: 4, modifiers: 0)
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
    XCTAssertFalse(model.isControlling, "The main-queue interruption must release input before returning")
    model.requestControl(on: .keyboard)
    await Task.yield()
    try await Task.sleep(for: .milliseconds(10))
    XCTAssertTrue(model.isControlling, "The previous interruption must not cancel a later deliberate capture")
    XCTAssertEqual(transport.writes, [.keyboard(0, [4]), .keyboard(0, [])])
  }

  @MainActor func testNativeDisconnectedTransportCompletionsStayOnMainActor() async {
    let transport = ClassicHIDTransport()
    defer { transport.shutdown() }
    let reports = expectation(description: "Native reports fail on the main queue")
    reports.expectedFulfillmentCount = 4
    let completion: KeyboardTrackpadResultCompletion = { result in
      XCTAssertTrue(Thread.isMainThread)
      guard case .failure = result else { return XCTFail("Disconnected transport accepted input") }
      reports.fulfill()
    }
    transport.keyboard(modifiers: 0, usages: [4], completion: completion)
    transport.mouse(buttons: 0, deltaX: 1, deltaY: 0, wheel: 0, completion: completion)
    transport.navigation(usage: 0x0224, pressed: true, completion: completion)
    transport.connect(address: "invalid", generation: 1, completion: completion)
    await fulfillment(of: [reports], timeout: 2)
    let disconnected = expectation(description: "Disconnect completes on the main queue")
    transport.disconnect {
      XCTAssertTrue(Thread.isMainThread)
      disconnected.fulfill()
    }
    await fulfillment(of: [disconnected], timeout: 2)
  }

  @MainActor func testConnectCompletionDoesNotDisarmControlStartedAfterReadiness() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    transport.deferConnect = true
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    let generation = try XCTUnwrap(transport.connectedGenerations.last)
    transport.stateChanged?(.changed(generation: generation, ready: true, suspended: false, reportProtocol: true, message: nil))
    model.requestControl(on: .keyboard)
    model.keyDown(usage: 4, modifiers: 0)
    transport.finishConnect()
    XCTAssertTrue(model.isControlling)
    XCTAssertEqual(model.currentSurface, .keyboard)
    model.keyUp(usage: 4, modifiers: 0)
    XCTAssertEqual(transport.writes, [.keyboard(0, [4]), .keyboard(0, [])])
  }

  @MainActor func testRepeatedModifierFlagsDoNotSendDuplicateReports() throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    model.requestControl(on: .keyboard)
    model.modifiersChanged(2)
    for _ in 0..<20 { model.modifiersChanged(2) }
    model.keyDown(usage: 4, modifiers: 2)
    model.modifiersChanged(2)
    model.modifiersChanged(0)
    model.modifiersChanged(0)
    model.keyUp(usage: 4, modifiers: 0)
    XCTAssertTrue(model.isControlling)
    XCTAssertEqual(transport.writes, [.keyboard(2, []), .keyboard(2, [4]), .keyboard(0, [4]), .keyboard(0, [])])
  }

  @MainActor func testPointerPreferencesDefaultToNativeDirectionAndRestoreExplicitChoices() {
    let preferences = testDefaults()
    let first = MacKeyboardTrackpadModel(transport: FakeKeyboardTrackpadTransport(), preferences: preferences)
    XCTAssertFalse(first.reverseVerticalPointer)
    XCTAssertEqual(first.pointerSpeed, .standard)
    first.reverseVerticalPointer = true
    first.pointerSpeed = .fast
    first.scrollSpeed = .gentle
    first.shutdown()

    let restored = MacKeyboardTrackpadModel(transport: FakeKeyboardTrackpadTransport(), preferences: preferences)
    defer { restored.shutdown() }
    XCTAssertTrue(restored.reverseVerticalPointer, "An explicit true preference must survive reconstruction")
    XCTAssertEqual(restored.pointerSpeed, .fast)
    XCTAssertEqual(restored.scrollSpeed, .gentle)
  }

  @MainActor func testPointerAndBothScrollSourcesHaveDistinctSpeedTotals() async throws {
    let speeds: [(KeyboardTrackpadSpeed, KeyboardTrackpadSpeed, Int, Int)] = [
      (.extraSlow, .extraSlow, 1, 1), (.gentle, .gentle, 4, 4),
      (.standard, .standard, 8, 8), (.fast, .fast, 16, 16),
      (.fast, .extraSlow, 16, 1), (.extraSlow, .fast, 1, 16)
    ]
    for (pointerSpeed, scrollSpeed, expectedPointer, expectedWheel) in speeds {
      for precise in [false, true] {
        let peer = try phone("Phone")
        let transport = FakeKeyboardTrackpadTransport()
        transport.devices = [paired(peer)]
        let model = readyModel(peer: peer, transport: transport)
        defer { model.shutdown() }
        model.pointerSpeed = pointerSpeed
        model.scrollSpeed = scrollSpeed
        model.connect()
        model.requestControl(on: .pad)
        model.pointerMoved(deltaX: 8, deltaY: -8)
        model.scroll(deltaY: precise ? 96 : 8, precise: precise)
        try await Task.sleep(for: .milliseconds(70))
        var x = 0, y = 0, wheel = 0
        for write in transport.writes {
          guard case .mouse(let buttons, let dx, let dy, let wh) = write else { return XCTFail("Unexpected non-pointer report") }
          XCTAssertEqual(buttons, 0)
          x += dx; y += dy; wheel += wh
        }
        XCTAssertEqual(x, expectedPointer, "Pointer x at \(pointerSpeed), precise scroll: \(precise)")
        XCTAssertEqual(y, -expectedPointer, "Pointer coordinates remain in HID space")
        XCTAssertEqual(wheel, expectedWheel, "Scroll at \(scrollSpeed), precise: \(precise)")
      }
    }
  }

  @MainActor func testNativePadDirectionAndVisibleClipping() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    let root = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
    let clip = NSClipView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let pad = MousePadNSView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
    pad.model = model
    let presentationID = UUID()
    pad.presentationID = presentationID
    model.enterPanel(id: presentationID, automaticallyConnect: false, refreshPairedDevices: false)
    clip.documentView = pad
    root.addSubview(clip)
    let window = KeyboardTrackpadTestWindow(contentRect: root.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = root
    defer { window.contentView = nil }
    window.makeFirstResponder(pad)
    model.connect()
    model.requestControl(owner: pad.captureOwner)
    let visiblePoint = NSPoint(x: pad.visibleRect.midX, y: pad.visibleRect.midY)

    func motion(at point: NSPoint, owner: NSWindow? = nil) throws -> NSEvent {
      let event = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved,
        location: pad.convert(point, to: nil), modifierFlags: [], timestamp: 0,
        windowNumber: (owner ?? window).windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
      let cgEvent = try XCTUnwrap(event.cgEvent)
      cgEvent.setIntegerValueField(.mouseEventDeltaX, value: 8)
      cgEvent.setIntegerValueField(.mouseEventDeltaY, value: 4)
      return try XCTUnwrap(NSEvent(cgEvent: cgEvent))
    }

    func wheel(at point: NSPoint, phase: Int64 = 0, owner: NSWindow? = nil) throws -> NSEvent {
      let cgEvent = try XCTUnwrap(motion(at: point, owner: owner).cgEvent)
      cgEvent.type = .scrollWheel
      cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
      cgEvent.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 8)
      cgEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
      return try XCTUnwrap(NSEvent(cgEvent: cgEvent))
    }

    pad.mouseMoved(with: try motion(at: visiblePoint))
    XCTAssertEqual(transport.writes, [.mouse(0, 8, 4, 0)], "The default direction preserves AppKit's downward-positive delta")
    model.reverseVerticalPointer = true
    try await Task.sleep(for: .milliseconds(30))
    pad.mouseMoved(with: try motion(at: visiblePoint))
    XCTAssertEqual(transport.writes.last, .mouse(0, 8, -4, 0))
    let count = transport.writes.count
    let clippedPoint = NSPoint(x: pad.visibleRect.maxX + 20, y: pad.visibleRect.midY)
    XCTAssertTrue(pad.bounds.contains(clippedPoint))
    XCTAssertFalse(pad.visibleRect.contains(clippedPoint))
    try await Task.sleep(for: .milliseconds(30))
    pad.mouseMoved(with: try motion(at: clippedPoint))
    XCTAssertEqual(transport.writes.count, count, "Clipped pad content must not capture motion")
    let otherWindow = KeyboardTrackpadTestWindow(contentRect: root.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    pad.mouseMoved(with: try motion(at: visiblePoint, owner: otherWindow))
    XCTAssertEqual(transport.writes.count, count, "A different window cannot feed the active pad")
    model.scrollSpeed = .standard
    let outsideWheel = try wheel(at: clippedPoint)
    XCTAssertEqual(outsideWheel.scrollingDeltaY, 8)
    pad.scrollWheel(with: outsideWheel)
    XCTAssertEqual(transport.writes.count, count, "Clipped content must not capture wheel input either")
    pad.scrollWheel(with: try wheel(at: visiblePoint))
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(transport.writes.last, .mouse(0, 0, 0, 8))
    for (cgPhase, nativePhase) in [(Int64(4), NSEvent.Phase.ended), (Int64(8), .cancelled)] {
      model.scrollGesture(deltaX: 12, deltaY: 0, phase: .began, precise: true, momentum: false)
      XCTAssertTrue(model.isScrolling)
      let wrongWindowEnd = try wheel(at: clippedPoint, phase: cgPhase, owner: otherWindow)
      pad.scrollWheel(with: wrongWindowEnd)
      XCTAssertTrue(model.isScrolling, "Another window must not retire this pad's gesture")
      let outsideEnd = try wheel(at: clippedPoint, phase: cgPhase)
      XCTAssertEqual(outsideEnd.phase, nativePhase)
      pad.scrollWheel(with: outsideEnd)
      XCTAssertFalse(model.isScrolling, "Leaving the visible pad must retire its sideways drag")
      try await Task.sleep(for: .milliseconds(30))
      XCTAssertEqual(transport.writes.last, .mouse(0, 0, 0, 0), "An ended or cancelled gesture outside the pad must release its held button")
    }
    model.pointerButtonDown()
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    XCTAssertFalse(model.isControlling)
    XCTAssertEqual(transport.writes.last, .mouse(0, 0, 0, 0), "Focus loss must synchronously release a held phone button")
    let stoppedCount = transport.writes.count
    pad.mouseMoved(with: try motion(at: visiblePoint))
    pad.scrollWheel(with: try wheel(at: visiblePoint))
    XCTAssertEqual(transport.writes.count, stoppedCount)
  }

  @MainActor func testFullScreenPadCoversMovementAreaAndKeepsLocalExitSeparate() async throws {
    let peer = try phone("Phone")
    let transport = FakeKeyboardTrackpadTransport()
    transport.devices = [paired(peer)]
    let model = readyModel(peer: peer, transport: transport)
    defer { model.shutdown() }
    model.connect()
    let controller = FullScreenTrackpadController(model: model)
    defer { controller.close() }
    let window = try XCTUnwrap(controller.window)
    let host = try XCTUnwrap(window.contentView)
    func pads(_ view: NSView) -> [MousePadNSView] {
      (view as? MousePadNSView).map { [$0] } ?? view.subviews.flatMap(pads)
    }
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      window.appearance = NSAppearance(named: appearance)
      for size in [NSSize(width: 600, height: 400), NSSize(width: 1200, height: 800)] {
        window.setContentSize(size)
        try await Task.sleep(for: .milliseconds(80))
        host.layoutSubtreeIfNeeded()
        let pad = try XCTUnwrap(pads(host).first)
        XCTAssertEqual(pads(host).count, 1)
        XCTAssertGreaterThan(pad.bounds.width, size.width - 40)
        XCTAssertGreaterThan(pad.bounds.height, size.height - 160)
        for point in [NSPoint(x: 20, y: 20), NSPoint(x: pad.bounds.maxX - 20, y: pad.bounds.maxY - 20),
                      NSPoint(x: pad.bounds.midX, y: pad.bounds.midY)] {
          XCTAssertTrue(host.hitTest(pad.convert(point, to: host.superview)) === pad,
            "The pointer surface must receive clicks throughout its visible area at \(size), \(appearance)")
        }
        let headerPoint = NSPoint(x: host.bounds.maxX - 40, y: host.isFlipped ? 20 : host.bounds.maxY - 20)
        XCTAssertFalse(host.hitTest(host.convert(headerPoint, to: host.superview)) === pad,
          "Done and Stop controlling must remain outside the phone-input surface")
      }
    }
    let pad = try XCTUnwrap(pads(host).first)
    let point = pad.convert(NSPoint(x: pad.bounds.midX, y: pad.bounds.midY), to: nil)
    let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      eventNumber: 0, clickCount: 1, pressure: 1))
    let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point,
      modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil,
      eventNumber: 1, clickCount: 1, pressure: 0))
    pad.mouseDown(with: down)
    pad.mouseUp(with: up)
    XCTAssertTrue(model.isControlling)
    XCTAssertTrue(transport.writes.isEmpty, "The full-screen arming click must be consumed")
    pad.mouseDown(with: down)
    pad.mouseUp(with: up)
    XCTAssertEqual(transport.writes, [.mouse(1, 0, 0, 0), .mouse(0, 0, 0, 0)])
    pad.mouseDown(with: down)
    controller.close()
    XCTAssertFalse(model.isControlling)
    XCTAssertEqual(transport.writes.last, .mouse(0, 0, 0, 0), "Closing must release a held phone button")
    XCTAssertNil(window.contentView)
  }

  private func phone(_ name: String, id: String = UUID().uuidString.lowercased()) throws -> DeviceIdentity {
    let key = P256.Signing.PrivateKey().publicKey.x963Representation
    let mac = try DeviceIdentity(deviceId: id, deviceName: name, publicKey: key)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(mac)) as? [String: Any])
    object["platform"] = "android"
    return try JSONDecoder().decode(DeviceIdentity.self, from: JSONSerialization.data(withJSONObject: object))
  }

  private func paired(_ peer: DeviceIdentity) -> PairedBluetoothDevice {
    PairedBluetoothDevice(address: "AA:BB:CC:DD:EE:FF", name: peer.deviceName)
  }

  private func testDefaults() -> UserDefaults {
    UserDefaults(suiteName: "KeyboardTrackpadTests.\(UUID().uuidString)")!
  }

  @MainActor func testAdaptiveTrackpadHeightExpandsInCombinedModeAndReducesInSplitMode() {
    let split = MacKeyboardTrackpadView.displayedTrackpadHeight(savedSplitHeight: 280, combinedInput: false)
    let combined = MacKeyboardTrackpadView.displayedTrackpadHeight(savedSplitHeight: 280, combinedInput: true)
    XCTAssertEqual(split, 280)
    XCTAssertEqual(combined, 330)
    XCTAssertGreaterThan(combined, split)

    XCTAssertEqual(MacKeyboardTrackpadView.displayedTrackpadHeight(savedSplitHeight: 500, combinedInput: true), 520)
    XCTAssertEqual(MacKeyboardTrackpadView.displayedTrackpadHeight(savedSplitHeight: 100, combinedInput: false), 160)
    XCTAssertEqual(MacKeyboardTrackpadView.savedSplitHeight(fromDisplayedHeight: 330, combinedInput: true), 280)
    XCTAssertEqual(MacKeyboardTrackpadView.savedSplitHeight(fromDisplayedHeight: 280, combinedInput: false), 280)
    XCTAssertEqual(MacKeyboardTrackpadView.savedSplitHeight(fromDisplayedHeight: 180, combinedInput: true), 160)
    XCTAssertEqual(MacKeyboardTrackpadView.clampedDisplayedTrackpadHeight(180, combinedInput: true), 210)
    XCTAssertEqual(MacKeyboardTrackpadView.clampedDisplayedTrackpadHeight(180, combinedInput: false), 180)
    XCTAssertEqual(
      MacKeyboardTrackpadView.updatedSavedSplitHeight(
        currentSavedSplitHeight: 520,
        startDisplayedHeight: 520,
        endDisplayedHeight: 520,
        combinedInput: true
      ),
      520
    )
    XCTAssertEqual(
      MacKeyboardTrackpadView.updatedSavedSplitHeight(
        currentSavedSplitHeight: 520,
        startDisplayedHeight: 520,
        endDisplayedHeight: 480,
        combinedInput: true
      ),
      430
    )
  }

  func testViewerReentryDeltaMapsClampedEntryAndFlipsVerticalAxis() {
    let bounds = NSRect(x: 0, y: 0, width: 300, height: 600)

    // Exit near top-right (280, 560) and re-enter near bottom-left (20, 40) -> negative dx, positive dy (downward).
    let cross = MousePadNSView.viewerReentryDelta(
      from: NSPoint(x: 280, y: 560),
      to: NSPoint(x: 20, y: 40),
      in: bounds
    )
    XCTAssertEqual(cross.dx, -260)
    XCTAssertEqual(cross.dy, 520)

    // Out-of-bounds coordinates clamp cleanly to the pad rect.
    let clamped = MousePadNSView.viewerReentryDelta(
      from: NSPoint(x: 340, y: 650),
      to: NSPoint(x: -20, y: -15),
      in: bounds
    )
    XCTAssertEqual(clamped.dx, -300)
    XCTAssertEqual(clamped.dy, 600)

    // Re-entering at the exact exit point emits zero delta.
    let same = MousePadNSView.viewerReentryDelta(
      from: NSPoint(x: 120, y: 240),
      to: NSPoint(x: 120, y: 240),
      in: bounds
    )
    XCTAssertEqual(same.dx, 0)
    XCTAssertEqual(same.dy, 0)
  }
}

private extension Result where Success: Collection {
  func getOrNil() -> Success? {
    if case .success(let value) = self { return value }
    return nil
  }
}

@MainActor private final class KeyboardTrackpadTestWindow: NSWindow {
  var keyOverride = true
  override var canBecomeKey: Bool { true }
  override var isKeyWindow: Bool { keyOverride }
  override func makeKey() {
    keyOverride = true
    super.makeKey()
  }
}

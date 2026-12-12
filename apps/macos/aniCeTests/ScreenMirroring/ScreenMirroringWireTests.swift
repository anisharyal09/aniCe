// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies screen-mirroring envelopes against independent canonical and adversarial fixtures.
import Foundation
import XCTest
@testable import aniCe

final class ScreenMirroringWireTests: XCTestCase {
  func testIndependentFixturesStayCanonicalAndRejectMalformedEnvelopes() throws {
    let root = try fixtures("screen-mirroring-vectors")
    let valid = try XCTUnwrap(root["valid"] as? [[String: Any]])
    let invalid = try XCTUnwrap(root["invalid"] as? [[String: Any]])
    let unrecognized = try XCTUnwrap(root["unrecognized"] as? [[String: Any]])
    XCTAssertGreaterThanOrEqual(valid.count, 50)
    XCTAssertGreaterThanOrEqual(invalid.count, 140)
    XCTAssertGreaterThanOrEqual(unrecognized.count, 5)

    var kinds = Set<Int64>()
    for row in valid {
      let name = row["name"] as? String ?? ""
      let encoded = try SessionFixtures().b(row, "bytes")
      let message = try XCTUnwrap(ScreenMirroringMessage.decode(encoded), name)
      XCTAssertEqual(message.kind, try XCTUnwrap(row["kind"] as? NSNumber).int64Value, name)
      XCTAssertEqual(try message.encode(), encoded, name)
      let limit = message.kind == ScreenMirroringMessage.kindFrame
        ? ScreenMirroringMessage.maximumFrameRecordBytes
        : ScreenMirroringMessage.maximumControlBytes
      XCTAssertLessThanOrEqual(encoded.count, limit, name)
      kinds.insert(message.kind)
    }
    XCTAssertEqual(kinds, Set(0...10))

    for row in invalid {
      let name = row["name"] as? String ?? ""
      XCTAssertThrowsError(try ScreenMirroringMessage.decode(SessionFixtures().b(row, "bytes")), name) {
        XCTAssertTrue($0 is ScreenMirroringWireError || $0 as? SessionFailure == .malformed, name)
      }
    }

    for row in unrecognized {
      let name = row["name"] as? String ?? ""
      XCTAssertNil(try ScreenMirroringMessage.decode(SessionFixtures().b(row, "bytes")), name)
    }
  }

  func testMaxFramePayloadFitsWithin256KiBAndOversizedPayloadIsRejected() throws {
    let streamID = "01234567-89ab-4cde-8fab-0123456789ab"
    let maxFrame = try ScreenMirroringMessage.frame(
      streamID: streamID,
      generation: ScreenMirroringMessage.maximumGeneration,
      sequence: Int64.max,
      ptsUs: Int64.max,
      flags: ScreenMirroringMessage.maxFrameFlags,
      payload: Data(count: ScreenMirroringMessage.maximumPayloadBytes))
    let encoded = try maxFrame.encode()
    XCTAssertLessThanOrEqual(encoded.count, ScreenMirroringMessage.maximumFrameRecordBytes)
    XCTAssertEqual(try ScreenMirroringMessage.decode(encoded), maxFrame)

    XCTAssertThrowsError(try ScreenMirroringMessage.frame(
      streamID: streamID,
      generation: 1,
      sequence: 1,
      ptsUs: 0,
      flags: 1,
      payload: Data(count: ScreenMirroringMessage.maximumPayloadBytes + 1)))
  }

  func testScreenMirroringTagNeverCollidesWithAudioEnvelopes() throws {
    let streamID = "01234567-89ab-4cde-8fab-0123456789ab"
    let start = try ScreenMirroringMessage.start(
      streamID: streamID, width: 720, height: 1600, rotation: 0, maxFPS: 60)
    XCTAssertNil(try AudioSharingMessage.decode(start.encode()))
    XCTAssertNil(try PhoneAudioMessage.decode(start.encode()))
    let shared = ScreenMirroringMessage.audioCapability(enabled: true)
    XCTAssertNil(try AudioSharingMessage.decode(shared.encode()))
    XCTAssertNil(try PhoneAudioMessage.decode(shared.encode()))
    let audio = AudioSharingMessage.capability(enabled: true)
    XCTAssertNil(try ScreenMirroringMessage.decode(audio.encode()))
  }

  private func fixtures(_ name: String) throws -> [String: Any] {
    let url = try XCTUnwrap(Bundle(for: Self.self).url(
      forResource: name, withExtension: "json"))
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  }
}

#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Generates independent canonical CBOR fixtures and rejects malformed screen-mirroring envelopes.
import argparse
import copy
import io
import json
import re
from pathlib import Path

import cbor2

TAG = "aniCe screen mirroring"
AUDIO_TAG = "aniCe screen mirroring audio"
STREAM_ID = "01234567-89ab-4cde-8fab-0123456789ab"
MAX_INTEGER = 2**63 - 1
MAX_GENERATION = 2**31 - 1
MAX_CONTROL_BYTES = 4000
MAX_FRAME_RECORD_BYTES = 262144
MAX_PAYLOAD_BYTES = 261888
MAX_PARAMETER_SET_BYTES = 1024
ROTATIONS = (0, 90, 180, 270)
UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}")


def encode(value):
    return cbor2.dumps(value, canonical=True)


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def parse(raw):
    if len(raw) > 524416:
        raise ValueError("malformed")
    try:
        source = io.BytesIO(raw)
        row = cbor2.CBORDecoder(source).decode()
    except (cbor2.CBORDecodeError, EOFError) as error:
        raise ValueError("malformed") from error
    if source.tell() != len(raw) or encode(row) != raw:
        raise ValueError("malformed")
    if type(row) is not list or not row or row[0] not in (TAG, AUDIO_TAG):
        return None
    kinds = range(8) if row[0] == TAG else range(8, 11)
    if (len(row) != 4 or type(row[1]) is not int or row[1] != 1 or
            type(row[2]) is not int or row[2] not in kinds or type(row[3]) is not list):
        raise ValueError("malformed")
    kind, fields = row[2], row[3]
    max_bytes = MAX_FRAME_RECORD_BYTES if kind == 5 else MAX_CONTROL_BYTES
    if len(raw) > max_bytes:
        raise ValueError("malformed")
    arities = (4, 3, 6, 2, 7, 6, 4, 2, 1, 2, 4)
    if len(fields) != arities[kind]:
        raise ValueError("malformed")

    def integer(index, minimum=0, maximum=MAX_INTEGER):
        return type(fields[index]) is int and minimum <= fields[index] <= maximum

    def even_integer(index, minimum, maximum):
        return integer(index, minimum, maximum) and fields[index] % 2 == 0

    def uuid(index=0):
        return type(fields[index]) is str and UUID.fullmatch(fields[index]) is not None

    def rotation(index):
        return type(fields[index]) is int and fields[index] in ROTATIONS

    def blob(index, minimum, maximum):
        return type(fields[index]) is bytes and minimum <= len(fields[index]) <= maximum

    if kind == 0:
        valid = (even_integer(0, 320, 3840) and integer(1, 15, 60) and
                 integer(2, 16384, MAX_FRAME_RECORD_BYTES) and type(fields[3]) is bool)
    elif kind == 1:
        valid = uuid(0) and even_integer(1, 320, 3840) and integer(2, 15, 60)
    elif kind == 2:
        valid = (uuid(0) and integer(1, 1, 1) and even_integer(2, 160, 3840) and
                 even_integer(3, 160, 3840) and rotation(4) and integer(5, 15, 60))
    elif kind == 3:
        valid = uuid(0) and integer(1, 0, 9)
    elif kind == 4:
        valid = (uuid(0) and integer(1, 1, MAX_GENERATION) and even_integer(2, 160, 3840) and
                 even_integer(3, 160, 3840) and rotation(4) and
                 blob(5, 1, MAX_PARAMETER_SET_BYTES) and blob(6, 1, MAX_PARAMETER_SET_BYTES))
    elif kind == 5:
        valid = (uuid(0) and integer(1, 1, MAX_GENERATION) and integer(2, 1, MAX_INTEGER) and
                 integer(3, 0, MAX_INTEGER) and integer(4, 0, 3) and
                 blob(5, 1, MAX_PAYLOAD_BYTES))
    elif kind == 6:
        valid = (uuid(0) and integer(1, 1, MAX_GENERATION) and
                 integer(2, 0, MAX_INTEGER) and integer(3, 0, 3))
    elif kind == 7:
        valid = uuid(0) and integer(1, 0, 8)
    elif kind == 8:
        valid = type(fields[0]) is bool
    elif kind == 9:
        valid = uuid(0) and type(fields[1]) is bool
    else:
        valid = uuid(0) and integer(1, 1, MAX_GENERATION) and integer(2) and blob(3, 3840, 3840)
    if not valid:
        raise ValueError("malformed")
    return row


def vectors():
    # Synthetic H.264 SPS/PPS and AVCC-framed IDR/P-frame payloads for wire verification.
    sps = bytes.fromhex("6742c01f95a014016e40")
    pps = bytes.fromhex("68ce3c80")
    idr_nalu = bytes([0x00, 0x00, 0x00, 0x05, 0x65, 0x88, 0x84, 0x21, 0xa0])
    p_nalu = bytes([0x00, 0x00, 0x00, 0x04, 0x41, 0x9a, 0x24, 0x6c])

    capability = [TAG, 1, 0, [1600, 60, MAX_FRAME_RECORD_BYTES, True]]
    invite = [TAG, 1, 1, [STREAM_ID, 1600, 60]]
    start = [TAG, 1, 2, [STREAM_ID, 1, 720, 1600, 0, 60]]
    start_result = [TAG, 1, 3, [STREAM_ID, 0]]
    codec_config = [TAG, 1, 4, [STREAM_ID, 1, 720, 1600, 0, sps, pps]]
    frame = [TAG, 1, 5, [STREAM_ID, 1, 1, 0, 1, idr_nalu]]
    feedback = [TAG, 1, 6, [STREAM_ID, 1, 1, 0]]
    stop = [TAG, 1, 7, [STREAM_ID, 0]]
    audio_capability = [AUDIO_TAG, 1, 8, [True]]
    audio_state = [AUDIO_TAG, 1, 9, [STREAM_ID, True]]
    audio_packet = [AUDIO_TAG, 1, 10, [STREAM_ID, MAX_GENERATION, MAX_INTEGER, bytes(3840)]]

    valid = [
        ("capability-enabled", capability),
        ("capability-disabled", [TAG, 1, 0, [1280, 30, 65536, False]]),
        ("capability-bounds-min", [TAG, 1, 0, [320, 15, 16384, True]]),
        ("capability-bounds-max", [TAG, 1, 0, [3840, 60, MAX_FRAME_RECORD_BYTES, True]]),
        ("invite-default", invite),
        ("invite-fallback", [TAG, 1, 1, [STREAM_ID, 1280, 30]]),
        ("start-portrait", start),
        ("start-landscape", [TAG, 1, 2, [STREAM_ID, 1, 1600, 720, 90, 60]]),
        ("start-bounds-min", [TAG, 1, 2, [STREAM_ID, 1, 160, 160, 180, 15]]),
        ("start-bounds-max", [TAG, 1, 2, [STREAM_ID, 1, 3840, 3840, 270, 60]]),
        ("codec-config-initial", codec_config),
        ("codec-config-reconfig", [TAG, 1, 4, [STREAM_ID, 2, 1600, 720, 90, sps, pps]]),
        ("codec-config-max-generation", [TAG, 1, 4, [STREAM_ID, MAX_GENERATION, 1280, 720, 0, bytes(64), bytes(64)]]),
        ("frame-idr", frame),
        ("frame-p-frame", [TAG, 1, 5, [STREAM_ID, 1, 2, 16667, 0, p_nalu]]),
        ("frame-discontinuity-idr", [TAG, 1, 5, [STREAM_ID, 2, 42, 700000, 3, idr_nalu]]),
        ("frame-max-timeline", [TAG, 1, 5, [STREAM_ID, MAX_GENERATION, MAX_INTEGER, MAX_INTEGER, 2, p_nalu]]),
        ("frame-large-payload", [TAG, 1, 5, [STREAM_ID, 1, 3, 33333, 1, bytes(256)]]),
        ("feedback-ack", feedback),
        ("feedback-request-idr", [TAG, 1, 6, [STREAM_ID, 1, 0, 1]]),
        ("feedback-congested", [TAG, 1, 6, [STREAM_ID, 1, 12, 2]]),
        ("feedback-idr-and-congested", [TAG, 1, 6, [STREAM_ID, MAX_GENERATION, MAX_INTEGER, 3]]),
        ("mirroring-audio-capability", audio_capability),
        ("mirroring-audio-available", audio_state),
        ("mirroring-audio-unavailable", [AUDIO_TAG, 1, 9, [STREAM_ID, False]]),
        ("mirroring-audio-pcm-max-timestamp", audio_packet),
    ]
    valid += [(f"result-{code}", [TAG, 1, 3, [STREAM_ID, code]]) for code in (0, 5, 9)]
    valid += [(f"stop-{code}", [TAG, 1, 7, [STREAM_ID, code]]) for code in (0, 4, 8)]
    valid += [(f"uuid-variant-{variant}", [TAG, 1, 1,
                                           [STREAM_ID[:19] + variant + STREAM_ID[20:], 1600, 60]])
              for variant in "89ab"]

    # Verify exact maximum payload fits inside the 256 KiB record ceiling (not stored verbatim in JSON to keep fixture size small).
    max_frame = encode([TAG, 1, 5, [STREAM_ID, MAX_GENERATION, MAX_INTEGER, MAX_INTEGER, 3, bytes(MAX_PAYLOAD_BYTES)]])
    require(len(max_frame) <= MAX_FRAME_RECORD_BYTES, f"Max frame exceeded 256 KiB: {len(max_frame)}")
    require(parse(max_frame) is not None, "Max frame failed parse")
    # Also verify audio packet rejection paths with exact 3,840-byte payloads without duplicating multi-KB blobs in JSON.
    for fields in (
        ["bad", 1, 0, bytes(3840)],
        [STREAM_ID, 0, 0, bytes(3840)],
        [STREAM_ID, 1, -1, bytes(3840)],
        [STREAM_ID, 1, MAX_INTEGER + 1, bytes(3840)],
        [STREAM_ID, 1, 0, bytes(3839)],
        [STREAM_ID, 1, 0, bytes(4000)],
    ):
        try:
            parse(encode([AUDIO_TAG, 1, 10, fields]))
        except ValueError:
            pass
        else:
            raise AssertionError("Audio negative accepted in oracle")

    bad = []

    def reject(name, row):
        bad.append((name, encode(row)))

    reject("unknown-version", [TAG, 2, 0, capability[3]])
    reject("boolean-version", [TAG, True, 0, capability[3]])
    reject("unknown-kind", [TAG, 1, 8, []])
    reject("negative-kind", [TAG, 1, -1, []])
    reject("boolean-kind", [TAG, 1, True, invite[3]])
    reject("missing-envelope-field", start[:-1])
    reject("extra-envelope-field", start + [0])
    reject("non-array-fields", [TAG, 1, 2, {}])
    reject("audio-kind-under-video-tag", [TAG] + audio_capability[1:])
    reject("video-kind-under-audio-tag", [AUDIO_TAG] + start[1:])
    reject("audio-capability-not-bool", [AUDIO_TAG, 1, 8, [1]])
    reject("audio-state-not-bool", [AUDIO_TAG, 1, 9, [STREAM_ID, 0]])
    reject("audio-unknown-kind", [AUDIO_TAG, 1, 11, []])
    reject("audio-short-pcm", [AUDIO_TAG, 1, 10, [STREAM_ID, 1, 0, bytes(16)]])
    reject("audio-invalid-stream", [AUDIO_TAG, 1, 10, ["bad", 1, 0, bytes(16)]])
    reject("audio-generation-zero", [AUDIO_TAG, 1, 10, [STREAM_ID, 0, 0, bytes(16)]])
    reject("audio-timestamp-negative", [AUDIO_TAG, 1, 10, [STREAM_ID, 1, -1, bytes(16)]])

    seeds = (capability, invite, start, start_result, codec_config, frame, feedback, stop)
    for kind, seed in enumerate(seeds):
        reject(f"kind-{kind}-missing-field", seed[:3] + [seed[3][:-1]])
        reject(f"kind-{kind}-extra-field", seed[:3] + [seed[3] + [0]])

    # Exhaustively test all malformed UUID shapes on kind 1, plus one invalid UUID on kinds 2..7.
    for name, invalid_id in (
        ("uppercase", STREAM_ID.upper()), ("short", "bad"),
        ("uuid-v1", STREAM_ID[:14] + "1" + STREAM_ID[15:]),
        ("variant", STREAM_ID[:19] + "7" + STREAM_ID[20:]),
        ("suffix", STREAM_ID + "\n"), ("unicode", "é" + STREAM_ID[1:]),
        ("wrong-type", bytes(36)),
    ):
        row = copy.deepcopy(seeds[1])
        row[3][0] = invalid_id
        reject(f"kind-1-uuid-{name}", row)
    for kind in range(2, 8):
        row = copy.deepcopy(seeds[kind])
        row[3][0] = "bad"
        reject(f"kind-{kind}-uuid-short", row)

    # Capability bounds
    for name, fields in (
        ("cap-odd-edge", [1601, 60, 262144, True]),
        ("cap-edge-too-small", [318, 60, 262144, True]),
        ("cap-edge-too-large", [3842, 60, 262144, True]),
        ("cap-fps-too-small", [1600, 14, 262144, True]),
        ("cap-fps-too-large", [1600, 61, 262144, True]),
        ("cap-frame-bytes-small", [1600, 60, 16383, True]),
        ("cap-frame-bytes-large", [1600, 60, 262145, True]),
        ("cap-enabled-int", [1600, 60, 262144, 1]),
        ("cap-enabled-null", [1600, 60, 262144, None]),
        ("cap-bool-fps", [1600, True, 262144, True]),
    ):
        reject(name, [TAG, 1, 0, fields])

    # Invite bounds
    for name, fields in (
        ("invite-odd-edge", [STREAM_ID, 1281, 60]),
        ("invite-edge-small", [STREAM_ID, 318, 60]),
        ("invite-fps-large", [STREAM_ID, 1600, 120]),
    ):
        reject(name, [TAG, 1, 1, fields])

    # Start bounds
    for name, fields in (
        ("start-codec-zero", [STREAM_ID, 0, 720, 1600, 0, 60]),
        ("start-codec-two", [STREAM_ID, 2, 720, 1600, 0, 60]),
        ("start-codec-bool", [STREAM_ID, True, 720, 1600, 0, 60]),
        ("start-odd-width", [STREAM_ID, 1, 721, 1600, 0, 60]),
        ("start-odd-height", [STREAM_ID, 1, 720, 1601, 0, 60]),
        ("start-small-width", [STREAM_ID, 1, 158, 1600, 0, 60]),
        ("start-large-height", [STREAM_ID, 1, 720, 3842, 0, 60]),
        ("start-bad-rotation", [STREAM_ID, 1, 720, 1600, 45, 60]),
        ("start-negative-rotation", [STREAM_ID, 1, 720, 1600, -90, 60]),
        ("start-bad-fps", [STREAM_ID, 1, 720, 1600, 0, 120]),
    ):
        reject(name, [TAG, 1, 2, fields])

    for code in (-1, 10, True):
        reject(f"result-invalid-{code}", [TAG, 1, 3, [STREAM_ID, code]])
    for code in (-1, 9, True):
        reject(f"stop-invalid-{code}", [TAG, 1, 7, [STREAM_ID, code]])

    # Codec config bounds
    for name, fields in (
        ("config-gen-zero", [STREAM_ID, 0, 720, 1600, 0, sps, pps]),
        ("config-gen-overflow", [STREAM_ID, MAX_GENERATION + 1, 720, 1600, 0, sps, pps]),
        ("config-odd-width", [STREAM_ID, 1, 721, 1600, 0, sps, pps]),
        ("config-bad-rotation", [STREAM_ID, 1, 720, 1600, 1, sps, pps]),
        ("config-empty-sps", [STREAM_ID, 1, 720, 1600, 0, b"", pps]),
        ("config-empty-pps", [STREAM_ID, 1, 720, 1600, 0, sps, b""]),
        ("config-oversized-sps", [STREAM_ID, 1, 720, 1600, 0, bytes(1025), pps]),
        ("config-oversized-pps", [STREAM_ID, 1, 720, 1600, 0, sps, bytes(1025)]),
        ("config-sps-text", [STREAM_ID, 1, 720, 1600, 0, "sps", pps]),
    ):
        reject(name, [TAG, 1, 4, fields])

    # Frame bounds
    for name, fields in (
        ("frame-gen-zero", [STREAM_ID, 0, 1, 0, 1, idr_nalu]),
        ("frame-gen-overflow", [STREAM_ID, MAX_GENERATION + 1, 1, 0, 1, idr_nalu]),
        ("frame-seq-zero", [STREAM_ID, 1, 0, 0, 1, idr_nalu]),
        ("frame-seq-negative", [STREAM_ID, 1, -1, 0, 1, idr_nalu]),
        ("frame-seq-uint64", [STREAM_ID, 1, 2**63, 0, 1, idr_nalu]),
        ("frame-pts-negative", [STREAM_ID, 1, 1, -1, 1, idr_nalu]),
        ("frame-pts-uint64", [STREAM_ID, 1, 1, 2**63, 1, idr_nalu]),
        ("frame-flags-negative", [STREAM_ID, 1, 1, 0, -1, idr_nalu]),
        ("frame-flags-reserved", [STREAM_ID, 1, 1, 0, 4, idr_nalu]),
        ("frame-flags-bool", [STREAM_ID, 1, 1, 0, True, idr_nalu]),
        ("frame-empty-payload", [STREAM_ID, 1, 1, 0, 1, b""]),
        ("frame-payload-text", [STREAM_ID, 1, 1, 0, 1, "nalu"]),
    ):
        reject(name, [TAG, 1, 5, fields])

    # Feedback bounds
    for name, fields in (
        ("feedback-gen-zero", [STREAM_ID, 0, 1, 0]),
        ("feedback-gen-overflow", [STREAM_ID, MAX_GENERATION + 1, 1, 0]),
        ("feedback-ack-negative", [STREAM_ID, 1, -1, 0]),
        ("feedback-ack-uint64", [STREAM_ID, 1, 2**63, 0]),
        ("feedback-flags-negative", [STREAM_ID, 1, 1, -1]),
        ("feedback-flags-reserved", [STREAM_ID, 1, 1, 4]),
        ("feedback-flags-bool", [STREAM_ID, 1, 1, True]),
    ):
        reject(name, [TAG, 1, 6, fields])

    # Non-canonical CBOR framing
    raw = encode(start)
    prefix = b"\x84" + encode(TAG)
    bad += [
        ("empty", b""),
        ("truncated", raw[:-1]),
        ("trailing", raw + b"\x00"),
        ("indefinite-envelope", b"\x9f" + raw[1:] + b"\xff"),
        ("nonminimal-version", prefix + b"\x18" + raw[len(prefix):]),
        ("float-version", prefix + b"\xf9\x3c\x00" + raw[len(prefix) + 1:]),
        ("tagged-envelope", b"\xc0" + raw),
    ]
    encoded_frame = encode(frame)
    payload_offset = len(encoded_frame) - len(idr_nalu) - 1
    bad += [
        ("nonminimal-payload-length", encoded_frame[:payload_offset] + b"\x58\x09" + idr_nalu),
        ("truncated-frame", encoded_frame[:-1]),
    ]

    positives = []
    for name, row in valid:
        raw = encode(row)
        require(parse(raw) == row, name)
        positives.append(dict(name=name, kind=row[2], bytesHex=raw.hex()))
    negatives = []
    for name, raw in bad:
        try:
            parse(raw)
        except ValueError:
            negatives.append(dict(name=name, bytesHex=raw.hex()))
        else:
            raise AssertionError("Negative fixture accepted: " + name)

    unknown = [
        ("phone-audio-tag", ["aniCe phone audio", 1, 2, [STREAM_ID, 0]]),
        ("audio-sharing-tag", ["aniCe audio sharing", 1, 0, [48000, 2, 16, 960, True]]),
        ("other-tag", ["another feature", 1, 5, []]),
        ("large-other-feature", ["aniCe transfer", 1, 5, [bytes(256)]]),
        ("non-array-data", b"aniCe connection check"),
    ]
    unrecognized = []
    for name, row in unknown:
        raw = encode(row)
        require(parse(raw) is None, "Other feature recognized: " + name)
        unrecognized.append(dict(name=name, bytesHex=raw.hex()))

    require(len(positives) >= 30 and len(negatives) >= 90, "Fixture inventory shrank")
    require(len({row["name"] for row in positives + negatives + unrecognized}) == (
        len(positives) + len(negatives) + len(unrecognized)), "Duplicate fixture names")
    return dict(valid=positives, invalid=negatives, unrecognized=unrecognized)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    rows = vectors()
    target = Path(__file__).with_name("screen-mirroring-vectors.json")
    content = json.dumps(rows, indent=2) + "\n"
    if args.check:
        if not target.exists() or target.read_text(encoding="utf-8") != content:
            raise SystemExit("Screen Mirroring fixtures differ; regenerate them and review the diff.")
    else:
        target.write_text(content, encoding="utf-8")
    print(f"Screen Mirroring: {len(rows['valid'])} valid / {len(rows['invalid'])} invalid")

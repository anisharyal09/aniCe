#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Generates and verifies independent Guest LAN QR, 0x10 framing, and six-domain pairing fixtures.
# /// script
# dependencies = ["cryptography"]
# ///
import argparse
import base64
import hashlib
import hmac
import json
from pathlib import Path
import struct

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF


def encode_fields(*elements: bytes) -> bytes:
    return b"".join(struct.pack(">I", len(e)) + e for e in elements)


def sha256(data: bytes) -> bytes:
    return hashlib.sha256(data).digest()


def hkdf_derive(ikm: bytes, salt: bytes, info: bytes, length: int = 32) -> bytes:
    return HKDF(algorithm=hashes.SHA256(), length=length, salt=salt, info=info).derive(ikm)


def public_uncompressed_bytes(key: ec.EllipticCurvePrivateKey) -> bytes:
    return key.public_key().public_bytes(
        serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint
    )


def valid_unicast_ipv4(raw: bytes) -> bool:
    if len(raw) != 4:
        return False
    first = raw[0]
    if first == 0 or first == 127 or first >= 224:
        return False
    return True


def encode_guest_qr(
    ttl_minutes: int,
    bootstrap_port: int,
    session_port: int,
    rendezvous: bytes,
    secret: bytes,
    mac_fingerprint: bytes,
    ipv4s: list[bytes],
) -> str:
    payload = (
        struct.pack(
            ">BHHH16s32s32sB",
            1,
            ttl_minutes,
            bootstrap_port,
            session_port,
            rendezvous,
            secret,
            mac_fingerprint,
            len(ipv4s),
        )
        + b"".join(ipv4s)
    )
    return "anice:guest:1:" + base64.urlsafe_b64encode(payload).decode("ascii").rstrip("=")


def decode_guest_qr(text: str) -> dict:
    prefix = "anice:guest:1:"
    if not text.startswith(prefix):
        raise ValueError("scheme")
    body = text[len(prefix):]
    if "=" in body or len(body) < 118:
        raise ValueError("noncanonical")
    padded = body + ("=" * ((4 - len(body) % 4) % 4))
    try:
        raw = base64.urlsafe_b64decode(padded.encode("ascii"))
    except Exception as exc:
        raise ValueError("malformed") from exc
    if len(raw) < 88:
        raise ValueError("length")
    version, ttl_minutes, bootstrap_port, session_port, rendezvous, secret, fp, ip_count = (
        struct.unpack(">BHHH16s32s32sB", raw[:88])
    )
    if version != 1:
        raise ValueError("version")
    if ttl_minutes > 1440:
        raise ValueError("ttl")
    if bootstrap_port == 0 or session_port == 0 or bootstrap_port == session_port:
        raise ValueError("port")
    if ip_count > 3:
        raise ValueError("ipv4Count")
    if len(raw) != 88 + 4 * ip_count:
        raise ValueError("length")
    ipv4s = [raw[88 + 4 * i : 88 + 4 * (i + 1)] for i in range(ip_count)]
    if len(set(ipv4s)) != len(ipv4s):
        raise ValueError("duplicateIpv4")
    for ip in ipv4s:
        if not valid_unicast_ipv4(ip):
            raise ValueError("invalidIpv4")
    reencoded = encode_guest_qr(
        ttl_minutes, bootstrap_port, session_port, rendezvous, secret, fp, ipv4s
    )
    if reencoded != text:
        raise ValueError("noncanonical")
    return {
        "ttlMinutes": ttl_minutes,
        "bootstrapPort": bootstrap_port,
        "sessionPort": session_port,
        "rendezvousHex": rendezvous.hex(),
        "secretHex": secret.hex(),
        "macFingerprintHex": fp.hex(),
        "ipv4Hex": [ip.hex() for ip in ipv4s],
    }


def oracle_bootstrap_frame(wire: bytes) -> None:
    while wire:
        if wire[0] != 0x10:
            raise ValueError("unsupportedProfile")
        if len(wire) < 5:
            raise ValueError("malformed")
        _, length = struct.unpack(">BI", wire[:5])
        if not 2 <= length <= 4096 or len(wire) < 5 + length:
            raise ValueError("malformed")
        wire = wire[5 + length :]


def generate_vectors() -> dict:
    client_key = ec.derive_private_key(1, ec.SECP256R1())
    server_key = ec.derive_private_key(2, ec.SECP256R1())
    client_pub = public_uncompressed_bytes(client_key)
    server_pub = public_uncompressed_bytes(server_key)

    rendezvous = bytes(range(16))
    psk = bytes(range(32))
    client_nonce = bytes(range(32, 64))
    server_nonce = bytes(range(64, 96))
    mac_fp = sha256(server_pub)

    ttl_minutes = 30
    bootstrap_port = 45123
    session_port = 45124

    ip_a = bytes([192, 168, 1, 10])
    ip_b = bytes([10, 0, 0, 5])
    ip_c = bytes([172, 20, 10, 2])

    valid_qrs = [
        {
            "name": "ttl-0-no-ipv4",
            "text": encode_guest_qr(0, bootstrap_port, session_port, rendezvous, psk, mac_fp, []),
            "ttlMinutes": 0,
            "bootstrapPort": bootstrap_port,
            "sessionPort": session_port,
            "ipv4Count": 0,
        },
        {
            "name": "ttl-15-one-ipv4",
            "text": encode_guest_qr(15, bootstrap_port, session_port, rendezvous, psk, mac_fp, [ip_a]),
            "ttlMinutes": 15,
            "bootstrapPort": bootstrap_port,
            "sessionPort": session_port,
            "ipv4Count": 1,
        },
        {
            "name": "ttl-30-two-ipv4",
            "text": encode_guest_qr(30, bootstrap_port, session_port, rendezvous, psk, mac_fp, [ip_a, ip_b]),
            "ttlMinutes": 30,
            "bootstrapPort": bootstrap_port,
            "sessionPort": session_port,
            "ipv4Count": 2,
        },
        {
            "name": "ttl-60-three-ipv4",
            "text": encode_guest_qr(60, bootstrap_port, session_port, rendezvous, psk, mac_fp, [ip_a, ip_b, ip_c]),
            "ttlMinutes": 60,
            "bootstrapPort": bootstrap_port,
            "sessionPort": session_port,
            "ipv4Count": 3,
        },
        {
            "name": "ttl-1440-max",
            "text": encode_guest_qr(1440, 1, 65535, rendezvous, psk, mac_fp, [ip_a]),
            "ttlMinutes": 1440,
            "bootstrapPort": 1,
            "sessionPort": 65535,
            "ipv4Count": 1,
        },
    ]

    base_qr = valid_qrs[1]["text"]
    base_raw = struct.pack(">BHHH16s32s32sB", 1, ttl_minutes, bootstrap_port, session_port, rendezvous, psk, mac_fp, 1) + ip_a

    def b64(raw_bytes: bytes) -> str:
        return "anice:guest:1:" + base64.urlsafe_b64encode(raw_bytes).decode("ascii").rstrip("=")

    invalid_qrs = [
        {"name": "scheme", "text": base_qr.replace("anice:guest:1:", "anice:pair:1:"), "reason": "scheme"},
        {"name": "padding", "text": base_qr + "=", "reason": "noncanonical"},
        {"name": "version-0", "text": b64(b"\x00" + base_raw[1:]), "reason": "version"},
        {"name": "version-2", "text": b64(b"\x02" + base_raw[1:]), "reason": "version"},
        {
            "name": "ttl-1441",
            "text": encode_guest_qr(1441, bootstrap_port, session_port, rendezvous, psk, mac_fp, [ip_a]),
            "reason": "ttl",
        },
        {
            "name": "bootstrap-port-0",
            "text": encode_guest_qr(30, 0, session_port, rendezvous, psk, mac_fp, [ip_a]),
            "reason": "port",
        },
        {
            "name": "session-port-0",
            "text": encode_guest_qr(30, bootstrap_port, 0, rendezvous, psk, mac_fp, [ip_a]),
            "reason": "port",
        },
        {
            "name": "equal-ports",
            "text": encode_guest_qr(30, bootstrap_port, bootstrap_port, rendezvous, psk, mac_fp, [ip_a]),
            "reason": "port",
        },
        {
            "name": "ipv4-count-4",
            "text": b64(struct.pack(">BHHH16s32s32sB", 1, 30, bootstrap_port, session_port, rendezvous, psk, mac_fp, 4) + ip_a * 4),
            "reason": "ipv4Count",
        },
        {"name": "truncated", "text": base_qr[:-4], "reason": "length"},
        {"name": "trailing-byte", "text": b64(base_raw + b"\x00"), "reason": "length"},
        {
            "name": "duplicate-ipv4",
            "text": encode_guest_qr(30, bootstrap_port, session_port, rendezvous, psk, mac_fp, [ip_a, ip_a]),
            "reason": "duplicateIpv4",
        },
        {
            "name": "ipv4-unspecified",
            "text": encode_guest_qr(30, bootstrap_port, session_port, rendezvous, psk, mac_fp, [bytes([0, 0, 0, 0])]),
            "reason": "invalidIpv4",
        },
        {
            "name": "ipv4-loopback",
            "text": encode_guest_qr(30, bootstrap_port, session_port, rendezvous, psk, mac_fp, [bytes([127, 0, 0, 1])]),
            "reason": "invalidIpv4",
        },
        {
            "name": "ipv4-multicast",
            "text": encode_guest_qr(30, bootstrap_port, session_port, rendezvous, psk, mac_fp, [bytes([224, 0, 0, 1])]),
            "reason": "invalidIpv4",
        },
    ]

    valid_frames = []
    for size in (2, 54, 118, 4096):
        payload = bytes([2]) + bytes(i % 256 for i in range(size - 1))
        valid_frames.append(
            {
                "name": f"length-{size}",
                "payloadHex": payload.hex(),
                "frameHex": (struct.pack(">BI", 0x10, size) + payload).hex(),
            }
        )

    invalid_frames = []
    for version in (0, 1, 3, 4, 255):
        invalid_frames.append(
            {
                "name": f"version-{version}",
                "frameHex": struct.pack(">BI", version, 2).hex(),
                "reason": "unsupportedProfile",
            }
        )
    for length in (0, 1, 4097, 0xFFFFFFFF):
        invalid_frames.append(
            {
                "name": f"length-{length}",
                "frameHex": struct.pack(">BI", 0x10, length).hex(),
                "reason": "malformed",
            }
        )
    for name, frame in (
        ("partial-header", b"\x10\x00\x00"),
        ("partial-body", struct.pack(">BI", 0x10, 2) + b"\x01"),
        ("trailing-header", struct.pack(">BI", 0x10, 2) + b"\x01\x00\x10"),
    ):
        invalid_frames.append({"name": name, "frameHex": frame.hex(), "reason": "malformed"})

    # Guest QR crypto trace
    ttl_bytes = struct.pack(">H", ttl_minutes)
    port_bytes = struct.pack(">H", session_port)
    invitation = b"\x02" + encode_fields(b"\x01", rendezvous, server_nonce, ttl_bytes, port_bytes)
    transcript = encode_fields(
        b"aniCe guest pairing v1",
        b"\x01",
        rendezvous,
        ttl_bytes,
        port_bytes,
        client_nonce,
        server_nonce,
        client_pub,
        server_pub,
    )
    transcript_hash = sha256(transcript)

    ecdh_secret = client_key.exchange(ec.ECDH(), server_key.public_key())
    bootstrap_info = encode_fields(b"aniCe guest qr bootstrap v1", transcript_hash)
    bootstrap_key = hkdf_derive(ecdh_secret, psk, bootstrap_info, 32)

    def guest_derive(k: bytes, label: bytes, h: bytes) -> bytes:
        return hkdf_derive(k, h, b"aniCe guest pairing v1 " + label, 32)

    server_auth_key = guest_derive(bootstrap_key, b"server-auth", transcript_hash)
    client_auth_key = guest_derive(bootstrap_key, b"client-auth", transcript_hash)
    confirm_key = guest_derive(bootstrap_key, b"channel-confirm", transcript_hash)
    c2s_key = guest_derive(bootstrap_key, b"client-to-server", transcript_hash)

    server_mac = hmac.digest(server_auth_key, transcript, "sha256")
    client_mac = hmac.digest(client_auth_key, transcript, "sha256")
    confirmation = hmac.digest(confirm_key, transcript, "sha256")

    counter = bytes(8)
    aad = encode_fields(b"aniCe guest pairing encrypted v1", transcript_hash, b"\x01", counter)
    encrypted_approval = b"\x07" + encode_fields(counter, AESGCM(c2s_key).encrypt(bytes(12), b"\x0c", aad))

    # Verify domain separation against Pairing v1 for identical inputs
    v1_transcript = encode_fields(
        b"aniCe pairing v1", b"\x01", rendezvous, client_nonce, server_nonce, client_pub, server_pub
    )
    v1_hash = sha256(v1_transcript)
    v1_bootstrap = hkdf_derive(ecdh_secret, psk, encode_fields(b"aniCe qr bootstrap v1", v1_hash), 32)
    if v1_hash == transcript_hash or v1_bootstrap == bootstrap_key:
        raise ValueError("Guest crypto failed domain separation check against Pairing v1")

    client_identity_json = json.dumps(
        {
            "identitySchemaVersion": 1,
            "deviceId": "00000000-0000-4000-8000-000000000001",
            "deviceName": "Guest Android",
            "platform": "android",
            "algorithm": "ECDSA_P256_SHA256",
            "publicKey": base64.b64encode(client_pub).decode("ascii"),
            "fingerprint": sha256(client_pub).hex(),
        },
        separators=(",", ":"),
        sort_keys=True,
    )
    server_identity_json = json.dumps(
        {
            "identitySchemaVersion": 1,
            "deviceId": "00000000-0000-4000-8000-000000000002",
            "deviceName": "Host Mac",
            "platform": "macos",
            "algorithm": "ECDSA_P256_SHA256",
            "publicKey": base64.b64encode(server_pub).decode("ascii"),
            "fingerprint": mac_fp.hex(),
        },
        separators=(",", ":"),
        sort_keys=True,
    )
    client_id_bytes = client_identity_json.encode("utf-8")
    server_id_bytes = server_identity_json.encode("utf-8")

    client_proof_input = encode_fields(
        b"aniCe guest proof v1",
        transcript_hash,
        client_id_bytes,
        server_id_bytes,
        ttl_bytes,
        port_bytes,
        b"\x01",
    )
    server_proof_input = encode_fields(
        b"aniCe guest proof v1",
        transcript_hash,
        client_id_bytes,
        server_id_bytes,
        ttl_bytes,
        port_bytes,
        b"\x02",
    )
    # Deterministic fixed-k check is not needed; verify generated DER signatures against public keys in oracle
    client_proof_sig = client_key.sign(client_proof_input, ec.ECDSA(hashes.SHA256()))
    server_proof_sig = server_key.sign(server_proof_input, ec.ECDSA(hashes.SHA256()))
    client_key.public_key().verify(client_proof_sig, client_proof_input, ec.ECDSA(hashes.SHA256()))
    server_key.public_key().verify(server_proof_sig, server_proof_input, ec.ECDSA(hashes.SHA256()))

    # PIN context trace
    pin_context = encode_fields(
        b"aniCe guest pin bootstrap v1",
        b"\x02",
        rendezvous,
        ttl_bytes,
        port_bytes,
        client_nonce,
        server_nonce,
    )
    pin_hash = sha256(pin_context)
    synthetic_opaque_session_key = bytes(range(64))
    pin_bootstrap_key = hkdf_derive(synthetic_opaque_session_key, pin_hash, b"aniCe guest pin bootstrap v1", 32)
    pin_server_auth = guest_derive(pin_bootstrap_key, b"server-auth", pin_hash)
    pin_client_auth = guest_derive(pin_bootstrap_key, b"client-auth", pin_hash)
    pin_confirm = guest_derive(pin_bootstrap_key, b"channel-confirm", pin_hash)
    pin_c2s = guest_derive(pin_bootstrap_key, b"client-to-server", pin_hash)
    pin_s2c = guest_derive(pin_bootstrap_key, b"server-to-client", pin_hash)

    return {
        "fixtureVersion": 1,
        "validQR": valid_qrs,
        "invalidQR": invalid_qrs,
        "validFrames": valid_frames,
        "invalidFrames": invalid_frames,
        "qrCrypto": {
            "ttlMinutes": ttl_minutes,
            "bootstrapPort": bootstrap_port,
            "sessionPort": session_port,
            "rendezvousHex": rendezvous.hex(),
            "secretHex": psk.hex(),
            "macFingerprintHex": mac_fp.hex(),
            "clientNonceHex": client_nonce.hex(),
            "serverNonceHex": server_nonce.hex(),
            "clientPublicHex": client_pub.hex(),
            "serverPublicHex": server_pub.hex(),
            "invitationHex": invitation.hex(),
            "transcriptHex": transcript.hex(),
            "transcriptHashHex": transcript_hash.hex(),
            "sharedSecretHex": ecdh_secret.hex(),
            "bootstrapKeyHex": bootstrap_key.hex(),
            "serverMacHex": server_mac.hex(),
            "clientMacHex": client_mac.hex(),
            "confirmationHex": confirmation.hex(),
            "encryptedApprovalHex": encrypted_approval.hex(),
            "clientIdentityJson": client_identity_json,
            "serverIdentityJson": server_identity_json,
            "clientProofInputHex": client_proof_input.hex(),
            "serverProofInputHex": server_proof_input.hex(),
        },
        "pinCrypto": {
            "method": 2,
            "ttlMinutes": ttl_minutes,
            "sessionPort": session_port,
            "contextHex": pin_context.hex(),
            "transcriptHashHex": pin_hash.hex(),
            "syntheticOpaqueSessionKeyHex": synthetic_opaque_session_key.hex(),
            "bootstrapKeyHex": pin_bootstrap_key.hex(),
            "serverAuthKeyHex": pin_server_auth.hex(),
            "clientAuthKeyHex": pin_client_auth.hex(),
            "confirmKeyHex": pin_confirm.hex(),
            "c2sKeyHex": pin_c2s.hex(),
            "s2cKeyHex": pin_s2c.hex(),
        },
    }


def validate_vectors(rows: dict) -> None:
    if len(rows["validQR"]) < 5:
        raise ValueError("validQR inventory shrank")
    if len(rows["invalidQR"]) < 15:
        raise ValueError("invalidQR inventory shrank")
    if len(rows["validFrames"]) < 4:
        raise ValueError("validFrames inventory shrank")
    if len(rows["invalidFrames"]) < 12:
        raise ValueError("invalidFrames inventory shrank")

    for row in rows["validQR"]:
        decoded = decode_guest_qr(row["text"])
        if decoded["ttlMinutes"] != row["ttlMinutes"] or len(decoded["ipv4Hex"]) != row["ipv4Count"]:
            raise ValueError("validQR mismatch: " + row["name"])
    for row in rows["invalidQR"]:
        try:
            decode_guest_qr(row["text"])
        except ValueError as err:
            if str(err) != row["reason"]:
                raise ValueError(f"invalidQR reason mismatch for {row['name']}: got {err}, want {row['reason']}")
        else:
            raise ValueError("invalidQR unexpectedly accepted: " + row["name"])

    for row in rows["validFrames"]:
        oracle_bootstrap_frame(bytes.fromhex(row["frameHex"]))
    for row in rows["invalidFrames"]:
        try:
            oracle_bootstrap_frame(bytes.fromhex(row["frameHex"]))
        except ValueError as err:
            if str(err) != row["reason"]:
                raise ValueError(f"invalidFrame reason mismatch for {row['name']}: got {err}, want {row['reason']}")
        else:
            raise ValueError("invalidFrame unexpectedly accepted: " + row["name"])


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    rows = generate_vectors()
    validate_vectors(rows)
    destination = Path(__file__).with_name("guest-lan-vectors.json")
    rendered = json.dumps(rows, indent=2) + "\n"
    if args.check:
        if destination.read_text() != rendered:
            raise SystemExit("Guest LAN fixtures differ; regenerate them and review the diff.")
        print("Guest LAN fixtures: %d validQR, %d invalidQR, %d validFrames, %d invalidFrames; independent oracle passed" % (
            len(rows["validQR"]), len(rows["invalidQR"]), len(rows["validFrames"]), len(rows["invalidFrames"])
        ))
    else:
        destination.write_text(rendered)
        print(f"Wrote test vectors to {destination}")


if __name__ == "__main__":
    main()

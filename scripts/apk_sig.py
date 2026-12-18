#!/usr/bin/env python3
"""Print KernelSU's expected certificate size and SHA-256 for an APK signer."""

import hashlib
import struct
import sys
from pathlib import Path

APK_SIG_MAGIC = b"APK Sig Block 42"
V2_SCHEME_ID = 0x7109871A
V3_SCHEME_ID = 0xF05368C0


def uint32(data, offset):
    if offset < 0 or offset + 4 > len(data):
        raise ValueError("truncated 32-bit field")
    return struct.unpack_from("<I", data, offset)[0]


def uint64(data, offset):
    if offset < 0 or offset + 8 > len(data):
        raise ValueError("truncated 64-bit field")
    return struct.unpack_from("<Q", data, offset)[0]


def length_prefixed(data, offset):
    size = uint32(data, offset)
    start = offset + 4
    end = start + size
    if end > len(data):
        raise ValueError("length-prefixed field exceeds its container")
    return data[start:end], end


def signer_certificate(value):
    signers, _ = length_prefixed(value, 0)
    signer, _ = length_prefixed(signers, 0)

    signed_data, _ = length_prefixed(signer, 0)
    _, offset = length_prefixed(signed_data, 0)
    certificates, _ = length_prefixed(signed_data, offset)
    certificate, _ = length_prefixed(certificates, 0)
    if not certificate:
        raise ValueError("empty signer certificate")
    return certificate


def signing_certificate(data):
    eocd = data.rfind(b"PK\x05\x06")
    if eocd < 0 or eocd + 20 > len(data):
        raise ValueError("ZIP end record not found")
    cd_offset = uint32(data, eocd + 16)
    if cd_offset > len(data):
        raise ValueError("central directory is outside the file")

    magic = data.rfind(APK_SIG_MAGIC, 0, cd_offset)
    if magic < 24 or magic + len(APK_SIG_MAGIC) != cd_offset:
        raise ValueError("APK signing block is not adjacent to the central directory")

    block_size = uint64(data, magic - 8)
    block_start = cd_offset - block_size - 8
    pair_offset = cd_offset - block_size
    pairs_end = magic - 8
    if block_size < 24 or block_start < 0 or pair_offset < block_start + 8 or pair_offset > pairs_end:
        raise ValueError("invalid APK signing block size")
    if uint64(data, block_start) != block_size:
        raise ValueError("APK signing block header and footer sizes differ")

    offset = pair_offset
    while offset < pairs_end:
        pair_size = uint64(data, offset)
        offset += 8
        if pair_size < 4 or offset + pair_size > pairs_end:
            raise ValueError("invalid APK signing block pair")
        pair_id = uint32(data, offset)
        value = data[offset + 4:offset + pair_size]
        offset += pair_size
        if pair_id in (V2_SCHEME_ID, V3_SCHEME_ID):
            return signer_certificate(value)
    raise ValueError("APK has no v2/v3 signature scheme")


def main(path):
    try:
        cert = signing_certificate(Path(path).read_bytes())
    except (OSError, ValueError, struct.error):
        return 1
    print(f"0x{len(cert):04x} {hashlib.sha256(cert).hexdigest()}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]) if len(sys.argv) == 2 else 2)

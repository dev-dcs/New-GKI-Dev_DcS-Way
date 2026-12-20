#!/usr/bin/env python3
"""Print KernelSU's expected certificate size and SHA-256 for an APK signer.

With --manager it also applies the kernel's manager rule: the signing block may
hold exactly one v2 scheme entry plus verity padding and nothing else, and the
signer certificate has to fit the kernel's read limit, or the throne tracker
never crowns the app.
"""

import hashlib
import struct
import sys
from pathlib import Path

APK_SIG_MAGIC = b"APK Sig Block 42"
V2_SCHEME_ID = 0x7109871A
V3_SCHEME_ID = 0xF05368C0
VERITY_PADDING_ID = 0x42726577
KERNEL_CERT_MAX = 2048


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


def signing_block_pairs(data):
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

    pairs = []
    offset = pair_offset
    while offset < pairs_end:
        pair_size = uint64(data, offset)
        offset += 8
        if pair_size < 4 or offset + pair_size > pairs_end:
            raise ValueError("invalid APK signing block pair")
        pairs.append((uint32(data, offset), data[offset + 4:offset + pair_size]))
        offset += pair_size
    return pairs


def signing_certificate(data):
    for pair_id, value in signing_block_pairs(data):
        if pair_id in (V2_SCHEME_ID, V3_SCHEME_ID):
            return signer_certificate(value)
    raise ValueError("APK has no v2/v3 signature scheme")


def manager_block_problems(data):
    ids = [pair_id for pair_id, _ in signing_block_pairs(data)]
    problems = [f"block 0x{i:08x} is not v2 or verity padding" for i in ids
                if i not in (V2_SCHEME_ID, VERITY_PADDING_ID)]
    if ids.count(V2_SCHEME_ID) != 1:
        problems.append(f"{ids.count(V2_SCHEME_ID)} v2 scheme blocks, the kernel wants exactly 1")
    else:
        size = len(signer_certificate(next(v for i, v in signing_block_pairs(data) if i == V2_SCHEME_ID)))
        if size > KERNEL_CERT_MAX:
            problems.append(f"certificate is {size} bytes, the kernel reads at most {KERNEL_CERT_MAX}")
    return problems


def main(path, manager=False):
    try:
        data = Path(path).read_bytes()
        cert = signing_certificate(data)
        problems = manager_block_problems(data) if manager else []
    except (OSError, ValueError, struct.error):
        return 1
    print(f"0x{len(cert):04x} {hashlib.sha256(cert).hexdigest()}")
    for problem in problems:
        print(f"kernel rejects this manager: {problem}", file=sys.stderr)
    return 3 if problems else 0


if __name__ == "__main__":
    args = sys.argv[1:]
    manager = args[:1] == ["--manager"]
    if manager:
        args = args[1:]
    sys.exit(main(args[0], manager) if len(args) == 1 else 2)

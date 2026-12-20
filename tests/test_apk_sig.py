import hashlib
import importlib.util
import struct
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts/apk_sig.py"
spec = importlib.util.spec_from_file_location("apk_sig", SCRIPT)
apk_sig = importlib.util.module_from_spec(spec)
spec.loader.exec_module(apk_sig)


SHIM = ROOT / "mosey/enabler/payload/MoseyBridgeShim.apk"


def write_signing_block(data, pairs):
    eocd = data.rfind(b"PK\x05\x06")
    cd_offset = struct.unpack_from("<I", data, eocd + 16)[0]
    block_start = cd_offset - struct.unpack_from("<Q", data, cd_offset - 24)[0] - 8
    body = b"".join(struct.pack("<QI", len(value) + 4, pair_id) + value for pair_id, value in pairs)
    size = len(body) + 24
    block = struct.pack("<Q", size) + body + struct.pack("<Q", size) + apk_sig.APK_SIG_MAGIC
    out = bytearray(data[:block_start] + block + data[cd_offset:])
    struct.pack_into("<I", out, out.rfind(b"PK\x05\x06") + 16, block_start + len(block))
    return bytes(out)


def rebuild_signing_block(data, keep):
    return write_signing_block(data, [p for p in apk_sig.signing_block_pairs(data) if keep(p[0])])


def with_extra_block(data, pair_id, payload=b"\0" * 16):
    return write_signing_block(data, apk_sig.signing_block_pairs(data) + [(pair_id, payload)])


class ApkSignatureTests(unittest.TestCase):
    def test_bundled_apk_signer_matches_the_original_parser_result(self):
        cert = apk_sig.signing_certificate(
            (ROOT / "mosey/enabler/payload/MoseyBridgeShim.apk").read_bytes()
        )

        self.assertEqual(len(cert), 0x030B)
        self.assertEqual(
            hashlib.sha256(cert).hexdigest(),
            "581d438f00adca8b60ffd36d3b3586ea5a142f9fab49b2c20ba1af56a7a2678c",
        )

    def test_unsigned_zip_is_rejected(self):
        with tempfile.NamedTemporaryFile(suffix=".apk") as source:
            with zipfile.ZipFile(source, "w") as archive:
                archive.writestr("AndroidManifest.xml", "not signed")
            source.flush()
            self.assertEqual(apk_sig.main(source.name), 1)

    def test_invalid_signing_block_sizes_are_rejected(self):
        data = bytearray((ROOT / "mosey/enabler/payload/MoseyBridgeShim.apk").read_bytes())
        magic = data.rfind(apk_sig.APK_SIG_MAGIC)
        self.assertGreater(magic, 0)

        for size in (0, 1, 23, 2**64 - 1):
            with self.subTest(size=size):
                malformed = bytearray(data)
                struct.pack_into("<Q", malformed, magic - 8, size)
                with self.assertRaises(ValueError):
                    apk_sig.signing_certificate(malformed)

    def test_manager_rule_accepts_only_v2_and_padding(self):
        v2_only = rebuild_signing_block(SHIM.read_bytes(), lambda i: i != apk_sig.V3_SCHEME_ID)
        self.assertEqual(apk_sig.manager_block_problems(v2_only), [])
        self.assertEqual(len(apk_sig.signing_certificate(v2_only)), 0x030B)

    def test_manager_rule_rejects_the_agp_dependency_info_block(self):
        v2_only = rebuild_signing_block(SHIM.read_bytes(), lambda i: i != apk_sig.V3_SCHEME_ID)
        with_deps = with_extra_block(v2_only, 0x504B4453)
        self.assertEqual(len(apk_sig.signing_certificate(with_deps)), 0x030B)
        self.assertEqual(
            apk_sig.manager_block_problems(with_deps),
            ["block 0x504b4453 is not v2 or verity padding"],
        )
        with tempfile.NamedTemporaryFile(suffix=".apk") as source:
            source.write(with_deps)
            source.flush()
            self.assertEqual(apk_sig.main(source.name), 0)
            self.assertEqual(apk_sig.main(source.name, manager=True), 3)

    def test_manager_rule_rejects_a_v3_block(self):
        self.assertIn(
            "block 0xf05368c0 is not v2 or verity padding",
            apk_sig.manager_block_problems(SHIM.read_bytes()),
        )

    def test_manager_rule_refuses_a_certificate_longer_than_the_kernel_reads(self):
        v2_only = rebuild_signing_block(SHIM.read_bytes(), lambda i: i != apk_sig.V3_SCHEME_ID)
        with mock.patch.object(apk_sig, "KERNEL_CERT_MAX", 0x030A):
            self.assertEqual(
                apk_sig.manager_block_problems(v2_only),
                ["certificate is 779 bytes, the kernel reads at most 778"],
            )
        with mock.patch.object(apk_sig, "KERNEL_CERT_MAX", 0x030B):
            self.assertEqual(apk_sig.manager_block_problems(v2_only), [])

    def test_manager_rule_wants_exactly_one_v2_block(self):
        no_v2 = rebuild_signing_block(SHIM.read_bytes(), lambda i: i == apk_sig.VERITY_PADDING_ID)
        self.assertIn("0 v2 scheme blocks, the kernel wants exactly 1", apk_sig.manager_block_problems(no_v2))

    def test_empty_input_returns_failure(self):
        with tempfile.NamedTemporaryFile() as source:
            self.assertEqual(apk_sig.main(source.name), 1)


if __name__ == "__main__":
    unittest.main()

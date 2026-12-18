import hashlib
import importlib.util
import struct
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts/apk_sig.py"
spec = importlib.util.spec_from_file_location("apk_sig", SCRIPT)
apk_sig = importlib.util.module_from_spec(spec)
spec.loader.exec_module(apk_sig)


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

    def test_empty_input_returns_failure(self):
        with tempfile.NamedTemporaryFile() as source:
            self.assertEqual(apk_sig.main(source.name), 1)


if __name__ == "__main__":
    unittest.main()

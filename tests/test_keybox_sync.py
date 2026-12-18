import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "integrity/keybox-autopilot/scripts/keybox_sync.sh"
KEYBOX = """<Keybox>
<Key algorithm="ecdsa">
<PrivateKey>private-material</PrivateKey>
<Certificate>-----BEGIN CERTIFICATE-----
test-certificate
-----END CERTIFICATE-----</Certificate>
</Key>
</Keybox>
"""


class KeyboxSyncTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.base = Path(self.temp.name)
        self.data = self.base / "data"
        self.store = self.base / "store"
        self.bin = self.base / "bin"
        self.data.mkdir()
        self.store.mkdir()
        self.bin.mkdir()
        self.keybox = self.store / "keybox.xml"
        self.target = self.store / "target.txt"
        self.keybox.write_text("known-good")
        self.config = self.data / "config"

        curl = self.bin / "curl"
        curl.write_text("""#!/bin/sh
out=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = "-o" ]; then out="$2"; shift 2; else shift; fi
done
case "$out" in
  */.incoming.xml|*/.incoming.xml.part.*) cat "$TEST_KEYBOX_SOURCE" > "$out"; exit 0 ;;
  */.status.json|*/.status.json.part.*) exit "${TEST_STATUS_RC:-1}" ;;
esac
exit 1
""")
        curl.chmod(0o755)
        wget = self.bin / "wget"
        wget.write_text("#!/bin/sh\nexit 1\n")
        wget.chmod(0o755)
        busybox = self.bin / "busybox"
        busybox.write_text("""#!/bin/sh
out=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = "-O" ]; then out="$2"; shift 2; else shift; fi
done
case "$out" in
  */.incoming.xml|*/.incoming.xml.part.*) cat "$TEST_KEYBOX_SOURCE" > "$out"; exit 0 ;;
  */.status.json|*/.status.json.part.*) exit "${TEST_STATUS_RC:-1}" ;;
esac
exit 1
""")
        busybox.chmod(0o755)
        self.source = self.base / "source.xml"
        self.source.write_text(KEYBOX)

    def tearDown(self):
        self.temp.cleanup()

    def sync(self, revocation):
        self.config.write_text(f"""SOURCE_URL=\"https://example.test/keybox.xml\"
REFRESH_HOURS=0
APPLY_RECOMMENDED=0
CHECK_REVOCATION={revocation}
KEYBOX_DEST=\"{self.keybox}\"
TARGET_DEST=\"{self.target}\"
""")
        env = os.environ.copy()
        env.update({
            "PATH": f"{self.bin}:/usr/bin:/bin",
            "KEYBOX_AUTOPILOT_DATA": str(self.data),
            "TEST_KEYBOX_SOURCE": str(self.source),
            "TEST_STATUS_RC": "1",
        })
        return subprocess.run(
            ["sh", str(SCRIPT), "now"],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_revocation_outage_preserves_known_good_keybox(self):
        done = self.sync(1)

        self.assertNotEqual(done.returncode, 0)
        self.assertEqual(self.keybox.read_text(), "known-good")
        self.assertFalse((self.data / "keybox.pending.xml").exists())
        self.assertIn("could not fetch attestation status", (self.data / "autopilot.log").read_text())
        self.assertEqual(stat.S_IMODE(self.data.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((self.data / "autopilot.log").stat().st_mode), 0o600)

    def test_explicitly_disabled_check_retains_offline_install_behavior(self):
        done = self.sync(0)

        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.keybox.read_text(), KEYBOX)
        self.assertEqual(stat.S_IMODE(self.keybox.stat().st_mode), 0o600)


if __name__ == "__main__":
    unittest.main()

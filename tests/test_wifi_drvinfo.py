import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APPLY = ROOT / "kernel-patches" / "wifi-drvinfo" / "apply.sh"
IOCTL = "static int\nethtool_get_drvinfo(void)\n{\n\tif (ops->get_drvinfo) {\n\t}\n}\n"
GUARDED = "if (ops->get_drvinfo && (!dev->ieee80211_ptr || dev->dev.parent)) {"


class WifiDrvinfoTest(unittest.TestCase):
    def tree(self, ioctl=IOCTL):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        source = Path(tmp.name) / "net" / "ethtool" / "ioctl.c"
        source.parent.mkdir(parents=True)
        source.write_text(ioctl)
        return Path(tmp.name), source

    def apply(self, root):
        return subprocess.run(["sh", str(APPLY), str(root)], capture_output=True, text=True)

    def test_adds_the_guard_and_is_safe_to_repeat(self):
        root, source = self.tree()
        for _ in range(2):
            self.assertEqual(self.apply(root).returncode, 0)
            self.assertEqual(source.read_text(), IOCTL.replace("if (ops->get_drvinfo) {", GUARDED))

    def test_unknown_layout_stops_the_build_and_changes_nothing(self):
        for text in ("int other;\n", IOCTL + IOCTL):
            root, source = self.tree(text)
            self.assertEqual(self.apply(root).returncode, 1)
            self.assertEqual(source.read_text(), text)

    def test_missing_source_stops_the_build(self):
        with tempfile.TemporaryDirectory() as empty:
            self.assertEqual(self.apply(empty).returncode, 1)

    def test_does_not_depend_on_cfg80211_being_enabled(self):
        self.assertNotIn("CONFIG_CFG80211", APPLY.read_text())

    def test_every_gki_workflow_applies_it_before_configuring(self):
        found = 0
        for wf in sorted((ROOT / ".github" / "workflows").glob("*.yml")):
            text = wf.read_text()
            if "- name: Configure Kernel (`gki_defconfig`" not in text:
                continue
            found += 1
            self.assertIn("wifi-drvinfo/apply.sh", text, wf.name)
            self.assertLess(text.index("wifi-drvinfo/apply.sh"), text.index("- name: Configure Kernel ("), wf.name)
        self.assertGreaterEqual(found, 10)
        self.assertIn("wifi-drvinfo/apply.sh", (ROOT / ".github/scripts/unified/patches.sh").read_text())


if __name__ == "__main__":
    unittest.main()

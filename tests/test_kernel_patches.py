import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
USB = ROOT / "kernel-patches" / "usb-hardening"
HEADER = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")


def hunks(path):
    found, current = [], None
    for line in path.read_text().split("\n"):
        m = HEADER.match(line)
        if m:
            current = {"old": int(m.group(2) or 1), "new": int(m.group(4) or 1), "body": []}
            found.append(current)
        elif line.startswith("diff --git"):
            current = None
        elif current is not None:
            current["body"].append(line)
    for h in found:
        while h["body"] and h["body"][-1] == "":
            h["body"].pop()
    return found


class UsbPatchTest(unittest.TestCase):
    PATCHES = sorted(USB.glob("000*.patch"))

    def test_hunk_headers_match_their_bodies(self):
        self.assertEqual(len(self.PATCHES), 2)
        for patch in self.PATCHES:
            for h in hunks(patch):
                old = sum(1 for l in h["body"] if l.startswith((" ", "-")) or l == "")
                new = sum(1 for l in h["body"] if l.startswith((" ", "+")) or l == "")
                self.assertEqual((old, new), (h["old"], h["new"]), patch.name)

    def test_both_switches_latch_at_two(self):
        for patch, name in zip(self.PATCHES, ("deny_new_usb", "deny_usb_gadget")):
            text = patch.read_text()
            self.assertIn(f"+	if (write && {name} == 2)", text)
            self.assertIn("+		.extra2		= SYSCTL_TWO,", text)
            self.assertNotIn("SYSCTL_ONE", text)


if __name__ == "__main__":
    unittest.main()

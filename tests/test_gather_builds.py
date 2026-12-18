import importlib.util
import io
import os
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / ".github/scripts/release/gather_builds.py"
os.environ.setdefault("GITHUB_REPOSITORY", "owner/repository")
spec = importlib.util.spec_from_file_location("gather_builds", SCRIPT)
gather = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gather)


def zip_bytes(entries):
    output = io.BytesIO()
    with zipfile.ZipFile(output, "w") as archive:
        for name, content in entries.items():
            archive.writestr(name, content)
    return output.getvalue()


class GatherBuildsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.base = Path(self.temp.name)
        gather.WORK = self.base / "work"
        gather.WORK.mkdir()
        self.run = {"id": 42}
        self.artifact = {"id": 7, "name": "kernel-AnyKernel3"}

    def tearDown(self):
        self.temp.cleanup()

    def download(self, payload):
        def fake_run(args, **kwargs):
            if args[:2] == ["gh", "api"]:
                kwargs["stdout"].write(payload)
                return subprocess.CompletedProcess(args, 0, stderr="")
            raise AssertionError(f"unexpected command: {args}")

        destination = self.base / "destination"
        with mock.patch.object(gather.subprocess, "run", side_effect=fake_run):
            ok = gather.fetch(self.run, self.artifact, destination)
        self.assertTrue(ok)
        return destination

    def test_raw_anykernel_zip_without_artifact_suffix_stays_flashable(self):
        payload = zip_bytes({
            "anykernel.sh": "echo flash",
            "META-INF/com/google/android/update-binary": "binary",
            "Image": b"kernel",
        })

        destination = self.download(payload)

        output = destination / "kernel-AnyKernel3.zip"
        self.assertEqual(output.read_bytes(), payload)
        self.assertFalse((destination / "anykernel.sh").exists())

    def test_raw_apk_without_artifact_suffix_stays_an_apk(self):
        self.artifact["name"] = "FinaSU-Manager"
        payload = zip_bytes({"AndroidManifest.xml": "manifest", "classes.dex": "dex"})

        destination = self.download(payload)

        self.assertEqual((destination / "FinaSU-Manager.apk").read_bytes(), payload)

    def test_github_wrapped_zip_is_unwrapped(self):
        self.artifact["name"] = "kernel.zip"
        payload = zip_bytes({"kernel.zip": b"flashable"})

        destination = self.download(payload)

        self.assertEqual((destination / "kernel.zip").read_bytes(), b"flashable")
        self.assertFalse((gather.WORK / "payload.bin").exists())

    def test_archive_member_cannot_escape_destination(self):
        payload = zip_bytes({"../outside.txt": "blocked"})
        with self.assertRaisesRegex(ValueError, "escapes its destination"):
            self.download(payload)
        self.assertFalse((self.base / "outside.txt").exists())

    def test_archive_symlinks_are_rejected(self):
        payload = io.BytesIO()
        with zipfile.ZipFile(payload, "w") as archive:
            link = zipfile.ZipInfo("linked-file")
            link.create_system = 3
            link.external_attr = 0o120777 << 16
            archive.writestr(link, "/etc/passwd")
        with self.assertRaisesRegex(ValueError, "unsupported symlink"):
            self.download(payload.getvalue())


if __name__ == "__main__":
    unittest.main()

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / ".github/actions/upload-flat/plan.py"


class UploadFlatTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.base = Path(self.temp.name)
        self.workspace = self.base / "workspace"
        self.runner_temp = self.base / "runner"
        self.workspace.mkdir()
        self.runner_temp.mkdir()
        self.output = self.base / "github-output"
        self.output.touch()

    def tearDown(self):
        self.temp.cleanup()

    def run_plan(self, paths, name="kernel-AnyKernel3", when_empty="warn"):
        env = os.environ.copy()
        env.update({
            "ARTIFACT_NAME": name,
            "ARTIFACT_PATHS": paths,
            "IF_NO_FILES_FOUND": when_empty,
            "GITHUB_WORKSPACE": str(self.workspace),
            "GITHUB_OUTPUT": str(self.output),
            "RUNNER_TEMP": str(self.runner_temp),
        })
        done = subprocess.run(
            [sys.executable, str(SCRIPT)],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        outputs = {}
        for line in self.output.read_text().splitlines():
            key, separator, value = line.partition("=")
            if separator:
                outputs[key] = value
        return done, outputs

    def test_each_file_gets_a_unique_staged_name(self):
        (self.workspace / "kernel-AnyKernel3.zip").write_bytes(b"first")
        (self.workspace / "notes.txt").write_text("second")

        done, outputs = self.run_plan("*.zip\nnotes.txt")

        self.assertEqual(done.returncode, 0, done.stderr)
        first, second = Path(outputs["file1"]), Path(outputs["file2"])
        self.assertEqual(first.name, "kernel-AnyKernel3.zip")
        self.assertNotEqual(first.name, second.name)
        self.assertEqual(first.read_bytes(), b"first")
        self.assertEqual(second.read_text(), "second")

    def test_same_named_files_are_disambiguated(self):
        for directory in ("one", "two"):
            path = self.workspace / directory
            path.mkdir()
            (path / "module.zip").write_text(directory)

        done, outputs = self.run_plan("one\n two", name="bundle")

        self.assertEqual(done.returncode, 0, done.stderr)
        first, second = Path(outputs["file1"]), Path(outputs["file2"])
        self.assertNotEqual(first.name, second.name)
        self.assertEqual(first.read_text(), "one")
        self.assertEqual(second.read_text(), "two")

    def test_symlinks_in_a_folder_are_not_uploaded(self):
        folder = self.workspace / "out"
        folder.mkdir()
        (folder / "real.zip").write_text("real")
        (folder / "link.zip").symlink_to("/etc/hostname")

        done, outputs = self.run_plan("out")

        self.assertEqual(done.returncode, 0, done.stderr)
        staged = [Path(v) for k, v in outputs.items() if k.startswith("file")]
        self.assertEqual(len(staged), 1)
        self.assertEqual(staged[0].read_text(), "real")

    def test_more_than_six_files_use_the_bundled_artifact(self):
        for index in range(7):
            (self.workspace / f"file-{index}.txt").write_text(str(index))

        done, outputs = self.run_plan("*.txt")

        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(outputs["bundle"], "true")
        self.assertNotIn("file1", outputs)

    def test_error_on_empty_selection(self):
        done, _ = self.run_plan("missing.zip", when_empty="error")

        self.assertNotEqual(done.returncode, 0)
        self.assertIn("No files were found", done.stdout)

    def test_composite_action_uploads_every_slot_unzipped(self):
        action = (ROOT / ".github/actions/upload-flat/action.yml").read_text()
        for slot in range(1, 7):
            self.assertIn(f"path: ${{{{ steps.plan.outputs.file{slot} }}}}", action)
        self.assertEqual(action.count("archive: false"), 6)

if __name__ == "__main__":
    unittest.main()

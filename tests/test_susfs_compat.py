import importlib.util
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("susfs_compat", ROOT / "scripts/susfs_compat.py")
susfs_compat = importlib.util.module_from_spec(spec)
spec.loader.exec_module(susfs_compat)

OLD_TREE = """#include <linux/fs_context.h>
#include <linux/shmem_fs.h>
#include <linux/mnt_idmapping.h>

#include "pnode.h"
#include "internal.h"

/* Maximum number of mounts in a mount namespace */
static unsigned int sysctl_mount_max __read_mostly = 100000;

static unsigned int m_hash_mask __read_mostly;
"""

PATCH = "\n".join([
    "diff --git a/fs/namespace.c b/fs/namespace.c",
    "--- a/fs/namespace.c",
    "+++ b/fs/namespace.c",
    "@@ -1,12 +1,19 @@",
    " #include <linux/fs_context.h>",
    " #include <linux/shmem_fs.h>",
    " #include <linux/mnt_idmapping.h>",
    "+#ifdef CONFIG_KSU_SUSFS",
    "+#include <linux/susfs_def.h>",
    "+#endif",
    " ",
    " #include \"pnode.h\"",
    " #include \"internal.h\"",
    " #include <trace/hooks/blk.h>",
    " ",
    "+#ifdef CONFIG_KSU_SUSFS_SUS_MOUNT",
    "+#define CL_COPY_MNT_NS BIT(25)",
    "+#endif",
    "+",
    " /* Maximum number of mounts in a mount namespace */",
    " static unsigned int sysctl_mount_max __read_mostly = 100000;",
    " ",
    " static unsigned int m_hash_mask __read_mostly;",
    "",
])


class SusfsCompatTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        (self.tmp / "fs").mkdir()
        (self.tmp / "fs/namespace.c").write_text(OLD_TREE)
        (self.tmp / "in.patch").write_text(PATCH)

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def patch(self, name, dry=True):
        args = ["patch", "-p1", "--forward", "-s", "-i", str(self.tmp / name)]
        return subprocess.run(args + (["--dry-run"] if dry else []), cwd=self.tmp, capture_output=True).returncode

    def test_original_does_not_fit_the_older_tree(self):
        self.assertNotEqual(self.patch("in.patch"), 0)

    def test_missing_vendor_hook_context_is_dropped_and_the_patch_applies(self):
        rc = susfs_compat.main(["x", str(self.tmp / "in.patch"), str(self.tmp), str(self.tmp / "fit.patch")])
        self.assertEqual(rc, 0)
        fitted = (self.tmp / "fit.patch").read_text()
        self.assertIn("@@ -1,11 +1,18 @@", fitted)
        self.assertNotIn("trace/hooks/blk.h", fitted)
        self.assertEqual(self.patch("fit.patch", dry=False), 0)
        self.assertIn("#include <linux/susfs_def.h>", (self.tmp / "fs/namespace.c").read_text())

    def test_added_and_removed_lines_never_change(self):
        fitted, _ = susfs_compat.fit(PATCH, self.tmp)
        changes = lambda text: [l for l in text.splitlines() if l[:1] in "+-" and not l.startswith(("+++", "---"))]
        self.assertEqual(changes(fitted), changes(PATCH))

    def test_context_present_in_the_tree_is_kept(self):
        (self.tmp / "fs/namespace.c").write_text(OLD_TREE.replace('"internal.h"\n', '"internal.h"\n#include <trace/hooks/blk.h>\n'))
        rc = susfs_compat.main(["x", str(self.tmp / "in.patch"), str(self.tmp), str(self.tmp / "fit.patch")])
        self.assertEqual(rc, 1)
        self.assertFalse((self.tmp / "fit.patch").exists())
        self.assertEqual(self.patch("in.patch"), 0)

    def test_bare_empty_context_lines_count_as_blank_context(self):
        bare = PATCH.replace("\n \n", "\n\n")
        fitted, dropped = susfs_compat.fit(bare, self.tmp)
        self.assertEqual(dropped, ["fs/namespace.c: #include <trace/hooks/blk.h>"])
        self.assertIn("@@ -1,11 +1,18 @@", fitted)
        self.assertTrue(fitted.endswith(" static unsigned int m_hash_mask __read_mostly;\n"))

    def test_other_missing_context_is_never_dropped(self):
        (self.tmp / "fs/namespace.c").write_text(OLD_TREE.replace('#include "internal.h"\n', ""))
        fitted, dropped = susfs_compat.fit(PATCH, self.tmp)
        self.assertIn(' #include "internal.h"', fitted)
        self.assertEqual(dropped, ["fs/namespace.c: #include <trace/hooks/blk.h>"])


if __name__ == "__main__":
    unittest.main()

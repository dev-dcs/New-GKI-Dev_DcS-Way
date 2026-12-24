import importlib.util
import json
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HARDENING = ROOT / "kernel-patches" / "hardening"
spec = importlib.util.spec_from_file_location("hardening_config", ROOT / "scripts/hardening_config.py")
hardening_config = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hardening_config)

DEFCONFIG = """CONFIG_AUDIT=y
CONFIG_CMDLINE="console=ttynull bootconfig"
CONFIG_CMDLINE_EXTEND=y
# CONFIG_SLAB_MERGE_DEFAULT is not set
CONFIG_SHUFFLE_PAGE_ALLOCATOR=y
"""

SYMBOLS = """# a comment
CONFIG_ZERO_CALL_USED_REGS=y
CONFIG_LIST_HARDENED=y
# CONFIG_LEGACY_THING is not set
"""

PARAMETERS = """[hardening]
page_alloc.shuffle=1 | mm/shuffle.c:module_param_cb(shuffle | CONFIG_SHUFFLE_PAGE_ALLOCATOR
future.knob=1 | mm/*.c:early_param("future.knob"

[hardened_cmdline]
init_on_free=1 | mm/*.c:early_param("init_on_free"
"""


class Tree:
    def __init__(self, kconfig, defconfig=DEFCONFIG, symbols=SYMBOLS, parameters=PARAMETERS):
        self.dir = Path(tempfile.mkdtemp())
        self.kernel = self.dir / "kernel"
        self.source = self.dir / "source"
        (self.kernel / "arch/arm64/configs").mkdir(parents=True)
        (self.kernel / "mm").mkdir()
        (self.kernel / "security").mkdir()
        self.source.mkdir()
        self.defconfig = self.kernel / "arch/arm64/configs/gki_defconfig"
        self.defconfig.write_text(defconfig)
        (self.kernel / "security/Kconfig").write_text("".join(f"config {name}\n\tbool \"x\"\n\n" for name in kconfig))
        (self.kernel / "mm/shuffle.c").write_text("module_param_cb(shuffle, &ops, &p, 0400);\n")
        (self.kernel / "mm/page_alloc.c").write_text('early_param("init_on_free", early_init_on_free);\n')
        (self.source / "hardening.config").write_text(symbols)
        (self.source / "hardening.cmdline").write_text(parameters)
        self.manifest = self.dir / "manifest.json"

    def apply(self, *optin):
        argv = ["apply", "--kernel", str(self.kernel), "--manifest", str(self.manifest), "--source-dir", str(self.source)]
        for name in optin:
            argv += ["--optin", name]
        return hardening_config.main(argv)

    def verify(self, built):
        config = self.dir / "built.config"
        config.write_text(built)
        return hardening_config.main(["verify", "--config", str(config), "--manifest", str(self.manifest),
                                      "--report", str(self.dir / "report.txt")])

    def read_manifest(self):
        return json.loads(self.manifest.read_text())

    def close(self):
        shutil.rmtree(self.dir, ignore_errors=True)


class ApplyTest(unittest.TestCase):
    def setUp(self):
        self.tree = Tree(["ZERO_CALL_USED_REGS", "LEGACY_THING"])
        self.addCleanup(self.tree.close)

    def test_only_symbols_the_tree_knows_are_written(self):
        self.assertEqual(self.tree.apply(), 0)
        lines = self.tree.defconfig.read_text().splitlines()
        self.assertIn("CONFIG_ZERO_CALL_USED_REGS=y", lines)
        self.assertIn("# CONFIG_LEGACY_THING is not set", lines)
        self.assertNotIn("CONFIG_LIST_HARDENED=y", lines)
        manifest = self.tree.read_manifest()
        self.assertEqual(manifest["symbols"], {"CONFIG_ZERO_CALL_USED_REGS": "y", "CONFIG_LEGACY_THING": "n"})
        self.assertEqual(manifest["skipped_symbols"], ["CONFIG_LIST_HARDENED"])

    def test_default_parameters_reach_the_built_in_command_line(self):
        self.tree.apply()
        lines = self.tree.defconfig.read_text().splitlines()
        self.assertIn('CONFIG_CMDLINE="console=ttynull bootconfig page_alloc.shuffle=1"', lines)
        manifest = self.tree.read_manifest()
        self.assertEqual(manifest["parameters"], ["page_alloc.shuffle=1"])
        self.assertEqual(manifest["skipped_parameters"], ["future.knob=1"])
        self.assertEqual(manifest["parameter_needs"], {"page_alloc.shuffle=1": "CONFIG_SHUFFLE_PAGE_ALLOCATOR"})

    def test_opt_in_section_is_added_only_when_asked(self):
        self.tree.apply("hardened_cmdline")
        self.assertIn('CONFIG_CMDLINE="console=ttynull bootconfig page_alloc.shuffle=1 init_on_free=1"',
                      self.tree.defconfig.read_text().splitlines())

    def test_applying_twice_changes_nothing_more(self):
        self.tree.apply("hardened_cmdline")
        first = self.tree.defconfig.read_text()
        self.tree.apply("hardened_cmdline")
        self.assertEqual(self.tree.defconfig.read_text(), first)

    def test_a_parameter_replaces_an_earlier_value_of_the_same_key(self):
        self.tree.defconfig.write_text(DEFCONFIG.replace("bootconfig", "bootconfig page_alloc.shuffle=0"))
        self.tree.apply()
        self.assertIn('CONFIG_CMDLINE="console=ttynull bootconfig page_alloc.shuffle=1"',
                      self.tree.defconfig.read_text().splitlines())

    def test_unknown_opt_in_section_is_refused(self):
        with self.assertRaises(SystemExit):
            self.tree.apply("no_such_section")

    def test_without_an_extendable_command_line_parameters_are_skipped(self):
        self.tree.defconfig.write_text(DEFCONFIG.replace("CONFIG_CMDLINE_EXTEND=y\n", ""))
        self.tree.apply()
        self.assertIn('CONFIG_CMDLINE="console=ttynull bootconfig"', self.tree.defconfig.read_text().splitlines())
        manifest = self.tree.read_manifest()
        self.assertEqual(manifest["parameters"], [])
        self.assertIn("page_alloc.shuffle=1", manifest["skipped_parameters"])


class VerifyTest(unittest.TestCase):
    BUILT = """CONFIG_ZERO_CALL_USED_REGS=y
# CONFIG_LEGACY_THING is not set
CONFIG_SHUFFLE_PAGE_ALLOCATOR=y
CONFIG_CMDLINE="console=ttynull bootconfig page_alloc.shuffle=1"
"""

    def setUp(self):
        self.tree = Tree(["ZERO_CALL_USED_REGS", "LEGACY_THING"])
        self.addCleanup(self.tree.close)
        self.tree.apply()

    def test_a_build_that_carries_everything_passes(self):
        self.assertEqual(self.tree.verify(self.BUILT), 0)
        report = (self.tree.dir / "report.txt").read_text()
        self.assertIn("Kernel hardening (config): ZERO_CALL_USED_REGS; disabled: LEGACY_THING", report)
        self.assertIn("Kernel hardening (boot parameters): page_alloc.shuffle=1", report)
        self.assertIn("not available on this tree: LIST_HARDENED, future.knob=1", report)

    def test_a_dropped_symbol_fails_the_build(self):
        self.assertEqual(self.tree.verify(self.BUILT.replace("CONFIG_ZERO_CALL_USED_REGS=y\n", "")), 1)
        self.assertIn("MISSING", (self.tree.dir / "report.txt").read_text())

    def test_a_symbol_that_should_be_off_but_is_on_fails(self):
        self.assertEqual(self.tree.verify(self.BUILT.replace("# CONFIG_LEGACY_THING is not set", "CONFIG_LEGACY_THING=y")), 1)

    def test_a_missing_parameter_fails(self):
        self.assertEqual(self.tree.verify(self.BUILT.replace(" page_alloc.shuffle=1", "")), 1)

    def test_a_parameter_whose_code_is_not_built_fails(self):
        self.assertEqual(self.tree.verify(self.BUILT.replace("CONFIG_SHUFFLE_PAGE_ALLOCATOR=y\n", "")), 1)


class ShippedSetTest(unittest.TestCase):
    def test_shipped_files_parse(self):
        symbols = hardening_config.read_symbols(HARDENING / "hardening.config")
        names = [name for name, _ in symbols]
        self.assertEqual(len(names), len(set(names)))
        self.assertIn(("CONFIG_RANDOMIZE_KSTACK_OFFSET_DEFAULT", "y"), symbols)
        default = hardening_config.read_parameters(HARDENING / "hardening.cmdline", {"hardening"})
        both = hardening_config.read_parameters(HARDENING / "hardening.cmdline", {"hardening", "hardened_cmdline"})
        self.assertEqual([p["token"] for p in default], ["page_alloc.shuffle=1"])
        self.assertEqual([p["token"] for p in both][1:], ["init_on_free=1", "proc_mem.force_override=ptrace"])

    def test_nothing_known_to_break_the_kmi_or_root_is_in_the_set(self):
        names = {name for name, _ in hardening_config.read_symbols(HARDENING / "hardening.config")}
        banned = {"CONFIG_ARM64_BTI_KERNEL", "CONFIG_RANDOM_KMALLOC_CACHES", "CONFIG_INIT_ON_FREE_DEFAULT_ON",
                  "CONFIG_RANDSTRUCT_FULL", "CONFIG_MODULE_SIG_FORCE", "CONFIG_SECURITY_LOCKDOWN_LSM",
                  "CONFIG_BPF_UNPRIV_DEFAULT_OFF", "CONFIG_PAGE_TABLE_CHECK"}
        self.assertEqual(names & banned, set())


class ModuleTest(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir, True)

    def test_module_zip_holds_the_script_the_values_and_the_boot_hook(self):
        out = self.dir / "out" / "module.zip"
        subprocess.run(["bash", str(HARDENING / "make-module.sh"), str(out)], check=True, capture_output=True)
        with zipfile.ZipFile(out) as z:
            self.assertEqual(sorted(z.namelist()), ["99-devdcs-hardening.conf", "apply-hardening.sh", "module.prop",
                                                    "post-fs-data.sh", "service.sh"])
            for name in ("apply-hardening.sh", "post-fs-data.sh", "service.sh"):
                self.assertTrue((z.getinfo(name).external_attr >> 16) & stat.S_IXUSR, name)
            self.assertIn("id=devdcs_hardening", z.read("module.prop").decode())

    def run_apply(self, conf):
        shutil.copy(HARDENING / "apply-hardening.sh", self.dir / "apply-hardening.sh")
        (self.dir / "99-devdcs-hardening.conf").write_text(conf)
        sysroot = self.dir / "root"
        for path in ("proc/sys/fs/protected_fifos", "proc/sys/net/ipv4/tcp_rfc1337", "sys/module/nv_guard/parameters/locked"):
            target = sysroot / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text("0\n")
        (sysroot / "etc").mkdir()
        (sysroot / "etc/passwd").write_text("untouched\n")
        result = subprocess.run(["sh", str(self.dir / "apply-hardening.sh")], capture_output=True, text=True,
                                env={**os.environ, "HARDENING_SYSROOT": str(sysroot)}, check=True)
        return sysroot, result.stdout

    def test_apply_script_writes_present_keys_and_skips_the_rest(self):
        sysroot, log = self.run_apply("# note\nfs.protected_fifos = 2\nnet.ipv4.tcp_rfc1337=1\nkernel.no_such_key = 1\n"
                                      "/sys/module/nv_guard/parameters/locked = 1\n")
        self.assertEqual((sysroot / "proc/sys/fs/protected_fifos").read_text().strip(), "2")
        self.assertEqual((sysroot / "proc/sys/net/ipv4/tcp_rfc1337").read_text().strip(), "1")
        self.assertEqual((sysroot / "sys/module/nv_guard/parameters/locked").read_text().strip(), "1")
        self.assertIn("skip kernel.no_such_key (not present)", log)

    def test_apply_script_only_writes_under_proc_sys_and_sys(self):
        sysroot, log = self.run_apply("/etc/passwd = owned\n/sys/../etc/passwd = owned\n")
        self.assertEqual((sysroot / "etc/passwd").read_text(), "untouched\n")
        self.assertIn("only /sys paths are written", log)
        self.assertIn("no .. in a path", log)

    def installed_module(self):
        module = self.dir / "module"
        module.mkdir()
        for name in ("post-fs-data.sh", "service.sh"):
            shutil.copy(HARDENING / "module" / name, module / name)
        shutil.copy(HARDENING / "apply-hardening.sh", module / "apply-hardening.sh")
        (module / "99-devdcs-hardening.conf").write_text("fs.protected_fifos = 2\n")
        sysroot = self.dir / "root"
        (sysroot / "proc/sys/fs").mkdir(parents=True)
        key = sysroot / "proc/sys/fs/protected_fifos"
        key.write_text("0\n")
        tools = self.dir / "bin"
        tools.mkdir()
        (tools / "getprop").write_text("#!/bin/sh\necho 1\n")
        (tools / "getprop").chmod(0o755)
        env = {**os.environ, "HARDENING_SYSROOT": str(sysroot), "PATH": f"{tools}:{os.environ['PATH']}"}
        return module, key, env

    def test_a_boot_that_finishes_clears_the_pending_mark(self):
        module, key, env = self.installed_module()
        subprocess.run(["sh", str(module / "post-fs-data.sh")], env=env, check=True)
        self.assertEqual(key.read_text().strip(), "2")
        self.assertTrue((module / "boot-pending").exists())
        subprocess.run(["sh", str(module / "service.sh")], env=env, check=True, timeout=20)
        self.assertFalse((module / "boot-pending").exists())
        key.write_text("0\n")
        subprocess.run(["sh", str(module / "post-fs-data.sh")], env=env, check=True)
        self.assertEqual(key.read_text().strip(), "2")
        self.assertFalse((module / "disable").exists())

    def test_a_boot_that_never_finished_switches_the_module_off(self):
        module, key, env = self.installed_module()
        subprocess.run(["sh", str(module / "post-fs-data.sh")], env=env, check=True)
        key.write_text("0\n")
        subprocess.run(["sh", str(module / "post-fs-data.sh")], env=env, check=True)
        self.assertEqual(key.read_text().strip(), "0")
        self.assertTrue((module / "disable").exists())
        self.assertFalse((module / "boot-pending").exists())
        self.assertIn("never finished", (module / "last-run.log").read_text())

    def test_shipped_values_keep_the_latches_off(self):
        active = [l.split("=")[0].strip() for l in (HARDENING / "99-devdcs-hardening.conf").read_text().splitlines()
                  if l.strip() and not l.startswith("#")]
        for key in ("kernel.deny_new_usb", "kernel.deny_usb_gadget", "/sys/module/nv_guard/parameters/locked",
                    "kernel.io_uring_disabled", "kernel.unprivileged_bpf_disabled", "net.ipv4.conf.all.rp_filter",
                    "kernel.warn_limit"):
            self.assertNotIn(key, active)
        self.assertIn("dev.tty.legacy_tiocsti", active)


if __name__ == "__main__":
    unittest.main()

# Extra hardening (@Dev_DcS)

A thin layer on top of what the GKI defconfig already does. Nothing here fights
KernelSU, SUSFS, Zygisk or Frida, and nothing touches the KMI, so stock vendor
modules still load.

Four parts: config and boot parameters baked into the kernel, runtime sysctls in
a root module, and two one-way latches.

## 1. Config side, baked into the kernel

`hardening.config` is the list. `scripts/hardening_config.py apply` puts each
line into `gki_defconfig` when the tree has that Kconfig entry, and
`scripts/hardening_config.py verify` stops the build when a line that was put in
is missing from the built `.config`. `BuildInfo.txt` shows what the build really
carries.

- `CONFIG_ZERO_CALL_USED_REGS=y`: zero call-used registers on return (kills
  ROP-gadget reuse and register infoleaks, about 1%).
- `CONFIG_LIST_HARDENED=y`: fatal list corruption (6.6 / 6.12; 6.1 has no such
  entry and the line is skipped there).
- `CONFIG_SECURITY_DMESG_RESTRICT=y`: dmesg behind `CAP_SYSLOG` from boot.
- `CONFIG_RANDOMIZE_KSTACK_OFFSET_DEFAULT=y`: random kernel stack offset on
  every syscall. GKI builds the code in and leaves it off.

`0001-proc-hide-tracerpid.patch` adds `kernel.hide_tracerpid` (default 0,
`CAP_SYS_ADMIN` to flip): set it to 1 and `/proc/<pid>/status` reports
`TracerPid: 0`, so anti-debug checks cannot see a ptrace injection. KMI-safe:
a file-scope static and a `register_sysctl()` in a `late_initcall`.

## 2. Boot parameters, baked into the kernel

`hardening.cmdline` is the list. GKI builds a command line into the image
(`CONFIG_CMDLINE` with `CONFIG_CMDLINE_EXTEND=y`) and puts it in front of what
the bootloader passes, so the parameters travel with the kernel: no boot image
header patching, gone again with the next kernel you flash.

Always, with the hardening set:

- `page_alloc.shuffle=1`: randomize the page allocator free lists.

Opt-in (`hardened_cmdline` in the unified workflow's feature list; repository
variable `HARDENED_CMDLINE` = `true` for build-finasu-mosey, build-fullhouse and
build-some-kernel-with-mosey):

- `init_on_free=1`: zero memory when it is freed. A few percent slower on
  allocation-heavy work.
- `proc_mem.force_override=ptrace`: `/proc/<pid>/mem` writes through read-only
  mappings only for a process that is ptrace-attached to the target. Frida, gdb
  and ptrace-based Zygisk loaders keep working.

Check on the phone, as root: `cat /proc/cmdline`.

## 3. Runtime side, applied by a root module

The build packs `DevDcS-Hardening-Sysctl.zip` (`make-module.sh`): install it
from the manager. It runs `apply-hardening.sh` at post-fs-data, which writes the
values in `99-devdcs-hardening.conf` and skips any key the kernel does not have.
`last-run.log` in the module folder shows what was set. If a boot with the
values applied never reaches boot-completed, the module switches itself off on
the next boot instead of looping.

The values: symlink / hardlink / FIFO protection, no suid core dumps, kptr and
dmesg restriction, BPF JIT hardening, `TIOCSTI` behind `CAP_SYS_ADMIN`,
RFC 1337. On GKI three lines do nothing: kexec and Yama are not built in, and
init sets `perf_event_paranoid` back to -1 because SELinux gates perf there.

`ptrace_scope` is deliberately 1, not 2/3: root, Zygisk and Frida still attach.

## 4. One-way latches

Off until something sets them; each holds until the next reboot, also against
root. The module's `.conf` has them as commented lines.

- `kernel.deny_new_usb = 2` and `kernel.deny_usb_gadget = 2`: deny like 1, and
  no further write is accepted.
- `/sys/module/nv_guard/parameters/locked = 1` (or `nv_guard.locked=1` on the
  command line): arms the modem NV guard and freezes `enforce`, `unlocked` and
  `names`.

## Deliberately left out

Checked against Google's android14-6.1, android15-6.6 and android16-6.12 trees
in December 2026.

| Left out | Why |
| --- | --- |
| `ARM64_BTI_KERNEL=y` | GKI turns it off on purpose. With it on, module text is mapped guarded, and vendor modules built without BTI landing pads fault on the first indirect call. The KMI check does not see this. |
| `RANDOM_KMALLOC_CACHES` | Changes `kmalloc_caches`, which is on the Pixel symbol list. |
| `INIT_ON_FREE_DEFAULT_ON` | Changes the type of the exported `init_on_free` key (Pixel symbol list on 6.6 / 6.12). Use the boot parameter. |
| `PAGE_TABLE_CHECK` | It panics when a page's mappings do not add up, and its hooks are inline code that prebuilt vendor modules were compiled without. Not testable without the phone. |
| `RANDSTRUCT` | Changes struct layouts that prebuilt vendor modules depend on. |
| lockdown, `MODULE_SIG_FORCE`, `modules_disabled`, kprobe restrictions | Break KernelSU and vendor modules. |
| `kernel.unprivileged_bpf_disabled = 1` | GKI leaves unprivileged BPF on because Android's BPF loader writes 0 there and reboots the phone when the write fails; 1 cannot be lowered again. |
| `kernel.io_uring_disabled` | Apps are already kept out by seccomp and SELinux; what is left are system daemons such as snapuserd, which merges OTA updates. |
| `net.ipv4.conf.all.rp_filter = 1` | Android keeps several networks up with one routing table each; strict reverse-path filtering drops packets that arrive on a network other than the default one. |
| `kernel.warn_limit`, `kernel.oops_limit` | GKI already panics on an oops, and a warn limit turns noisy vendor drivers into reboots. |
| `vm.mmap_min_addr = 65536` | KSPP asks for it only without 32-bit compat; GKI has compat on and init sets 32768. |
| `ptrace_scope` 2 or 3, Yama built in | Breaks Zygisk / Frida, and child-attaches-parent anti-debug in ordinary apps. |
| `STACKLEAK` | GCC plugin only; this is a clang build. |
| `slab_nomerge`, `iommu.strict=1`, `LDISC_AUTOLOAD`, `INIT_STACK_ALL_ZERO`, `SLAB_BUCKETS` | Already what GKI does (module autoload is off because the usermode helper path is empty). |

# FullHouse kernel workflow

`.github/workflows/build-fullhouse.yml` — made from `build-finasu-mosey.yml` by `make_fullhouse_wf.py` (kept in the FullHouse docs), with no hand edits after. Rerun the script when the FinaSU workflow changes.

## What changed from build-finasu-mosey

- Root driver comes from the FullHouse core fork (`core` input, `owner/repo@ref`, default `dev-dcs/FullHouse@fullhouse`). Private repo: add a `FULLHOUSE_TOKEN` secret with read access
- The build stops if the fork's Kbuild does not lock the manager to `ca.devdcs.fullhouse` with both key hashes
- `fh_root` input writes `FH_ROOT` into the Kbuild (validated, no shared storage)
- `dynamic_manager` input sets `CONFIG_KSU_DYNAMIC_MANAGER` (default off)
- Hybrid Mount VFS is built into the kernel (latest release sources, upstream `setup.sh`, `CONFIG_HYBRIDMOUNT=y`, OverlayFS, tmpfs xattr/ACL); its userspace lives inside ksud, so no metamodule zip is shipped
- Kernel family defaults to `all`: 6.1 (Pixel 9) and 6.6 (Pixel 10 Pro XL) in one run
- Removed inputs: `root_variant` (FullHouse only), `metamodule` (always Hybrid), `integrity_bundle` (always on now)
- Everything comes out of one run, nothing to add by hand:
  - `build-app` job: builds `ksud` from the same core commit with the same `fh_root`, the kernel JNI library and the FullHouse app, signs it with your key from secrets and refuses an APK whose certificate the kernel would not trust
  - Kernel jobs wait for it and put `FullHouse-0.2.<run>.apk` in the bundle and the release
  - House chips built from the fork in the same job: Treat Wheel (FullHouse fork) and ReVector (pinned upstream + patch), in `house-chips/`; a failed ReVector build only warns. They build even when the app step fails
  - `FullHouse-tools.zip` in `house-chips/`: `baseline.sh` (run before flashing) and `fh-check.sh` (run after the first boot)
  - KPM runtime, Mosey, Wi-Fi modules as before
  - Integrity Tools job runs every time and attaches `Integrity_Tools.zip`
- Secrets: `FULLHOUSE_KEYSTORE_B64`, `FULLHOUSE_KEYSTORE_PASSWORD`, `FULLHOUSE_KEY_PASSWORD` (set them with `fullhouse/keystore/set-github-secrets.sh` from the core fork), plus `FULLHOUSE_TOKEN` if the core repo is private. The key alias is the repo variable `FULLHOUSE_KEY_ALIAS`, default `fullhouse` (as a secret it masked every "fullhouse" in the logs). Without the key secrets the kernel still builds and the app step says why it skipped
- SUSFS v2.4.0 pinned per branch to match the driver: 6.1 `69b8e73`, 6.6 `ec03d0c`, 6.12 `395a8c0` (the vendored 2.3.0 copy is no longer used); `susfs_ref` still overrides; `CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER=y`
- BuildInfo records the core commit, manager lock, root folder and Hybrid Mount ref
- 25 inputs (GitHub's maximum)
- One core commit for the whole run: the app job outputs the commit it built, the kernel jobs check out that commit (a push during the run can no longer give the kernel and the app different code)
- The keystore is written with mode 600 and deleted on any exit of the signing step

## Checked

- YAML parses, 4 jobs, 25 inputs; actionlint clean; shellcheck notes in the new steps are only the 2 intended ones on the literal `$(CONFIG_KSU)` Makefile lines; all other notes come from the original FinaSU steps
- The app job's key check (keystore certificate SHA-256 against the Kbuild hashes), run locally: matches

## First run (2026-12-17, family 6.6, all sublevels)

- Built and packaged: 6.6.165 and 6.6.143. SUSFS v2.4.0 `ec03d0c` compiled in, Hybrid Mount built in, KMI check on 6.6.165: all 3336 Pixel symbols intact
- App job failed on the old key check (`apksigner` printed no digest) and the payloads were skipped after it: fixed (keystore check, `!cancelled()`)
- Release upload failed with no APK: fixed (`nullglob`)
- 6.6.98 Mosey out-of-tree build failed in libbpf/resolve_btfids (host gcc `-Werror`): fixed by turning BTF off for out-of-tree module configs
- 6.6.118 / .127 / .139 / .102 were cancelled at the same second (manual cancel)
- Mosey shim missing: `MOSEY_SHIM_BASE` repo variable not set. Fixed: both shim APKs are now in `mosey/enabler/` (checksums match `blobs.manifest`), every Mosey workflow packs them without the variable

## Audit merge (2026-12-18)

Gemini's and Kimi's audits of the repo, checked one by one and merged (`tests/` + `test-source.yml` run the regression tests on every push):

- Taken: `fetch-blobs.sh` path/hash/scheme checks; `wonder-mac.sh` local variables and atomic write; Baseband-guard fallback is a pinned clone that stops the build if it cannot be wired (was `curl | bash || true`); FinaSU signer read from the manager APK or the build stops; Mosey release, symvers and vermagic checks are errors; SuperKey only from the `APATCH_SUPERKEY` secret; release gathering keeps raw zips/APKs whole and refuses escaping or symlinked archive entries; `apk_sig.py` bounded parsing; `nv_guard` name list under a lock and name snapshots; stale watchdog PID no longer killed blindly; Hybrid `disable_umount` written at the TOML root; Keybox Autopilot fails closed and reports sync failures; WebUI keyboard and screen-reader fixes
- Corrected: Gemini's operation-lock release recursed forever and its boot cleanup could no longer clear a crashed lock (now one stale-lock check, tested); Gemini's Keybox `fetch` downloaded to the wrong folder under mksh/dash (`local` expands before assigning); the module installer uses `abort`, not `exit`
- Not taken: dropping `KBUILD_MODPOST_WARN=1` for Mosey (wonder0 needs cfg80211 symbols that are not in vmlinux.symvers; the 6.6 logs show 8); Kimi's artifact `name:` for `archive: false` uploads (GitHub ignores it, the file name is the artifact name); Gemini's `tx_dropped` change (no `DEV_STATS_INC` or `dev->tx_dropped` on 6.1); Gemini's `lib.sh` build refactor; deleting `Kernel-Hardening-AddOn_DevDcS/`; stripping comments from the kernel sources; removing the Wi-Fi safety net in the Mosey `service.sh`

## Not checked

- 6.1 never built yet (first run was 6.6 only)
- SUSFS 2.4 patches against the WildKernels feature patches (the apply step dry-runs and stops with a clear error)
- ReVector's Gradle build on the runner
- Hybrid Mount built-in against the KMI check on 6.1
- Kernel C changes from the audit merge (`nv_guard.c`, `wonder_mosey_wild.c`, `devdcs_bootstate.c`, `hide_shell_su.c`) are only compiled by the workflow

@Dev_DcS

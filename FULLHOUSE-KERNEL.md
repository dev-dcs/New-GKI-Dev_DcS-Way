# FullHouse kernel workflow

`.github/workflows/build-fullhouse.yml` — made from `build-finasu-mosey.yml` by `make_fullhouse_wf.py` (kept in the FullHouse docs), with no hand edits after. Rerun the script when the FinaSU workflow changes.

## What changed from build-finasu-mosey

- Root driver comes from the FullHouse core fork (`core` input, `owner/repo@ref`, default `dev-dcs/FullHouse@fullhouse`). Private repo: add a `FULLHOUSE_TOKEN` secret with read access
- The build stops if the fork's Kbuild does not lock the manager to `ca.devdcs.fullhouse` with both key hashes
- `fh_root` input writes `FH_ROOT` into the Kbuild (validated, no shared storage)
- `dynamic_manager` input sets `CONFIG_KSU_DYNAMIC_MANAGER` (default off)
- Hybrid Mount VFS is built into the kernel (latest release sources, upstream `setup.sh`, `CONFIG_HYBRIDMOUNT=y`, OverlayFS, tmpfs xattr/ACL); its userspace lives inside ksud, so no metamodule zip is shipped
- Removed inputs: `root_variant` (FullHouse only), `metamodule` (always Hybrid), `integrity_bundle` (always on now)
- Everything comes out of one run, nothing to add by hand:
  - `build-app` job: builds `ksud` from the same core commit with the same `fh_root`, the kernel JNI library and the FullHouse app, signs it with your key from secrets and refuses an APK whose certificate the kernel would not trust
  - Kernel jobs wait for it and put `FullHouse-0.2.<run>.apk` in the bundle and the release
  - House chips built from the fork in the same job: Treat Wheel (FullHouse fork) and ReVector (pinned upstream + patch), in `house-chips/`; a failed ReVector build only warns
  - KPM runtime, Mosey, Wi-Fi modules as before
  - Integrity Tools job runs every time and attaches `Integrity_Tools.zip`
- Secrets: `FULLHOUSE_KEYSTORE_B64`, `FULLHOUSE_KEYSTORE_PASSWORD`, `FULLHOUSE_KEY_ALIAS`, `FULLHOUSE_KEY_PASSWORD` (set them with `fullhouse/keystore/set-github-secrets.sh` from the core fork), plus `FULLHOUSE_TOKEN` if the core repo is private. Without the key secrets the kernel still builds and the app step says why it skipped
- SUSFS v2.4.0 pinned per branch to match the driver: 6.1 `69b8e73`, 6.6 `ec03d0c`, 6.12 `395a8c0` (the vendored 2.3.0 copy is no longer used); `susfs_ref` still overrides; `CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER=y`
- BuildInfo records the core commit, manager lock, root folder and Hybrid Mount ref
- 25 inputs (GitHub's maximum)

## Checked

- YAML parses, 4 jobs, 25 inputs; actionlint clean; shellcheck notes in the new steps are only the 2 intended ones on the literal `$(CONFIG_KSU)` Makefile lines; all other notes come from the original FinaSU steps
- The app job's key check, run locally against the local APK: hash matches the Kbuild

## Not checked

- SUSFS 2.4 patches against the WildKernels feature patches (the apply step dry-runs and stops with a clear error)
- ReVector's Gradle build on the runner

- Never run on GitHub: needs the core fork pushed first
- Hybrid Mount built-in against the KMI check step (it patches inode ops; the KMI step will tell)

@Dev_DcS

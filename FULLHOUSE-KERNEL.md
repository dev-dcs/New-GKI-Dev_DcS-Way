# FullHouse kernel workflow

`.github/workflows/build-fullhouse.yml` — made from `build-finasu-mosey.yml` by `make_fullhouse_wf.py` (kept in the FullHouse docs), with no hand edits after. Rerun the script when the FinaSU workflow changes.

## What changed from build-finasu-mosey

- Root driver comes from the FullHouse core fork (`core` input, `owner/repo@ref`, default `dev-dcs/FullHouse@fullhouse`). Private repo: add a `FULLHOUSE_TOKEN` secret with read access
- The build stops if the fork's Kbuild does not lock the manager to `ca.devdcs.fullhouse` with both key hashes
- `fh_root` input writes `FH_ROOT` into the Kbuild (validated, no shared storage)
- `dynamic_manager` input sets `CONFIG_KSU_DYNAMIC_MANAGER` (default off)
- Hybrid Mount VFS is built in: latest release sources, upstream `setup.sh`, `CONFIG_HYBRIDMOUNT=y`, plus OverlayFS and tmpfs xattr/ACL
- Removed inputs: `root_variant` (FullHouse only), `metamodule` (always Hybrid), `integrity_bundle` (always on now)
- Everything comes out of one run, nothing to add by hand:
  - `build-app` job: builds `ksud` from the same core commit with the same `fh_root`, the kernel JNI library and the FullHouse app, signs it with your key from secrets and refuses an APK whose certificate the kernel would not trust
  - Kernel jobs wait for it and put `FullHouse-0.2.<run>.apk` in the bundle and the release
  - House chips: latest Treat Wheel and ReVector zips in `house-chips/`
  - Hybrid Mount metamodule zip, KPM runtime, Mosey, Wi-Fi modules as before
  - Integrity Tools job runs every time and attaches `Integrity_Tools.zip`
- Secrets: `FULLHOUSE_KEYSTORE_B64`, `FULLHOUSE_KEYSTORE_PASSWORD`, `FULLHOUSE_KEY_ALIAS`, `FULLHOUSE_KEY_PASSWORD` (set them with `fullhouse/keystore/set-github-secrets.sh` from the core fork), plus `FULLHOUSE_TOKEN` if the core repo is private. Without the key secrets the kernel still builds and the app step says why it skipped
- SUSFS: same FinaSU-compatible pins as before (v2.3.0 vendored / pinned commits). Moving the driver and SUSFS to 2.4 together is a later step
- BuildInfo records the core commit, manager lock, root folder and Hybrid Mount ref
- 25 inputs (GitHub's maximum)

## Checked

- YAML parses, 4 jobs, 25 inputs; actionlint clean; shellcheck notes in the new steps are only the 2 intended ones on the literal `$(CONFIG_KSU)` Makefile lines; all other notes come from the original FinaSU steps
- The app job's key check, run locally against the local APK: hash matches the Kbuild

## Not checked

- Never run on GitHub: needs the core fork pushed first
- Hybrid Mount built-in against the KMI check step (it patches inode ops; the KMI step will tell)

@Dev_DcS

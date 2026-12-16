# FullHouse kernel workflow

`.github/workflows/build-fullhouse.yml` — made from `build-finasu-mosey.yml` by `make_fullhouse_wf.py` (kept in the FullHouse docs), with no hand edits after. Rerun the script when the FinaSU workflow changes.

## What changed from build-finasu-mosey

- Root driver comes from the FullHouse core fork (`core` input, `owner/repo@ref`, default `dev-dcs/FullHouse@fullhouse`). Private repo: add a `FULLHOUSE_TOKEN` secret with read access
- The build stops if the fork's Kbuild does not lock the manager to `ca.devdcs.fullhouse` with both key hashes
- `fh_root` input writes `FH_ROOT` into the Kbuild (validated, no shared storage)
- `dynamic_manager` input sets `CONFIG_KSU_DYNAMIC_MANAGER` (default off)
- Hybrid Mount VFS is built in: latest release sources, upstream `setup.sh`, `CONFIG_HYBRIDMOUNT=y`, plus OverlayFS and tmpfs xattr/ACL
- Removed: `root_variant` (FullHouse only), `metamodule` (always Hybrid), `integrity_bundle` (run `build-integrity-tools.yml` instead), the manager APK fetch (the FullHouse app is built from its own project)
- SUSFS: same FinaSU-compatible pins as before (v2.3.0 vendored / pinned commits). Moving the driver and SUSFS to 2.4 together is a later step
- BuildInfo records the core commit, manager lock, root folder and Hybrid Mount ref
- 25 inputs (GitHub's maximum)

## Checked

- YAML parses, actionlint clean apart from shellcheck notes that the original workflow also has (26 vs 34)

## Not checked

- Never run on GitHub: needs the core fork pushed first
- Hybrid Mount built-in against the KMI check step (it patches inode ops; the KMI step will tell)
- A non-default `fh_root` needs the app's bundled ksud built with the same path

@Dev_DcS

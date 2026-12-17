# To-do

## Next update

Nothing open.

## Done

- [x] Mosey wonder0 MAC (`mosey_mac_addr`) — 2026-12-17
  - Box empty by default (was `6a:b0:5d:c7:27:3d`); a MAC typed in still wins
  - Empty: `mosey/wonder-mac.sh` makes a Pixel-based MAC on the phone (sha256 of codename + serial, unicast, locally administered), saves it to the module's `mac_addr` at install and reuses it every boot; an invalid value there is replaced the same way
  - Used by the Mosey enabler (`wonder-load.sh`, `customize.sh`), the small wonder module (`mosey/ksu-module`, and the built-in copy in each workflow) and the unified scripts
  - Workflows: `build-fullhouse.yml` (regenerated), `build-finasu-mosey.yml`, `build-finasu-xiaomi.yml`, `build-kernelsu-family.yml`, `build-some-kernel-with-mosey.yml`, `build-wild-all-versions-mosey-fix.yml`, `kernelsu_experiment.yml`, `test-unified-gki.yml`; the empty-box check also in `apatch_experiment.yml`, `build-apatch-family.yml`, `build_folkpatch.yml`

@Dev_DcS

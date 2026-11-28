#!/usr/bin/env bash
# bakasu_compat <driver-dir> <kernel-version> <sublevel>
# BakaSU either carries susfs natively (recent tree) or it doesn't build - the
# middle ground used to be a silent skip, which is how "susfs" zips with no
# susfs kept happening. This script exists so the failure is loud and specific.
set -euo pipefail

DRV="${1:?usage: apply.sh <driver-dir> <kernel-version> <sublevel>}"
KVER="${2:-unknown}"
SUB="${3:-unknown}"
SUSFS_DIR="${SUSFS_DIR:-$PWD/susfs4ksu}"

[ -d "$DRV/kernel" ] || { echo "::error::bakasu_compat: '$DRV' has no kernel/ dir - clone layout changed?"; exit 1; }

if grep -q "config KSU_SUSFS" "$DRV/kernel/Kconfig" 2>/dev/null; then
  echo "[+] BakaSU: native KSU_SUSFS found in driver Kconfig, nothing to shim"
  exit 0
fi

GLUE="$SUSFS_DIR/kernel_patches/KernelSU/10_enable_susfs_for_ksu.patch"
if [ -f "$GLUE" ] && (cd "$DRV" && patch -p1 --forward --dry-run < "$GLUE" >/dev/null 2>&1); then
  (cd "$DRV" && patch -p1 --forward < "$GLUE")
  echo "[+] BakaSU: driver had no native susfs, applied $(basename "$GLUE")"
  exit 0
fi

echo "::error::BakaSU ($KVER.$SUB) has no native KSU_SUSFS and the susfs4ksu driver patch does not fit it - there is no honest way to glue susfs here. Pick another root variant or pin susfs_ref to a commit that matches this driver."
exit 1

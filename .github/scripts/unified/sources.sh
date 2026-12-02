#!/usr/bin/env bash
set -eo pipefail
. "$(dirname "$0")/lib.sh"

cd kernel_workspace
V_WILD="$GITHUB_WORKSPACE/sources/wild_patches"
if [ -d "$V_WILD" ]; then
  echo "[+] Using vendored wild_patches from repo"
  mkdir -p wild_patches && cp -a "$V_WILD/." wild_patches/
else
  git clone --depth=1 https://github.com/WildKernels/kernel_patches.git wild_patches
fi
V_SUSFS="$GITHUB_WORKSPACE/sources/susfs4ksu"
SUSFS_KPATCH="50_add_susfs_in_${SUSFS_BRANCH}.patch"
if [ "${ROOT_VARIANT}" = "FinaSU" ] && [ -f "$V_SUSFS/kernel_patches/$SUSFS_KPATCH" ]; then
  echo "[+] Using vendored susfs4ksu from repo (FinaSU-pinned v2.3.0, $SUSFS_KPATCH)"
  rm -rf susfs4ksu && cp -a "$V_SUSFS" susfs4ksu
else
  if ! git clone --depth=1 -b "${SUSFS_BRANCH}" https://gitlab.com/simonpunk/susfs4ksu.git susfs4ksu; then
    git clone --depth=1 -b "${SUSFS_BRANCH}" https://github.com/ShirkNeko/susfs4ksu.git susfs4ksu || { echo "::error::susfs4ksu would not clone from either mirror"; exit 1; }
  fi
  case "${SUSFS_BRANCH}" in
    gki-android14-6.1)  SUSFS_PIN="b57ed1998b82c4e3a2a81cdbf11172a560979c40" ;;
    gki-android15-6.6)  SUSFS_PIN="4a4cb1be85a4694372d3efb9420de69982eac29a" ;;
    gki-android16-6.12) SUSFS_PIN="9c9f19d8395693327c78df36569b44e94c187b8a" ;;
    *)                  SUSFS_PIN="" ;;
  esac
  if [ "${ROOT_VARIANT}" = "FinaSU" ] && [ -d susfs4ksu/.git ] && [ -n "$SUSFS_PIN" ]; then
    git -C susfs4ksu fetch --unshallow 2>/dev/null || git -C susfs4ksu fetch --depth=100 origin "${SUSFS_BRANCH}" 2>/dev/null || true
    if git -C susfs4ksu checkout -q "$SUSFS_PIN" 2>/dev/null; then
      echo "[+] SUSFS pinned to FinaSU-compatible commit ${SUSFS_PIN:0:10}"
    else
      echo "::error::could not pin SUSFS to $SUSFS_PIN - FinaSU on branch-tip susfs is a bootloop risk, not a warning"
      exit 1
    fi
  fi
fi

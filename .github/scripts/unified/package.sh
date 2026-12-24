#!/usr/bin/env bash
set -eo pipefail
. "$(dirname "$0")/lib.sh"

cd "$GITHUB_WORKSPACE"
git clone --depth=1 https://github.com/WildKernels/AnyKernel3.git AnyKernel3 || \
  git clone --depth=1 https://github.com/osm0sis/AnyKernel3.git AnyKernel3
AK3_COMMIT="$(git -C AnyKernel3 rev-parse --short HEAD 2>/dev/null || echo unknown)"
rm -rf AnyKernel3/.git

if [ -f kernel_workspace/out/dist/Image ]; then
  cp -f kernel_workspace/out/dist/Image AnyKernel3/Image
elif [ -f kernel_workspace/bazel-bin/common/${KTARGET:-kernel_aarch64}/Image ]; then
  cp -f kernel_workspace/bazel-bin/common/${KTARGET:-kernel_aarch64}/Image AnyKernel3/Image
else
  FOUND_IMG=$(find kernel_workspace -type f -name "Image" | head -n 1 || true)
  if [ -n "$FOUND_IMG" ]; then
    cp -f "$FOUND_IMG" AnyKernel3/Image
  fi
fi

if [ ! -f AnyKernel3/Image ]; then
  echo "[-] Error: Compiled kernel Image not found!"
  exit 1
fi

cat > AnyKernel3/tools/kmi-guard.sh <<'GUARD_EOF'
zip_kmi="@KMI@"
zip_page="@PAGE@"

run_rel="$(uname -r)"
run_kmi="$(echo "$run_rel" | grep -o 'android[0-9][0-9]*-[0-9][0-9]*' | head -n1)"
case "$(awk '/^KernelPageSize:/ { print $2; exit }' /proc/self/smaps 2>/dev/null)" in
  4)  run_page=4k ;;
  16) run_page=16k ;;
  *)  run_page="" ;;
esac

ui_print " " "  -> This zip:    KMI ${zip_kmi:-unknown}, $zip_page pages"
ui_print "  -> Running now: KMI ${run_kmi:-unknown}, ${run_page:-unknown} pages"

if [ -e /data/local/tmp/kmi_guard_off ]; then
  ui_print "  -> /data/local/tmp/kmi_guard_off is there, not checking"
elif [ -n "$zip_kmi" ] && [ -n "$run_kmi" ] && [ "$run_kmi" != "$zip_kmi" ]; then
  abort "  -> Wrong KMI generation for this phone ($run_rel)." \
        "     Its drivers are built for $run_kmi and will not load on $zip_kmi:" \
        "     that is a bootloop, so nothing was flashed." \
        "     Build ${run_kmi%-*}-$(echo "$run_rel" | cut -d. -f1,2) with kmi_generation=${run_kmi##*-} instead."
elif [ -n "$run_page" ] && [ "$run_page" != "$zip_page" ]; then
  abort "  -> Wrong page size for this phone." \
        "     It runs $run_page pages, this kernel is built for $zip_page:" \
        "     that is a bootloop, so nothing was flashed." \
        "     Build again with page_size=$run_page."
fi
GUARD_EOF
sed -i "s/@KMI@/${KMI_TAG}/; s/@PAGE@/${PAGE_SIZE}/" AnyKernel3/tools/kmi-guard.sh
if grep -q '^\. tools/ak3-core\.sh' AnyKernel3/anykernel.sh; then
  sed -i '/^\. tools\/ak3-core\.sh/a . $AKHOME/tools/kmi-guard.sh' AnyKernel3/anykernel.sh
  echo "[+] flash guard in place: KMI ${KMI_TAG:-unknown}, ${PAGE_SIZE} pages"
else
  echo "::warning::anykernel.sh has a layout this step does not know - the zip has no KMI / page-size guard"
fi

KVER_FULL="${RESOLVED_KVER}"
PS_TAG=""
[ "${PAGE_SIZE}" = "16k" ] && PS_TAG="-16k"
BLOCK_LIST="$(printf '%s' "$BLOCK_MODULES" | tr -cd 'A-Za-z0-9._,-')"
if [ -n "$BLOCK_LIST" ]; then
  sed -i "/^write_boot;/i patch_cmdline 'kernelsu.block_modules' 'kernelsu.block_modules=$BLOCK_LIST'" AnyKernel3/anykernel.sh
  grep -q "kernelsu.block_modules=$BLOCK_LIST" AnyKernel3/anykernel.sh || { echo "::error::could not wire block_modules into anykernel.sh"; exit 1; }
  echo "[+] block list for the boot police: $BLOCK_LIST"
fi

ZIP_NAME="${KVER_FULL}-${KERNEL_VERSION}${PS_TAG}-${ROOT_VARIANT}-AnyKernel3.zip"
(cd AnyKernel3 && zip -r9 "$GITHUB_WORKSPACE/$ZIP_NAME" .)

if susfs_driver; then
  SUSFS_STATE="ON, verified in .config @ $(cat kernel_workspace/susfs_commit.txt 2>/dev/null || echo '?')"
elif susfs_sources; then
  SUSFS_STATE="sources in-tree, inert (no driver here to drive it)"
else
  SUSFS_STATE="off"
fi

BUILT_CFG="$(built_config)"
cfg_state() {
  if [ -n "$BUILT_CFG" ] && grep -q "^CONFIG_$1=[ym]" "$BUILT_CFG"; then echo "on"; else echo "off"; fi
}

cat << EOF > BuildInfo.txt
Kernel Family: ${KERNEL_VERSION}
Resolved Kernel Version: ${KVER_FULL}
Page Size: ${PAGE_SIZE}
KMI: ${KMI_TAG} (flash only on a phone whose stock uname -r shows the same)
Manifest Branch: ${MANIFEST_BRANCH}
Device profile: ${PROFILE}
Root Implementation: ${ROOT_VARIANT}
Requested features: $(printf '%s' "$FEATURES" | sed 's/^,//; s/,$//')
SUSFS: ${SUSFS_STATE} (${SUSFS_BRANCH})
Blocked modules: ${BLOCK_LIST:-none}
Metamodule: ${METAMODULE}
Partition Guards: Baseband-guard $(cfg_state BBG), nv_guard $(cfg_state NV_WRITE_GUARD)
$(cat "$GITHUB_WORKSPACE/hardening-report.txt" 2>/dev/null || echo "Kernel hardening: off")
Networking Suite: $(cfg_state TCP_CONG_BBR) (stock BBR + FQ/CAKE; the BBRv3 backport is not applied)
Extended BPF/BTF: $(cfg_state DEBUG_INFO_BTF)
NTSync (/dev/ntsync): $(cfg_state NTSYNC)
DroidSpaces-OSS: $(cfg_state SYSVIPC)
Container CPU/pids limits: $(cfg_state CFS_BANDWIDTH)
Boot-state spoof: $(cfg_state DEVDCS_BOOTSTATE_SPOOF)
shell->su SELinux hide: $(cfg_state SELINUX_HIDE_SHELL_SU_TRANS)
Mosey wonder module: $(state_of mosey) (MAC: ${MOSEY_MAC:-Pixel-based, made on the phone})
NLMON Capture: $(cfg_state NLMON)
Module Check Bypass: $(state_of mismatch)
AnyKernel3: ${AK3_COMMIT}
Built by: test-unified-gki.yml (@Dev_DcS)
EOF

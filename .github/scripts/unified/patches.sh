#!/usr/bin/env bash
set -eo pipefail
. "$(dirname "$0")/lib.sh"

cd kernel_workspace
PATCH_DIR="$GITHUB_WORKSPACE/kernel_workspace/wild_patches"
SUSFS_DIR="$GITHUB_WORKSPACE/kernel_workspace/susfs4ksu"
SUBLEVEL="${RESOLVED_SUBLEVEL}"
SUSFS_REF="${SUSFS_REF:-}"

pushd common >/dev/null
case "${SECURITY_PATCHES}" in
  latest-cve)
    echo "[+] security_patches=latest-cve: topping up with post-release stable CVE fixes..."
    git config user.email "ci@local" 2>/dev/null || true
    git config user.name "ci" 2>/dev/null || true
    KVER="$(make -s kernelversion 2>/dev/null || true)"
    SERIES="$(echo "$KVER" | cut -d. -f1-2)"
    OUTD="$GITHUB_WORKSPACE/cve-out"; mkdir -p "$OUTD"
    OKF="$OUTD/cve-applied.txt"; SKF="$OUTD/cve-skipped.txt"; : > "$OKF"; : > "$SKF"
    STABLE="https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux-stable.git"
    if git fetch --no-tags --depth=400 "$STABLE" "linux-${SERIES}.y:refs/cve_tip" "refs/tags/v${KVER}:refs/tags/v${KVER}" 2>/dev/null; then
      for d in 800 1600 3200; do
        git merge-base --is-ancestor "v${KVER}" refs/cve_tip 2>/dev/null && break
        git fetch --no-tags --deepen="$d" "$STABLE" "linux-${SERIES}.y:refs/cve_tip" 2>/dev/null || break
      done
      if git merge-base --is-ancestor "v${KVER}" refs/cve_tip 2>/dev/null; then
        mapfile -t SHAS < <(git rev-list --reverse "v${KVER}..refs/cve_tip" 2>/dev/null)
        echo "[i] ${SERIES}: ${#SHAS[@]} post-${KVER} stable commits to try"
        for sha in "${SHAS[@]}"; do
          subj="$(git log -1 --format='%s' "$sha" 2>/dev/null || true)"
          if git format-patch -1 --stdout "$sha" 2>/dev/null | git am --3way >/dev/null 2>&1; then
            echo "$sha  $subj" >> "$OKF"
          else
            git am --abort >/dev/null 2>&1 || true
            echo "$sha  $subj" >> "$SKF"
          fi
        done
        echo "[+] latest-cve: applied $(wc -l < "$OKF" | tr -d ' '), skipped $(wc -l < "$SKF" | tr -d ' ') (lists in cve-out/)"
      else
        echo "::warning::latest-cve: base tag v${KVER} not reachable in the synced tree; skipping CVE top-up (monthly base is unchanged)"
      fi
    else
      echo "::warning::latest-cve: could not fetch the stable tree for ${SERIES}; skipping CVE top-up"
    fi
    ;;
  none)
    echo "[i] security_patches=none: building the base exactly as pinned"
    ;;
  *)
    echo "[i] security_patches=monthly: latest tagged GKI/LTS base carries the Android monthly CVE set"
    ;;
esac
popd >/dev/null

if susfs_sources; then
  if [ -n "$SUSFS_REF" ]; then
    if [ -d "$SUSFS_DIR/.git" ]; then
      if git -C "$SUSFS_DIR" fetch --depth=1 origin "$SUSFS_REF" 2>/dev/null; then
        SUSFS_WANT="FETCH_HEAD"
      else
        git -C "$SUSFS_DIR" fetch --unshallow origin 2>/dev/null || git -C "$SUSFS_DIR" fetch origin
        SUSFS_WANT="$SUSFS_REF"
      fi
      SUSFS_COMMIT="$(git -C "$SUSFS_DIR" rev-parse -q --verify "${SUSFS_WANT}^{commit}" 2>/dev/null || true)"
      if [ -z "$SUSFS_COMMIT" ]; then
        echo "::error::susfs_ref '$SUSFS_REF' not resolvable in susfs4ksu"
        exit 1
      fi
      git -C "$SUSFS_DIR" checkout -q "$SUSFS_COMMIT"
      echo "[+] SUSFS pinned to $SUSFS_REF (${SUSFS_COMMIT:0:10})"
    else
      echo "::warning::susfs_ref set but susfs4ksu is vendored (no .git) - ref ignored"
    fi
  fi
  { git -C "$SUSFS_DIR" rev-parse HEAD 2>/dev/null || echo "vendored sources/susfs4ksu"; } > "$GITHUB_WORKSPACE/kernel_workspace/susfs_commit.txt"

  SUSFS_PATCH="$SUSFS_DIR/kernel_patches/50_add_susfs_in_${SUSFS_BRANCH}.patch"
  if [ ! -f "$SUSFS_PATCH" ]; then
    echo "::error::SUSFS: no kernel patch for ${SUSFS_BRANCH} (expected $(basename "$SUSFS_PATCH"))"
    exit 1
  fi
  echo "[+] Copying SUSFS fs/ and include/linux/ sources..."
  cp -rf "$SUSFS_DIR/kernel_patches/fs/"* common/fs/
  cp -rf "$SUSFS_DIR/kernel_patches/include/linux/"* common/include/linux/

  case "${ROOT_VARIANT}" in
    KernelSU)
      for kp in "$SUSFS_DIR"/kernel_patches/KernelSU/*.patch; do
        [ -f "$kp" ] || continue
        echo "[+] KernelSU driver glue: $(basename "$kp")"
        if ! (cd KernelSU && patch -p1 --forward --dry-run < "$kp" >/dev/null && patch -p1 --forward < "$kp"); then
          echo "::error::$(basename "$kp") does not fit current KernelSU main - pin susfs_ref to a susfs4ksu commit that still matches the driver"
          exit 1
        fi
      done
      ;;
    BakaSU)
      SUSFS_DIR="$SUSFS_DIR" bash "$GITHUB_WORKSPACE/.github/actions/susfs/bakasu_compat/apply.sh" BakaSU "${KERNEL_VERSION}" "${SUBLEVEL}"
      ;;
    *)
      echo "[+] ${ROOT_VARIANT}: native SUSFS, kernel-side 50_add only"
      ;;
  esac

  cd common

  echo "[+] Applying $(basename "$SUSFS_PATCH")"
  if ! patch -p1 --forward --dry-run < "$SUSFS_PATCH" >/dev/null; then
    echo "::error::$(basename "$SUSFS_PATCH") does not fit this tree (${GKI_BRANCH}, sublevel $SUBLEVEL) - build the LTS tip or pin susfs_ref"
    exit 1
  fi
  patch -p1 --forward < "$SUSFS_PATCH"

else
  echo "[i] ${ROOT_VARIANT}: no SUSFS in this build (susfs feature is $(state_of susfs))"
  cd common
fi

U="$PATCH_DIR/common/unicode_bypass_fix_6.1+.patch"
[ -f "$U" ] && patch -p1 --forward --fuzz=3 < "$U" || true
LEFTOVERS="$(find . \( -name "*.rej" -o -name "*.orig" \) -print -delete)"
if grep -q '\.rej$' <<< "$LEFTOVERS"; then
  echo "::warning::tolerated patches left rejects behind:"
  printf '%s\n' "$LEFTOVERS" | grep '\.rej$' | sed 's/^/  reject: /'
fi

if has bbg; then
  echo "[+] Integrating Baseband Guard (BBG)..."
  BV="$GITHUB_WORKSPACE/sources/baseband-guard"
  if [ -d "$BV" ]; then
    echo "[+] Using vendored Baseband-guard from repo (pinned)"
    rm -rf Baseband-guard security/baseband-guard
    cp -a "$BV" Baseband-guard
    git -C Baseband-guard init -q 2>/dev/null || true
    git -C Baseband-guard remote add origin https://github.com/vc-teahouse/Baseband-guard 2>/dev/null || true
    ln -sfn ../Baseband-guard security/baseband-guard
    grep -q 'baseband-guard/' security/Makefile || \
      printf '\nobj-$(CONFIG_BBG) += baseband-guard/\n' >> security/Makefile
    grep -q 'security/baseband-guard/Kconfig' security/Kconfig || \
      sed -i 's#^source "security/keys/Kconfig"#&\nsource "security/baseband-guard/Kconfig"#' security/Kconfig
    if [ -f security/baseband-guard/baseband_guard.c ] && grep -q 'security/baseband-guard/Kconfig' security/Kconfig; then
      echo "[+] Baseband-guard wired (sources + Kconfig/Makefile)"
    else
      echo "::error::Baseband-guard could not be wired into security/"
      exit 1
    fi
  else
    BBG_PIN="028ff7fd509e2104596da7cc1ef8e6ce2a0c9082"
    rm -rf Baseband-guard security/baseband-guard
    git clone https://github.com/vc-teahouse/Baseband-guard.git Baseband-guard
    git -C Baseband-guard checkout -q "$BBG_PIN"
    ln -sfn ../Baseband-guard security/baseband-guard
    grep -q 'baseband-guard/' security/Makefile || \
      printf '\nobj-$(CONFIG_BBG) += baseband-guard/\n' >> security/Makefile
    grep -q 'security/baseband-guard/Kconfig' security/Kconfig || \
      sed -i 's#^source "security/keys/Kconfig"#&\nsource "security/baseband-guard/Kconfig"#' security/Kconfig
    if [ ! -f security/baseband-guard/baseband_guard.c ] || ! grep -q 'security/baseband-guard/Kconfig' security/Kconfig; then
      echo "::error::Baseband-guard could not be wired from pinned clone $BBG_PIN"
      exit 1
    fi
  fi
  if [ -d security/baseband-guard ]; then
    sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' security/Kconfig
    DEF="arch/arm64/configs/gki_defconfig"
    if grep -q '^CONFIG_LSM=' "$DEF" && ! grep -q '^CONFIG_LSM=.*baseband_guard' "$DEF"; then
      sed -i 's/^\(CONFIG_LSM="[^"]*\)selinux/\1selinux,baseband_guard/' "$DEF"
    fi
    grep -q baseband_guard security/Kconfig \
      && echo "[+] baseband_guard added to CONFIG_LSM default" \
      || echo "::warning::BBG: could not add baseband_guard to CONFIG_LSM"
  fi
fi

if has nv; then
  echo "[+] Integrating NV write guard (nv_guard LSM)..."
  NVD="$GITHUB_WORKSPACE/kernel-patches/nv_guard"
  if [ ! -f security/nv_guard/nv_guard.c ] && [ -f "$NVD/nv_guard.c" ]; then
    mkdir -p security/nv_guard
    cp "$NVD/nv_guard.c" "$NVD/Kconfig" "$NVD/Makefile" security/nv_guard/
    echo "[+] nv_guard sources copied into security/nv_guard/"
  fi
  if [ -f security/nv_guard/nv_guard.c ]; then
    grep -q 'security/nv_guard/Kconfig' security/Kconfig || \
      sed -i 's#^source "security/keys/Kconfig"#&\nsource "security/nv_guard/Kconfig"#' security/Kconfig
    grep -q 'nv_guard/' security/Makefile || \
      printf 'obj-$(CONFIG_NV_WRITE_GUARD) += nv_guard/\n' >> security/Makefile
    DEF="arch/arm64/configs/gki_defconfig"
    grep -q '^CONFIG_NV_WRITE_GUARD=y' "$DEF" || echo 'CONFIG_NV_WRITE_GUARD=y' >> "$DEF"
    sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /nv_guard/! s/selinux/selinux,nv_guard/ } }' security/Kconfig
    if grep -q '^CONFIG_LSM=' "$DEF" && ! grep -q '^CONFIG_LSM=.*nv_guard' "$DEF"; then
      sed -i 's/^\(CONFIG_LSM="[^"]*\)selinux/\1selinux,nv_guard/' "$DEF"
    fi
    echo "[+] nv_guard wired (sources + Kconfig/Makefile + CONFIG_LSM)"
  else
    echo "::warning::nv_write_guard requested but kernel-patches/nv_guard sources not found; skipping"
  fi
fi

if [ -d security/baseband-guard ] || [ -f security/nv_guard/nv_guard.c ]; then
  if ! sh "$GITHUB_WORKSPACE/kernel-patches/lsm-slots/add-lsm-slots.sh" .; then
    echo "::error::could not reserve LSM slots for Baseband-guard / nv_guard"
    exit 1
  fi
fi

if has usb; then
  echo "[+] Applying USB hardening switches (deny_new_usb + deny_usb_gadget)..."
  USBD="$GITHUB_WORKSPACE/kernel-patches/usb-hardening"
  if [ -d "$USBD" ]; then
    for p in "$USBD"/0001-usb-core-add-deny_new_usb-sysctl.patch \
             "$USBD"/0002-usb-gadget-add-deny_usb_gadget-sysctl.patch; do
      [ -f "$p" ] || { echo "::error::USB hardening: missing $(basename "$p")"; exit 1; }
      if patch -p1 -N -s --fuzz=3 --dry-run -i "$p" >/dev/null 2>&1; then
        patch -p1 -N -s --fuzz=3 --no-backup-if-mismatch -i "$p"
        echo "[+] applied $(basename "$p")"
      else
        echo "::error::USB hardening patch did not apply cleanly: $(basename "$p")"
        exit 1
      fi
    done
    echo "[+] USB hardening switches in place"
  else
    echo "::error::USB hardening requested but kernel-patches/usb-hardening not found"
    exit 1
  fi
fi

if has hardening; then
  echo "[+] Applying @Dev_DcS kernel hardening config..."
  DEF="arch/arm64/configs/gki_defconfig"
  grep -q '^CONFIG_ZERO_CALL_USED_REGS=y'   "$DEF" || echo 'CONFIG_ZERO_CALL_USED_REGS=y'   >> "$DEF"
  grep -q '^CONFIG_SECURITY_DMESG_RESTRICT=y' "$DEF" || echo 'CONFIG_SECURITY_DMESG_RESTRICT=y' >> "$DEF"
  case "${KERNEL_VERSION}" in
    android15-6.6|android16-6.12)
      grep -q '^CONFIG_LIST_HARDENED=y' "$DEF" || echo 'CONFIG_LIST_HARDENED=y' >> "$DEF"
      ;;
    *)
      echo "[i] LIST_HARDENED skipped on ${KERNEL_VERSION} (6.6+ only)"
      ;;
  esac
  echo "[+] hardening config appended"
fi

if has tracerpid; then
  echo "[+] Applying TracerPid leak fix (hide_tracerpid)..."
  TPP="$GITHUB_WORKSPACE/kernel-patches/hardening/0001-proc-hide-tracerpid.patch"
  if [ -f "$TPP" ]; then
    if patch -p1 -N -s --fuzz=3 --dry-run -i "$TPP" >/dev/null 2>&1; then
      patch -p1 -N -s --fuzz=3 --no-backup-if-mismatch -i "$TPP"
      echo "[+] TracerPid fix applied"
    else
      echo "::error::TracerPid patch did not apply cleanly"
      exit 1
    fi
  else
    echo "::error::TracerPid fix requested but patch not found"
    exit 1
  fi
fi

if has prochide; then
  echo "[+] Applying /proc/net/unix manager-socket hider (proc-hide)..."
  PNU="$GITHUB_WORKSPACE/kernel-patches/proc-hide/0001-proc-net-unix-hide-manager-socket.patch"
  if [ -f "$PNU" ]; then
    if patch -p1 -N -s --fuzz=3 --dry-run -i "$PNU" >/dev/null 2>&1; then
      patch -p1 -N -s --fuzz=3 --no-backup-if-mismatch -i "$PNU"
      echo "[+] proc-hide applied (inert until net.hide_manager_socket=1)"
    else
      echo "::error::proc-hide patch did not apply cleanly"
      exit 1
    fi
  else
    echo "::error::proc-hide requested but patch not found"
    exit 1
  fi
fi

echo "[+] Integrating boot-state concealment (devdcs_bootstate)..."
BSD="$GITHUB_WORKSPACE/kernel-patches/bootstate-spoof"
if [ -f "$BSD/devdcs_bootstate.c" ]; then
  cp -f "$BSD/devdcs_bootstate.c" init/devdcs_bootstate.c
  cp -f "$BSD/Kconfig" Kconfig.devdcs_bootstate
  grep -q 'Kconfig.devdcs_bootstate' Kconfig || \
    echo 'source "Kconfig.devdcs_bootstate"' >> Kconfig
  grep -q 'devdcs_bootstate\.o' init/Makefile || \
    printf 'obj-$(CONFIG_DEVDCS_BOOTSTATE_SPOOF) += devdcs_bootstate.o\n' >> init/Makefile
  echo "[+] devdcs_bootstate wired (source + Kconfig + Makefile)"
  if has bootspoof; then
    DEF="arch/arm64/configs/gki_defconfig"
    grep -q '^CONFIG_DEVDCS_BOOTSTATE_SPOOF=y' "$DEF" || echo 'CONFIG_DEVDCS_BOOTSTATE_SPOOF=y' >> "$DEF"
    echo "[!] boot-state spoof ON - presentation only; boot-test, and pair with a keybox for hardware attestation"
  else
    echo "[i] boot-state spoof built but OFF (set enable_bootstate_spoof=true to enable)"
  fi
else
  echo "::warning::bootstate-spoof sources not found; skipping"
fi

if has ntsync; then
  echo "[+] Applying NTSync for ${KERNEL_VERSION}..."
  NT="$PATCH_DIR/common/ntsync"
  if [ "${KERNEL_VERSION}" = "android16-6.12" ]; then
    rm -f include/uapi/linux/ntsync.h drivers/misc/ntsync.c
  fi
  COMPAT="$NT/ntsync_compat_${KERNEL_VERSION}.patch"
  if [ -f "$COMPAT" ]; then patch -p1 --forward --fuzz=3 < "$COMPAT" || true; else echo "::warning::NTSync: compat patch not found ($COMPAT)"; fi
  if [ -f "$NT/ntsync_base.patch" ]; then patch -p1 --forward --fuzz=3 < "$NT/ntsync_base.patch" || true; else echo "::warning::NTSync: ntsync_base.patch not found"; fi
fi

if has net; then
  echo "[+] Applying Networking patches for ${KVER_SHORT}..."
  find "$PATCH_DIR/common" -path "*${KVER_SHORT}*" -name "*bbr*.patch" -exec sh -c 'patch -p1 --forward --fuzz=3 < "$1" || true' _ {} \;
fi

if has droidspaces; then
  echo "[+] Applying DroidSpaces-OSS kernel patches..."
  DSP="$PATCH_DIR/common/droidspaces"

  apply_dsp_soft() {
    f="$1"; label="$2"
    if [ ! -f "$f" ]; then echo "::warning::DroidSpaces: $label patch not found ($f)"; return; fi
    if patch -p1 -N -s --dry-run -i "$f" >/dev/null 2>&1; then
      patch -p1 -N -s --no-backup-if-mismatch -i "$f"; echo "  [ok]   $label"
    else
      echo "::warning::DroidSpaces: $label did not apply on ${KERNEL_VERSION}; skipped"
    fi
  }
  apply_dsp_soft "$DSP/0001-Return-ghost-task-if-task-is-null-and-is-requested-b.patch" "ghost-task pid.c guard"
  apply_dsp_soft "$DSP/0001-Guard-USER_NS-for-non-root-users.patch" "USER_NS non-root guard"
  apply_dsp_soft "$DSP/export_ipc_ns_for_rust_binder.patch" "export ipc_ns for rust binder (6.12 rust_binder.ko)"

  case "$KVER_SHORT" in
    6.12|6.13|6.14|6.15) KABI="$DSP/fix_sysvipc_kabi_a16-6.12.patch"; SLOTS="gendwarfksyms __kabi_ignored unions" ;;
    *)                   KABI="$DSP/fix_sysvipc_kabi_6_7_8.patch";    SLOTS="ANDROID_KABI reserved slots 6/7/8" ;;
  esac
  echo "[+] SysV IPC: relocating sysvsem/sysvshm ($SLOTS) for ${KVER_SHORT}..."
  if [ ! -f "$KABI" ]; then
    echo "::error::DroidSpaces: SysV IPC kABI patch missing ($KABI)"; exit 1
  fi
  if ! patch -p1 -N --fuzz=3 --dry-run -i "$KABI" >/dev/null 2>&1; then
    echo "::error::DroidSpaces: $(basename "$KABI") does not apply on ${KERNEL_VERSION} - refusing to enable CONFIG_SYSVIPC without the kABI relocation (would bootloop). Check the ANDROID_KABI reserved slots are still free in task_struct."
    exit 1
  fi
  patch -p1 -N --fuzz=3 --no-backup-if-mismatch -i "$KABI"
  echo "  [ok]   SysV IPC kABI relocation applied (task_struct CRC unchanged)"
fi

if has perf; then
  echo "[+] Applying WildKernels performance patches..."
  for name in \
    add_timeout_wakelocks_globally adjust_cpu_scan_order \
    avoid_extra_s2idle_wake_attempts clear_page_16bytes_align \
    disable_cache_hot_buddy f2fs_enlarge_min_fsync_blocks \
    f2fs_reduce_congestion file_struct_8bytes_align \
    increase_ext4_default_commit_age increase_sk_mem_packets \
    int_sqrt mem_opt_prefetch minimise_wakeup_time optimise_memcmp \
    optimized_mem_operations reduce_cache_pressure reduce_freeze_timeout \
    reduce_gc_thread_sleep_time reduce_pci_pme_wakeups \
    use_unlikely_wrap_cpufreq; do
    p="$PATCH_DIR/common/${name}.patch"
    [ -f "$p" ] || continue
    if patch -p1 -N -s --dry-run -i "$p" >/dev/null 2>&1; then
      patch -p1 -N -s --no-backup-if-mismatch -i "$p"
      echo "  [ok]   $name"
    else
      echo "  [skip] $name (doesn't apply on ${KERNEL_VERSION})"
    fi
  done
fi

if has mismatch && [ -f kernel/module/version.c ]; then
  echo "[+] Applying Module Check Bypass..."
  sed -i 's/return 0;/return 1;/g' kernel/module/version.c || true
fi

LEFTOVERS="$(find . \( -name "*.rej" -o -name "*.orig" \) -print -delete)"
if grep -q '\.rej$' <<< "$LEFTOVERS"; then
  echo "::warning::tolerated patches left rejects behind:"
  printf '%s\n' "$LEFTOVERS" | grep '\.rej$' | sed 's/^/  reject: /'
fi

if has hide_shell_su; then
  bash "$GITHUB_WORKSPACE/Construction_Site/KernelStuff/selinux_hide_shell_su/apply.sh" "$GITHUB_WORKSPACE/kernel_workspace/common"
fi

#!/usr/bin/env bash
set -eo pipefail
. "$(dirname "$0")/lib.sh"

cd kernel_workspace/common
: > .scmversion 2>/dev/null || true
DEFCONFIG="arch/arm64/configs/gki_defconfig"

set_kconfig() {
  local key="$1"
  local val="$2"
  sed -i "/^${key}=/d" "$DEFCONFIG"
  sed -i "/^# ${key} is not set/d" "$DEFCONFIG"
  if [ "$val" = "n" ]; then
    echo "# ${key} is not set" >> "$DEFCONFIG"
  else
    echo "${key}=${val}" >> "$DEFCONFIG"
  fi
}

if [ -f scripts/setlocalversion ]; then
  sed -i 's/-maybe-dirty//g; s/-dirty//g' scripts/setlocalversion
fi
sed -i 's/-maybe-dirty//g' ../build/kernel/kleaf/impl/stamp.bzl 2>/dev/null || true
set_kconfig CONFIG_LOCALVERSION_AUTO n

CUSTOM_KERNEL_NAME="${KERNEL_NAME:-}"
if [ -n "$CUSTOM_KERNEL_NAME" ]; then
  KN="$(printf '%s' "$CUSTOM_KERNEL_NAME" | tr -cd 'A-Za-z0-9._-')"
  if [ -n "$KN" ]; then
    set_kconfig CONFIG_LOCALVERSION "\"-$KN\""
    PS_FRAG="../build/kernel/kleaf/impl/defconfig/arm64_16k_defconfig"
    if grep -qs '^CONFIG_LOCALVERSION=' "$PS_FRAG"; then
      sed -i "s/^CONFIG_LOCALVERSION=.*/CONFIG_LOCALVERSION=\"-$KN\"/" "$PS_FRAG"
    fi
    echo "[+] Kernel name: -$KN"
  fi
fi

set_kconfig CONFIG_WERROR n
case "${ZRAM_ALGO}" in
  zstd)
    set_kconfig CONFIG_CRYPTO_ZSTD y
    set_kconfig CONFIG_ZRAM_DEF_COMP_ZSTD y
    set_kconfig CONFIG_ZRAM_DEF_COMP "\"zstd\""
    echo "[+] ZRAM default compressor: zstd"
    ;;
  *)
    set_kconfig CONFIG_CRYPTO_LZ4 y
    set_kconfig CONFIG_ZRAM_DEF_COMP_LZ4 y
    echo "[+] ZRAM default compressor: lz4 (default)"
    ;;
esac
echo "KBUILD_CFLAGS += -Wno-error -Wno-unused-variable -Wno-unused-function -Wno-unused-label -Wno-unused-but-set-variable" >> Makefile

if is_ksu; then
  set_kconfig CONFIG_KSU y
  set_kconfig CONFIG_KPROBES y
fi
if is_ksu || is_apatch || has kpm; then
  set_kconfig CONFIG_KALLSYMS_ALL y
fi
if susfs_driver; then
  set_kconfig CONFIG_KSU_SUSFS y
  set_kconfig CONFIG_KSU_SUSFS_SUS_PATH y
  set_kconfig CONFIG_KSU_SUSFS_SUS_MOUNT y
  set_kconfig CONFIG_KSU_SUSFS_SUS_KSTAT y
  set_kconfig CONFIG_KSU_SUSFS_SPOOF_UNAME y
  set_kconfig CONFIG_KSU_SUSFS_ENABLE_LOG y
  set_kconfig CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS y
  set_kconfig CONFIG_KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG y
  set_kconfig CONFIG_KSU_SUSFS_OPEN_REDIRECT y
  set_kconfig CONFIG_KSU_SUSFS_SUS_MAP y
  set_kconfig CONFIG_KSU_HOOK_SUSFS_INLINE y
  set_kconfig CONFIG_KSU_HOOK_TRACEPOINT n
fi

if has hide_shell_su; then
  set_kconfig CONFIG_SELINUX_HIDE_SHELL_SU_TRANS y
fi

if [ "${METAMODULE}" != "none" ]; then
  set_kconfig CONFIG_TMPFS_XATTR y
  set_kconfig CONFIG_TMPFS_POSIX_ACL y
  case "${METAMODULE}" in
    Mountify|Hybrid) set_kconfig CONFIG_OVERLAY_FS y ;;
  esac
fi

if has droidspaces; then
  set_kconfig CONFIG_PID_NS y
  set_kconfig CONFIG_UTS_NS y
  set_kconfig CONFIG_NET_NS y
  set_kconfig CONFIG_IPC_NS y
  set_kconfig CONFIG_USER_NS y
  set_kconfig CONFIG_SYSVIPC y
  set_kconfig CONFIG_POSIX_MQUEUE y
  set_kconfig CONFIG_DEVTMPFS y
  set_kconfig CONFIG_OVERLAY_FS y
  set_kconfig CONFIG_TMPFS_POSIX_ACL y
  set_kconfig CONFIG_TMPFS_XATTR y
  set_kconfig CONFIG_NETFILTER_XT_MATCH_ADDRTYPE y
  set_kconfig CONFIG_NETFILTER_XT_TARGET_REJECT y
  set_kconfig CONFIG_NETFILTER_XT_TARGET_LOG y
  set_kconfig CONFIG_NETFILTER_XT_MATCH_RECENT y
  set_kconfig CONFIG_IP_SET y
  set_kconfig CONFIG_IP_SET_HASH_IP y
  set_kconfig CONFIG_IP_SET_HASH_NET y
  set_kconfig CONFIG_NETFILTER_XT_SET y
  set_kconfig CONFIG_MACVLAN y
  set_kconfig CONFIG_NF_NAT y
  set_kconfig CONFIG_IP6_NF_NAT y
  set_kconfig CONFIG_IP6_NF_TARGET_MASQUERADE y
  echo "[+] DroidSpaces: PID/UTS/NET/IPC/USER ns + SysV IPC + POSIX MQ + devtmpfs + overlay + netfilter/ipset + macvlan/IPv6-NAT (GKI-ABI-safe set)"
fi

if has cgroup; then
  set_kconfig CONFIG_CGROUP_SCHED y
  set_kconfig CONFIG_FAIR_GROUP_SCHED y
  set_kconfig CONFIG_CFS_BANDWIDTH y
  set_kconfig CONFIG_CGROUP_PIDS y
  echo "[!] Container CPU/pids limits: CFS_BANDWIDTH + CGROUP_PIDS ON - these shift GKI ABI structs; the post-build KMI check will fail the build if a Pixel-list symbol CRC moves, and a boot test is required for the rest"
fi

if has net; then
  set_kconfig CONFIG_WIREGUARD y
  set_kconfig CONFIG_TCP_CONG_ADVANCED y
  set_kconfig CONFIG_TCP_CONG_BBR y
  set_kconfig CONFIG_TCP_CONG_BIC n
  set_kconfig CONFIG_TCP_CONG_WESTWOOD n
  set_kconfig CONFIG_TCP_CONG_HTCP n
  set_kconfig CONFIG_NET_SCH_FQ y
  set_kconfig CONFIG_NET_SCH_CAKE y
  set_kconfig CONFIG_IP_SET y
  set_kconfig CONFIG_IP_SET_MAX 256
  set_kconfig CONFIG_NETFILTER_XT_TARGET_HL y
  set_kconfig CONFIG_NETFILTER_XT_TARGET_CONNMARK y
  if grep -q 'fs/netfs/netfs.ko' modules.bzl 2>/dev/null && \
     grep -q 'select NETFS_SUPPORT' fs/smb/client/Kconfig 2>/dev/null; then
    echo "[i] CIFS left out on ${KERNEL_VERSION}: it would turn the GKI module netfs.ko into a built-in"
  else
    set_kconfig CONFIG_CIFS y
  fi
fi

if has nlmon; then
  set_kconfig CONFIG_NLMON y
fi

if has bpf; then
  set_kconfig CONFIG_BPF_SYSCALL y
  set_kconfig CONFIG_BPF_JIT y
  set_kconfig CONFIG_DEBUG_INFO_BTF y
fi

if has ntsync && [ -f drivers/misc/ntsync.c ]; then
  set_kconfig CONFIG_NTSYNC y
fi

sed -i 's/check_defconfig//' build.config.gki* || true
sed -i 's/TRIM_NONLISTED_KMI=1/TRIM_NONLISTED_KMI=0/g' build.config.gki* || true
sed -i 's/KMI_SYMBOL_LIST_STRICT_MODE=1/KMI_SYMBOL_LIST_STRICT_MODE=0/g' build.config.gki* || true

for f in android/abi_gki_protected_exports_*; do
  [ -f "$f" ] && : > "$f"
done
for bzl in BUILD.bazel ../build/kernel/kleaf/common_kernels.bzl; do
  if [ -f "$bzl" ]; then
    sed -i 's/trim_nonlisted_kmi = True/trim_nonlisted_kmi = False/g' "$bzl" || true
    sed -i 's/kmi_symbol_list_strict_mode = True/kmi_symbol_list_strict_mode = False/g' "$bzl" || true
  fi
done

if [ -f BUILD.bazel ] && grep -q '^common_kernel($' BUILD.bazel; then
  for t in kernel_aarch64 kernel_aarch64_16k; do
    if grep -q "^    name = \"$t\",\$" BUILD.bazel && \
       ! sed -n "/^    name = \"$t\",\$/,/^)/p" BUILD.bazel | grep -q 'check_defconfig'; then
      sed -i "/^    name = \"$t\",\$/a\\    check_defconfig = \"disabled\"," BUILD.bazel
      echo "[+] Kleaf defconfig check disabled for $t"
    fi
  done
fi
KLEAF_CK="../build/kernel/kleaf/common_kernels.bzl"
if [ -f "$KLEAF_CK" ]; then
  sed -i 's/"match" if pre_defconfig_fragments else "minimized"/"disabled"/' "$KLEAF_CK" || true
fi

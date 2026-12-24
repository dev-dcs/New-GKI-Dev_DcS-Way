#!/usr/bin/env bash
set -eo pipefail
. "$(dirname "$0")/lib.sh"

cd kernel_workspace
cfg="$(built_config)"
[ -n "$cfg" ] || { echo "::error::no .config anywhere after the build - can't verify susfs, refusing to guess"; exit 1; }
if susfs_driver; then
  grep -q "^CONFIG_KSU_SUSFS=y" "$cfg" || { echo "::error::CONFIG_KSU_SUSFS is not in $cfg - the driver offers no such symbol, so susfs.o never compiled. This would have shipped as a 'susfs' build with zero susfs in it."; exit 1; }
fi
if has kpm || is_apatch; then
  grep -q "^CONFIG_KALLSYMS_ALL=y" "$cfg" || { echo "::error::bundle_kpm asked but CONFIG_KALLSYMS_ALL didn't stick - a KPM runtime would starve on this kernel"; exit 1; }
fi
if susfs_driver; then
  obj="$(find -L bazel-bin out -name 'susfs*.o' -type f 2>/dev/null | head -n1 || true)"
  [ -n "$obj" ] || { echo "::error::config claims susfs but no susfs object exists in the output tree - something's lying"; exit 1; }
  echo "[+] susfs verified in the walls: CONFIG_KSU_SUSFS=y and $(basename "$obj") on disk"
fi

missing=""
for opt in NETFILTER_XT_TARGET_NFQUEUE NETFILTER_NETLINK_QUEUE \
           NF_CONNTRACK NETFILTER_XT_MATCH_CONNTRACK \
           NF_CONNTRACK_MARK NETFILTER_XT_CONNMARK \
           NETFILTER_XT_TARGET_CONNMARK NETFILTER_XT_MATCH_CONNMARK; do
  grep -q "^CONFIG_${opt}=y" "$cfg" || missing="$missing CONFIG_${opt}"
done
if [ -n "$missing" ]; then
  echo "::error::not built into this kernel:$missing - NFQUEUE / conntrack / connmark rules would fail on the phone"
  exit 1
fi
echo "[+] netfilter verified: NFQUEUE, conntrack and connmark are built in"

feature_rc=0
for pair in bbg:BBG nv:NV_WRITE_GUARD ntsync:NTSYNC net:TCP_CONG_BBR nlmon:NLMON hide_shell_su:SELINUX_HIDE_SHELL_SU_TRANS droidspaces:SYSVIPC bpf:DEBUG_INFO_BTF bootspoof:DEVDCS_BOOTSTATE_SPOOF; do
  if has "${pair%%:*}" && ! grep -q "^CONFIG_${pair##*:}=[ym]" "$cfg"; then
    echo "::error::feature '${pair%%:*}' was requested but CONFIG_${pair##*:} is absent from $cfg"
    feature_rc=1
  fi
done
if has hardening; then
  python3 "$GITHUB_WORKSPACE/scripts/hardening_config.py" verify --config "$cfg" \
    --manifest "$GITHUB_WORKSPACE/hardening-manifest.json" \
    --report "$GITHUB_WORKSPACE/hardening-report.txt" || feature_rc=1
fi
exit "$feature_rc"

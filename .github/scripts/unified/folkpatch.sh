#!/usr/bin/env bash
set -uo pipefail
. "$(dirname "$0")/lib.sh"

is_apatch || { echo "[i] ${ROOT_VARIANT}: prepatch only applies to the APatch family"; exit 0; }

cd kernel_workspace
IMG="$GITHUB_WORKSPACE/AnyKernel3/Image"
if [ ! -f "$IMG" ]; then echo "::error::FolkPatch: no AnyKernel3/Image to prepatch - the stock build above did not produce one"; exit 1; fi

SKEY="${APATCH_SUPERKEY:-}"
[ -n "$SKEY" ] || SKEY="$(jq -r '.inputs.superkey // empty' "$GITHUB_EVENT_PATH")"
if [ -z "$SKEY" ]; then
  echo "::error::ci_prepatch needs a SuperKey and blank is no longer rolled for you - a random key printed in CI logs on a public repo is a root-equivalent leak. Generate one yourself: openssl rand -hex 8"
  exit 1
fi
echo "::add-mask::$SKEY"
echo "[+] superkey supplied and masked - it will not show up again"

case "${ROOT_VARIANT}" in
  APatch) KP_REPO="https://github.com/bmax121/KernelPatch" ;;
  Aster)  KP_REPO="https://github.com/LyraVoid/KernelPatch-Aster" ;;
  *)      KP_REPO="https://github.com/LyraVoid/KernelPatch" ;;
esac
KP="$RUNNER_TEMP/kernelpatch"; rm -rf "$KP"
if ! git clone --depth=1 "$KP_REPO" "$KP"; then
  echo "::warning::${ROOT_VARIANT}: KernelPatch clone failed ($KP_REPO), skipping prepatch"; exit 0
fi
if ! make -C "$KP/tools" >/dev/null 2>&1; then
  ( cd "$KP/tools" && rm -rf build && mkdir -p build && cd build \
      && cmake .. >/dev/null 2>&1 && cmake --build . >/dev/null 2>&1 ) || true
fi
KPTOOLS="$(find "$KP/tools" -maxdepth 3 -type f -name kptools -perm -u+x 2>/dev/null | head -n1 || true)"
if [ -z "$KPTOOLS" ]; then echo "::error::FolkPatch: kptools build failed - ci_prepatch was explicitly asked for, not skipping quietly"; exit 1; fi

command -v aarch64-linux-gnu-gcc >/dev/null 2>&1 || sudo apt-get install -y gcc-aarch64-linux-gnu >/dev/null 2>&1 || true
if ! make -C "$KP/kernel" TARGET_COMPILE=aarch64-linux-gnu- >/dev/null 2>&1; then
  make -C "$KP/kernel" >/dev/null 2>&1 || true
fi
KPIMG="$(find "$KP/kernel" -maxdepth 2 -type f -name 'kpimg*' ! -name '*.lds' 2>/dev/null | head -n1 || true)"
if [ -z "$KPIMG" ]; then echo "::error::FolkPatch: kpimg build failed (no aarch64 toolchain?) - ci_prepatch was explicitly asked for, not skipping quietly"; exit 1; fi

CL="$(find prebuilts*/clang/host/linux-x86 -maxdepth 2 -path '*/clang-r*/bin' -type d 2>/dev/null | sort -V | tail -n1 || true)"
CLANG=""; [ -n "$CL" ] && [ -x "$PWD/$CL/clang" ] && CLANG="$PWD/$CL/clang"
command -v aarch64-linux-gnu-gcc >/dev/null 2>&1 || sudo apt-get install -y gcc-aarch64-linux-gnu >/dev/null 2>&1 || true
mkdir -p "$RUNNER_TEMP/kpms" "$GITHUB_WORKSPACE/folkpatch_companions"
kpm_have() { ls "$RUNNER_TEMP/kpms/"*.kpm 2>/dev/null | grep -qiE "$1"; }

if ls "$GITHUB_WORKSPACE/sources/kpms/"*.kpm >/dev/null 2>&1; then
  cp "$GITHUB_WORKSPACE/sources/kpms/"*.kpm "$RUNNER_TEMP/kpms/"
  echo "[+] vendored KPMs: $(ls "$GITHUB_WORKSPACE/sources/kpms/"*.kpm | xargs -n1 basename | tr '\n' ' ')"
fi

if ! kpm_have 'nomount'; then
  gh release download --repo lzghzr/APatch_kpm --pattern 'NoMount.kpm' --dir "$RUNNER_TEMP/kpms" 2>/dev/null \
    && echo "[+] NoMount.kpm fetched" \
    || echo "::warning::FolkPatch: NoMount.kpm not fetched (lzghzr/APatch_kpm); vendor it under sources/kpms/"
fi
gh release download --repo lzghzr/APatch_kpm --pattern 'NoMount-kpm.zip' --dir "$GITHUB_WORKSPACE/folkpatch_companions" 2>/dev/null \
  || echo "::warning::FolkPatch: NoMount companion zip not fetched - grab it from lzghzr/APatch_kpm releases"

case "${HIDE_KPM}" in
  xechide)
    XE="$RUNNER_TEMP/xechide"; rm -rf "$XE"
    if command -v zig >/dev/null 2>&1 && git clone --depth=1 https://github.com/byBOOK10086/XEChide "$XE" 2>/dev/null; then
      KP_SRC="$KP" bash "$XE/kpm/build.sh" >/dev/null 2>&1 && [ -f "$XE/kpm/out/xechide.kpm" ] \
        && { cp "$XE/kpm/out/xechide.kpm" "$RUNNER_TEMP/kpms/"; echo "[+] xechide.kpm built"; } \
        || echo "::warning::FolkPatch: XEChide build failed - vendor your xechide.kpm under sources/kpms/"
    else
      echo "::warning::FolkPatch: zig/XEChide unavailable - vendor your xechide.kpm under sources/kpms/"
    fi
    ;;
  hide_env)
    HD="$RUNNER_TEMP/hide_env"; rm -rf "$HD"
    if git clone --depth=1 https://github.com/klcok/kpm-hide-env "$HD" 2>/dev/null; then
      make -C "$HD" TARGET_COMPILE=aarch64-linux-gnu- KP_DIR="$KP" >/dev/null 2>&1 || true
      HKPM="$(find "$HD" -maxdepth 1 -name 'hide_env*.kpm' 2>/dev/null | sort | head -n1 || true)"
      [ -n "$HKPM" ] && { cp "$HKPM" "$RUNNER_TEMP/kpms/hide_env.kpm"; echo "[+] hide_env.kpm ready"; } \
        || echo "::warning::FolkPatch: hide_env KPM unavailable - vendor it under sources/kpms/"
      for z in "$HD"/hide_env-kpm.zip "$HD"/hide_env_v*.zip; do [ -f "$z" ] && { cp "$z" "$GITHUB_WORKSPACE/folkpatch_companions/"; break; }; done
    else
      echo "::warning::FolkPatch: kpm-hide-env clone failed - vendor hide_env.kpm under sources/kpms/"
    fi
    ;;
  *) echo "[i] slot #2 hide KPM: none" ;;
esac

if ! kpm_have 'selinux'; then
  SH="$RUNNER_TEMP/selinux_hook"; rm -rf "$SH"
  if git clone --depth=1 https://github.com/Admirepowered/selinux_hook "$SH" 2>/dev/null; then
    BD="$SH"; [ -d "$SH/selinux_hook" ] && BD="$SH/selinux_hook"
    built=""
    if [ -n "$CLANG" ]; then make -C "$BD" CC="$CLANG --target=aarch64-linux-android33" KP_DIR="$KP" >/dev/null 2>&1 && built=1; fi
    [ -n "$built" ] || { make -C "$BD" TARGET_COMPILE=aarch64-linux-gnu- KP_DIR="$KP" >/dev/null 2>&1 && built=1; }
    shk="$(find "$BD" -maxdepth 1 -name '*.kpm' 2>/dev/null | head -n1 || true)"
    [ -n "$shk" ] && { cp "$shk" "$RUNNER_TEMP/kpms/selinux_magisk_access_filter.kpm"; echo "[+] selinux_magisk_access_filter.kpm built"; } \
      || echo "::warning::FolkPatch: selinux_hook build failed - vendor your selinux_magisk_access_filter.kpm under sources/kpms/"
  else
    echo "::warning::FolkPatch: selinux_hook clone failed - vendor selinux_magisk_access_filter.kpm under sources/kpms/"
  fi
fi

SKD="$GITHUB_WORKSPACE/sources/susfs-kpm"
if [ -f "$SKD/Makefile" ]; then
  make -C "$SKD" TARGET_COMPILE=aarch64-linux-gnu- KP_DIR="$KP" >/dev/null 2>&1 \
    && find "$SKD" -name '*.kpm' -exec cp {} "$RUNNER_TEMP/kpms/" \; 2>/dev/null \
    && echo "[+] built SUSFS KPM" \
    || echo "::warning::FolkPatch: SUSFS KPM build failed"
fi

KPM_ARGS=()
while IFS= read -r kpm; do
  [ -n "$kpm" ] || continue
  nm="$(basename "$kpm" .kpm)"
  KPM_ARGS+=( -M "$kpm" -T kpm -N "$nm" -V load -A "" )
  echo "[+] embedding KPM: $nm"
done < <(find "$RUNNER_TEMP/kpms" -type f -name '*.kpm' 2>/dev/null)
[ "${#KPM_ARGS[@]}" -gt 0 ] || echo "::warning::FolkPatch: no KPMs embedded (all sources failed); baking root only"

if "$KPTOOLS" -p -i "$IMG" -S "$SKEY" -k "$KPIMG" "${KPM_ARGS[@]}" -o "$RUNNER_TEMP/Image.kp"; then
  cp "$RUNNER_TEMP/Image.kp" "$IMG"
  KVER_FULL="${RESOLVED_KVER}"
  ZIP="$GITHUB_WORKSPACE/${KVER_FULL}-${KERNEL_VERSION}-${ROOT_VARIANT}-prepatched-AnyKernel3.zip"
  ( cd "$GITHUB_WORKSPACE/AnyKernel3" && zip -r9 "$ZIP" . )
  {
    echo "${ROOT_VARIANT} CI-prepatched kernel (@Dev_DcS)"
    echo "KernelPatch: ${KP_REPO#https://github.com/} (built in CI)"
    echo "SuperKey: the one you supplied (masked in logs, not written here either)"
    echo "Embedded KPMs: $(ls "$RUNNER_TEMP/kpms"/*.kpm 2>/dev/null | xargs -r -n1 basename | tr '\n' ' ')"
    echo "Also flash (folkpatch_companions/): $(ls "$GITHUB_WORKSPACE/folkpatch_companions" 2>/dev/null | tr '\n' ' ')"
    echo "NOTE: experimental - verify the FolkPatch app accepts this image; if boot fails, flash the stock zip and patch on-device instead. NoMount/hide_env also need their companion zip flashed to do anything."
  } > "$GITHUB_WORKSPACE/FolkPatch-prepatched.txt"
  echo "[+] FolkPatch-prepatched zip: $(basename "$ZIP")"
else
  echo "::error::FolkPatch: kptools patch failed (kpimg/ABI mismatch?) - stock zip is unaffected but the prepatch you asked for did not happen"
  exit 1
fi

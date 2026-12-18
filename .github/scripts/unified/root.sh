#!/usr/bin/env bash
set -eo pipefail
. "$(dirname "$0")/lib.sh"

if ! is_ksu; then
  echo "[i] ${ROOT_VARIANT}: no in-kernel root driver to integrate"
  exit 0
fi

cd kernel_workspace
DRIVERS_DIR="common/drivers"
rm -rf "$DRIVERS_DIR/kernelsu"

VARIANT="${ROOT_VARIANT}"

ROOT_BRANCH=""
case "$VARIANT" in
  FinaSU)        ROOT_REPO="https://github.com/LyraVoid/FinaSU.git";           ROOT_DIR="FinaSU" ;;
  BakaSU)        ROOT_REPO="https://github.com/Baka-SU/BakaSU.git";            ROOT_DIR="BakaSU" ;;
  KernelSU)      ROOT_REPO="https://github.com/tiann/KernelSU.git";            ROOT_DIR="KernelSU";      ROOT_BRANCH="main" ;;
  SukiSU-Nova)   ROOT_REPO="https://github.com/SukiSU-Nova/SukiSU-Nova.git";   ROOT_DIR="SukiSU-Nova";   ROOT_BRANCH="builtin-new" ;;
  SukiSU-Ultra)  ROOT_REPO="https://github.com/SukiSU-Ultra/SukiSU-Ultra.git"; ROOT_DIR="SukiSU-Ultra";  ROOT_BRANCH="main" ;;
  ReSukiSU)      ROOT_REPO="https://github.com/ReSukiSU/ReSukiSU.git";         ROOT_DIR="ReSukiSU";      ROOT_BRANCH="main" ;;
  KowSU)         ROOT_REPO="https://github.com/KOWX712/KernelSU.git";          ROOT_DIR="KowSU";         ROOT_BRANCH="master" ;;
  RKSU)          ROOT_REPO="https://github.com/rsuntk/KernelSU.git";           ROOT_DIR="RKSU";          ROOT_BRANCH="main" ;;
  xxksu)         ROOT_REPO="https://github.com/backslashxx/KernelSU.git";      ROOT_DIR="xxksu";         ROOT_BRANCH="master" ;;
  HyperSU)       ROOT_REPO="https://github.com/HyperSU-Team/HyperSU.git";      ROOT_DIR="HyperSU";       ROOT_BRANCH="main" ;;
  KernelSU-Next)
    ROOT_DIR="KernelSU-Next"
    if has susfs; then
      ROOT_REPO="https://github.com/pershoot/KernelSU-Next.git"; ROOT_BRANCH="dev-susfs"
    else
      ROOT_REPO="https://github.com/KernelSU-Next/KernelSU-Next.git"
    fi
    ;;
  *) echo "::error::unknown root_variant '$VARIANT'"; exit 1 ;;
esac

echo "[+] Cloning ${ROOT_DIR} from ${ROOT_REPO}..."
rm -rf "$ROOT_DIR"
if [ "$VARIANT" = "FinaSU" ]; then
  FINASU_PIN="2d5786b9129a254a87ac358c8bec0203ccd53351"
  FINASU_PIN_COMMITS="3156"
  FINASU_PIN_FULL="v1.4.3-2d5786b9@HEAD"
  V_FINASU="$GITHUB_WORKSPACE/sources/finasu/kernel"
  if git clone "$ROOT_REPO" "$ROOT_DIR"; then
    if git -C "$ROOT_DIR" checkout -q "$FINASU_PIN" 2>/dev/null; then
      echo "[+] FinaSU pinned to ${FINASU_PIN:0:10}"
    else
      echo "::error::could not pin FinaSU to ${FINASU_PIN:0:10} - an unpinned driver against the pinned susfs is a bootloop risk, not a warning"
      exit 1
    fi
  elif [ -f "$V_FINASU/Kbuild" ]; then
    echo "::warning::FinaSU would not clone - building the vendored copy in sources/finasu (same pin)"
    rm -rf "$ROOT_DIR"; mkdir -p "$ROOT_DIR"
    cp -a "$V_FINASU" "$ROOT_DIR/kernel"
    sed -i -e "s|^KSU_GIT_VERSION := .*|KSU_GIT_VERSION := $FINASU_PIN_COMMITS|" \
           -e "s|^KSU_VERSION_FULL := v\$(if .*|KSU_VERSION_FULL := $FINASU_PIN_FULL|" "$ROOT_DIR/kernel/Kbuild"
    if ! grep -q "^KSU_GIT_VERSION := $FINASU_PIN_COMMITS\$" "$ROOT_DIR/kernel/Kbuild"; then
      echo "::error::vendored FinaSU Kbuild has a layout this step does not know - the driver version would be wrong"
      exit 1
    fi
    git -C "$ROOT_DIR" init -q
    git -C "$ROOT_DIR" add -A
    git -C "$ROOT_DIR" -c user.name=ci -c user.email=ci@local commit -qm "vendored FinaSU $FINASU_PIN"
  else
    echo "::error::FinaSU would not clone and sources/finasu/kernel is not in the checkout"
    exit 1
  fi
elif [ -n "$ROOT_BRANCH" ]; then
  git clone --depth=1 -b "$ROOT_BRANCH" "$ROOT_REPO" "$ROOT_DIR" || { echo "::error::branch '$ROOT_BRANCH' not found on $ROOT_REPO - not silently substituting whatever the default branch is"; exit 1; }
else
  git clone --depth=1 "$ROOT_REPO" "$ROOT_DIR"
fi

if [ ! -d "$ROOT_DIR/kernel" ]; then
  echo "[-] Error: $ROOT_DIR/kernel directory not found!"
  exit 1
fi

REL_KERNEL="$(realpath --relative-to="$DRIVERS_DIR" "$PWD/$ROOT_DIR/kernel")"
ln -s "$REL_KERNEL" "$DRIVERS_DIR/kernelsu"
echo "[+] Linked $DRIVERS_DIR/kernelsu -> $REL_KERNEL"

grep -q 'obj-$(CONFIG_KSU) += kernelsu/' "$DRIVERS_DIR/Makefile" || \
  printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> "$DRIVERS_DIR/Makefile"

if [ -f "$DRIVERS_DIR/Kconfig" ] && ! grep -q 'source "drivers/kernelsu/Kconfig"' "$DRIVERS_DIR/Kconfig"; then
  sed -i '/endmenu/i source "drivers/kernelsu/Kconfig"' "$DRIVERS_DIR/Kconfig"
fi

if [ "$VARIANT" = "FinaSU" ]; then
  [ -f "$ROOT_DIR/kernel/Kbuild" ] || { echo "::error::FinaSU: kernel/Kbuild is missing"; exit 1; }
  FMGR="$(find "$GITHUB_WORKSPACE/managers" -maxdepth 1 -type f -name '*.apk' -print 2>/dev/null | sort | head -n1 || true)"
  if [ -z "$FMGR" ]; then
    mkdir -p "$RUNNER_TEMP/fmgr"
    gh release download --repo LyraVoid/FinaSU --pattern '*.apk' --dir "$RUNNER_TEMP/fmgr" 2>/dev/null || true
    FMGR="$(find "$RUNNER_TEMP/fmgr" -maxdepth 1 -type f -name '*.apk' -print 2>/dev/null | sort | head -n1 || true)"
  fi
  [ -n "$FMGR" ] || { echo "::error::FinaSU: no manager APK is available; refusing to bake a stale signer identity"; exit 1; }
  SIG="$(python3 "$GITHUB_WORKSPACE/scripts/apk_sig.py" "$FMGR" 2>/dev/null || true)"
  if ! printf '%s' "$SIG" | grep -qE '^0x[0-9a-f]+ [0-9a-f]{64}$'; then
    echo "::error::FinaSU: could not read the v2/v3 signer certificate from $(basename "$FMGR")"
    exit 1
  fi
  FINA_SZ="${SIG%% *}"
  FINA_HASH="${SIG##* }"
  sed -i "s/^KSU_EXPECTED_SIZE := .*/KSU_EXPECTED_SIZE := $FINA_SZ/" "$ROOT_DIR/kernel/Kbuild"
  sed -i "s/^KSU_EXPECTED_HASH := .*/KSU_EXPECTED_HASH := $FINA_HASH/" "$ROOT_DIR/kernel/Kbuild"
  grep -qE "^KSU_EXPECTED_SIZE := ${FINA_SZ}\$" "$ROOT_DIR/kernel/Kbuild" && \
    grep -qE "^KSU_EXPECTED_HASH := ${FINA_HASH}\$" "$ROOT_DIR/kernel/Kbuild" || {
      echo "::error::FinaSU: Kbuild did not accept both manager signer values"
      exit 1
    }
  echo "[+] FinaSU: trusted manager baked from $(basename "$FMGR") ($FINA_SZ)"
fi

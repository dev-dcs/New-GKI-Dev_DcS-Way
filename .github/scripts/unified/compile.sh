#!/usr/bin/env bash
set -eo pipefail
. "$(dirname "$0")/lib.sh"

cd kernel_workspace
mkdir -p "$GITHUB_WORKSPACE/kernel_workspace/out/dist"

if [ -x tools/bazel ]; then
  echo "[+] Building ${KERNEL_VERSION} with Kleaf / Bazel (page_size=${PAGE_SIZE})..."
  KTARGET="kernel_aarch64"
  if [ "${PAGE_SIZE}" = "16k" ]; then
    if grep -qs '"kernel_aarch64_16k"' common/BUILD.bazel build/kernel/kleaf/common_kernels.bzl; then
      KTARGET="kernel_aarch64_16k"
    else
      echo "::error::page_size=16k: this tree has no kernel_aarch64_16k target, and a 4k kernel under a 16k label won't boot"
      exit 1
    fi
  fi
  echo "KTARGET=$KTARGET" >> "$GITHUB_ENV"
  BAZEL_TARGET="//common:${KTARGET}_dist"
  DIST_OUT="$GITHUB_WORKSPACE/kernel_workspace/out/dist"
  if grep -q 'pkg_install' build/kernel/kleaf/common_kernels.bzl 2>/dev/null; then
    DIST_FLAG="--destdir=$DIST_OUT"
  else
    DIST_FLAG="--dist_dir=$DIST_OUT"
  fi
  BAZEL_CACHE=()
  if has cache; then
    BAZEL_CACHE=(--disk_cache="$HOME/.cache/bazel/disk")
  fi
  tools/bazel run --config=fast --verbose_failures "${BAZEL_CACHE[@]}" "${BAZEL_TARGET}" -- "$DIST_FLAG"
else
  if [ "${PAGE_SIZE}" = "16k" ]; then
    echo "::error::page_size=16k needs the Kleaf build; build.sh here only does the default 4k config"
    exit 1
  fi
  echo "[+] Building ${KERNEL_VERSION} with legacy build/build.sh + ccache..."
  export CCACHE_DIR="$HOME/.cache/ccache"
  export USE_CCACHE=1
  ccache -M 12G || true
  LTO=thin BUILD_CONFIG=common/build.config.gki.aarch64 DIST_DIR="$GITHUB_WORKSPACE/kernel_workspace/out/dist" build/build.sh
fi

IMG="out/dist/Image"
[ -f "$IMG" ] || IMG="bazel-bin/common/${KTARGET:-kernel_aarch64}/Image"
if [ -f "$IMG" ] && [ "$(od -An -tx4 -j56 -N4 "$IMG" | tr -d ' ')" = "644d5241" ]; then
  case $(( ($(od -An -tu8 -j24 -N8 "$IMG" | tr -d ' ') >> 1) & 3 )) in
    1) BUILT_PS=4k ;; 2) BUILT_PS=16k ;; 3) BUILT_PS=64k ;; *) BUILT_PS="" ;;
  esac
  if [ -n "$BUILT_PS" ]; then
    echo "[i] Image page size: $BUILT_PS"
    if [ "$BUILT_PS" != "${PAGE_SIZE}" ]; then
      echo "::error::asked for ${PAGE_SIZE} pages but the Image that came out is $BUILT_PS"
      exit 1
    fi
  fi
fi

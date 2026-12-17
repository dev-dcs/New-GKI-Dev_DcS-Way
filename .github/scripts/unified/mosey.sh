#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

SRC="$GITHUB_WORKSPACE/mosey_src"
rm -rf "$SRC"; mkdir -p "$SRC"

cp "$GITHUB_WORKSPACE/mosey/Kbuild" "$GITHUB_WORKSPACE/mosey/wonder_mosey_wild.c" "$SRC/"

cd "$GITHUB_WORKSPACE/kernel_workspace"
OBJ="$RUNNER_TEMP/mosey_kobj"; rm -rf "$OBJ"; mkdir -p "$OBJ"

cfg=""
for c in bazel-bin/common/${KTARGET:-kernel_aarch64}_config/out_dir/.config out/dist/.config out/.config; do
  [ -f "$c" ] && { cfg="$c"; break; }
done
[ -n "$cfg" ] || cfg="$(find bazel-bin/common out -maxdepth 4 -name .config -type f 2>/dev/null | head -n1 || true)"
img=""
for i in out/dist/Image bazel-bin/common/${KTARGET:-kernel_aarch64}/Image; do
  [ -f "$i" ] && { img="$i"; break; }
done
[ -n "$img" ] || img="$(find . -maxdepth 5 -type f -name Image 2>/dev/null | head -n1 || true)"
if [ -z "$cfg" ] || [ -z "$img" ]; then
  echo "::warning::Mosey: no .config/Image found for this family, skipping module (kernel zip unaffected)"
  exit 0
fi

krel="$(strings -n 16 "$img" | sed -n 's/^Linux version \([0-9][^ ]*\) .*/\1/p' | head -n1)"
[ -n "$krel" ] || krel="${RESOLVED_KVER}"

clang_ver="$(sed -n 's/^CLANG_VERSION=//p' common/build.config.constants 2>/dev/null | head -n1 || true)"
clang_bin="$(sed -n 's/^CLANG_PREBUILT_BIN=//p' common/build.config.common 2>/dev/null | head -n1 || true)"
clang_bin="${clang_bin//\$\{CLANG_VERSION\}/$clang_ver}"
if [ ! -x "$clang_bin/clang" ] && [ -n "$clang_ver" ]; then
  clang_bin="prebuilts/clang/host/linux-x86/clang-${clang_ver}/bin"
fi
if [ ! -x "$clang_bin/clang" ]; then
  clang_bin="$(find prebuilts*/clang/host/linux-x86 -maxdepth 2 -path '*/clang-r*/bin' -type d 2>/dev/null | sort -V | tail -n1 || true)"
fi
if [ -z "$clang_bin" ] || [ ! -x "$clang_bin/clang" ]; then
  echo "::warning::Mosey: no prebuilt clang found, skipping module (kernel zip unaffected)"
  exit 0
fi
export PATH="$PWD/$clang_bin:$PATH"

cp "$cfg" "$OBJ/.config"
if [ -f common/scripts/config ]; then
  common/scripts/config --file "$OBJ/.config" --disable RUST --disable TRIM_UNUSED_KSYMS || true
fi

mk=(make -C common O="$OBJ" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
    LLVM=1 LLVM_IAS=1 HOSTCC=gcc HOSTCXX=g++ -j"$(nproc)")
"${mk[@]}" olddefconfig
"${mk[@]}" modules_prepare
echo "$krel" > "$OBJ/include/config/kernel.release"
printf '#define UTS_RELEASE "%s"\n' "$krel" > "$OBJ/include/generated/utsrelease.h"

sv="$(find "bazel-bin/common/${KTARGET:-kernel_aarch64}" out -maxdepth 3 \( -name vmlinux.symvers -o -name Module.symvers \) -type f 2>/dev/null | head -n1 || true)"
if [ -n "$sv" ]; then cp "$sv" "$OBJ/Module.symvers"; else echo "::warning::Mosey: no symvers, core symbols unversioned"; fi
: > "$OBJ/.module_tree_ready"

"${mk[@]}" M="$SRC" KBUILD_MODPOST_WARN=1 modules
ko="$SRC/wonder_mosey_wild.ko"
llvm-strip --strip-debug "$ko" || true
vermagic="$(modinfo -F vermagic "$ko" 2>/dev/null || echo '?')"
echo "[+] built wonder_mosey_wild.ko  vermagic: $vermagic"
case "$vermagic" in
  "$krel "*) ;;
  *) echo "::warning::Mosey: vermagic '$vermagic' does not start with $krel" ;;
esac

ENABLER="$GITHUB_WORKSPACE/mosey/enabler"
PKG="$GITHUB_WORKSPACE/mosey_wonder/pkg"
rm -rf "$GITHUB_WORKSPACE/mosey_wonder"; mkdir -p "$PKG"
if [ -d "$ENABLER" ]; then
  echo "[+] Baking wonder_mosey_wild.ko into the full Mosey enabler module"
  cp -a "$ENABLER/." "$PKG/"
  rm -f "$PKG/NOTICE-wonder.md"
  MODNAME="Mosey-enabler"
  if [ -f "$ENABLER/blobs.manifest" ]; then
    MOSEY_SHIM_BASE="${MOSEY_SHIM_BASE:-}" bash "$GITHUB_WORKSPACE/tools/fetch-blobs.sh" "$ENABLER/blobs.manifest" "$PKG" \
      || echo "::warning::Mosey enabler: blob fetch reported errors; the shim may be absent from the zip. Set the MOSEY_SHIM_BASE repo variable to where you host the GPLv2 shim APKs."
    rm -f "$PKG/blobs.manifest"
  fi
  for a in system_ext/priv-app/MoseyBridgeShim/MoseyBridgeShim.apk payload/MoseyBridgeShim.apk; do
    [ -s "$PKG/$a" ] || echo "::warning::Mosey enabler: $a missing from the zip - fetch-blobs couldn't place it (check the MOSEY_SHIM_BASE repo variable and the manifest URLs). customize.sh will flag it on-device."
  done
else
  echo "[+] No mosey/enabler in repo; shipping the minimal wonder loader module"
  cp -a "$GITHUB_WORKSPACE/mosey/ksu-module/." "$PKG/"
  sed -i -e "s|unknown-build-it-yourself|$krel|g" -e "s|^versionCode=.*|versionCode=${GITHUB_RUN_NUMBER}|" \
    "$PKG/module.prop" "$PKG/customize.sh"
  MODNAME="Mosey-wonder"
fi

cp "$ko" "$PKG/wonder_mosey_wild.ko"
cp "$GITHUB_WORKSPACE/mosey/wonder-mac.sh" "$PKG/wonder-mac.sh"
if [ -n "${MOSEY_MAC:-}" ]; then echo "$MOSEY_MAC" > "$PKG/mac_addr"; else : > "$PKG/mac_addr"; fi
for s in post-fs-data.sh wonder-load.sh service.sh post-mount.sh boot-completed.sh customize.sh \
         uninstall.sh action.sh mosey-control.sh META-INF/com/google/android/update-binary; do
  [ -f "$PKG/$s" ] && chmod 0755 "$PKG/$s"
done

ZIP="$GITHUB_WORKSPACE/${krel}-${KERNEL_VERSION}-${ROOT_VARIANT}-${MODNAME}.zip"
(cd "$PKG" && zip -qr9 "$ZIP" .)
echo "built=1" >> "$GITHUB_OUTPUT"
unzip -l "$ZIP" | tail -25

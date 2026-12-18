#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

cd kernel_workspace
REK_SRC="$GITHUB_WORKSPACE/sources/rekernel/LKM-Source"
LOADER="$GITHUB_WORKSPACE/sources/rekernel/loader"
if [ ! -f "$REK_SRC/Makefile" ]; then echo "::warning::Re-Kernel: vendored source missing, skipping (kernel zip unaffected)"; exit 0; fi
SHARED_OBJ="$RUNNER_TEMP/mosey_kobj"
if [ -f "$SHARED_OBJ/.module_tree_ready" ]; then
  OBJ="$SHARED_OBJ"
  echo "[i] Re-Kernel: building in the module tree the Mosey step already prepared"
else
  OBJ="$RUNNER_TEMP/rek_kobj"; rm -rf "$OBJ"; mkdir -p "$OBJ"
fi
REK="$GITHUB_WORKSPACE/rekernel_build"; rm -rf "$REK"; mkdir -p "$REK"; cp -a "$REK_SRC/." "$REK/"
cfg=""; for c in bazel-bin/common/${KTARGET:-kernel_aarch64}_config/out_dir/.config out/dist/.config out/.config; do [ -f "$c" ] && cfg="$c" && break; done
[ -n "$cfg" ] || cfg="$(find . -maxdepth 5 -type f -name .config 2>/dev/null | head -n1 || true)"
img=""; for i in out/dist/Image bazel-bin/common/${KTARGET:-kernel_aarch64}/Image; do [ -f "$i" ] && img="$i" && break; done
[ -n "$img" ] || img="$(find . -maxdepth 5 -type f -name Image 2>/dev/null | head -n1 || true)"
if [ -z "$cfg" ] || [ -z "$img" ]; then echo "::warning::Re-Kernel: no .config/Image, skipping (kernel zip unaffected)"; exit 0; fi
krel="$(strings -n 16 "$img" | sed -n 's/^Linux version \([0-9][^ ]*\) .*/\1/p' | head -n1)"
[ -n "$krel" ] || { echo "::warning::Re-Kernel: could not read the kernel release; skipping"; exit 0; }
clang_ver="$(sed -n 's/^CLANG_VERSION=//p' common/build.config.constants 2>/dev/null | head -n1 || true)"
clang_bin="$(sed -n 's/^CLANG_PREBUILT_BIN=//p' common/build.config.common 2>/dev/null | head -n1 || true)"
clang_bin="${clang_bin//\$\{CLANG_VERSION\}/$clang_ver}"
[ -x "$clang_bin/clang" ] || clang_bin="prebuilts/clang/host/linux-x86/clang-${clang_ver}/bin"
[ -x "$clang_bin/clang" ] || clang_bin="$(find prebuilts*/clang/host/linux-x86 -maxdepth 2 -path '*/clang-r*/bin' -type d 2>/dev/null | sort -V | tail -n1 || true)"
if [ -z "$clang_bin" ] || [ ! -x "$clang_bin/clang" ]; then echo "::warning::Re-Kernel: no prebuilt clang, skipping"; exit 0; fi
export PATH="$PWD/$clang_bin:$PATH"
[ "$OBJ" = "$SHARED_OBJ" ] || cp "$cfg" "$OBJ/.config"
if [ -f common/scripts/config ]; then
  common/scripts/config --file "$OBJ/.config" --disable RUST --disable TRIM_UNUSED_KSYMS || true
fi
mk=(make -C common O="$OBJ" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- LLVM=1 LLVM_IAS=1 HOSTCC=gcc HOSTCXX=g++ -j"$(nproc)")
"${mk[@]}" olddefconfig || { echo "::warning::Re-Kernel: olddefconfig failed, skipping"; exit 0; }
"${mk[@]}" modules_prepare || { echo "::warning::Re-Kernel: modules_prepare failed, skipping"; exit 0; }
echo "$krel" > "$OBJ/include/config/kernel.release"
printf '#define UTS_RELEASE "%s"\n' "$krel" > "$OBJ/include/generated/utsrelease.h"
sv="$(find "bazel-bin/common/${KTARGET:-kernel_aarch64}" out -maxdepth 3 \( -name vmlinux.symvers -o -name Module.symvers \) -type f 2>/dev/null | head -n1 || true)"
if [ -n "$sv" ]; then
  cp "$sv" "$OBJ/Module.symvers"
elif grep -q '^CONFIG_MODVERSIONS=y' "$OBJ/.config"; then
  echo "::warning::Re-Kernel: CONFIG_MODVERSIONS requires a missing Module.symvers; skipping"
  exit 0
fi
if ! "${mk[@]}" M="$REK" modules; then echo "::warning::Re-Kernel: module build failed (vendor-hook mismatch on this KMI?); skipping, kernel zip unaffected"; exit 0; fi
ko="$(find "$REK" -name 'rekernel*.ko' -type f | head -n1 || true)"
[ -n "$ko" ] || { echo "::warning::Re-Kernel: no .ko produced, skipping"; exit 0; }
llvm-strip --strip-debug "$ko" 2>/dev/null || true
rek_vermagic="$(modinfo -F vermagic "$ko" 2>/dev/null || echo '?')"
case "$rek_vermagic" in
  "$krel "*) echo "[+] built $(basename "$ko")  vermagic: $rek_vermagic" ;;
  *) echo "::warning::Re-Kernel: vermagic '$rek_vermagic' does not match $krel; skipping"; exit 0 ;;
esac
PKG="$GITHUB_WORKSPACE/rekernel_pkg"; rm -rf "$PKG"; mkdir -p "$PKG"
cp -a "$LOADER/." "$PKG/"
cp "$ko" "$PKG/rekernel-${krel}.ko"
sed -i "s|@KREL@|${krel}|g; s|@VC@|$(date +%Y%m%d)|g" "$PKG/module.prop.in"
mv "$PKG/module.prop.in" "$PKG/module.prop"
ZIP="$GITHUB_WORKSPACE/Re-Kernel-${krel}-DevDcS.zip"
(cd "$PKG" && zip -rqX "$ZIP" .)
echo "[+] packaged $(basename "$ZIP")"

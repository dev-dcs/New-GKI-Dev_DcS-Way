#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
[ $# -eq 1 ] || { echo "usage: make-module.sh <output.zip>" >&2; exit 2; }
mkdir -p "$(dirname "$1")"
out="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cp "$here/module/module.prop" "$here/module/post-fs-data.sh" "$here/module/service.sh" \
   "$here/99-devdcs-hardening.conf" "$here/apply-hardening.sh" "$stage/"
chmod 0755 "$stage/post-fs-data.sh" "$stage/service.sh" "$stage/apply-hardening.sh"
chmod 0644 "$stage/module.prop" "$stage/99-devdcs-hardening.conf"
rm -f "$out"
(cd "$stage" && zip -qrX "$out" .)
echo "[+] packaged $(basename "$out"): $(unzip -Z1 "$out" | tr '\n' ' ')"

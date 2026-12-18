#!/usr/bin/env bash
set -uo pipefail

manifest=${1:?usage: fetch-blobs.sh <manifest> <dest-root>}
root=${2:?usage: fetch-blobs.sh <manifest> <dest-root>}
[ -f "$manifest" ] || { echo "[blobs] manifest not found: $manifest" >&2; exit 2; }

mkdir -p "$root"
root_real="$(cd "$root" && pwd -P)"
base=${MOSEY_SHIM_BASE:-}
rc=0
placed=0

fetch() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --proto '=https,http' --proto-redir '=https,http' \
      --retry 3 --connect-timeout 20 --max-time 180 "$1" -o "$2"
  else
    wget -q -T 20 "$1" -O "$2"
  fi
}

valid_dest() {
  case "$1" in
    ''|/*|..|../*|*/..|*/../*) return 1 ;;
  esac
  return 0
}

valid_sha256() {
  case "$1" in
    *[!0-9a-fA-F]*) return 1 ;;
  esac
  [ "${#1}" -eq 64 ]
}

while read -r sha dest url rest || [ -n "${sha:-}" ]; do
  case "${sha:-}" in ''|'#'*) continue ;; esac
  if [ -z "${dest:-}" ] || [ -z "${url:-}" ] || ! valid_sha256 "$sha" || ! valid_dest "$dest"; then
    echo "[blobs] invalid manifest entry: $sha $dest $url" >&2
    rc=1
    continue
  fi

  out="$root_real/$dest"
  if [ -s "$out" ] && [ "$(sha256sum "$out" | cut -d' ' -f1)" = "$sha" ]; then
    placed=$((placed + 1))
    echo "[blobs] $dest already in place from the repo (sha256 ok)"
    continue
  fi

  raw=$url
  url=${url//'${MOSEY_SHIM_BASE}'/$base}
  if [ "$raw" != "$url" ] && [ -z "$base" ]; then
    echo "[blobs] $dest: MOSEY_SHIM_BASE is not set - point it at where you host the shim APKs (e.g. a Release on your repo)" >&2
    rc=1
    continue
  fi
  case "$url" in
    *'${'*) echo "[blobs] $dest: URL still has an unset variable ($url) - set it or edit the manifest" >&2; rc=1; continue ;;
    https://*|http://*) ;;
    *) echo "[blobs] $dest: unsupported URL scheme ($url)" >&2; rc=1; continue ;;
  esac

  mkdir -p "$(dirname "$out")"
  tmp="$out.part.$$"
  if ! fetch "$url" "$tmp"; then
    echo "[blobs] $dest: download failed from $url" >&2
    rm -f "$tmp"
    rc=1
    continue
  fi

  have=$(sha256sum "$tmp" | cut -d' ' -f1)
  if [ "$have" != "$sha" ]; then
    echo "[blobs] $dest: checksum mismatch (want $sha, got $have)" >&2
    rm -f "$tmp"
    rc=1
    continue
  fi

  mv -f "$tmp" "$out"
  placed=$((placed + 1))
  echo "[blobs] $dest <- $url  (sha256 ok)"
done < "$manifest"

echo "[blobs] placed $placed file(s), rc=$rc"
exit $rc

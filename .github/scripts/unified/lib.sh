#!/usr/bin/env bash

has() {
  case ",${FEATURES:-}," in *",$1,"*) return 0 ;; esac
  return 1
}

is_apatch() {
  case "${ROOT_VARIANT:-}" in FolkPatch|APatch|Aster) return 0 ;; esac
  return 1
}

is_ksu() {
  [ "${ROOT_VARIANT:-}" != "NoRoot" ] && ! is_apatch
}

susfs_sources() {
  has susfs && [ "${ROOT_VARIANT:-}" != "KowSU" ] && [ "${ROOT_VARIANT:-}" != "NoRoot" ]
}

susfs_driver() {
  susfs_sources && is_ksu
}

state_of() {
  if has "$1"; then echo on; else echo off; fi
}

built_config() {
  local root="$GITHUB_WORKSPACE/kernel_workspace"
  local target="${KTARGET:-kernel_aarch64}"
  local candidate
  for candidate in \
    "$root/bazel-bin/common/${target}_config/out_dir/.config" \
    "$root/out/dist/.config" \
    "$root/out/.config"; do
    if [ -f "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  find "$root/bazel-bin/common/$target" "$root/out" \
    -maxdepth 5 -name .config -type f 2>/dev/null | head -n1 || true
}

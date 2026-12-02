#!/usr/bin/env bash

has() {
  case ",${FEATURES:-}," in *",$1,"*) return 0 ;; esac
  return 1
}

is_apatch() {
  case "$ROOT_VARIANT" in FolkPatch|APatch|Aster) return 0 ;; esac
  return 1
}

is_ksu() {
  [ "$ROOT_VARIANT" != "NoRoot" ] && ! is_apatch
}

susfs_sources() {
  has susfs && [ "$ROOT_VARIANT" != "KowSU" ] && [ "$ROOT_VARIANT" != "NoRoot" ]
}

susfs_driver() {
  susfs_sources && is_ksu
}

state_of() {
  if has "$1"; then echo on; else echo off; fi
}

built_config() {
  find "$GITHUB_WORKSPACE/kernel_workspace/bazel-bin/common" "$GITHUB_WORKSPACE/kernel_workspace/out" \
    -maxdepth 5 -name .config -type f 2>/dev/null | head -n1 || true
}

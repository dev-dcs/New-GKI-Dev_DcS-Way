#!/system/bin/sh
# Keybox Autopilot - shared helpers. @Dev_DcS
umask 077
DATA="${KEYBOX_AUTOPILOT_DATA:-/data/adb/keybox_autopilot}"
CFG="$DATA/config"
LOG="$DATA/autopilot.log"
RECOMMENDED="com.android.vending
com.google.android.gms
com.google.android.apps.walletnfcrel
com.google.android.apps.nbu.paisa.user"

log() {
  mkdir -p "$DATA" 2>/dev/null
  printf '%s  %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOG" 2>/dev/null
  chmod 600 "$LOG" 2>/dev/null
  [ "$(wc -l < "$LOG" 2>/dev/null || echo 0)" -gt 400 ] || return 0
  tail -n 200 "$LOG" > "$LOG.tmp.$$" 2>/dev/null && mv -f "$LOG.tmp.$$" "$LOG" 2>/dev/null || rm -f "$LOG.tmp.$$"
}

cfg() {
  local k="$1" line="" v=""
  [ -f "$CFG" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$(printf '\r')}"
    case "$line" in
      "${k}="*) v="${line#*=}" ;;
    esac
  done < "$CFG"
  v="${v# }"
  v="${v#\"}"
  v="${v%\"}"
  printf '%s\n' "$v"
}

set_cfg() {
  local k="$1" val="$2" tmp="$CFG.tmp.$$" line="" placed=0
  mkdir -p "$DATA"
  (
    umask 077
    : > "$tmp" || exit 1
    if [ -f "$CFG" ]; then
      while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$(printf '\r')}"
        case "$line" in
          "${k}="*)
            if [ "$placed" -eq 0 ]; then
              printf '%s="%s"\n' "$k" "$val" >> "$tmp" || exit 1
              placed=1
            fi
            ;;
          *)
            printf '%s\n' "$line" >> "$tmp" || exit 1
            ;;
        esac
      done < "$CFG"
    fi
    if [ "$placed" -eq 0 ]; then
      printf '%s="%s"\n' "$k" "$val" >> "$tmp" || exit 1
    fi
  ) || {
    rm -f "$tmp"
    return 1
  }
  mv -f "$tmp" "$CFG"
}

fetch() {
  local url="$1" out="$2" part
  part="${out}.part.$$"
  [ -n "$url" ] || return 1
  case "$url" in
    https://*|http://*) ;;
    *) return 1 ;;
  esac
  (
    umask 077
    if command -v curl >/dev/null 2>&1; then
      curl -fsSL --proto '=https,http' --proto-redir '=https,http' \
        --connect-timeout 15 --max-time 180 -o "$part" "$url" && exit 0
    fi
    if command -v wget >/dev/null 2>&1; then
      wget -q -T 15 -O "$part" "$url" && exit 0
    fi
    if command -v busybox >/dev/null 2>&1; then
      busybox wget -q -T 15 -O "$part" "$url" && exit 0
    fi
    exit 1
  ) || {
    rm -f "$part"
    return 1
  }
  mv -f "$part" "$out"
}

LOCK="$DATA/.sync.lock"

lock_sync() {
  local holder="" tries=0 pid_tmp="$DATA/.sync.pid.$$"
  mkdir -p "$DATA"
  while [ "$tries" -lt 2 ]; do
    if mkdir "$LOCK" 2>/dev/null; then
      printf '%s\n' "$$" > "$pid_tmp" && mv -f "$pid_tmp" "$LOCK/pid" && return 0
      rm -f "$pid_tmp"
      rm -rf "$LOCK"
      return 1
    fi
    sleep 1
    holder="$(cat "$LOCK/pid" 2>/dev/null)"
    if [ -n "$holder" ] && grep -q keybox_sync "/proc/$holder/cmdline" 2>/dev/null; then
      return 1
    fi
    if [ -n "$holder" ] || [ ! -f "$LOCK/pid" ]; then
      rm -rf "$LOCK"
    fi
    tries=$((tries + 1))
  done
  return 1
}

unlock_sync() {
  local holder
  holder="$(cat "$LOCK/pid" 2>/dev/null)"
  [ "$holder" = "$$" ] && rm -rf "$LOCK"
}

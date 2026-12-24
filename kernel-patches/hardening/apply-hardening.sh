#!/system/bin/sh
# @Dev_DcS - apply the runtime hardening sysctls. The hardening module calls
# this from post-fs-data.sh; by hand: sh /path/to/apply-hardening.sh
# A `key.path = value` line is written to /proc/sys, a `/sys/... = value` line
# to that file. An unsupported key is skipped, so this never bootloops or
# aborts a module.
DIR="$(dirname "$0")"
CONF="$DIR/99-devdcs-hardening.conf"
ROOT="${HARDENING_SYSROOT:-}"
[ -f "$CONF" ] || exit 0

while IFS= read -r line; do
  case "$line" in ''|\#*) continue ;; esac
  key="${line%%=*}"
  val="${line#*=}"
  key="$(echo "$key" | tr -d '[:space:]')"
  val="$(echo "$val" | tr -d '[:space:]')"
  [ -n "$key" ] || continue
  case "$key" in
    /sys/*) path="$ROOT$key" ;;
    /*)     echo "[i] skip $key (only /sys paths are written)"; continue ;;
    *)      path="$ROOT/proc/sys/$(echo "$key" | tr '.' '/')" ;;
  esac
  case "$path" in *..*) echo "[i] skip $key (no .. in a path)"; continue ;; esac
  if [ -w "$path" ]; then
    echo "$val" > "$path" 2>/dev/null && echo "[+] $key = $val" || echo "[i] skip $key (write failed)"
  else
    echo "[i] skip $key (not present)"
  fi
done < "$CONF"

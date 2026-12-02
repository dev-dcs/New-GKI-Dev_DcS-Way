#!/system/bin/sh
# Keybox Autopilot - WebUI backend dispatcher. Called by app.js via ksu.exec.
# @Dev_DcS
DIR="$(dirname "$0")"
. "$DIR/common.sh"
ACTION="$1"; shift 2>/dev/null

j() { printf '%s' "$1" | tr -d '\r\n\t' | sed 's/\\/\\\\/g; s/"/\\"/g'; }

valid_target() {
  case "$1" in
    *[!A-Za-z0-9._!?]*|.*|*..*) return 1 ;;
    *.*) return 0 ;;
  esac
  return 1
}

case "$ACTION" in
  state)
    src="$(cfg SOURCE_URL)"; rec="$(cfg APPLY_RECOMMENDED)"; rh="$(cfg REFRESH_HOURS)"
    dest="$(cfg KEYBOX_DEST)"; [ -n "$dest" ] || dest="/data/adb/tricky_store/keybox.xml"
    last="$(cat "$DATA/.last_run" 2>/dev/null)"
    kb="no"; [ -f "$dest" ] && kb="yes"
    store="no"; [ -d "$(dirname "$dest")" ] && store="yes"
    targets="$(awk 'NF' "$DATA/targets.custom" 2>/dev/null | tr '\n' ',' | sed 's/,$//')"
    printf '{"source":"%s","recommended":"%s","refresh":"%s","last":"%s","keybox":"%s","backend":"%s","targets":"%s"}' \
      "$(j "$src")" "$(j "$rec")" "$(j "$rh")" "$(j "$last")" "$kb" "$store" "$(j "$targets")"
    ;;
  set)
    key="$1"; val="$(printf '%s' "$2" | tr -d '\r\n"')"
    case "$key" in
      SOURCE_URL)
        case "$val" in
          ''|https://*) ;;
          http://*) log "SOURCE_URL is plain http - the keybox will travel unencrypted" ;;
          *) echo "ERR source must be an http(s) URL"; exit 0 ;;
        esac
        set_cfg "$key" "$val"; echo OK ;;
      REFRESH_HOURS)
        case "$val" in ''|*[!0-9]*) echo "ERR refresh must be a whole number of hours"; exit 0 ;; esac
        set_cfg "$key" "$val"; echo OK ;;
      APPLY_RECOMMENDED|CHECK_REVOCATION)
        case "$val" in 0|1) set_cfg "$key" "$val"; echo OK ;; *) echo "ERR expected 0 or 1" ;; esac ;;
      *) echo "ERR bad key" ;;
    esac
    ;;
  addtarget)
    pkg="$1"
    [ -n "$pkg" ] || { echo "ERR empty"; exit 0; }
    valid_target "$pkg" || { echo "ERR that is not a package name"; exit 0; }
    touch "$DATA/targets.custom"
    grep -qxF "$pkg" "$DATA/targets.custom" 2>/dev/null || echo "$pkg" >> "$DATA/targets.custom"
    echo OK
    ;;
  deltarget)
    pkg="$1"
    [ -f "$DATA/targets.custom" ] && { grep -vxF "$pkg" "$DATA/targets.custom" > "$DATA/.t" 2>/dev/null; mv "$DATA/.t" "$DATA/targets.custom"; }
    echo OK
    ;;
  sync)
    "$DIR/keybox_sync.sh" now >/dev/null 2>&1
    echo OK
    ;;
  log)
    tail -n 60 "$LOG" 2>/dev/null
    ;;
  *)
    echo "ERR unknown action"
    ;;
esac

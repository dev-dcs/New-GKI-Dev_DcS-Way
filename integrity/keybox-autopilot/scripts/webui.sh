#!/system/bin/sh
# Keybox Autopilot - WebUI backend dispatcher. Called by app.js via ksu.exec.
# @Dev_DcS
DIR="$(dirname "$0")"
. "$DIR/common.sh"
ACTION="$1"; shift 2>/dev/null

j() { printf '%s' "$1" | tr -d '\r\n\t' | sed 's/\\/\\\\/g; s/"/\\"/g'; }

valid_target() {
  case "$1" in
    ''|-*|*[!A-Za-z0-9._!?]*|.*|*..*) return 1 ;;
    *.*) return 0 ;;
  esac
  return 1
}

case "$ACTION" in
  state)
    src="$(cfg SOURCE_URL)"; rec="$(cfg APPLY_RECOMMENDED)"; rh="$(cfg REFRESH_HOURS)"
    rev="$(cfg CHECK_REVOCATION)"
    dest="$(cfg KEYBOX_DEST)"; [ -n "$dest" ] || dest="/data/adb/tricky_store/keybox.xml"
    last="$(cat "$DATA/.last_run" 2>/dev/null)"
    kb="no"; [ -f "$dest" ] && kb="yes"
    store="no"; [ -d "$(dirname "$dest")" ] && store="yes"
    targets="$(sed '/^[[:space:]]*$/d' "$DATA/targets.custom" 2>/dev/null | tr '\n' ',' | sed 's/,$//')"
    printf '{"source":"%s","recommended":"%s","refresh":"%s","revocation":"%s","last":"%s","keybox":"%s","backend":"%s","targets":"%s"}' \
      "$(j "$src")" "$(j "$rec")" "$(j "$rh")" "$(j "$rev")" "$(j "$last")" "$kb" "$store" "$(j "$targets")"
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
        set_cfg "$key" "$val" && echo OK || echo "ERR save failed" ;;
      REFRESH_HOURS)
        case "$val" in ''|*[!0-9]*) echo "ERR refresh must be a whole number of hours"; exit 0 ;; esac
        set_cfg "$key" "$val" && echo OK || echo "ERR save failed" ;;
      APPLY_RECOMMENDED|CHECK_REVOCATION)
        case "$val" in
          0|1) set_cfg "$key" "$val" && echo OK || echo "ERR save failed" ;;
          *) echo "ERR expected 0 or 1" ;;
        esac ;;
      *) echo "ERR bad key" ;;
    esac
    ;;
  addtarget)
    pkg="$1"
    [ -n "$pkg" ] || { echo "ERR empty"; exit 0; }
    valid_target "$pkg" || { echo "ERR that is not a package name"; exit 0; }
    mkdir -p "$DATA"
    touch "$DATA/targets.custom"
    grep -qxF -- "$pkg" "$DATA/targets.custom" 2>/dev/null || printf '%s\n' "$pkg" >> "$DATA/targets.custom"
    echo OK
    ;;
  deltarget)
    pkg="$1"
    if [ -f "$DATA/targets.custom" ]; then
      tmp="$DATA/.t.$$"
      grep -vxF -- "$pkg" "$DATA/targets.custom" > "$tmp" 2>/dev/null
      rc=$?
      if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
        mv -f "$tmp" "$DATA/targets.custom"
      else
        rm -f "$tmp"
        echo "ERR failed to update targets"
        exit 0
      fi
    fi
    echo OK
    ;;
  sync)
    if "$DIR/keybox_sync.sh" now >/dev/null 2>&1; then
      echo OK
    else
      echo "ERR sync failed (check log)"
    fi
    ;;
  log)
    tail -n 60 "$LOG" 2>/dev/null
    ;;
  *)
    echo "ERR unknown action"
    ;;
esac

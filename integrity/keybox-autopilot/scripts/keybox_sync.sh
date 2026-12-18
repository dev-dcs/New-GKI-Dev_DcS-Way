#!/system/bin/sh
# Keybox Autopilot - fetch, verify, apply. @Dev_DcS
# Usage: keybox_sync.sh [boot|now]
DIR="$(dirname "$0")"
. "$DIR/common.sh"

MODE="${1:-now}"
mkdir -p "$DATA"
chmod 700 "$DATA" 2>/dev/null
if ! lock_sync; then
  log "sync skipped ($MODE): another sync is still running"
  exit 0
fi
trap unlock_sync EXIT
trap 'exit 1' HUP INT TERM
log "sync start ($MODE)"

SOURCE_URL="$(cfg SOURCE_URL)"
APPLY_RECOMMENDED="$(cfg APPLY_RECOMMENDED)"
CHECK_REVOCATION="$(cfg CHECK_REVOCATION)"
KEYBOX_DEST="$(cfg KEYBOX_DEST)"; [ -n "$KEYBOX_DEST" ] || KEYBOX_DEST="/data/adb/tricky_store/keybox.xml"
TARGET_DEST="$(cfg TARGET_DEST)"; [ -n "$TARGET_DEST" ] || TARGET_DEST="/data/adb/tricky_store/target.txt"

store_dir="$(dirname "$KEYBOX_DEST")"
if [ ! -d "$store_dir" ]; then
  log "backend dir $store_dir missing - is TrickyStore/TEESimulator installed? skipping keybox install"
fi

PENDING="$DATA/keybox.pending.xml"
check_state="off"
sync_rc=0

install_keybox() {
  local src="$1" tmp="$KEYBOX_DEST.new"
  if [ -f "$KEYBOX_DEST" ] && cmp -s "$src" "$KEYBOX_DEST"; then
    log "keybox unchanged - left in place"
    return 0
  fi
  cp -f "$KEYBOX_DEST" "$KEYBOX_DEST.bak" 2>/dev/null
  if cp -f "$src" "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$KEYBOX_DEST"; then
    chmod 600 "$KEYBOX_DEST" 2>/dev/null
    log "installed new keybox -> $KEYBOX_DEST (revocation check: $check_state)"
    return 0
  fi
  rm -f "$tmp"
  log "could not write $KEYBOX_DEST"
  return 1
}

validate_keybox() {
  local src="$1" status="$DATA/.status.json" certs="$DATA/.certs"
  local cf ser checked=0 invalid=0 revoked=0
  check_state="off"

  if ! grep -qi '<Keybox\([[:space:]>]\)' "$src" || \
     ! grep -qi '<PrivateKey\([[:space:]>]\)' "$src" || \
     ! grep -q 'BEGIN CERTIFICATE' "$src"; then
    log "rejected: downloaded file is not a keybox.xml"
    return 1
  fi
  [ "$CHECK_REVOCATION" = "1" ] || return 0
  check_state="UNVERIFIED"

  if ! command -v openssl >/dev/null 2>&1; then
    log "revocation check required but openssl is unavailable - keeping current keybox"
    return 1
  fi
  if ! fetch "https://android.googleapis.com/attestation/status" "$status"; then
    rm -f "$status"
    log "could not fetch attestation status list - keeping current keybox"
    return 1
  fi

  rm -rf "$certs"
  mkdir -p "$certs"
  chmod 700 "$certs" 2>/dev/null
  awk -v dir="$certs" '
    /-----BEGIN CERTIFICATE-----/ {
      n++; c = 1
      sub(/^.*-----BEGIN CERTIFICATE-----/, "-----BEGIN CERTIFICATE-----")
    }
    c {
      sub(/^[ \t]+/, ""); sub(/\r$/, "")
      last = ($0 ~ /-----END CERTIFICATE-----/)
      if (last) sub(/-----END CERTIFICATE-----.*$/, "-----END CERTIFICATE-----")
      print > (dir "/" n ".pem")
      if (last) { c = 0; close(dir "/" n ".pem") }
    }
  ' "$src"

  for cf in "$certs"/*.pem; do
    [ -f "$cf" ] || continue
    ser="$(openssl x509 -in "$cf" -noout -serial 2>/dev/null | cut -d= -f2 | tr 'A-F' 'a-f' | sed 's/^0*//')"
    if [ -z "$ser" ] && openssl x509 -in "$cf" -noout -serial 2>/dev/null | grep -qi '=0*$'; then
      ser="0"
    fi
    if [ -z "$ser" ]; then
      invalid=1
      continue
    fi
    checked=$((checked + 1))
    if grep -qiE "\"${ser}\"[[:space:]]*:" "$status"; then
      log "REVOKED serial $ser found in Google status list - refusing keybox"
      revoked=1
    fi
  done
  rm -rf "$certs" "$status"

  if [ "$invalid" -ne 0 ] || [ "$checked" -eq 0 ]; then
    log "UNVERIFIED: not every certificate serial could be read - keeping current keybox"
    return 1
  fi
  [ "$revoked" -eq 0 ] || return 1
  check_state="passed ($checked certs)"
  return 0
}

if [ -z "$SOURCE_URL" ]; then
  log "no SOURCE_URL set - skipping keybox fetch (set one in the WebUI)"
else
  TMP="$DATA/.incoming.xml"
  rm -f "$TMP"
  if ! fetch "$SOURCE_URL" "$TMP"; then
    log "fetch failed - keeping current keybox"
    sync_rc=1
  elif validate_keybox "$TMP"; then
    if [ -d "$store_dir" ]; then
      install_keybox "$TMP" && rm -f "$PENDING" || sync_rc=1
    else
      log "staged verified keybox (backend dir missing)"
      cp -f "$TMP" "$PENDING" && chmod 600 "$PENDING" || sync_rc=1
    fi
  else
    sync_rc=1
  fi
  rm -f "$TMP"
fi

if [ -f "$PENDING" ] && [ -d "$store_dir" ]; then
  if validate_keybox "$PENDING"; then
    install_keybox "$PENDING" && rm -f "$PENDING" || sync_rc=1
  else
    sync_rc=1
  fi
fi

if [ -d "$store_dir" ]; then
  [ -f "$TARGET_DEST" ] && [ ! -f "$TARGET_DEST.orig" ] && cp -f "$TARGET_DEST" "$TARGET_DEST.orig"
  TL="$DATA/.targets.build"; : > "$TL"
  if [ "$APPLY_RECOMMENDED" = "1" ]; then
    echo "$RECOMMENDED" >> "$TL"
  fi
  [ -f "$DATA/targets.custom" ] && cat "$DATA/targets.custom" >> "$TL"
  if awk 'NF && !seen[$0]++' "$TL" > "$TARGET_DEST.new" 2>/dev/null; then
    if [ -s "$TARGET_DEST.new" ]; then
      if mv -f "$TARGET_DEST.new" "$TARGET_DEST" && chmod 644 "$TARGET_DEST" 2>/dev/null; then
        log "wrote $(wc -l < "$TARGET_DEST") targets -> $TARGET_DEST"
      else
        sync_rc=1
      fi
    fi
  else
    sync_rc=1
  fi
  rm -f "$TL" "$TARGET_DEST.new"
fi

date '+%s' > "$DATA/.last_run"
if [ "$sync_rc" -eq 0 ]; then
  log "sync done"
else
  log "sync finished with errors; last known-good files retained"
fi
exit "$sync_rc"

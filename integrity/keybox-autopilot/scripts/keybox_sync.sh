#!/system/bin/sh
# Keybox Autopilot - fetch, verify, apply. @Dev_DcS
# Usage: keybox_sync.sh [boot|now]   (both behave the same; "now" is for the WebUI)
DIR="$(dirname "$0")"
. "$DIR/common.sh"

MODE="${1:-now}"
mkdir -p "$DATA"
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

install_keybox() {
  local src="$1" tmp="$KEYBOX_DEST.new"
  if [ -f "$KEYBOX_DEST" ] && cmp -s "$src" "$KEYBOX_DEST"; then
    log "keybox unchanged - left in place"
    return 0
  fi
  cp -f "$KEYBOX_DEST" "$KEYBOX_DEST.bak" 2>/dev/null
  if cp -f "$src" "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$KEYBOX_DEST"; then
    log "installed new keybox -> $KEYBOX_DEST (revocation check: $check_state)"
    return 0
  fi
  rm -f "$tmp"
  log "could not write $KEYBOX_DEST"
  return 1
}

# ---- 1. keybox -------------------------------------------------------------
if [ -z "$SOURCE_URL" ]; then
  log "no SOURCE_URL set - skipping keybox fetch (set one in the WebUI)"
else
  TMP="$DATA/.incoming.xml"
  rm -f "$TMP"
  if ! fetch "$SOURCE_URL" "$TMP"; then
    log "fetch failed from $SOURCE_URL - keeping current keybox"
  else
    # structure check: must look like a keybox
    if ! grep -qi "Keybox" "$TMP" || ! grep -qi "PrivateKey\|Certificate" "$TMP"; then
      log "rejected: downloaded file is not a keybox.xml"
      rm -f "$TMP"
    else
      revoked=0
      [ "$CHECK_REVOCATION" = "1" ] && check_state="UNVERIFIED"
      if [ "$CHECK_REVOCATION" = "1" ] && command -v openssl >/dev/null 2>&1; then
        STATUS="$DATA/.status.json"
        CERTS="$DATA/.certs"
        if fetch "https://android.googleapis.com/attestation/status" "$STATUS"; then
          # pull each cert's serial (hex, lowercase, no leading zeros) and look
          # it up in Google's status list. Any hit -> refuse the whole keybox.
          rm -rf "$CERTS"; mkdir -p "$CERTS"
          awk -v dir="$CERTS" '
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
          ' "$TMP"
          checked=0
          for cf in "$CERTS"/*.pem; do
            [ -f "$cf" ] || continue
            ser="$(openssl x509 -in "$cf" -noout -serial 2>/dev/null | cut -d= -f2 | tr 'A-F' 'a-f' | sed 's/^0*//')"
            [ -n "$ser" ] || continue
            checked=$((checked + 1))
            if grep -qi "\"$ser\"" "$STATUS"; then
              log "REVOKED serial $ser found in Google status list - refusing keybox"
              revoked=1
            fi
          done
          rm -rf "$CERTS" "$STATUS"
          if [ "$checked" -gt 0 ]; then
            check_state="passed ($checked certs)"
          else
            log "UNVERIFIED: no certificate serial could be read from the keybox - proceeding"
          fi
        else
          rm -f "$STATUS"
          log "could not fetch attestation status list - proceeding (unverified)"
        fi
      elif [ "$CHECK_REVOCATION" = "1" ]; then
        log "revocation check requested but openssl not present - proceeding (unverified)"
      fi

      if [ "$revoked" = "0" ]; then
        if [ -d "$store_dir" ]; then
          install_keybox "$TMP" && rm -f "$PENDING"
        else
          log "staged keybox at $TMP (backend dir missing)"
          cp -f "$TMP" "$PENDING"
        fi
      fi
      rm -f "$TMP"
    fi
  fi
fi

if [ -f "$PENDING" ] && [ -d "$store_dir" ]; then
  check_state="done when it was staged"
  install_keybox "$PENDING" && rm -f "$PENDING"
fi

# ---- 2. target list --------------------------------------------------------
if [ -d "$store_dir" ]; then
  [ -f "$TARGET_DEST" ] && [ ! -f "$TARGET_DEST.orig" ] && cp -f "$TARGET_DEST" "$TARGET_DEST.orig"
  TL="$DATA/.targets.build"; : > "$TL"
  if [ "$APPLY_RECOMMENDED" = "1" ]; then
    echo "$RECOMMENDED" >> "$TL"
  fi
  [ -f "$DATA/targets.custom" ] && cat "$DATA/targets.custom" >> "$TL"
  # clean: drop blanks/dups, keep order
  awk 'NF && !seen[$0]++' "$TL" > "$TARGET_DEST.new" 2>/dev/null
  if [ -s "$TARGET_DEST.new" ]; then
    mv "$TARGET_DEST.new" "$TARGET_DEST"
    chmod 644 "$TARGET_DEST" 2>/dev/null
    log "wrote $(wc -l < "$TARGET_DEST") targets -> $TARGET_DEST"
  fi
  rm -f "$TL" "$TARGET_DEST.new"
fi

# stamp last run for the WebUI / refresh timer
date '+%s' > "$DATA/.last_run"
log "sync done"

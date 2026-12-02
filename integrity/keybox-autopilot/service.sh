#!/system/bin/sh
# Keybox Autopilot - network is up by late_start service; do the real fetch and
# then honour the refresh timer for as long as the device is up. @Dev_DcS
MODDIR="${0%/*}"
. "$MODDIR/scripts/common.sh"

# wait for connectivity (max ~2 min) so the first fetch doesn't fail on boot
i=0
while [ $i -lt 24 ]; do
  if ping -c1 -W2 android.googleapis.com >/dev/null 2>&1; then break; fi
  sleep 5; i=$((i+1))
done

"$MODDIR/scripts/keybox_sync.sh" boot >/dev/null 2>&1

# periodic refresh loop (only if REFRESH_HOURS > 0)
number_or_zero() {
  case "$1" in ''|*[!0-9]*) echo 0 ;; *) echo "$1" ;; esac
}

while true; do
  sleep 900
  RH="$(number_or_zero "$(cfg REFRESH_HOURS)")"
  [ "$RH" -gt 0 ] || continue
  last="$(number_or_zero "$(cat "$DATA/.last_run" 2>/dev/null)")"
  if [ $(( $(date '+%s') - last )) -ge $((RH * 3600)) ]; then
    "$MODDIR/scripts/keybox_sync.sh" boot >/dev/null 2>&1
  fi
done &

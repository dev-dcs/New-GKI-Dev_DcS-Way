#!/system/bin/sh
MODDIR="${0%/*}"
if [ -e "$MODDIR/boot-pending" ]; then
  rm -f "$MODDIR/boot-pending"
  : > "$MODDIR/disable"
  echo "[!] the last boot with these values never finished: nothing applied, module switched off. Fix 99-devdcs-hardening.conf, then enable the module again." > "$MODDIR/last-run.log"
  exit 0
fi
: > "$MODDIR/boot-pending"
sh "$MODDIR/apply-hardening.sh" > "$MODDIR/last-run.log" 2>&1

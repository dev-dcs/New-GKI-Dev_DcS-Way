#!/bin/sh
set -eu

file=${1:-.}/net/ethtool/ioctl.c
call='if (ops->get_drvinfo) {'
guard='(!dev->ieee80211_ptr || dev->dev.parent)'

if [ ! -f "$file" ]; then
	echo "::error::wifi-drvinfo: $file not found"
	exit 1
fi

if grep -qF "ops->get_drvinfo && $guard" "$file"; then
	echo "[i] wifi-drvinfo: already in place"
	exit 0
fi

if [ "$(grep -cF "$call" "$file")" != 1 ]; then
	echo "::error::wifi-drvinfo: ioctl.c has a layout this script does not know"
	exit 1
fi

sed -i "s/if (ops->get_drvinfo) {/if (ops->get_drvinfo \&\& $guard) {/" "$file"
grep -qF "ops->get_drvinfo && $guard" "$file"
echo "[+] wifi-drvinfo: Wi-Fi interfaces without a parent device are not asked for driver info"

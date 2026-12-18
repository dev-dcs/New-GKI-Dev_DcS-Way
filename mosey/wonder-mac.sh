#!/system/bin/sh
# @Dev_DcS

wonder_mac_valid() {
    local mac="$1" first
    case "$mac" in
        [0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]) ;;
        *) return 1 ;;
    esac
    first="$(printf '%d' "0x${mac%%:*}")"
    [ $((first % 2)) -eq 0 ] && [ $((first / 2 % 2)) -eq 1 ]
}

wonder_mac_seed() {
    local serial
    serial="$(getprop ro.serialno 2>/dev/null)"
    [ -n "$serial" ] || serial="$(getprop ro.boot.serialno 2>/dev/null)"
    [ -n "$serial" ] || serial="$(cat /sys/class/net/wlan0/address 2>/dev/null)"
    [ -n "$serial" ] || serial="$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    printf '%s:%s:wonder0' "$(getprop ro.product.device 2>/dev/null)" "$serial"
}

wonder_mac_hash() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum | cut -c1-12
    elif command -v toybox >/dev/null 2>&1; then
        toybox sha256sum | cut -c1-12
    elif command -v busybox >/dev/null 2>&1; then
        busybox sha256sum | cut -c1-12
    elif command -v md5sum >/dev/null 2>&1; then
        md5sum | cut -c1-12
    else
        return 1
    fi
}

wonder_mac_generate() {
    local hex first
    hex="$(wonder_mac_seed | wonder_mac_hash)" || return 1
    [ "${#hex}" -eq 12 ] || return 1
    first="$(printf '%d' "0x$(printf '%s' "$hex" | cut -c1-2)")"
    first=$((first / 4 * 4 + 2))
    printf '%02x:%s\n' "$first" "$(printf '%s' "$hex" | cut -c3-12 | sed 's/../&:/g; s/:$//')"
}

wonder_mac() {
    local file="$1/mac_addr" current mac tmp
    current="$(head -n1 "$file" 2>/dev/null | tr -d ' \r\t')"
    if wonder_mac_valid "$current"; then
        printf '%s\n' "$current"
        return 0
    fi
    mac="$(wonder_mac_generate)" || return 1
    tmp="$file.tmp.$$"
    if printf '%s\n' "$mac" > "$tmp" 2>/dev/null; then
        mv -f "$tmp" "$file" 2>/dev/null || rm -f "$tmp"
    fi
    printf '%s\n' "$mac"
}

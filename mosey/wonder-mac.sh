#!/system/bin/sh
# Sourced by the Mosey loaders. wonder_mac DIR prints the MAC for wonder0:
# the one in DIR/mac_addr when it is a valid unicast, locally administered
# address, otherwise one made from this Pixel (codename + serial) and saved
# there, so it stays the same on every boot and differs between phones.
#
# @Dev_DcS

wonder_mac_valid() {
    case "$1" in
        [0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]) ;;
        *) return 1 ;;
    esac
    first="$(printf '%d' "0x${1%%:*}")"
    [ $((first % 2)) -eq 0 ] && [ $((first / 2 % 2)) -eq 1 ]
}

wonder_mac_seed() {
    serial="$(getprop ro.serialno 2>/dev/null)"
    [ -n "$serial" ] || serial="$(getprop ro.boot.serialno 2>/dev/null)"
    [ -n "$serial" ] || serial="$(cat /sys/class/net/wlan0/address 2>/dev/null)"
    [ -n "$serial" ] || serial="$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    printf '%s:%s:wonder0' "$(getprop ro.product.device 2>/dev/null)" "$serial"
}

wonder_mac_generate() {
    hex="$(wonder_mac_seed | sha256sum | cut -c1-12)"
    [ ${#hex} -eq 12 ] || return 1
    first="$(printf '%d' "0x$(echo "$hex" | cut -c1-2)")"
    first=$((first / 4 * 4 + 2))
    printf '%02x:%s\n' "$first" "$(echo "$hex" | cut -c3-12 | sed 's/../&:/g; s/:$//')"
}

wonder_mac() {
    file="$1/mac_addr"
    current="$(head -n1 "$file" 2>/dev/null | tr -d ' \r\t')"
    if wonder_mac_valid "$current"; then
        echo "$current"
        return 0
    fi
    mac="$(wonder_mac_generate)" || return 1
    echo "$mac" > "$file" 2>/dev/null
    echo "$mac"
}

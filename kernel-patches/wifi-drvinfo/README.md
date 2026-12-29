# wifi-drvinfo

Stops the kernel panic that Quick Share sets off while a Linux container shares the phone's network.

1. Quick Share starts Mosey, and the Pixel 10's `wonder` driver creates `wonder0` through mac80211.
2. That driver registers its Wi-Fi device without a parent device.
3. `systemd-udevd` in the container sees the new interface and asks for its driver info (`ETHTOOL_GDRVINFO`).
4. `cfg80211_get_drvinfo()` reads the driver of that missing parent: `Kernel panic - not syncing: Oops`.

`wonder.ko`, `mac80211.ko` and `cfg80211.ko` are not part of the kernel image, so the check sits in `net/ethtool/ioctl.c`, which is. A Wi-Fi interface without a parent device now answers "not supported". Every other interface answers as before.

The check reads `net_device` only. The GKI config has `CONFIG_CFG80211` off and lets vendors change the cfg80211 structures, so neither `IS_ENABLED(CONFIG_CFG80211)` nor `struct wiphy` can be relied on here. It adds no include, so the exported symbols of `ioctl.c` keep their checksums (KMI).

    sh kernel-patches/wifi-drvinfo/apply.sh <kernel source root>

Safe to run twice. An unknown source layout stops the build.

@Dev_DcS

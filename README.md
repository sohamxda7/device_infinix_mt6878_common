# OrangeFox common tree for Infinix MT6878 phones

Unofficial OrangeFox `fox_14.1` recovery, built into `vendor_boot` (header v4, Virtual A/B). Use at your own risk.

This repo holds everything the phones share. Each phone has its own device tree next to it.

| Device | Model | Codename | Device tree |
|---|---|---|---|
| Infinix Note 50s 5G+ | X6870 | `x6870_h781` | [device_infinix_x6870_h781](https://github.com/sohamxda7/device_infinix_x6870_h781) |
| Infinix Note 50x | X6857B | `x6857b_h782` | [device_infinix_x6857b_h782](https://github.com/sohamxda7/device_infinix_x6857b_h782) |

## Layout

```
device/infinix/mt6878-common/      common tree (this repo)
├── BoardConfigCommon.mk           platform config (mt6878, vendor_boot v4, A/B)
├── common.mk, Android.mk          common product + build guards
├── fox_options.sh                 OrangeFox build options
├── recovery.fstab                 partitions (twrp.flags in recovery/root/system/etc)
├── recovery/root/                 common ramdisk files (init rc, twrp.flags, keystore libs)
├── sepolicy/                      recovery sepolicy
├── patches/                       bootable/recovery and system/core patches
├── tools/                         build.sh, repack onto stock vendor_boot, checks
├── source-pins*.txt               pinned OrangeFox source
└── MANIFEST.variable, SAFETY_FILES.sha256, stock_bases.txt   gate data
device/infinix/<codename>/         device tree
├── BoardConfig.mk, twrp_*.mk      device config
├── device.conf                    firmware, stock base sha, common commit pin
├── MANIFEST                       exact ramdisk file list (build gate)
├── ATTESTATION                    phone-test record
├── prebuilt/vendor_boot-*.img     stock vendor_boot the image is repacked onto
└── recovery/root/                 device files (touch, Trustonic, firmware)
```

## Build

Needs a Linux AOSP 14 build host, `repo`, and `zstd` 1.5.5 first in `PATH`.

```bash
# OrangeFox source (pinned)
git clone https://gitlab.com/OrangeFox/sync && git -C sync checkout 361607de14684e0b32f5c691d17a2b9d67e683f0
cd sync && ./orangefox_sync.sh --branch 14.1 --path /home/build/ofox14; cd /home/build/ofox14
for p in "bootable/recovery fox_14.1 1d941746141f319e931c7b291fbb0f789f6f5a55" \
         "vendor/recovery main 1998cfcaca9bb247ea20d587e565676faa281de9" \
         "system/update_engine fox_14.1 b349620d3e863365cb480db1dc1e4e7a5c19b637" \
         "external/se_omapi fox_14.1 9ea6e4a9ecfe04ffb82767d7cbcab3e8dc6295af"; do
    set -- $p; git -C "$1" checkout -B "$2" "$3"
done

# Trees (CODENAME=x6870_h781 or x6857b_h782)
CODENAME=x6870_h781
git clone -b fox_14.1 https://github.com/sohamxda7/device_infinix_mt6878_common device/infinix/mt6878-common
git clone -b fox_14.1 https://github.com/sohamxda7/device_infinix_$CODENAME device/infinix/$CODENAME
git -C device/infinix/mt6878-common checkout "$(sed -n 's/^COMMON_COMMIT=//p' device/infinix/$CODENAME/device.conf)"

# Build
bash device/infinix/mt6878-common/tools/build.sh "$CODENAME"
```

Output: `out/ofox_images/<codename>/vendor_boot_ofox_<codename>_<firmware>.img`. Use `--clean-out` when switching devices in one source tree.
The source path `/home/build/ofox14` gives binaries identical to the tested images; a rebuild differs only in build-date stamps.
If a build is killed hard, remove `out/.ofox_build.lock` and reverse the patches listed in `device.conf` before building again.

## Working

- Boot, touch, display, vibration
- Data decryption (FBE, Trustonic)
- MTP, adb
- Backup / Restore (Data, Boot, Init Boot, Vendor Boot, Super) with digest check; restore Super only on the same firmware
- USB-OTG storage (exFAT; pick `usb_otg 1` in Select Storage)
- Wipe, Install Image (active slot)
- File manager, Terminal, nano, App Manager
- Reboot to System / Recovery / Bootloader, Power + Volume Up entry

## WIP

- Format Data (refused safely; use factory reset in Android)
- Zip install (untested), ADB sideload
- "Install Recovery Ramdisk" is refused (the button is still shown)
- Other-slot writes (slot switch, flash to both slots, OTA/payload zips) are disabled by design; for a GSI use DSU or the stock recovery's fastbootd

## Credits

[OrangeFox](https://gitlab.com/OrangeFox), [TWRP](https://github.com/TeamWin), [hiddenruins/infinix-x6870-recovery](https://github.com/hiddenruins/infinix-x6870-recovery), AOSP.
License: GPL-3.0-or-later (`LICENSE`); `tools/avbtool.py` MIT (AOSP).

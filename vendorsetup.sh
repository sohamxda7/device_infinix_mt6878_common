#!/bin/bash
# vendorsetup.sh (COMMON) - Infinix MT6878 OrangeFox trees - fox_14.1
# ---------------------------------------------------------------------------
# build/envsetup.sh sources EVERY vendorsetup.sh under device/ (find -L device vendor product -maxdepth 4, sorted; envsetup.sh
# :2030-2048 of the nebrassy build/make), in the caller's shell, before lunch. This file therefore has NO device guard and holds ONLY
# what is true for every device of this family and is a SAFETY property (layer 1 of the safety design):
# the exports that must always be on, the unsets that must always happen, and a sentinel. It names no device, so two device
# trees cannot contradict each other. Device values (OF_SCREEN_H, FOX_TARGET_DEVICES) live in the device's own GUARDED vendorsetup.sh,
# which sources fox_options.sh (device-independent options) from this directory.
# An unset only clears what the caller exported BEFORE envsetup: a variable typed between envsetup and lunch survives. That case is
# caught by the $(error) asserts in BoardConfigCommon.mk (layer 3) and by tools/build.sh after lunch (layer 4).
# Every var below was checked in the fox_14.1 sources (bootable/Recovery 1d94174 orangefox.mk / data.cpp,
# vendor/recovery main OrangeFox_vendor.sh).
# Lunch choices come from the device's AndroidProducts.mk (add_lunch_combo is obsolete).
# ---------------------------------------------------------------------------

export ALLOW_MISSING_DEPENDENCIES=true   # needed: some prebuilt dependencies are absent from the minimal OrangeFox source (OrangeFox wiki)
export LC_ALL="C"                        # wiki dev/building

# Platform facts: Virtual A/B, recovery lives in vendor_boot (header v4). FOX_VIRTUAL_AB_DEVICE also forces
# FOX_AB_DEVICE=1 and FOX_VANILLA_BUILD=1 (orangefox.mk:87-94), but FOX_VENDOR_BOOT_RECOVERY sets vanilla
# only at orangefox.mk:184, after the -DFOX_VANILLA_BUILD emit at :103, so FOX_VANILLA_BUILD is exported
# explicitly.
export FOX_VIRTUAL_AB_DEVICE=1
export FOX_VANILLA_BUILD=1
export FOX_VENDOR_BOOT_RECOVERY=1

# Partition-rule vars: one image for both slots. /boot, /init_boot and /vendor_boot are `slotselect` entries in the device's
# twrp.flags (the running slot is used automatically); dtbo only from a PC; OrangeFox reflash stays hidden (the "install ramdisk" /
# repack / flash-both paths of /vendor_boot are closed by patch 0003 and the PREPARE seds, which OF_NO_REFLASH alone does not do).
export OF_NO_REFLASH_CURRENT_ORANGEFOX=1   # fox_14.1: hides the two reflash items AND flips the default tw_auto_reflashtwrp to 0 (data.cpp:1266-1269)

# Original OrangeFox option, read from the ENVIRONMENT at orangefox.mk:799-805 (-DFOX_USE_DMSETUP="1").
# Release 2 replaces OF_USE_DMCTL (release 1) with FOX_USE_DMSETUP: the Format Data path
# then removes the dm-default-key mapper through dmsetup instead of dmctl. UNPROVEN on the phone: test only
# on a phone, after a PC backup. orangefox.mk:799-813 $(error)s if both are set, so
# OF_USE_DMCTL is in the unset guard below (FOX_USE_DMSETUP itself must NOT be unset).
export FOX_USE_DMSETUP=1

# Original OrangeFox option, read from the ENVIRONMENT at orangefox.mk:517-520 (-DOF_UNBIND_SDCARD_F2FS="1").
# It only adds `umount -f /sdcard /data` before the dm step of the f2fs Data format (partition.cpp:2696-2705, inside
# `if (Mount_Point == "/data")`), `umount /sdcard` before the Data repair (:2061-2065) and an ext-only umount (:2406-2412).
# Return values are ignored, nothing is written and no process is killed. NOT expected to fix "Format Data: In use by the
# system": the holder of userdata seen on the Note 50s is not known to be a mount this umount can reach. Kept as the
# customary companion of FOX_USE_DMSETUP; Format Data stays a known issue until a phone shows otherwise.
export OF_UNBIND_SDCARD_F2FS=1

# Hide Reboot > Fastboot (userspace fastbootd) in the GUI. Original OrangeFox option: orangefox.mk:878-881
# -DOF_NO_REBOOT_FASTBOOT, data.cpp:1113-1116 (tw_fastboot_mode=0, ro.fastbootd.available=0).
# Reboot > Bootloader (the phone's normal bootloader fastboot) stays. `adb reboot fastboot` still reaches
# fastbootd (init reboot.cpp:1059-1063 with dynamic partitions).
export OF_NO_REBOOT_FASTBOOT=1

# Original OrangeFox option orangefox.mk:477 (-DFOX_DELETE_MAGISK_ADDON), data.cpp:938,
# OrangeFox_vendor.sh:1334-1340. Magisk install/uninstall rows become inert ("Magisk (Disabled)") and
# Module Manager's Magisk-modules row is hidden (KernelSU + APatch rows stay).
export FOX_DELETE_MAGISK_ADDON=1

# KernelSU Next support (orangefox.mk:837-842 -DFOX_ENABLE_KERNELSU_NEXT_SUPPORT) is left UNSET.
# OrangeFox_vendor.sh then deletes sbin/ksud and the installer zip, and the whole "Other root" menu is
# hidden (advanced.xml:544-575). Module Manager's "KernelSU modules" row stays (it needs only /data/adb/ksu).
unset FOX_ENABLE_KERNELSU_NEXT_SUPPORT

# Guards against environment leakage: each of these would enable a write this recovery must not do, or break boot.
unset OF_SUPPORT_VBMETA_AVB2_PATCHING   # would write the vbmeta flag byte in vbmeta_a/_b/system_a/_b (partitionmanager.cpp:289-329)
unset FOX_PATCH_VBMETA_FLAG OF_PATCH_AVB20
unset OF_RECOVERY_AB_FULL_REFLASH_RAMDISK OF_AB_DEVICE_WITH_RECOVERY_PARTITION   # ramdisk reflash to both slots / /recovery target
unset FOX_SETTINGS_ROOT_DIRECTORY FOX_MISCELLANEOUS_ROOT_DIRECTORY FOX_USE_DATA_RECOVERY_FOR_SETTINGS   # never persist
unset FOX_ADD_API_V36_PREBUILTS FOX_MOVE_MAGISK_INSTALLER_TO_RAMDISK OF_USE_LZMA_COMPRESSION OF_ADVANCED_SECURITY
unset OF_SKIP_FBE_DECRYPTION OF_SKIP_FBE_DECRYPTION_SDKVERSION FOX_BUILD_TYPE
unset FOX_USE_DMCTL OF_USE_DMCTL      # orangefox.mk:799-813 $(error)s if FOX_USE_DMSETUP is set with OF_USE_DMCTL, or FOX_USE_DMCTL (obsolete) at all
unset OF_ENABLE_FRP_ADDON             # orangefox.mk:866-867: would add the FRP-deletion addon (frp is a protected partition)
unset OF_ENABLE_LPTOOLS OF_ENABLE_ALL_PARTITION_TOOLS   # orangefox.mk:489-505: extra super/partition tools, not wanted (a leaked env must not enable them)
unset OF_ENABLE_LAB                   # orangefox.mk:323: OrangeFox "lab" features (not wanted; a leaked env must not enable them)

# Sentinel: BoardConfigCommon.mk $(error)s when this is not 1, i.e. when this file was not sourced.
export FOX_COMMON_ENV=1

#
# BoardConfigCommon.mk - Infinix MT6878 phones (common part) - OrangeFox recovery, branch fox_14.1
# (nebrassy twrp-14 manifest, Android 14 build base). Included by every device's BoardConfig.mk.
#
# SoC   : MediaTek MT6878 (Dimensity 7300 Ultimate)
# GKI   : 6.1.x-android14 (the boot.img kernel is reused, never built or flashed here)
# Recov : lives INSIDE vendor_boot (header v4) as ramdisk fragment type 2 "recovery"
# Base  : the device's own recovery userspace is Android 14 (sdk=34), so the 14.1 branch is used to match it
#         (an earlier attempt with an Android 16 based recovery did not boot; the cause was not isolated).
#
# What belongs here: only values that hold for every MT6878 phone of this family AND that were proven equal on
# the Note 50s 5G+ (X6870) and on the Note 50x (X6857B) dumps (the values moved here: the four partition sizes, brightness,
# input blacklist, theme, TARGET_RECOVERY_FSTAB with the common recovery.fstab/twrp.flags). Everything
# that is a property of one phone (density, super size, firmware identity OFOX_SPL / OFOX_ANDROID_RELEASE, touch modules,
# modules.dep, Trustonic blobs and rc) lives in that phone's repo. A device repo sets, BEFORE it includes this file:
#     DEVICE_PATH  := device/infinix/<codename>
#     COMMON_PATH  := device/infinix/mt6878-common
#     TARGET_RECOVERY_DEVICE_DIRS := $(COMMON_PATH) $(DEVICE_PATH)      (common first, device last: the last one wins per file)
#     OFOX_SPL := <yyyy-mm-dd>   OFOX_ANDROID_RELEASE := <n>             (the firmware's security patch and release)
# and AFTER the include: BOARD_SUPER_PARTITION_SIZE, TARGET_SCREEN_DENSITY, TW_LOAD_VENDOR_MODULES. The values below use `:=`, so a device
# may reassign one after the include. The final asserts (Android.mk of this repo) run after every BoardConfig/product file.
# Source line numbers quoted in comments refer to the pinned OrangeFox / nebrassy sources and can be stale for
# other revisions.
#

# ------------------------------------------------------------------------------
# SAFETY ASSERTS (layer 3 of the safety design; layers: common vendorsetup.sh, device BoardConfig.mk, this file,
# tools/build.sh after lunch, tools/make_image.sh on the output). They run at lunch / make parse time, so a
# hand build that skipped tools/build.sh still stops here. OrangeFox reads every FOX_*/OF_* variable below
# from the environment (orangefox.mk), and make imports environment variables, so a value exported
# AFTER vendorsetup.sh (which only unsets what the caller exported before) is seen here.
# ------------------------------------------------------------------------------
ifneq ($(COMMON_PATH),device/infinix/mt6878-common)
$(error COMMON_PATH must be device/infinix/mt6878-common (set it in the device BoardConfig.mk before the include); got '$(COMMON_PATH)')
endif
ifeq ($(strip $(DEVICE_PATH)),)
$(error DEVICE_PATH is empty: the device BoardConfig.mk must set it before including BoardConfigCommon.mk)
endif
# With TARGET_RECOVERY_DEVICE_DIRS set, build/make copies ONLY the listed dirs' recovery/root, in list order
# (core/Makefile:2550-2554, :2752-2753), so the common safety files (shadow rc files, stubs) are present and the
# device dir, listed last, can add its own files.
ifneq ($(strip $(TARGET_RECOVERY_DEVICE_DIRS)),$(COMMON_PATH) $(DEVICE_PATH))
$(error TARGET_RECOVERY_DEVICE_DIRS must be exactly '$(COMMON_PATH) $(DEVICE_PATH)'; got '$(TARGET_RECOVERY_DEVICE_DIRS)')
endif
# Sentinels exported by the common vendorsetup.sh (always sourced by build/envsetup.sh) and by the common
# fox_options.sh (sourced by a device's guarded vendorsetup.sh): if they are missing, the safety exports did not run.
ifneq ($(FOX_COMMON_ENV),1)
$(error FOX_COMMON_ENV is not 1: device/infinix/mt6878-common/vendorsetup.sh was not sourced (source build/envsetup.sh from the source root first))
endif
ifneq ($(FOX_OPTIONS_ENV),1)
$(error FOX_OPTIONS_ENV is not 1: the device vendorsetup.sh did not run (export FOX_BUILD_DEVICE=<codename> BEFORE sourcing build/envsetup.sh))
endif
ifeq ($(strip $(OFOX_SPL)),)
$(error OFOX_SPL is empty: the device BoardConfig.mk must set it (firmware security patch, yyyy-mm-dd) before including BoardConfigCommon.mk)
endif
ifeq ($(strip $(OFOX_ANDROID_RELEASE)),)
$(error OFOX_ANDROID_RELEASE is empty: the device BoardConfig.mk must set it (the firmware's Android release) before including BoardConfigCommon.mk)
endif
ifneq ($(OF_NO_REFLASH_CURRENT_ORANGEFOX),1)
$(error OF_NO_REFLASH_CURRENT_ORANGEFOX must be 1 (hides the OrangeFox reflash items, default tw_auto_reflashtwrp 0))
endif
ifneq ($(FOX_USE_DMSETUP),1)
$(error FOX_USE_DMSETUP must be 1 (release 2: Format Data removes the dm-default-key mapper with dmsetup))
endif
# Each of these would enable a write (or break the dmsetup design) that this recovery must not have. vendorsetup.sh
# unsets them too; this is the belt. OF_USE_DMCTL / FOX_USE_DMCTL: orangefox.mk:799-813 $(error)s when combined
# with FOX_USE_DMSETUP anyway. OF_ENABLE_LAB: orangefox.mk:323. OF_ENABLE_FRP_ADDON: orangefox.mk:866 (frp is a
# protected partition). LPTOOLS / ALL_PARTITION_TOOLS: orangefox.mk:489-505 (super/partition tools, not wanted).
# FOX_SETTINGS_ROOT_DIRECTORY / FOX_MISCELLANEOUS_ROOT_DIRECTORY (orangefox.mk:666-681) could point the settings writes at /persist;
# OF_SUPPORT_ALL_BLOCK_OTA_UPDATES lifts the OTA block rule. A device file that assigns one of these AFTER the include is
# caught by the final Android.mk of this repo (it runs after every BoardConfig/product file; a device cannot replace it).
OFOX_FORBIDDEN_VARS := OF_USE_DMCTL FOX_USE_DMCTL OF_ENABLE_LAB OF_ENABLE_FRP_ADDON OF_ENABLE_LPTOOLS \
    OF_ENABLE_ALL_PARTITION_TOOLS OF_SUPPORT_VBMETA_AVB2_PATCHING FOX_PATCH_VBMETA_FLAG OF_PATCH_AVB20 \
    OF_RECOVERY_AB_FULL_REFLASH_RAMDISK OF_AB_DEVICE_WITH_RECOVERY_PARTITION FOX_USE_DATA_RECOVERY_FOR_SETTINGS \
    FOX_SETTINGS_ROOT_DIRECTORY FOX_MISCELLANEOUS_ROOT_DIRECTORY OF_SUPPORT_ALL_BLOCK_OTA_UPDATES
$(foreach v,$(OFOX_FORBIDDEN_VARS),$(if $(strip $($(v))),$(error $(v) is set to '$($(v))': it would enable a write this recovery must not do; unset it before envsetup/lunch)))
# FOX_DISABLE_UPDATEZIP=1 (fox_options.sh) must stay on: an OrangeFox installer zip would dd BOTH slots. It is exported by
# the common fox_options.sh and asserted here and by tools/build.sh after lunch.
ifneq ($(FOX_DISABLE_UPDATEZIP),1)
$(error FOX_DISABLE_UPDATEZIP must be 1 (no OrangeFox installer zip is built: it would write both slots); the common fox_options.sh sets it)
endif

# ------------------------------------------------------------------------------
# Platform / arch
# ------------------------------------------------------------------------------
TARGET_BOARD_PLATFORM          := mt6878
TARGET_BOOTLOADER_BOARD_NAME   := mt6878

TARGET_ARCH                    := arm64
TARGET_ARCH_VARIANT            := armv8-2a
TARGET_CPU_ABI                 := arm64-v8a
TARGET_CPU_VARIANT             := generic
TARGET_CPU_VARIANT_RUNTIME     := cortex-a78
TARGET_2ND_ARCH                := arm
TARGET_2ND_ARCH_VARIANT        := armv8-2a
TARGET_2ND_CPU_ABI             := armeabi-v7a
TARGET_2ND_CPU_ABI2            := armeabi
TARGET_2ND_CPU_VARIANT         := generic
TARGET_2ND_CPU_VARIANT_RUNTIME := cortex-a78

# This is a 64-bit (arm64) device. board_config.mk:322-331 sets TARGET_SUPPORTS_32_BIT_APPS := true by
# default but leaves _64_BIT_APPS unset, which hard-errors "32-bit-app-only product on a 64-bit device".
# Declaring 64-bit app support (the error's own fix) makes the recovery fragment's binaries arm64,
# matching the stock recovery. It affects only the built recovery fragment; the stock platform
# fragment (frag0) is preserved byte-exact.
TARGET_SUPPORTS_64_BIT_APPS    := true

# ------------------------------------------------------------------------------
# Kernel - NOT compiled. GKI stays in the stock boot.img, which we never touch.
# Only a repacked vendor_boot is flashed; it carries no kernel.
# ------------------------------------------------------------------------------
TARGET_NO_KERNEL                := true
TARGET_NO_RECOVERY              := true
BOARD_USES_GENERIC_KERNEL_IMAGE := true
BOARD_KERNEL_CMDLINE            := bootopt=64S3,32N2,64N2

# ------------------------------------------------------------------------------
# vendor_boot (header v4) with the recovery ramdisk as fragment[1]
# Layout of the stock Note 50s vendor_boot (struct-level parse); the Note 50x vendor_boot was compared at the
# header / fragment level and has the same layout:
#   [0] type=1 PLATFORM "" lz4-legacy (the complete Android 14 recovery root: init, HALs, ~70 libs, ~248 .ko,
#       sepolicy). Preserved byte-exact.
#   [1] type=2 RECOVERY "recovery" lz4 (stock recovery).
#       This fragment is replaced by the OrangeFox ramdisk, recompressed with zstd -19.
# The partition is 64 MiB. With the zstd -19 recovery fragment the final image has vendor_ramdisk_size about
# 50.87 MB and varies per build by a few KB (build stamps, comment text).
# The kernel has CONFIG_RD_ZSTD=y and RD_LZ4=y. RD_ZSTD alone is not enough: the bootloader copies frag0
# (lz4-legacy, no end marker) and frag1 back to back, and the kernel's unlz4 would read the zstd magic
# as a chunk length and stop ("Decoding failed"), so the recovery would never unpack. The repack
# therefore puts 4 zero bytes at the start of frag1 (clean unlz4 end).
# ------------------------------------------------------------------------------
BOARD_BOOT_HEADER_VERSION      := 4
# header_version must be passed to mkbootimg or it defaults to v0.
BOARD_MKBOOTIMG_ARGS           += --header_version $(BOARD_BOOT_HEADER_VERSION)

BOARD_MOVE_RECOVERY_RESOURCES_TO_VENDOR_BOOT  := true
BOARD_INCLUDE_RECOVERY_RAMDISK_IN_VENDOR_BOOT := true
BOARD_USES_RECOVERY_AS_BOOT                   := false
# BOARD_INCLUDE_DTB_IN_BOOTIMG and BOARD_INCLUDE_RECOVERY_DTBO are deliberately NOT set. make tests them
# with `ifdef`, which is true for any non-empty value, so `:= false` would turn them ON: it adds
# `--dtb dtb.img` and makes vendor_boot depend on dtb.img, but no rule produces it
# (BOARD_PREBUILT_DTBIMAGE_DIR is unset), a hard build failure ("dtb.img missing and no known rule").
# Left undefined, vendor_boot is built with no DTB, as intended: the stock DTB is grafted in
# byte-exact at repack time and the build's own vendor_boot is never flashed.
BOARD_EXCLUDE_KERNEL_FROM_RECOVERY_IMAGE      := true
# The intermediate recovery ramdisk may be lz4; the final recovery fragment is recompressed with zstd -19
# (after the 4-byte zero pad described above) by tools/repack_vendor_boot.py, which also preserves the
# stock frag0 and DTB byte-exact and adds an AVB NONE footer padded to the partition size.
# The build's own vendor_boot is not flashed.
BOARD_RAMDISK_USE_LZ4          := true

# Partition sizes: the four below are equal on the Note 50s and the Note 50x (both dumps: proc_partitions, 50x partition_sizes.txt).
# BOARD_SUPER_PARTITION_SIZE differs per phone and is set in the device BoardConfig.mk (after the include).
BOARD_BOOTIMAGE_PARTITION_SIZE         := 67108864
BOARD_VENDOR_BOOTIMAGE_PARTITION_SIZE  := 67108864
BOARD_INIT_BOOT_IMAGE_PARTITION_SIZE   := 8388608
BOARD_DTBOIMG_PARTITION_SIZE           := 8388608

# ------------------------------------------------------------------------------
# Dynamic partitions: the recovery reads the live super metadata at runtime and super is not built
# (PRODUCT_BUILD_SUPER_PARTITION := false in common.mk), so no BOARD_SUPER_PARTITION_GROUPS
# is needed for a recovery-only tree.
# ------------------------------------------------------------------------------
BOARD_USES_METADATA_PARTITION  := true

# ------------------------------------------------------------------------------
# Virtual A/B (compressed) - BoardConfig declares only BOARD_*/AB_OTA_*;
# PRODUCT_VIRTUAL_AB_* are inherited at product level (common.mk).
# ------------------------------------------------------------------------------
# AB_OTA_UPDATER cannot be switched off on fox_14.1: orangefox.mk:167-171 sets it for any FOX_AB_DEVICE
# (forced by FOX_VIRTUAL_AB_DEVICE and FOX_VENDOR_BOOT_RECOVERY), twrpinstall/Android.bp:61 hard-codes
# -DAB_OTA_UPDATER=1, and Soong reads the variable (libaosprecovery_defaults.go:11) only from the value
# defined here (vendor/twrp/config/BoardConfigSoong.mk:22). Removing this line would leave the Make-side
# and Soong-side flags inconsistent. The slot hazard (payload.bin zips -> update_engine_sideload ->
# inactive slot) is stopped by the update_engine_sideload stub in BOARD_RECOVERY_IMAGE_PREPARE below.
AB_OTA_UPDATER                 := true
AB_OTA_PARTITIONS += \
    boot init_boot vendor_boot dtbo vbmeta vbmeta_system vbmeta_vendor \
    system system_ext vendor product odm vendor_dlkm odm_dlkm system_dlkm

# ------------------------------------------------------------------------------
# AVB is handled host-side, not in this build:
#   * vendor_boot: tools/repack_vendor_boot.py adds `avbtool add_hash_footer --algorithm NONE
#     --partition_size <PART_SIZE of device.conf>`.
#   * vbmeta is not modified by this tree. The tested phone boots the image with an unlocked
#     bootloader (verified boot state orange) and its stock vbmeta, whose vendor_boot hash no longer matches;
#     an unlocked bootloader tolerates that. A locked bootloader would reject the image: never relock.
# No BOARD_AVB_* here: system/vendor/boot are not built, so there is nothing to sign.
# ------------------------------------------------------------------------------

# ------------------------------------------------------------------------------
# Filesystems: the stock superblock type of the logical partitions is erofs. Declared for
# config-parse coherence; none of these images is rebuilt.
# ------------------------------------------------------------------------------
TARGET_USERIMAGES_USE_EXT4             := true
TARGET_USERIMAGES_USE_F2FS             := true
TARGET_COPY_OUT_VENDOR                 := vendor

# ------------------------------------------------------------------------------
# Recovery / OrangeFox (fox_14.1)
# TARGET_SCREEN_DENSITY is per device. The fstab, theme, brightness and the input blacklist are common: equal on both analysed phones
# (confirmed on both dumps).
# ------------------------------------------------------------------------------
# recovery.fstab and recovery/root/system/etc/twrp.flags are in THIS repo (byte-equal on both phones). A device that needs another one
# replaces recovery/root/system/etc/twrp.flags by path (device dir copied last) and tools/check_frag1.py still checks the result.
TARGET_RECOVERY_FSTAB                  := $(COMMON_PATH)/recovery.fstab
# portrait_hdpi is the only theme of the pinned bootable/recovery tree.
TW_THEME                               := portrait_hdpi


# Display / brightness: path and maximum 5119 read on both phones (50x: sysfs max_brightness 5119; 50s: the same scale, release 1 tested).
# 1400 (27 %) is a POLICY start level taken from the public hiddenruins tree; its magnitude was not measured (cosmetic, recoverable).
TW_BRIGHTNESS_PATH                     := /sys/class/leds/lcd-backlight/brightness
TW_MAX_BRIGHTNESS                      := 5119
TW_DEFAULT_BRIGHTNESS                  := 1400

# Input: "tran-keys" is the Transsion phantom-key input node to ignore (present on both phones).
TW_INPUT_BLACKLIST                     := "tran-keys"
TARGET_RECOVERY_PIXEL_FORMAT           := BGRA_8888
TARGET_USES_MKE2FS                     := true
RECOVERY_SDCARD_ON_DATA                := true

TW_USE_TOOLBOX                         := true
TW_INCLUDE_RESETPROP                   := true
TW_INCLUDE_LIBRESETPROP                := true
# TW_INCLUDE_REPACKTOOLS is left unset: orangefox.mk:70-76 turns magiskboot on by itself.
# TW_NO_FLASH_CURRENT_TWRP is not used: it only maps to OF_NO_REFLASH_CURRENT_ORANGEFOX
# (orangefox.mk:554-556), which vendorsetup.sh sets directly (it must be exported before
# orangefox.mk:550 to emit the -D).

# Decryption: fox_14.1 uses the nebrassy android-14 vold (AIDL Gatekeeper, SP v1-v3) and Android.mk:349-375
# adds -DTW_INCLUDE_FBE_METADATA_DECRYPT by itself, so TW_INCLUDE_FBE_METADATA_DECRYPT and
# TW_FORCE_KEYMASTER_VER stay unset. The patch levels (common.mk) and the prop.default values
# (BOARD_RECOVERY_IMAGE_PREPARE) must equal the firmware: the Trustonic KeyMint HAL reads them once at
# start; a higher level makes keystore2 ask the TA to upgrade keys (can invalidate Android's blobs), a
# lower one fails safe. Rebuild after every firmware update.
TW_INCLUDE_CRYPTO                      := true
TW_INCLUDE_CRYPTO_FBE                  := true
TW_USE_FSCRYPT_POLICY                  := 2
TW_SKIP_ADDITIONAL_FSTAB               := true

# Use the legacy battery path. Without this flag the battery thread calls GetBatteryInfo() ->
# AServiceManager_isDeclared -> defaultServiceManager() (bootable/recovery twrp.cpp:560-600,
# recovery_utils/battery_utils.cpp:27-52); health is undeclared here (shadowed fragment) and there is
# no hwservicemanager, so it would report a fake 100 %. The legacy path reads
# /sys/class/power_supply/battery/{capacity,status}, which exist, and needs no service at all.
TW_USE_LEGACY_BATTERY_SERVICES         := true

# system/bin/recovery, libtar.so and fscryptpolicyget need libsysutils.so. Upstream relinks it only under
# TWRP_INCLUDE_LOGCAT + TARGET_USES_LOGD (bootable/recovery/prebuilt/Android.mk:366-371), which are not
# set here. The TW_RECOVERY_ADDITIONAL_RELINK_LIBRARY_FILES hook (prebuilt/Android.mk:340, :450) adds it. The stock frag0 has no
# libsysutils.so.
TW_RECOVERY_ADDITIONAL_RELINK_LIBRARY_FILES += $(TARGET_OUT_SHARED_LIBRARIES)/libsysutils.so

# TWRP_INCLUDE_LOGCAT, TARGET_USES_LOGD and TW_EXCLUDE_MTP are not set. MTP is a wanted
# feature: the USB block in init.recovery.mt6878.rc makes the `mtp,adb` configuration bindable (without
# it no configfs rule handles `mtp,adb` and USB drops when MTP is enabled).

# Never blank the panel (gui/blanktimer.cpp): whether the MediaTek DRM re-enables cleanly after a blank
# is unproven. The X6873 tree sets this too.
TW_NO_SCREEN_BLANK                     := true
# TW_EXCLUDE_ENCRYPTED_BACKUPS is left unset. TWRP bootable/recovery android-14.1 has an inverted
# condition for it: openaes/Android.mk:4 and twrpTarMain/Android.mk:31 test `($(flag),true)` (flag==true
# => exclude => skip building libopenaes), while recovery/Android.mk:395/584 and prebuilt/Android.mk:304/481
# test `($(flag),)` (flag non-empty => link/require libopenaes). Setting it to true therefore skips
# libopenaes but still links it (ninja: "libopenaes.so.toc: no known rule"). Unset, nothing demands the
# unbuilt lib and openaes:4 builds libopenaes, which the tar engine uses. Setting it to false does not
# work either: openaes (2012 K&R C) is rejected by clang (-Werror,-Wdeprecated-non-prototype).
# Encrypted backups are compiled out; this affects only a backup feature, never boot safety.

# TW_LOAD_VENDOR_MODULES is per device (the touch .ko list). TW_LOAD_VENDOR_BOOT_MODULES is the platform
# part of the module loader: in RECOVERY_IN_BOOT_MODE the /lib/modules search is itself inside
# `#ifdef TW_LOAD_VENDOR_BOOT_MODULES` (kernel_module_loader.cpp:79); without it /lib/modules is never searched.
TW_LOAD_VENDOR_BOOT_MODULES            := true

# TW_NO_REBOOT_RECOVERY, TW_EXCLUDE_APEX, TW_EXTRA_LANGUAGES and TW_DEFAULT_LANGUAGE are left at the
# OrangeFox defaults. Reboot-to-recovery is an original feature; its sticky-BCB hazard on this
# bootloader is covered by the early-BCB-clear patch (patches/bootable_recovery/0001-*). Extra languages
# and APEX are upstream defaults.

# ------------------------------------------------------------------------------
# SELinux: the recovery must come up permissive. androidboot.selinux=permissive cannot be added (the
# vendor_boot header/cmdline is preserved byte-exact), so the lever used is per-domain `permissive <domain>` statements.
# The stock platform fragment is a user build; this build is eng (ro.build.type=eng, ro.secure=0, ro.debuggable=1).
# Whether the built /sepolicy is globally permissive was not isolated (all 67 avc denials in the run-2 dmesg show
# permissive=1, including domains not listed in permissive.te); permissive.te is kept as the explicit lever.
#   * Build time: $(COMMON_PATH)/sepolicy/permissive.te. system/sepolicy/Android.mk:83-84 folds
#     BOARD_SEPOLICY_DIRS into BOARD_VENDOR_SEPOLICY_DIRS -> vendor_sepolicy.cil (:399), so these
#     statements are compiled into the policy shipped in the recovery fragment's /sepolicy (loaded via
#     OpenMonolithicPolicy, selinux.cpp:470). A `permissive` for an undefined type would break secilc at
#     build time; all domains in permissive.te are defined in the Android 14 recovery policy,
#     including `kernel`.
#   * Only the common dir holds sepolicy: a device repo must not add a second copy of the same `permissive`
#     lines. Whether a duplicate statement across two dirs compiles is UNPROVEN, so a device sepolicy dir
#     (if ever needed) lists only domains that are NOT in the common file.
#   * Fallback: magiskpolicy `permissive <domain>` applied to the built /sepolicy at repack time.
#     magiskpolicy is not buildable in-tree (no source or binary in external/magisk-prebuilt); source it
#     externally only if the built policy proves enforcing.
# Check the built /sepolicy with `seinfo --permissive`: the recovery-critical domains must be permissive.
# Never ship a .cil or precompiled policy (secilc at boot is fatal). AVB flags=3 is a separate subsystem
# and does not make SELinux permissive.
# ------------------------------------------------------------------------------
BOARD_SEPOLICY_DIRS += $(COMMON_PATH)/sepolicy

# ------------------------------------------------------------------------------
# Post-process the recovery root as the very last step before it is packed. In nebrassy's build/make
# core/Makefile $(BOARD_RECOVERY_IMAGE_PREPARE) runs after the OrangeFox Fox_Before_Recovery_Image hook in
# the same recipe (sync patch patch-manifest-fox_14.1.diff), so these edits win; that patch also moves
# the ramdisk-files.sha256sum lines after PREPARE, so OrangeFox's own checksum covers the result.
# `=` not `:=` because TARGET_RECOVERY_ROOT_OUT is defined later. Do NOT redefine BOARD_RECOVERY_IMAGE_PREPARE in a
# device file: it is one variable, the redefinition would drop every step below (the final Android.mk of this repo asserts that the step
# tokens are still in it). tools/make_image.sh / tools/check_frag1.py check the OUTCOME on the built ramdisk for: the two layout tokens, the
# four protected-partition zips, the update_engine_sideload stub, the bootstrap linker link and the security patch props (the manifest pins the rest). The patch markers
# (0001, 0002, fsck, 0003) are checked in the binaries. UNPROVEN: that no other PREPARE step is silently dropped (no outcome check for it).
#  - Bootstrap linker: TWRP ships the bootstrap (system) servicemanager, whose ELF interpreter
#    /system/bin/bootstrap/linker64 is absent, so it exits 127 forever. The symlink points it at the
#    regular linker; the binary and its 11 libraries are already present.
#  - Security patch props: the KeyMint HAL reads these at start and they must equal the firmware
#    (OFOX_ANDROID_RELEASE / OFOX_SPL of the DEVICE BoardConfig.mk: 16 / 2026-10-05 on both phones today; the
#    device owns the value). Existing lines are deleted and the values appended, so a prop the
#    build did not emit is still set (an empty ro.vendor.build.security_patch makes the HAL skip
#    TEE_Configure).
#  - update_engine_sideload stub: the C++ refusal in twinstall.cpp is not part of this tree, so the stub is
#    the only thing that stops a payload.bin zip from writing the inactive slot and super; no zip script
#    may run update_engine_sideload directly. The stock platform fragment (frag0, a complete Android 14 recovery root) ships its own 2.7 MB
#    copy at the same path, so deleting ours would expose the stock one (last fragment wins). Overwriting
#    it with a refusing stub shadows both, the same pattern as the empty .rc shadows.
#  - NOTE: no literal '#' may appear inside this variable: make/kati would start a comment there and,
#    because the line ends in a backslash, swallow the following lines too. The stub's shebang is
#    therefore written as printf's octal escape \043.
#  - reboot.xml (Reboot page): the "Switch to slot A/B" list items get an impossible tw_active_slot
#    condition (token NO_SLOT_SWITCH), so no slot switch button is ever shown; the "Slot A/B is active" items stay.
#    Layout text only, no C++. wipe.xml is left genuine (Repair runs fsck.f2fs on the decrypted /dev/block/mapper/userdata).
#  - install.xml (Install Image page): the caption and the "Flash to both slots" checkbox are shown only when
#    tw_is_slot_part=1 (install.xml:477,487). The two conditions get an impossible value (token NO_BOTH_SLOTS), so the box
#    is never shown and tw_flash_both_slots stays 0 (data.cpp:1494). /boot, /init_boot and /vendor_boot are slotselect
#    entries (twrp.flags), so without this sed the box WOULD appear. Patch 0003 additionally forces the flag to 0 in C++.
#  - install.xml (Install Image page): the "Install Ramdisk" button ({@img_advanced}, flash_image_confirm) opens flash_image_ab (repack of the
#    recovery ramdisk or kernel). It is shown only when tw_has_boot_slots=1 and tw_has_repack_tools=1. Its tw_has_repack_tools condition gets an
#    impossible value (token NO_REPACK_BTN), so the button is never shown. The same condition on the two other pages (install.xml:60, :231)
#    stays. Layout text only, no C++; patch 0003 still refuses a repack in C++. The Install Image list itself is not touched.
#  - FFiles zips OF_DelFRP.zip (writes frp), OF_verity_crypt.zip (boot, dtbo), OF_avb10.zip and
#    OF_avb20.zip (boot) are removed from the ramdisk: they write protected or boot partitions when run by hand
#    from the file browser. The other FFiles zips stay (OF_avb20.sh, a script no code runs, stays too).
#    The three folders OF_DelFRP, OF_verity_crypt and OF_avb10 are empty after that and are removed too (rmdir fails if one is not empty);
#    OF_avb20 stays, it still holds OF_avb20.sh.
#  - One image for both slots (release 2): no slot letter is baked in; slotselect picks the running slot at
#    run time. Every layout sed is guarded: the build fails if the expected number of matches is not found
#    before, or if an original condition is left after (a changed upstream layout must not pass silently);
#    every rm fails if the file was not there before or is still there after.
#    (genuine build/make/core/Makefile:2816 copies recovery/root every run, :2827 runs PREPARE, :2828-2829
#    checksum the files after it).
#  - Guards use `grep -c ... | grep -qx N` so no `$` needs make-escaping.
# ------------------------------------------------------------------------------
OFOX_D5_ZIPS := OF_DelFRP OF_verity_crypt OF_avb10 OF_avb20
OFOX_D5_RM = $(foreach z,$(OFOX_D5_ZIPS),\
    test -f $(TARGET_RECOVERY_ROOT_OUT)/FFiles/$(z)/$(z).zip && \
    rm -f $(TARGET_RECOVERY_ROOT_OUT)/FFiles/$(z)/$(z).zip && \
    ! test -e $(TARGET_RECOVERY_ROOT_OUT)/FFiles/$(z)/$(z).zip && )
OFOX_D5_DIRS := OF_DelFRP OF_verity_crypt OF_avb10
OFOX_D5_RMDIR = $(foreach z,$(OFOX_D5_DIRS),\
    test -d $(TARGET_RECOVERY_ROOT_OUT)/FFiles/$(z) && \
    rmdir $(TARGET_RECOVERY_ROOT_OUT)/FFiles/$(z) && \
    ! test -e $(TARGET_RECOVERY_ROOT_OUT)/FFiles/$(z) && )
BOARD_RECOVERY_IMAGE_PREPARE = \
    test $(OFOX_MK_PARSED)x = 1x && \
    $(foreach v,$(OFOX_FORBIDDEN_VARS),test -z '$(strip $($(v)))' && ) \
    mkdir -p $(TARGET_RECOVERY_ROOT_OUT)/system/bin/bootstrap && \
    ln -sfn /system/bin/linker64 $(TARGET_RECOVERY_ROOT_OUT)/system/bin/bootstrap/linker64 && \
    sed -i \
      -e '/^ro\.build\.version\.release=/d' \
      -e '/^ro\.build\.version\.release_or_codename=/d' \
      -e '/^ro\.build\.version\.release_or_preview_display=/d' \
      -e '/^ro\.build\.version\.security_patch=/d' \
      -e '/^ro\.vendor\.build\.security_patch=/d' \
      $(TARGET_RECOVERY_ROOT_OUT)/prop.default && \
    printf '%s\n' '' \
      'ro.build.version.release=$(OFOX_ANDROID_RELEASE)' \
      'ro.build.version.release_or_codename=$(OFOX_ANDROID_RELEASE)' \
      'ro.build.version.release_or_preview_display=$(OFOX_ANDROID_RELEASE)' \
      'ro.build.version.security_patch=$(OFOX_SPL)' \
      'ro.vendor.build.security_patch=$(OFOX_SPL)' \
      >> $(TARGET_RECOVERY_ROOT_OUT)/prop.default && \
    rm -f $(TARGET_RECOVERY_ROOT_OUT)/system/bin/update_engine_sideload && \
    printf '\043!/system/bin/sh\necho "update_engine_sideload is disabled on this recovery (other-slot protection)" >&2\nexit 1\n' \
      > $(TARGET_RECOVERY_ROOT_OUT)/system/bin/update_engine_sideload && \
    chmod 0755 $(TARGET_RECOVERY_ROOT_OUT)/system/bin/update_engine_sideload && \
    grep -c 'slot_switch_[ab]}' $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/reboot.xml | grep -qx 2 && \
    sed -i \
      -e '/slot_switch_a}/,/<\/listitem>/s/var1="tw_active_slot" var2="B"/var1="tw_active_slot" var2="NO_SLOT_SWITCH"/' \
      -e '/slot_switch_b}/,/<\/listitem>/s/var1="tw_active_slot" var2="A"/var1="tw_active_slot" var2="NO_SLOT_SWITCH"/' \
      $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/reboot.xml && \
    grep -c 'var1="tw_active_slot" var2="NO_SLOT_SWITCH"' $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/reboot.xml | grep -qx 2 && \
    ( grep -c 'var1="tw_is_slot_part" var2="1"' $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/install.xml | grep -qx 2 || \
      grep -c 'var1="tw_is_slot_part" var2="NO_BOTH_SLOTS"' $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/install.xml | grep -qx 2 ) && \
    sed -i \
      -e 's/var1="tw_is_slot_part" var2="1"/var1="tw_is_slot_part" var2="NO_BOTH_SLOTS"/' \
      $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/install.xml && \
    grep -c 'var1="tw_is_slot_part" var2="NO_BOTH_SLOTS"' $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/install.xml | grep -qx 2 && \
    ! grep -q 'var1="tw_is_slot_part" var2="1"' $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/install.xml && \
    ( grep -c 'var1="tw_has_repack_tools" var2="1"' $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/install.xml | grep -qx 3 || \
      grep -c 'var1="tw_has_repack_tools" var2="NO_REPACK_BTN"' $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/install.xml | grep -qx 1 ) && \
    sed -i \
      -e '/{@img_advanced}/,/<\/button>/s/var1="tw_has_repack_tools" var2="1"/var1="tw_has_repack_tools" var2="NO_REPACK_BTN"/' \
      $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/install.xml && \
    grep -c 'var1="tw_has_repack_tools" var2="NO_REPACK_BTN"' $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/install.xml | grep -qx 1 && \
    grep -c 'var1="tw_has_repack_tools" var2="1"' $(TARGET_RECOVERY_ROOT_OUT)/twres/pages/install.xml | grep -qx 2 && \
    $(OFOX_D5_RM) \
    $(OFOX_D5_RMDIR) \
    true

#
# common.mk - OrangeFox (fox_14.1) common product part for Infinix MT6878 phones.
# Inherited by every device's twrp_<codename>.mk with
#     $(call inherit-product, device/infinix/mt6878-common/common.mk)
# (a literal path: COMMON_PATH is a BoardConfig variable and is not defined yet when product makefiles are read).
# The device file adds PRODUCT_DEVICE / PRODUCT_NAME / PRODUCT_BRAND / PRODUCT_MODEL / PRODUCT_MANUFACTURER after the inherit.
# The product name keeps the twrp_ prefix: OrangeFox's lunch recipe is `lunch twrp_<device>-ap2a-eng` (wiki dev/building).
# PRODUCT_VIRTUAL_AB_OTA below makes orangefox.mk:87-89 define FOX_VIRTUAL_AB_DEVICE (also exported in vendorsetup.sh).
#

# --- Dynamic partitions + Virtual A/B (compressed). Super is not built:
#     the recovery reads the live super metadata at runtime. ---
PRODUCT_USE_DYNAMIC_PARTITIONS := true
PRODUCT_BUILD_SUPER_PARTITION  := false
PRODUCT_VIRTUAL_AB_OTA         := true
PRODUCT_VIRTUAL_AB_COMPRESSION := true

# --- Security patch levels are device-owned: PLATFORM_SECURITY_PATCH / VENDOR_SECURITY_PATCH are set in each device's twrp_<codename>.mk
#     after the inherit, and OFOX_SPL / OFOX_ANDROID_RELEASE in its BoardConfig.mk (BoardConfigCommon.mk `$(error)`s when they are empty).
#     They must equal the phone's firmware (both analysed phones, 160SP03: 2026-10-05): the Trustonic KeyMint HAL reads them
#     once at start; a higher level makes keystore2 ask the TA to upgrade every key, which can invalidate Android's keys; a lower level fails safe
#     (no decryption, nothing written). BOARD_RECOVERY_IMAGE_PREPARE re-asserts the values in the built prop.default and tools/check_frag1.py
#     (PROPS) checks them against device.conf. Update all of them and rebuild after every firmware update. ---

# --- AOSP base product. Required: without it this product installs no module under $(TARGET_ROOT_OUT),
#     so INTERNAL_ROOT_FILES is empty, out/.../root is never created, and the recovery-ramdisk rule
#     (build/make core/Makefile INTERNAL_RECOVERY_RAMDISK_FILES_TIMESTAMP, line ~2709) dies on
#     `rsync ... $(TARGET_ROOT_OUT) ...: link_stat ".../root": No such file or directory`.
#     base.mk -> base_system.mk pulls init.environ.rc (system/core/rootdir Android.mk:55-60), whose
#     POST_INSTALL mkdir's the root skeleton + `ln -sf /system/bin/init root/init`, and init_system
#     (/system/bin/init). core_64_bit.mk sets the 64-bit(+32-bit) zygote/app config. TWRP's own
#     common.mk deliberately provides neither, so the device product must. Inheritance order
#     (core_64_bit -> base -> common) is the same as in other MT6878 recovery trees. ---
$(call inherit-product, $(SRC_TARGET_DIR)/product/core_64_bit.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/base.mk)

# --- Recovery base (vendor/twrp/config/common.mk of the nebrassy twrp-14 manifest; OrangeFox builds on it). ---
$(call inherit-product, vendor/twrp/config/common.mk)

#!/bin/bash
# fox_options.sh (COMMON, sourced by a device's guarded vendorsetup.sh; never by envsetup itself: it is not named vendorsetup.sh)
# ---------------------------------------------------------------------------
# Device-independent OrangeFox options that are NOT safety properties (feature selection and maintainer settings). They are
# kept in one file so that every device of this family builds the same feature set. All are read from the ENVIRONMENT
# (orangefox.mk); defaults are off except flashlight. Safety exports/unsets are in vendorsetup.sh next to this file.
# ---------------------------------------------------------------------------

export FOX_DISABLE_UPDATEZIP=1             # build output only: no installer zip is created (OrangeFox_vendor.sh:1906,1924)

export FOX_USE_NANO_EDITOR=1      # orangefox.mk:327-328 (-DFOX_USE_NANO_EDITOR), :420; OrangeFox_vendor.sh:1452-1459 copies sbin/nano, FFiles/nano, nano.bin
export FOX_ENABLE_APP_MANAGER=1   # orangefox.mk:469-470 (-DFOX_ENABLE_APP_MANAGER); data.cpp:912-913 enable_app_manager; vendor.sh:1661-1668 keeps sbin/aapt
export OF_FLASHLIGHT_ENABLE=0     # orangefox.mk:212-213 (-DOF_FLASHLIGHT_ENABLE="0"); data.cpp:863-864 only ==1 enables the buttons (the phone torch has no LED-class node)

# Maintainer shown in Settings > About (below the OrangeFox team names). Original OrangeFox variable:
# orangefox.mk:206-209 -> -DOF_MAINTAINER (unset = "Testing build (unofficial)"), data.cpp:736 OF_MAINTAINER_STR.
export OF_MAINTAINER="Soham Sen (sohamxda7)"

# Default recovery time zone India instead of OrangeFox's default CET. Original OrangeFox variable:
# orangefox.mk:571-575 -> -DOF_DEFAULT_TIMEZONE, data.cpp:1262-1263 default, data.cpp:657-662 setenv TZ.
# POSIX TZ: "IST-5:30" = UTC+5:30, no DST rule. A value saved earlier in /sdcard/Fox/.foxs is loaded after
# the default.
export OF_DEFAULT_TIMEZONE="IST-5:30"

# Fixed build user/host (not the build machine's) in the image (prop.default ro.build.user/ro.build.host) instead of the build
# machine's account. Original AOSP build variables read by soong_ui (build/soong/ui/build/config.go:436-443,
# kati.go:174-188). Build environment only: no effect on recovery behaviour.
export BUILD_USERNAME="sohamxda7"
export BUILD_HOSTNAME="ofox"

# Sentinel: BoardConfigCommon.mk $(error)s when this is not 1.
export FOX_OPTIONS_ENV=1

# Android.mk (COMMON): final safety assert. Parsed after EVERY BoardConfig*.mk / product makefile, so a device file
# cannot assign a forbidden variable or replace BOARD_RECOVERY_IMAGE_PREPARE behind the asserts of BoardConfigCommon.mk. Defines no module.
# UNPROVEN: a kati run (tested with GNU make 4.3 only); the first real build is the proof (its log must show the PREPARE step ran).
ifeq ($(TARGET_BOARD_PLATFORM),mt6878)
ifeq ($(strip $(OFOX_FORBIDDEN_VARS)),)
$(error mt6878-common: BoardConfigCommon.mk was not included by the device BoardConfig.mk)
endif
$(foreach v,$(OFOX_FORBIDDEN_VARS),$(if $(strip $($(v))),$(error FINAL: $(v) is '$($(v))': it would enable a write this recovery must not do)))
$(foreach t,NO_SLOT_SWITCH NO_BOTH_SLOTS NO_REPACK_BTN OF_DelFRP rmdir OF_avb20 linker64 update_engine_sideload,$(if $(findstring $(t),$(BOARD_RECOVERY_IMAGE_PREPARE)),,$(error FINAL: BOARD_RECOVERY_IMAGE_PREPARE lost its step '$(t)')))
# Positive marker: BOARD_RECOVERY_IMAGE_PREPARE (BoardConfigCommon.mk) refuses to run unless this line was parsed. A recipe is expanded after ALL makefiles
# are read, so the recipe sees the final values of every variable, and it runs on every rebuild of the vendor_boot image (a kati cache of the $(error) lines
# above would not). This must stay the LAST line of the block.
OFOX_MK_PARSED := 1
endif

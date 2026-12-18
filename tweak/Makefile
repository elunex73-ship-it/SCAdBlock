TARGET := iphone:clang:latest:16.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = SoundCloud

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = scadblock

scadblock_FILES = Tweak.m fishhook/fishhook.c
scadblock_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-cast-function-type -Wno-unused-function -Wno-unused-variable
scadblock_FRAMEWORKS = Foundation UIKit Security MediaPlayer

include $(THEOS_MAKE_PATH)/tweak.mk

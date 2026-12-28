TARGET := iphone:clang:latest:13.0
ARCHS = arm64
# TrollFools/TrollStore injects a plain dylib; no deb packaging needed.

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = HuijingAdBlocker
HuijingAdBlocker_FILES = HuijingAdBlocker.xm
HuijingAdBlocker_CFLAGS = -I$(CURDIR)/include -Wno-unused-parameter
HuijingAdBlocker_FRAMEWORKS = UIKit Foundation

include $(THEOS_MAKE_PATH)/tweak.mk

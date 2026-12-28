TARGET := iphone:clang:latest:13.0
ARCHS = arm64
# Plain dylib, no CydiaSubstrate dependency:
# works with EasySign (轻松签) dylib injection and TrollFools alike.

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = HuijingAdBlocker
HuijingAdBlocker_FILES = HuijingAdBlocker.m
HuijingAdBlocker_CFLAGS = -I$(CURDIR)/include -Wno-unused-parameter -fobjc-arc
HuijingAdBlocker_FRAMEWORKS = UIKit Foundation

include $(THEOS_MAKE_PATH)/library.mk

TARGET := iphone:clang:latest:15.0
ARCHS := arm64 arm64e

ifeq ($(THEOS),)
$(error THEOS is not set. Install Theos first: https://theos.dev/docs/installation)
endif

include $(THEOS)/makefiles/common.mk

TWEAK_NAME := XVideoMax
XVideoMax_FILES := Tweak.x
XVideoMax_CFLAGS := -fobjc-arc -Wno-everything
XVideoMax_FRAMEWORKS := Foundation AVFoundation UIKit

include $(THEOS_MAKE_PATH)/tweak.mk

after-install::
	install.exec "killall -9 Twitter"

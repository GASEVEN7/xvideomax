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
# 让 substrate 依赖指向包内自带的 ElleKit（NFB 模组已内置 Frameworks/libellekit.dylib），
# 避免在非越狱设备上因 /Library/Frameworks/CydiaSubstrate.framework 不存在而崩溃。
XVideoMax_LDFLAGS += -Wl,-dylib_file,/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate:@executable_path/Frameworks/libellekit.dylib

include $(THEOS_MAKE_PATH)/tweak.mk

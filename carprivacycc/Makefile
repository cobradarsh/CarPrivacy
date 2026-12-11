TARGET := iphone:clang:16.5:15.0
ARCHS = arm64 arm64e

export THEOS_PACKAGE_SCHEME = roothide

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = CarPrivacyCC

CarPrivacyCC_BUNDLE_EXTENSION = bundle
CarPrivacyCC_FILES = CarPrivacyCC.m
CarPrivacyCC_FRAMEWORKS = UIKit
CarPrivacyCC_PRIVATE_FRAMEWORKS = ControlCenterUIKit
CarPrivacyCC_INSTALL_PATH = /Library/ControlCenter/Bundles
CarPrivacyCC_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/bundle.mk

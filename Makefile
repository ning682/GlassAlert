DEBUG = 0
FINALPACKAGE = 1

ARCHS = arm64 arm64e

# Share the SDK and deployment targets with the PreferenceBundle.
include YuGlassAlertBuild.mk
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = YuGlassAlert
YuGlassAlert_FILES = $(wildcard Hooks/*.m Sources/*.m)
YuGlassAlert_CFLAGS = -fobjc-arc -I./Headers -I./Sources
YuGlassAlert_FRAMEWORKS = UIKit Foundation CoreFoundation QuartzCore CoreImage Metal
YuGlassAlert_LIBRARIES = substrate

include $(THEOS_MAKE_PATH)/tweak.mk



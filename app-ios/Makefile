ARCHS := armv7
TARGET := iphone:clang:7.1:5.1
PACKAGE_FORMAT = ipa
INSTALL_TARGET_PROCESSES = LunaIA

include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = LunaIA

LunaIA_FILES = main.m LunaAppDelegate.m LunaChatViewController.m LunaVoiceSocket.m LunaVoiceClient.m
LunaIA_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore AudioToolbox AVFoundation CFNetwork MediaPlayer
LunaIA_CFLAGS = -fobjc-arc -Wall

include $(THEOS_MAKE_PATH)/application.mk

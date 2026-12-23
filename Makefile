TARGET := iphone:clang:latest:12.0
ARCHS := arm64

# RootHide's Theos fork implements "rootless" and "roothide" as package schemes;
# rootful is the default when no scheme is selected.
ifeq ($(THEOS_PACKAGE_SCHEME),rootful)
override THEOS_PACKAGE_SCHEME :=
endif

ifeq ($(THEOS_PACKAGE_SCHEME),rootless)
THEOS_LAYOUT_DIR_NAME := layout-rootless
else ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
THEOS_LAYOUT_DIR_NAME := layout-roothide
else
THEOS_LAYOUT_DIR_NAME := layout
endif

# gzip works everywhere (including stock macOS Perl/Perl tools) and every
# jailbreak package manager. Override on the command line if needed.
THEOS_PLATFORM_DEB_COMPRESSION_TYPE ?= gzip

include $(THEOS)/makefiles/common.mk

BK_CORE_SOURCES := \
	shared/src/bk_archive.c \
	shared/src/bk_dpkg.c \
	shared/src/bk_json.c \
	shared/src/bk_sources.c \
	shared/src/bk_util.c \
	shared/src/bk_zip.c

ADDITIONAL_CFLAGS += \
	-I$(THEOS_PROJECT_DIR)/shared/include \
	-I$(THEOS_PROJECT_DIR)/shared/ios \
	-I$(THEOS_PROJECT_DIR)/ui \
	-I$(THEOS_PROJECT_DIR)/daemon

# The source uses modern Objective-C weak/strong references and blocks. Compile
# every tool/tweak instance under ARC, including CLI and injected UI binaries.
ADDITIONAL_OBJCFLAGS += -fobjc-arc

# ---------------------------------------------------------------------------
# backkedd: root LaunchDaemon that owns backup archives and restore work.
# ---------------------------------------------------------------------------
TOOL_NAME = backkedd
backkedd_FILES = \
	daemon/main.m \
	daemon/BKDaemonService.m \
	shared/ios/BKLayout.m \
	shared/ios/BKPreferences.m \
	shared/ios/BKTask.m \
	shared/ios/BKBackupService.m \
	shared/ios/BKRestoreEngine.m \
	$(BK_CORE_SOURCES)
backkedd_INSTALL_PATH = /usr/libexec
backkedd_FRAMEWORKS = Foundation
backkedd_CODESIGN_FLAGS = -S$(THEOS_PROJECT_DIR)/entitlements/backkedd.entitlements
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
backkedd_LIBRARIES = roothide
endif

# ---------------------------------------------------------------------------
# backked-cli: thin XPC client for the helper daemon.
# ---------------------------------------------------------------------------
TOOL_NAME += backked-cli
backked-cli_FILES = \
	cli/main.m \
	shared/ios/BKDaemonClient.m \
	$(BK_CORE_SOURCES)
backked-cli_INSTALL_PATH = /usr/bin
backked-cli_FRAMEWORKS = Foundation

# ---------------------------------------------------------------------------
# BackkedUI: MobileSubstrate dylib injected into Sileo and Zebra.
# ---------------------------------------------------------------------------
TWEAK_NAME = BackkedUI
BackkedUI_FILES = \
	tweak/BKBackkedTweak.m \
	ui/BKUICommon.m \
	ui/BKBackkedHomeViewController.m \
	ui/BKBackupViewController.m \
	ui/BKArchivesViewController.m \
	ui/BKRestorePreviewViewController.m \
	ui/BKHostInstaller.m \
	shared/ios/BKDaemonClient.m
BackkedUI_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries
BackkedUI_FRAMEWORKS = UIKit QuartzCore

include $(THEOS_MAKE_PATH)/tool.mk
include $(THEOS_MAKE_PATH)/tweak.mk

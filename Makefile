export ARCHS = arm64 arm64e
export TARGET = iphone:clang:16.5:16.0
export THEOS_PACKAGE_SCHEME = roothide
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

# ---------------------------------------------------------------------------
# 主 tweak：SpringBoard HUD + app 音频引擎（MSHook* 走 roothide substrate stub，
#   install-name = @loader_path/.jbroot/usr/lib/libsubstrate.dylib，与原版一致）
# ---------------------------------------------------------------------------
TWEAK_NAME = SuperVolume
SuperVolume_FILES = SRC/Tweak.xm SRC/SVHUD.m SRC/AudioHooks.m SRC/SVGesture.m SRC/SVDiag.m
SuperVolume_FRAMEWORKS = UIKit AVFoundation AVFAudio AudioToolbox CoreFoundation MobileCoreServices
SuperVolume_LDFLAGS = -L$(THEOS_PROJECT_DIR) -lsubstrate_roothide
SuperVolume_CFLAGS = -fobjc-arc -Wall -Wno-unused-function -Wno-unused-variable -Wno-error -DOBJC_OLD_DISPATCH_PROTOTYPES=1
SuperVolume_OBJCCFLAGS = -fno-modules

# ---------------------------------------------------------------------------
# 设置面板（PreferenceBundle，独立 Mach-O；CI 用 Apple 工具链自带完整 PAC 认证，
#   不做本地补丁 —— AGENTS 硬规则 1 的"Apple 工具链产物不许再补"分支）
# ---------------------------------------------------------------------------
BUNDLE_NAME = SuperVolumePrefs
SuperVolumePrefs_FILES = SRC/SVRootListController.m SRC/SVApplicationList.m SRC/SVDiag.m
SuperVolumePrefs_FRAMEWORKS = UIKit Preferences CoreFoundation MobileCoreServices
SuperVolumePrefs_INSTALL_PATH = /Library/PreferenceBundles
SuperVolumePrefs_CFLAGS = -fobjc-arc -Wall -Wno-unused-function -Wno-unused-variable -Wno-error -DOBJC_OLD_DISPATCH_PROTOTYPES=1
SuperVolumePrefs_OBJCCFLAGS = -fno-modules
SuperVolumePrefs_OBJCFLAGS = -fno-modules

# ---------------------------------------------------------------------------
# 注入白名单同步守护进程（root LaunchDaemon；entitlements 见 SRC/SVInjectionSync.ent.plist，
#   after-stage 里 ldid 单独重签 —— 不能全包统一 -S，避免污染 tweak/面板）
# ---------------------------------------------------------------------------
TOOL_NAME = SVInjectionSync
SVInjectionSync_FILES = SRC/SVInjectionSync.m SRC/SVDiag.m
SVInjectionSync_FRAMEWORKS = Foundation CoreFoundation
SVInjectionSync_INSTALL_PATH = /usr/libexec
SVInjectionSync_CFLAGS = -fobjc-arc -Wall -Wno-unused-function -Wno-unused-variable -Wno-error -DOBJC_OLD_DISPATCH_PROTOTYPES=1

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/bundle.mk
include $(THEOS_MAKE_PATH)/tool.mk

after-stage::
	@if [ -f "$(THEOS_STAGING_DIR)/usr/libexec/SVInjectionSync" ]; then \
		ldid -SSRC/SVInjectionSync.ent.plist \
			"$(THEOS_STAGING_DIR)/usr/libexec/SVInjectionSync" && \
			echo "[SV] daemon entitlements applied"; \
	fi
	@echo "[SV] stage done (Apple toolchain — isa auth 自带，无需补丁；发版前仍跑 isa 断言复核)"

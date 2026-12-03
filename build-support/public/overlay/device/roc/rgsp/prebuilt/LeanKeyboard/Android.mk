LOCAL_PATH := $(call my-dir)

include $(CLEAR_VARS)
LOCAL_MODULE := LeanKeyboard
LOCAL_SRC_FILES := LeanKeyboard.apk
LOCAL_CERTIFICATE := PRESIGNED
LOCAL_MODULE_CLASS := APPS
LOCAL_MODULE_TAGS := optional
LOCAL_MODULE_SUFFIX := $(COMMON_ANDROID_PACKAGE_SUFFIX)
LOCAL_DEX_PREOPT := false
# Same pattern as AT4K: PRESIGNED repacking strips v2/v3 signatures, so copy
# the APK unchanged (original Play-store signature stays valid for an IME).
LOCAL_REPLACE_PREBUILT_APK_INSTALLED := $(LOCAL_PATH)/LeanKeyboard.apk
include $(BUILD_PREBUILT)

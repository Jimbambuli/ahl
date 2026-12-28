# The products the runtime is built from, one per architecture (components/arch.sh), without a second (32-bit) architecture.
PRODUCT_MAKEFILES := $(LOCAL_DIR)/ahl_x86_64.mk $(LOCAL_DIR)/ahl_arm64.mk
COMMON_LUNCH_CHOICES := ahl_x86_64-cp4a-user ahl_x86_64-cp4a-userdebug ahl_arm64-cp4a-user ahl_arm64-cp4a-userdebug

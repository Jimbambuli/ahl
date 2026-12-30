# AHL's product for x86_64 (AOSP's aosp_x86_64): the shared part and the native bridge for arm64 code
AHL_BOARD := generic_x86_64
include vendor/ahl/product/ahl.mk
PRODUCT_NAME := ahl_x86_64
PRODUCT_DEVICE := ahl_x86_64
PRODUCT_MODEL := AOSP on x86_64

# arm64 code of apps: Berberis with Digitalis' arm64 guest as the device's native bridge, as an
# x86_64 device with a native bridge has it (aosp/local_manifests: frameworks/libs/binary_translation is DigitalisX64's).
# Its product file sets ro.dalvik.vm.native.bridge and ro.dalvik.vm.isa.arm64 and names the packages: the translator, its
# proxies of the NDK's libraries and the guest's side (bionic, linker and the NDK's libraries as arm64 code in
# /system/lib64/arm64, /system/bin/arm64); the board names the guest architecture, which adds arm64-v8a to the ABI list.
$(call inherit-product, frameworks/libs/binary_translation/enable_arm64_to_x86_64.mk)
# (and the guest's libgui and libm: vendor/ahl/nativebridge)
PRODUCT_PACKAGES += ahl_arm64_guest_libraries
# ... all of it on the system partition, as on such a device (its files are on that product file's allowed list): AOSP's
# products with a native bridge do not enforce generic_system.mk's artifact paths at all (sdk_phone64_x86_64_riscv64);
# this one keeps the check and allows what the bridge adds: its properties, the guest's libraries (that file's list
# lacks RenderScript's) and RenderScript's BLAS library
PRODUCT_ARTIFACT_PATH_REQUIREMENT_ALLOWED_LIST += system/lib64/arm64/% system/lib64/libblasV8.so
PRODUCT_ARTIFACT_PATH_REQUIREMENT_SYSPROP_ALLOWED_LIST += \
    ro.dalvik.vm.native.bridge \
    ro.dalvik.vm.isa.arm64 \
    ro.enable.native.bridge.exec \
    ro.berberis.flags

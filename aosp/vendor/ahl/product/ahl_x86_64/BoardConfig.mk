# build/make/target/board/generic_x86_64/BoardConfig.mk without the second architecture
TARGET_CPU_ABI := x86_64
TARGET_ARCH := x86_64
TARGET_ARCH_VARIANT := x86_64
# arm64 code of apps runs translated (the product's native bridge, ahl_x86_64.mk): the guest architecture, whose variants
# of bionic and the NDK's libraries the build makes (native_bridge_supported modules), as an x86_64 board with a native
# bridge sets it (device/generic/goldfish/board/emu64xr for riscv64). 64 bit only: no 32-bit ARM
TARGET_NATIVE_BRIDGE_ARCH := arm64
TARGET_NATIVE_BRIDGE_ARCH_VARIANT := armv8-a
TARGET_NATIVE_BRIDGE_CPU_VARIANT := generic
TARGET_NATIVE_BRIDGE_ABI := arm64-v8a
include build/make/target/board/BoardConfigGsiCommon.mk
# the device's additions to AOSP's SELinux policy (vendor/ahl/sepolicy/vendor): its service names in vendor_service_contexts,
# which the service manager's role decides by (ahl.Broker.Sm.canFind), and its programs' labels in vendor_file_contexts,
# whose domains init's role gives them (ahl.Hals), and the rules of its HALs' clients (keystore.te)
BOARD_VENDOR_SEPOLICY_DIRS += vendor/ahl/sepolicy/vendor
# the product's system programs (vendor/ahl/sepolicy/system_ext): their labels in system_ext_file_contexts, init's domain for
# each (ahl_resolv, DnsResolver's host: netd's)
SYSTEM_EXT_PRIVATE_SEPOLICY_DIRS += vendor/ahl/sepolicy/system_ext/private
# HWUI draws with Vulkan (sysprop_config.mk sets ro.hwui.use_vulkan from it)
TARGET_USES_VULKAN := true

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
include vendor/ahl/product/common/BoardConfigAhl.mk

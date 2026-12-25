# build/make/target/board/generic_arm64/BoardConfig.mk without the second architecture and its SELinux files (of Qualcomm's partitions).
# The ELF files' alignment is AOSP's for arm64, 16 KB (build/make/core/config.mk): for kernels with pages of 4 KB and 16 KB
TARGET_CPU_ABI := arm64-v8a
TARGET_ARCH := arm64
TARGET_ARCH_VARIANT := armv8-a
TARGET_CPU_VARIANT := generic
include vendor/ahl/product/common/BoardConfigAhl.mk

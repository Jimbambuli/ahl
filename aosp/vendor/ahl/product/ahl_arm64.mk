# AHL's product for arm64 (AOSP's aosp_arm64): the shared part alone. No native bridge: code of other architectures does not run
AHL_BOARD := generic_arm64
include vendor/ahl/product/ahl.mk
PRODUCT_NAME := ahl_arm64
PRODUCT_DEVICE := ahl_arm64
PRODUCT_MODEL := AOSP on ARM64

# ART's concurrent copying collector, in the compiled code and the processes alike: it runs on every kernel. AOSP's default (CMC) needs
# userfaultfd, which arm64 kernels of phones leave out; ART would then drop the boot image (image_space.cc, read barrier state)
PRODUCT_ENABLE_UFFD_GC := false

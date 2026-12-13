# build/make/target/board/generic_x86_64/BoardConfig.mk without the second architecture
TARGET_CPU_ABI := x86_64
TARGET_ARCH := x86_64
TARGET_ARCH_VARIANT := x86_64
include build/make/target/board/BoardConfigGsiCommon.mk
# the device's additions to AOSP's SELinux policy (vendor/ahl/sepolicy/vendor): its service names in vendor_service_contexts,
# which the service manager's role decides by (ahl.Broker.Sm.canFind), and its programs' labels in vendor_file_contexts,
# whose domains init's role gives them (ahl.Hals)
BOARD_VENDOR_SEPOLICY_DIRS += vendor/ahl/sepolicy/vendor
# the product's system programs (vendor/ahl/sepolicy/system_ext): their labels in system_ext_file_contexts, init's domain for
# each (ahl_resolv, DnsResolver's host: netd's)
SYSTEM_EXT_PRIVATE_SEPOLICY_DIRS += vendor/ahl/sepolicy/system_ext/private

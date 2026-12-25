# What the boards of AHL's products share (included by ahl_*/BoardConfig.mk)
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

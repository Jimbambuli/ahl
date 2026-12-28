/*
 * ahl_check kernel|vulkan|wayland: what broker/check.sh cannot ask from a shell, a fact a line:
 *   kernel    "userfaultfd yes|no", as ART's garbage collector uses it (user faults only), and "landlock ABI" (0: none)
 *   vulkan    "gpu NAME (DRIVER), Vulkan X.Y" or "cpu NAME" for each device the machine's loader finds
 *   wayland   "global NAME" for each global of the compositor; exit status 1 without one
 * One subject a call: a driver that crashes or hangs takes only its own answer along.
 */
#include <dlfcn.h>
#include <fcntl.h>
#include <linux/landlock.h>
#include <linux/userfaultfd.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/syscall.h>
#include <unistd.h>
#include <vulkan/vulkan.h>
#include <wayland-client.h>

#ifndef UFFD_USER_MODE_ONLY
#define UFFD_USER_MODE_ONLY 1
#endif

static int kernel(void) {
    const int fd = (int)syscall(SYS_userfaultfd, O_CLOEXEC | O_NONBLOCK | UFFD_USER_MODE_ONLY);
    struct uffdio_api api = {.api = UFFD_API, .features = UFFD_FEATURE_SIGBUS};
    const int ok = fd >= 0 && ioctl(fd, UFFDIO_API, &api) == 0;
    if (fd >= 0) close(fd);
    printf("userfaultfd %s\n", ok ? "yes" : "no");
    const long abi = syscall(SYS_landlock_create_ruleset, NULL, 0, LANDLOCK_CREATE_RULESET_VERSION);
    printf("landlock %ld\n", abi > 0 ? abi : 0);
    return 0;
}

static int vulkan(void) {
    void* lib = dlopen("libvulkan.so.1", RTLD_NOW);
    if (lib == NULL) return 1;
    const PFN_vkGetInstanceProcAddr get = (PFN_vkGetInstanceProcAddr)dlsym(lib, "vkGetInstanceProcAddr");
    if (get == NULL) return 1;
    const PFN_vkCreateInstance create = (PFN_vkCreateInstance)get(NULL, "vkCreateInstance");
    const VkApplicationInfo app = {.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .apiVersion = VK_API_VERSION_1_2};
    const VkInstanceCreateInfo info = {.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app};
    VkInstance instance;
    if (create == NULL || create(&info, NULL, &instance) != VK_SUCCESS) return 1;
    const PFN_vkEnumeratePhysicalDevices list = (PFN_vkEnumeratePhysicalDevices)get(instance, "vkEnumeratePhysicalDevices");
    const PFN_vkGetPhysicalDeviceProperties2 properties = (PFN_vkGetPhysicalDeviceProperties2)get(instance, "vkGetPhysicalDeviceProperties2");
    VkPhysicalDevice devices[16];
    uint32_t n = 16;
    if (list == NULL || properties == NULL || list(instance, &n, devices) < 0) return 1;
    for (uint32_t i = 0; i < n; i++) {
        VkPhysicalDeviceDriverProperties driver = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES};
        VkPhysicalDeviceProperties2 p = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &driver};
        properties(devices[i], &p);
        if (p.properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU) printf("cpu %s\n", p.properties.deviceName);
        else printf("gpu %s (%s), Vulkan %u.%u\n", p.properties.deviceName, driver.driverName,
                VK_API_VERSION_MAJOR(p.properties.apiVersion), VK_API_VERSION_MINOR(p.properties.apiVersion));
    }
    return 0;
}

static void global(void* data, struct wl_registry* r, uint32_t name, const char* iface, uint32_t version) {
    (void)data; (void)r; (void)name; (void)version;
    printf("global %s\n", iface);
}
static void global_remove(void* data, struct wl_registry* r, uint32_t name) { (void)data; (void)r; (void)name; }
static const struct wl_registry_listener registry_listener = {global, global_remove};

static int wayland(void) {
    struct wl_display* d = wl_display_connect(NULL);
    if (d == NULL) return 1;
    wl_registry_add_listener(wl_display_get_registry(d), &registry_listener, NULL);
    const int r = wl_display_roundtrip(d) < 0;
    wl_display_disconnect(d);
    return r;
}

int main(int argc, char** argv) {
    const char* what = argc == 2 ? argv[1] : "";
    int r = 2;
    if (strcmp(what, "kernel") == 0) r = kernel();
    else if (strcmp(what, "vulkan") == 0) r = vulkan();
    else if (strcmp(what, "wayland") == 0) r = wayland();
    else fprintf(stderr, "usage: ahl_check kernel|vulkan|wayland\n");
    fflush(stdout);
    _exit(r);   /* no driver's own clean-up */
}

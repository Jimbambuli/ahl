/*
 * ahl_check kernel|vulkan|devices|wayland: what broker/check.sh cannot ask from a shell, a fact a line:
 *   kernel    "userfaultfd yes|no", as ART's garbage collector uses it (user faults only), and "landlock ABI" (0: none)
 *   vulkan    "gpu NAME (DRIVER), Vulkan X.Y" or "cpu NAME" for each device the machine's loader finds
 *   devices   "device PATH" for each file below /dev that the drivers of the graphics cards have open once a card is in use
 *   wayland   "global NAME" for each global of the compositor; exit status 1 without one
 * One subject a call: a driver that crashes or hangs takes only its own answer along.
 */
#include <dirent.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <linux/landlock.h>
#include <linux/userfaultfd.h>
#include <stdbool.h>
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

/* what this process has open below /dev, but its standard streams */
static void devices_open(void) {
    DIR* d = opendir("/proc/self/fd");
    if (d == NULL) return;
    for (const struct dirent* e; (e = readdir(d)) != NULL;) {
        char path[256];
        const ssize_t n = readlinkat(dirfd(d), e->d_name, path, sizeof(path) - 1);
        if (n <= 0 || atoi(e->d_name) <= STDERR_FILENO) continue;
        path[n] = 0;
        if (strncmp(path, "/dev/", 5) == 0) printf("device %s\n", path);
    }
    closedir(d);
}

static int vulkan(bool use) {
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
    const PFN_vkCreateDevice open = (PFN_vkCreateDevice)get(instance, "vkCreateDevice");
    for (uint32_t i = 0; i < n; i++) {
        VkPhysicalDeviceDriverProperties driver = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES};
        VkPhysicalDeviceProperties2 p = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &driver};
        properties(devices[i], &p);
        if (use) {
            const float priority = 1;
            const VkDeviceQueueCreateInfo queue = {.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueCount = 1, .pQueuePriorities = &priority};
            const VkDeviceCreateInfo make = {.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1, .pQueueCreateInfos = &queue};
            VkDevice device;
            if (open != NULL && p.properties.deviceType != VK_PHYSICAL_DEVICE_TYPE_CPU) open(devices[i], &make, NULL, &device);
        } else if (p.properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU) printf("cpu %s\n", p.properties.deviceName);
        else printf("gpu %s (%s), Vulkan %u.%u\n", p.properties.deviceName, driver.driverName,
                VK_API_VERSION_MAJOR(p.properties.apiVersion), VK_API_VERSION_MINOR(p.properties.apiVersion));
    }
    if (use) devices_open();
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
    else if (strcmp(what, "vulkan") == 0) r = vulkan(false);
    else if (strcmp(what, "devices") == 0) r = vulkan(true);
    else if (strcmp(what, "wayland") == 0) r = wayland();
    else fprintf(stderr, "usage: ahl_check kernel|vulkan|devices|wayland\n");
    fflush(stdout);
    _exit(r);   /* no driver's own clean-up */
}

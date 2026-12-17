// ahl_vulkan_features: the hardware features android.hardware.vulkan.level, .version and .compute of the world.
//
// On a device the product declares them for its GPU (frameworks/native/data/etc/android.hardware.vulkan.*.xml). The world's
// GPU is the desktop's, which Vulkan in the world reaches through Mesa's Venus and the process's render server
// (/dev/socket/venus): what it offers is known only when the world starts, and only Venus says what an app gets (its API
// version, and formats such as ETC2 and ASTC that the render server emulates). broker/device-world.sh runs this program in
// the world, with the render server of the broker, before the PackageManager reads the features (AHL 8.3 §8: no hardware
// feature that is not there).
//
// The values are those CTS derives (android.graphics.cts.VulkanFeaturesTest) from the same description of the devices
// (vkjson, as the test's native part gets it): of the best physical device (getBestDevice: the highest level, compute and
// version), its level (determineHardwareLevel), its compute level (determineHardwareCompute) and its API version with the
// patch level that Android declares (1.0.3, else major.minor.0: isHardwareVersionAllowed, isVersionCompatible).
//
// Output, one line each: "level N", "version N", "compute N" (compute only where the device has it); "devices 0" when there
// is none, "cpu only" when every device is a CPU device (no hardware: no feature); a line "device NAME API" for the log.
// Exit status 0 when it could ask, 1 when Vulkan could not be asked.
#include <cstdint>
#include <cstdio>
#include <vkjson.h>

namespace {

// determineHardwareLevel: -1 without ETC2, 1 with all of the level 1 features, else 0
int32_t level(const VkJsonDevice& d) {
    const VkPhysicalDeviceFeatures& f = d.features;
    if (!f.textureCompressionETC2) return -1;
    const bool one = f.fullDrawIndexUint32 && f.imageCubeArray && f.independentBlend && f.geometryShader &&
                     f.tessellationShader && f.sampleRateShading && f.textureCompressionASTC_LDR &&
                     f.fragmentStoresAndAtomics && f.shaderImageGatherExtended &&
                     f.shaderUniformBufferArrayDynamicIndexing && f.shaderSampledImageArrayDynamicIndexing;
    return one ? 1 : 0;
}

// determineHardwareCompute: variable pointers (core from 1.1, else VK_KHR_variable_pointers) and 16 storage buffers per stage
int32_t compute(const VkJsonDevice& d) {
    bool variablePointers = false;
    if (d.properties.apiVersion >= VK_API_VERSION_1_1)
        variablePointers = d.variable_pointers_features.variablePointers != 0;
    else if (d.khr_variable_pointers.reported)
        variablePointers = d.khr_variable_pointers.variable_pointer_features_khr.variablePointers != 0;
    if (!variablePointers || d.properties.limits.maxPerStageDescriptorStorageBuffers < 16) return -1;
    return 0;
}

// the version Android declares for a device's API version: its major and minor version, patch 0 (1.0: 1.0.3)
uint32_t declared(uint32_t api) {
    const uint32_t v = VK_MAKE_API_VERSION(VK_API_VERSION_VARIANT(api), VK_API_VERSION_MAJOR(api), VK_API_VERSION_MINOR(api), 0);
    return v == VK_API_VERSION_1_0 ? VK_MAKE_API_VERSION(0, 1, 0, 3) : v;
}

}  // namespace

int main() {
    const VkJsonInstance instance = VkJsonGetInstance();
    if (instance.api_version == 0) {   // vkjson's instance without an instance: Vulkan could not be asked
        fprintf(stderr, "ahl_vulkan_features: no Vulkan instance\n");
        return 1;
    }
    printf("devices %zu\n", instance.devices.size());
    const VkJsonDevice* best = nullptr;
    int32_t bestLevel = -1, bestCompute = -1;
    int64_t bestVersion = -1;
    bool cpuOnly = true;
    for (const VkJsonDevice& d : instance.devices) {
        const int32_t l = level(d), c = compute(d);
        const int64_t v = static_cast<int32_t>(d.properties.apiVersion);   // the test compares Java ints
        printf("device %s api 0x%x level %d compute %d\n", d.properties.deviceName, d.properties.apiVersion, l, c);
        if (d.properties.deviceType != VK_PHYSICAL_DEVICE_TYPE_CPU) cpuOnly = false;
        if (l >= bestLevel && c >= bestCompute && v >= bestVersion) best = &d, bestLevel = l, bestCompute = c, bestVersion = v;
    }
    if (best == nullptr) return 0;
    if (cpuOnly) {
        printf("cpu only\n");
        return 0;
    }
    printf("level %d\n", bestLevel);
    printf("version %u\n", declared(best->properties.apiVersion));
    if (bestCompute >= 0) printf("compute %d\n", bestCompute);
    return 0;
}

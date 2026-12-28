#include "BufferReader.h"

#include <drm/drm_fourcc.h>
#include <fcntl.h>
#include <linux/dma-buf.h>
#include <log/log.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <algorithm>
#include <cinttypes>
#include <cstdio>
#include <cstring>
#include <vector>

namespace {

constexpr uint64_t kCopyNs = 1000000000;   // a copy the GPU has not made in it: none

// Whether the dma-buf is of the system's memory (udmabuf), which the CPU reads as fast as any
bool ofSystemMemory(int32_t fd) {
    char path[64], line[256];
    snprintf(path, sizeof(path), "/proc/self/fdinfo/%d", fd);
    FILE* f = fopen(path, "re");
    if (f == nullptr) return false;
    bool found = false;
    while (!found && fgets(line, sizeof(line), f) != nullptr) found = strncmp(line, "exp_name:\tudmabuf", 17) == 0;
    fclose(f);
    return found;
}

void access(int32_t fd, uint64_t flags) {
    const dma_buf_sync sync{.flags = flags | DMA_BUF_SYNC_READ};
    (void)ioctl(fd, DMA_BUF_IOCTL_SYNC, &sync);
}

}  // namespace

BufferReader::Source::~Source() {
    if (at != nullptr) munmap(at, mapped);
    if (image != VK_NULL_HANDLE) vkDestroyImage(reader->mDevice, image, nullptr);
    if (memory != VK_NULL_HANDLE) vkFreeMemory(reader->mDevice, memory, nullptr);
}

BufferReader::~BufferReader() {
    if (mDevice != VK_NULL_HANDLE) {
        vkDeviceWaitIdle(mDevice);
        for (Staging& s : mStaging) drop(&s);
        vkDestroyFence(mDevice, mFence, nullptr);
        vkDestroyCommandPool(mDevice, mPool, nullptr);
        vkDestroyDevice(mDevice, nullptr);
    }
    if (mInstance != VK_NULL_HANDLE) vkDestroyInstance(mInstance, nullptr);
}

bool BufferReader::device() {
    if (mState != State::kUnknown) return mState == State::kOpen;
    mState = State::kNone;
    const VkApplicationInfo app{.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .pApplicationName = "hwc3-wayland", .apiVersion = VK_API_VERSION_1_2};
    const VkInstanceCreateInfo instance{.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app};
    if (vkCreateInstance(&instance, nullptr, &mInstance) != VK_SUCCESS) {
        mInstance = VK_NULL_HANDLE;
        return false;
    }
    VkPhysicalDevice devices[8];
    uint32_t count = 8;
    if (vkEnumeratePhysicalDevices(mInstance, &count, devices) < 0) count = 0;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t n = 0;
        vkEnumerateDeviceExtensionProperties(devices[i], nullptr, &n, nullptr);
        std::vector<VkExtensionProperties> has(n);
        if (vkEnumerateDeviceExtensionProperties(devices[i], nullptr, &n, has.data()) != VK_SUCCESS) continue;
        const auto known = [&has](const char* name) {
            return std::any_of(has.begin(), has.end(), [name](const VkExtensionProperties& e) { return strcmp(e.extensionName, name) == 0; });
        };
        std::vector<const char*> want{VK_EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME, VK_KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME,
                                      VK_EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME};
        if (!std::all_of(want.begin(), want.end(), known)) continue;
        const bool foreign = known(VK_EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME);
        if (foreign) want.push_back(VK_EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME);
        const float priority = 1.0f;
        const VkDeviceQueueCreateInfo queue{.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueCount = 1, .pQueuePriorities = &priority};
        const VkDeviceCreateInfo device{.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
                                        .queueCreateInfoCount = 1,
                                        .pQueueCreateInfos = &queue,
                                        .enabledExtensionCount = static_cast<uint32_t>(want.size()),
                                        .ppEnabledExtensionNames = want.data()};
        if (vkCreateDevice(devices[i], &device, nullptr, &mDevice) != VK_SUCCESS) {
            mDevice = VK_NULL_HANDLE;
            continue;
        }
        mPhysicalDevice = devices[i];
        vkGetPhysicalDeviceMemoryProperties(mPhysicalDevice, &mMemory);
        vkGetDeviceQueue(mDevice, 0, 0, &mQueue);
        if (foreign) mOutside = VK_QUEUE_FAMILY_FOREIGN_EXT;
        mFdProperties = reinterpret_cast<PFN_vkGetMemoryFdPropertiesKHR>(vkGetDeviceProcAddr(mDevice, "vkGetMemoryFdPropertiesKHR"));
        const VkCommandPoolCreateInfo pool{.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
                                           .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT};
        const VkFenceCreateInfo fence{.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
        VkCommandBufferAllocateInfo commands{.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
                                             .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
                                             .commandBufferCount = 1};
        if (mFdProperties == nullptr || vkCreateFence(mDevice, &fence, nullptr, &mFence) != VK_SUCCESS ||
            vkCreateCommandPool(mDevice, &pool, nullptr, &mPool) != VK_SUCCESS)
            return false;
        commands.commandPool = mPool;
        if (vkAllocateCommandBuffers(mDevice, &commands, &mCommands) != VK_SUCCESS) return false;
        mState = State::kOpen;
        return true;
    }
    return false;
}

std::unique_ptr<BufferReader::Source> BufferReader::open(int32_t fd, uint32_t width, uint32_t height, uint64_t modifier, uint32_t offset,
                                                         uint32_t stride) {
    auto source = std::make_unique<Source>();
    source->reader = this, source->fd = fd, source->offset = offset, source->stride = stride;
    if (ofSystemMemory(fd)) {
        const off_t size = lseek(fd, 0, SEEK_END);
        if (modifier != DRM_FORMAT_MOD_LINEAR || size <= 0 || static_cast<uint64_t>(size) < offset + uint64_t{stride} * height) return nullptr;
        void* at = mmap(nullptr, static_cast<size_t>(size), PROT_READ, MAP_SHARED, fd, 0);
        if (at == MAP_FAILED) return nullptr;
        source->at = at, source->mapped = static_cast<size_t>(size);
        return source;
    }
    if (!device()) return nullptr;
    // (the channels' order is the caller's: a copy keeps the bytes)
    const VkSubresourceLayout plane{.offset = offset, .rowPitch = stride};
    const VkImageDrmFormatModifierExplicitCreateInfoEXT layout{.sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_EXPLICIT_CREATE_INFO_EXT,
                                                               .drmFormatModifier = modifier,
                                                               .drmFormatModifierPlaneCount = 1,
                                                               .pPlaneLayouts = &plane};
    const VkExternalMemoryImageCreateInfo external{.sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
                                                   .pNext = &layout,
                                                   .handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT};
    const VkImageCreateInfo image{.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
                                  .pNext = &external,
                                  .imageType = VK_IMAGE_TYPE_2D,
                                  .format = VK_FORMAT_R8G8B8A8_UNORM,
                                  .extent = {width, height, 1},
                                  .mipLevels = 1,
                                  .arrayLayers = 1,
                                  .samples = VK_SAMPLE_COUNT_1_BIT,
                                  .tiling = VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
                                  .usage = VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
                                  .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
                                  .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED};
    if (vkCreateImage(mDevice, &image, nullptr, &source->image) != VK_SUCCESS) {
        source->image = VK_NULL_HANDLE;
        ALOGW("hwc3-wayland: the GPU takes no image of %ux%u with modifier %" PRIx64, width, height, modifier);
        return nullptr;
    }
    VkMemoryRequirements needs;
    vkGetImageMemoryRequirements(mDevice, source->image, &needs);
    VkMemoryFdPropertiesKHR of{.sType = VK_STRUCTURE_TYPE_MEMORY_FD_PROPERTIES_KHR};
    if (mFdProperties(mDevice, VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT, fd, &of) != VK_SUCCESS) return nullptr;
    const uint32_t types = needs.memoryTypeBits & of.memoryTypeBits;
    const off_t size = lseek(fd, 0, SEEK_END);
    if (types == 0 || size < 0 || static_cast<uint64_t>(size) < needs.size) return nullptr;
    const VkMemoryDedicatedAllocateInfo owner{.sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO, .image = source->image};
    const VkImportMemoryFdInfoKHR import{.sType = VK_STRUCTURE_TYPE_IMPORT_MEMORY_FD_INFO_KHR,
                                         .pNext = &owner,
                                         .handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
                                         .fd = fcntl(fd, F_DUPFD_CLOEXEC, 0)};
    const VkMemoryAllocateInfo memory{.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                                      .pNext = &import,
                                      .allocationSize = needs.size,
                                      .memoryTypeIndex = static_cast<uint32_t>(__builtin_ctz(types))};
    if (import.fd < 0) return nullptr;
    if (vkAllocateMemory(mDevice, &memory, nullptr, &source->memory) != VK_SUCCESS) {   // (else the descriptor is the driver's)
        source->memory = VK_NULL_HANDLE;
        close(import.fd);
        return nullptr;
    }
    if (vkBindImageMemory(mDevice, source->image, source->memory, 0) != VK_SUCCESS) return nullptr;
    return source;
}

void BufferReader::drop(Staging* staging) {
    if (staging->buffer != VK_NULL_HANDLE) vkDestroyBuffer(mDevice, staging->buffer, nullptr);
    if (staging->memory != VK_NULL_HANDLE) vkFreeMemory(mDevice, staging->memory, nullptr);   // (unmaps it)
    *staging = {};
}

// Memory in the CPU's cache for at least size bytes
bool BufferReader::stage(Staging* staging, VkDeviceSize size) {
    if (staging->size >= size) return true;
    drop(staging);
    const VkBufferCreateInfo buffer{.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
                                    .size = size,
                                    .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT,
                                    .sharingMode = VK_SHARING_MODE_EXCLUSIVE};
    if (vkCreateBuffer(mDevice, &buffer, nullptr, &staging->buffer) != VK_SUCCESS) {
        staging->buffer = VK_NULL_HANDLE;
        return false;
    }
    VkMemoryRequirements needs;
    vkGetBufferMemoryRequirements(mDevice, staging->buffer, &needs);
    const VkMemoryPropertyFlags seen = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT, cached = seen | VK_MEMORY_PROPERTY_HOST_CACHED_BIT;
    for (const VkMemoryPropertyFlags want : {cached, seen}) {
        for (uint32_t t = 0; t < mMemory.memoryTypeCount; t++) {
            const VkMemoryPropertyFlags flags = mMemory.memoryTypes[t].propertyFlags;
            if ((needs.memoryTypeBits >> t & 1) == 0 || (flags & want) != want) continue;
            const VkMemoryAllocateInfo memory{.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = needs.size, .memoryTypeIndex = t};
            void* at = nullptr;
            if (vkAllocateMemory(mDevice, &memory, nullptr, &staging->memory) == VK_SUCCESS &&
                vkBindBufferMemory(mDevice, staging->buffer, staging->memory, 0) == VK_SUCCESS &&
                vkMapMemory(mDevice, staging->memory, 0, VK_WHOLE_SIZE, 0, &at) == VK_SUCCESS) {
                staging->at = static_cast<const uint32_t*>(at), staging->size = size;
                staging->coherent = (flags & VK_MEMORY_PROPERTY_HOST_COHERENT_BIT) != 0;
                return true;
            }
            drop(staging);
            return false;
        }
    }
    drop(staging);
    return false;
}

BufferReader::Pixels BufferReader::read(size_t slot, Source* source, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    if (source == nullptr || slot >= kSlots || w == 0 || h == 0 || (source->at == nullptr && mState != State::kOpen)) return {};
    if (source->at != nullptr) {
        access(source->fd, DMA_BUF_SYNC_START);
        const auto* rows = static_cast<const uint8_t*>(source->at) + source->offset + size_t{source->stride} * y;
        return {reinterpret_cast<const uint32_t*>(rows) + x, source->stride / sizeof(uint32_t)};
    }
    Staging& to = mStaging[slot];
    if (!stage(&to, VkDeviceSize{w} * h * sizeof(uint32_t))) return {};
    const VkCommandBufferBeginInfo begin{.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT};
    if (vkBeginCommandBuffer(mCommands, &begin) != VK_SUCCESS) return {};
    VkImageMemoryBarrier image{.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
                               .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT,
                               .oldLayout = VK_IMAGE_LAYOUT_GENERAL,
                               .newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                               .srcQueueFamilyIndex = mOutside,
                               .dstQueueFamilyIndex = 0,
                               .image = source->image,
                               .subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1}};
    vkCmdPipelineBarrier(mCommands, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, nullptr, 0, nullptr, 1, &image);
    const VkBufferImageCopy part{.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1},
                                 .imageOffset = {static_cast<int32_t>(x), static_cast<int32_t>(y), 0},
                                 .imageExtent = {w, h, 1}};
    vkCmdCopyImageToBuffer(mCommands, source->image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, to.buffer, 1, &part);
    std::swap(image.oldLayout, image.newLayout), std::swap(image.srcQueueFamilyIndex, image.dstQueueFamilyIndex);
    image.srcAccessMask = 0, image.dstAccessMask = 0;
    const VkMemoryBarrier host{.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER, .srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT, .dstAccessMask = VK_ACCESS_HOST_READ_BIT};
    vkCmdPipelineBarrier(mCommands, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &host, 0, nullptr, 1, &image);
    const VkSubmitInfo submit{.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &mCommands};
    if (vkEndCommandBuffer(mCommands) != VK_SUCCESS || vkQueueSubmit(mQueue, 1, &submit, mFence) != VK_SUCCESS) return {};
    const VkResult copied = vkWaitForFences(mDevice, 1, &mFence, VK_TRUE, kCopyNs);
    if (copied != VK_SUCCESS) {   // the commands may still run: this device makes no more copies
        ALOGE("hwc3-wayland: the GPU did not copy a buffer (%d)", copied);
        mState = State::kNone;
        return {};
    }
    vkResetFences(mDevice, 1, &mFence);
    if (!to.coherent) {
        const VkMappedMemoryRange range{.sType = VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE, .memory = to.memory, .size = VK_WHOLE_SIZE};
        vkInvalidateMappedMemoryRanges(mDevice, 1, &range);
    }
    return {to.at, w};
}

void BufferReader::done(Source* source) {
    if (source != nullptr && source->at != nullptr) access(source->fd, DMA_BUF_SYNC_END);
}

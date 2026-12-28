// The CPU's view of a part of a buffer that lies in the GPU's memory: a mapping of that is refused, slow or in tiles, so the
// GPU copies the part into memory of the CPU. The Vulkan device is the process's own (Venus, its render server), opened with
// the first buffer; a buffer without a GPU behind it (udmabuf) is mapped instead.
#pragma once

#include <sys/types.h>
#include <vulkan/vulkan.h>

#include <cstddef>
#include <cstdint>
#include <memory>

class BufferReader {
  public:
    // Rows of pixels of 32 bits, stride pixels apart; px is nullptr where there are none to read
    struct Pixels {
        const uint32_t* px = nullptr;
        size_t stride = 0;
    };

    // A buffer of one plane with 32 bits a pixel, for as long as it is read
    class Source {
      public:
        ~Source();

      private:
        friend class BufferReader;
        BufferReader* reader = nullptr;
        void* at = nullptr;   // mapped
        size_t mapped = 0;
        int32_t fd = -1;      // the caller's
        uint32_t offset = 0, stride = 0;
        VkImage image = VK_NULL_HANDLE;   // or imported
        VkDeviceMemory memory = VK_NULL_HANDLE;
    };

    ~BufferReader();

    // The buffer of the dma-buf fd, which has to stay open; nullptr if neither the CPU nor the GPU can read it
    std::unique_ptr<Source> open(int32_t fd, uint32_t width, uint32_t height, uint64_t modifier, uint32_t offset, uint32_t stride);

    // The part of w x h pixels at x, y, which has to lie in the buffer and which nobody writes meanwhile. Valid until the
    // slot's next read and until done()
    static constexpr size_t kSlots = 2;
    Pixels read(size_t slot, Source* source, uint32_t x, uint32_t y, uint32_t w, uint32_t h);
    void done(Source* source);   // (a mapping's end of the CPU's access)

  private:
    struct Staging {
        VkBuffer buffer = VK_NULL_HANDLE;
        VkDeviceMemory memory = VK_NULL_HANDLE;
        VkDeviceSize size = 0;
        const uint32_t* at = nullptr;
        bool coherent = false;
    };

    bool device();
    bool stage(Staging* staging, VkDeviceSize size);
    void drop(Staging* staging);

    enum class State { kUnknown, kNone, kOpen } mState = State::kUnknown;
    VkInstance mInstance = VK_NULL_HANDLE;
    VkPhysicalDevice mPhysicalDevice = VK_NULL_HANDLE;
    VkPhysicalDeviceMemoryProperties mMemory{};
    VkDevice mDevice = VK_NULL_HANDLE;
    VkQueue mQueue = VK_NULL_HANDLE;
    VkCommandPool mPool = VK_NULL_HANDLE;
    VkCommandBuffer mCommands = VK_NULL_HANDLE;
    VkFence mFence = VK_NULL_HANDLE;
    PFN_vkGetMemoryFdPropertiesKHR mFdProperties = nullptr;
    uint32_t mOutside = VK_QUEUE_FAMILY_EXTERNAL;   // the queue family of whoever drew the buffer
    Staging mStaging[kSlots];
};

/*
 * Copyright 2026 Jimbambuli
 * Use of this source code is governed by a BSD-style license that can be
 * found in the LICENSE file.
 */

/*
 * The layout of linear images as the process's Vulkan driver takes them
 * (VK_EXT_image_drm_format_modifier), for the udmabuf backend, which has no DRM device to ask.
 * The device is open only while layouts are asked: it holds the driver's resources.
 */

#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <vulkan/vulkan.h>

#include "drv_helpers.h"
#include "drv_priv.h"
#include "udmabuf_vk.h"
#include "util.h"

struct vk_format {
	uint32_t drm_format;
	VkFormat format;
	/* The DRM format has Cr before Cb, the Vulkan format Cb before Cr. */
	bool swap_chroma;
};

static const struct vk_format vk_formats[] = {
	{ DRM_FORMAT_ARGB8888, VK_FORMAT_B8G8R8A8_UNORM, false },
	{ DRM_FORMAT_XRGB8888, VK_FORMAT_B8G8R8A8_UNORM, false },
	{ DRM_FORMAT_ABGR8888, VK_FORMAT_R8G8B8A8_UNORM, false },
	{ DRM_FORMAT_XBGR8888, VK_FORMAT_R8G8B8A8_UNORM, false },
	{ DRM_FORMAT_BGR888, VK_FORMAT_R8G8B8_UNORM, false },
	{ DRM_FORMAT_RGB565, VK_FORMAT_R5G6B5_UNORM_PACK16, false },
	{ DRM_FORMAT_ABGR2101010, VK_FORMAT_A2B10G10R10_UNORM_PACK32, false },
	{ DRM_FORMAT_ABGR16161616F, VK_FORMAT_R16G16B16A16_SFLOAT, false },
	{ DRM_FORMAT_R8, VK_FORMAT_R8_UNORM, false },
	{ DRM_FORMAT_NV12, VK_FORMAT_G8_B8R8_2PLANE_420_UNORM, false },
	{ DRM_FORMAT_P010, VK_FORMAT_G10X6_B10X6R10X6_2PLANE_420_UNORM_3PACK16, false },
	{ DRM_FORMAT_YVU420, VK_FORMAT_G8_B8_R8_3PLANE_420_UNORM, true },
	{ DRM_FORMAT_YVU420_ANDROID, VK_FORMAT_G8_B8_R8_3PLANE_420_UNORM, true },
};

/* The device closes when no layout was asked for this long. */
#define VK_IDLE_MS 10000

enum vk_state {
	/* Not looked for yet. */
	VK_UNKNOWN,
	/* The process has no Vulkan device with DRM format modifiers: not looked for again. */
	VK_NONE,
	/* It has one, open (device set) or closed. */
	VK_FOUND,
};

static struct {
	pthread_mutex_t lock;
	enum vk_state state;
	VkInstance instance;
	VkPhysicalDevice physical_device;
	VkDevice device;
	/* The queries that use the device now. */
	uint32_t users;
	/* The end of the last query. */
	struct timespec last_use;
	/* The thread that closes the idle device runs. */
	bool closing;
	/* The name of the device found first. */
	char name[VK_MAX_PHYSICAL_DEVICE_NAME_SIZE];
} vk = { .lock = PTHREAD_MUTEX_INITIALIZER };

static bool vk_has_modifiers(VkPhysicalDevice physical_device)
{
	VkExtensionProperties *extensions;
	uint32_t count = 0;
	bool found = false;

	if (vkEnumerateDeviceExtensionProperties(physical_device, NULL, &count, NULL) != VK_SUCCESS)
		return false;
	extensions = calloc(count ? count : 1, sizeof(*extensions));
	if (!extensions)
		return false;
	if (vkEnumerateDeviceExtensionProperties(physical_device, NULL, &count, extensions) !=
	    VK_SUCCESS)
		count = 0;
	for (uint32_t i = 0; i < count && !found; i++)
		found = !strcmp(extensions[i].extensionName,
				VK_EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME);
	free(extensions);
	return found;
}

/* Opens the first device with DRM format modifiers. Called with the lock held. */
static bool vk_open(void)
{
	static const char *const extensions[] = { VK_EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME };
	/* Vulkan 1.2 has the extension's dependencies in the core. */
	const VkApplicationInfo application = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
						.pApplicationName = "minigbm",
						.apiVersion = VK_API_VERSION_1_2 };
	const VkInstanceCreateInfo instance_info = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
						     .pApplicationInfo = &application };
	const float priority = 1.0f;
	const VkDeviceQueueCreateInfo queue = { .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
						.queueFamilyIndex = 0,
						.queueCount = 1,
						.pQueuePriorities = &priority };
	const VkDeviceCreateInfo device_info = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
						 .queueCreateInfoCount = 1,
						 .pQueueCreateInfos = &queue,
						 .enabledExtensionCount = ARRAY_SIZE(extensions),
						 .ppEnabledExtensionNames = extensions };
	VkPhysicalDevice physical_devices[8];
	uint32_t count = ARRAY_SIZE(physical_devices);
	VkPhysicalDeviceProperties properties;
	struct timespec start, end;
	VkResult result;

	clock_gettime(CLOCK_MONOTONIC, &start);
	result = vkCreateInstance(&instance_info, NULL, &vk.instance);
	if (result != VK_SUCCESS) {
		drv_logi("no Vulkan instance (%d)\n", result);
		vk.instance = VK_NULL_HANDLE;
		return false;
	}
	result = vkEnumeratePhysicalDevices(vk.instance, &count, physical_devices);
	if (result != VK_SUCCESS && result != VK_INCOMPLETE)
		count = 0;
	for (uint32_t i = 0; i < count; i++) {
		vkGetPhysicalDeviceProperties(physical_devices[i], &properties);
		if (properties.apiVersion < VK_API_VERSION_1_2 ||
		    !vk_has_modifiers(physical_devices[i]))
			continue;
		result = vkCreateDevice(physical_devices[i], &device_info, NULL, &vk.device);
		if (result != VK_SUCCESS) {
			drv_loge("no Vulkan device on %s (%d)\n", properties.deviceName, result);
			continue;
		}
		vk.physical_device = physical_devices[i];
		if (vk.state != VK_FOUND)
			memcpy(vk.name, properties.deviceName, sizeof(vk.name));
		clock_gettime(CLOCK_MONOTONIC, &end);
		drv_logd("linear layouts from %s, opened in %lld ms\n", properties.deviceName,
			 (long long)(end.tv_sec - start.tv_sec) * 1000 +
			     (end.tv_nsec - start.tv_nsec) / 1000000);
		return true;
	}
	drv_logi("no Vulkan device with DRM format modifiers (%u devices)\n", count);
	vkDestroyInstance(vk.instance, NULL);
	vk.instance = VK_NULL_HANDLE;
	vk.device = VK_NULL_HANDLE;
	return false;
}

static int64_t vk_idle_ms(void)
{
	struct timespec now;

	clock_gettime(CLOCK_MONOTONIC, &now);
	return (int64_t)(now.tv_sec - vk.last_use.tv_sec) * 1000 +
	       (now.tv_nsec - vk.last_use.tv_nsec) / 1000000;
}

/* Closes the device once no query used it for VK_IDLE_MS; started by the query that found none. */
static void *vk_close_idle(void *arg)
{
	(void)arg;
	pthread_mutex_lock(&vk.lock);
	for (;;) {
		int64_t left = VK_IDLE_MS - vk_idle_ms();
		struct timespec wait;

		if (!vk.users && left <= 0)
			break;
		/* A query that runs at the end of the time: its end starts the time anew. */
		if (left <= 0)
			left = VK_IDLE_MS;
		wait.tv_sec = left / 1000;
		wait.tv_nsec = (left % 1000) * 1000000;
		pthread_mutex_unlock(&vk.lock);
		nanosleep(&wait, NULL);
		pthread_mutex_lock(&vk.lock);
	}
	vkDestroyDevice(vk.device, NULL);
	vkDestroyInstance(vk.instance, NULL);
	vk.device = VK_NULL_HANDLE;
	vk.instance = VK_NULL_HANDLE;
	vk.closing = false;
	drv_logd("%s closed: no layout asked for %d ms\n", vk.name, VK_IDLE_MS);
	pthread_mutex_unlock(&vk.lock);
	return NULL;
}

/*
 * The device for a query, opened if it is closed. Returns 0, -ENODEV if the process has none, -EIO
 * if the one it had does not open again.
 */
static int vk_acquire(void)
{
	int ret = 0;

	pthread_mutex_lock(&vk.lock);
	if (vk.state != VK_NONE && !vk.device) {
		if (vk_open()) {
			vk.state = VK_FOUND;
		} else if (vk.state == VK_UNKNOWN) {
			drv_logi("no GPU: layouts by format\n");
			vk.state = VK_NONE;
		} else {
			drv_loge("%s does not open again\n", vk.name);
		}
	}
	if (vk.device)
		vk.users++;
	else
		ret = vk.state == VK_NONE ? -ENODEV : -EIO;
	pthread_mutex_unlock(&vk.lock);
	return ret;
}

static void vk_release(void)
{
	pthread_t thread;

	pthread_mutex_lock(&vk.lock);
	vk.users--;
	clock_gettime(CLOCK_MONOTONIC, &vk.last_use);
	/* Without the thread the device stays open until the next query's end. */
	if (!vk.closing && !pthread_create(&thread, NULL, vk_close_idle, NULL)) {
		pthread_detach(thread);
		vk.closing = true;
	}
	pthread_mutex_unlock(&vk.lock);
}

const char *udmabuf_vk_device_name(void)
{
	const char *name;

	pthread_mutex_lock(&vk.lock);
	name = vk.state == VK_FOUND ? vk.name : NULL;
	pthread_mutex_unlock(&vk.lock);
	return name;
}

/* The number of memory planes of the format's linear images, 0 if the device has none. */
static uint32_t vk_linear_planes(VkFormat format)
{
	VkDrmFormatModifierPropertiesListEXT list = {
		.sType = VK_STRUCTURE_TYPE_DRM_FORMAT_MODIFIER_PROPERTIES_LIST_EXT
	};
	VkFormatProperties2 properties = { .sType = VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_2,
					   .pNext = &list };
	uint32_t planes = 0;

	vkGetPhysicalDeviceFormatProperties2(vk.physical_device, format, &properties);
	if (!list.drmFormatModifierCount)
		return 0;
	list.pDrmFormatModifierProperties =
	    calloc(list.drmFormatModifierCount, sizeof(*list.pDrmFormatModifierProperties));
	if (!list.pDrmFormatModifierProperties)
		return 0;
	vkGetPhysicalDeviceFormatProperties2(vk.physical_device, format, &properties);
	for (uint32_t i = 0; i < list.drmFormatModifierCount; i++) {
		const VkDrmFormatModifierPropertiesEXT *modifier =
		    &list.pDrmFormatModifierProperties[i];

		if (modifier->drmFormatModifier == DRM_FORMAT_MOD_LINEAR)
			planes = modifier->drmFormatModifierPlaneCount;
	}
	free(list.pDrmFormatModifierProperties);
	return planes;
}

/* udmabuf_vk_layout() on the open device. */
static int vk_layout(uint32_t format, uint32_t width, uint32_t height,
		     const struct udmabuf_vk_layout *wanted, struct udmabuf_vk_layout *layout)
{
	const uint64_t linear = DRM_FORMAT_MOD_LINEAR;
	const VkPhysicalDeviceImageDrmFormatModifierInfoEXT modifier_info = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_DRM_FORMAT_MODIFIER_INFO_EXT,
		.drmFormatModifier = linear,
		.sharingMode = VK_SHARING_MODE_EXCLUSIVE,
	};
	VkPhysicalDeviceImageFormatInfo2 format_info = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_FORMAT_INFO_2,
		.pNext = &modifier_info,
		.type = VK_IMAGE_TYPE_2D,
		.tiling = VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
		.usage = VK_IMAGE_USAGE_SAMPLED_BIT,
	};
	VkImageFormatProperties2 format_properties = {
		.sType = VK_STRUCTURE_TYPE_IMAGE_FORMAT_PROPERTIES_2
	};
	const VkImageDrmFormatModifierListCreateInfoEXT chosen = {
		.sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT,
		.drmFormatModifierCount = 1,
		.pDrmFormatModifiers = &linear,
	};
	VkSubresourceLayout planes[DRV_MAX_PLANES] = { 0 };
	VkImageDrmFormatModifierExplicitCreateInfoEXT explicit = {
		.sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_EXPLICIT_CREATE_INFO_EXT,
		.drmFormatModifier = linear,
		.pPlaneLayouts = planes,
	};
	VkImageCreateInfo image_info = {
		.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
		.imageType = VK_IMAGE_TYPE_2D,
		.extent = { width, height, 1 },
		.mipLevels = 1,
		.arrayLayers = 1,
		.samples = VK_SAMPLE_COUNT_1_BIT,
		.tiling = VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
		.usage = VK_IMAGE_USAGE_SAMPLED_BIT,
		.sharingMode = VK_SHARING_MODE_EXCLUSIVE,
		.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
	};
	const struct vk_format *vk_format = NULL;
	VkMemoryRequirements requirements;
	uint32_t num_planes, vk_plane[DRV_MAX_PLANES] = { 0, 1, 2, 3 };
	VkImage image;
	VkResult result;

	for (uint32_t i = 0; i < ARRAY_SIZE(vk_formats) && !vk_format; i++) {
		if (vk_formats[i].drm_format == format)
			vk_format = &vk_formats[i];
	}
	if (!vk_format)
		return -ENOTSUP;
	if (vk_format->swap_chroma) {
		vk_plane[1] = 2;
		vk_plane[2] = 1;
	}

	num_planes = vk_linear_planes(vk_format->format);
	if (num_planes != drv_num_planes_from_format(format))
		return -ENOTSUP;
	format_info.format = vk_format->format;
	result = vkGetPhysicalDeviceImageFormatProperties2(vk.physical_device, &format_info,
							   &format_properties);
	if (result != VK_SUCCESS ||
	    width > format_properties.imageFormatProperties.maxExtent.width ||
	    height > format_properties.imageFormatProperties.maxExtent.height)
		return -ENOTSUP;

	image_info.format = vk_format->format;
	if (wanted) {
		for (uint32_t plane = 0; plane < num_planes; plane++) {
			planes[vk_plane[plane]].offset = wanted->offsets[plane];
			planes[vk_plane[plane]].rowPitch = wanted->strides[plane];
		}
		explicit.drmFormatModifierPlaneCount = num_planes;
		image_info.pNext = &explicit;
	} else {
		image_info.pNext = &chosen;
	}
	result = vkCreateImage(vk.device, &image_info, NULL, &image);
	if (result != VK_SUCCESS)
		return -EINVAL;

	memset(layout, 0, sizeof(*layout));
	for (uint32_t plane = 0; plane < num_planes; plane++) {
		const VkImageSubresource subresource = {
			.aspectMask = VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT << vk_plane[plane]
		};
		VkSubresourceLayout memory;

		vkGetImageSubresourceLayout(vk.device, image, &subresource, &memory);
		layout->strides[plane] = (uint32_t)memory.rowPitch;
		layout->offsets[plane] = (uint32_t)memory.offset;
		layout->sizes[plane] = (uint32_t)memory.size;
		layout->total_size = MAX(layout->total_size, memory.offset + memory.size);
	}
	vkGetImageMemoryRequirements(vk.device, image, &requirements);
	layout->total_size = MAX(layout->total_size, requirements.size);
	vkDestroyImage(vk.device, image, NULL);
	/* minigbm describes planes in 32 bits. */
	return layout->total_size > UINT32_MAX ? -ENOTSUP : 0;
}

int udmabuf_vk_layout(uint32_t format, uint32_t width, uint32_t height,
		      const struct udmabuf_vk_layout *wanted, struct udmabuf_vk_layout *layout)
{
	int ret = vk_acquire();

	if (ret)
		return ret;
	ret = vk_layout(format, width, height, wanted, layout);
	vk_release();
	return ret;
}

bool udmabuf_vk_lacks(uint32_t format)
{
	/* The answers: 0 not asked yet, 1 it has the format, 2 it lacks it. */
	static uint8_t answers[ARRAY_SIZE(vk_formats)];
	size_t i = 0;
	uint8_t answer;

	while (i < ARRAY_SIZE(vk_formats) && vk_formats[i].drm_format != format)
		i++;
	if (i == ARRAY_SIZE(vk_formats))
		return false;
	answer = __atomic_load_n(&answers[i], __ATOMIC_RELAXED);
	if (!answer) {
		if (vk_acquire())
			return false;
		answer = vk_linear_planes(vk_formats[i].format) ? 1 : 2;
		vk_release();
		if (answer == 2)
			drv_logi("%.4s: no linear image in %s, not for the GPU\n",
				 (const char *)&format, udmabuf_vk_device_name());
		__atomic_store_n(&answers[i], answer, __ATOMIC_RELAXED);
	}
	return answer == 2;
}

/*
 * Copyright 2026 Jimbambuli
 * Use of this source code is governed by a BSD-style license that can be
 * found in the LICENSE file.
 */

/*
 * The process's Vulkan driver for minigbm's backend of AHL, which has no DRM device: the layouts the
 * driver takes (VK_EXT_image_drm_format_modifier, a driver on the CPU: linear tiling) and memory of the
 * GPU as dma-bufs (VK_EXT_external_memory_dma_buf). The device is open only while it is used: it holds
 * the driver's resources, while a dma-buf keeps its memory without it.
 */

#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/system_properties.h>
#include <time.h>
#include <vulkan/vulkan.h>

#include "drv_helpers.h"
#include "drv_priv.h"
#include "ahl_vk.h"
#include "util.h"

struct vk_format {
	uint32_t drm_format;
	VkFormat format;
	/* The DRM format has Cr before Cb, the Vulkan format Cb before Cr. */
	bool swap_chroma;
	/* The sRGB view apps draw through, VK_FORMAT_UNDEFINED without one. */
	VkFormat srgb;
};

static const struct vk_format vk_formats[] = {
	{ DRM_FORMAT_ARGB8888, VK_FORMAT_B8G8R8A8_UNORM, false, VK_FORMAT_B8G8R8A8_SRGB },
	{ DRM_FORMAT_XRGB8888, VK_FORMAT_B8G8R8A8_UNORM, false, VK_FORMAT_B8G8R8A8_SRGB },
	{ DRM_FORMAT_ABGR8888, VK_FORMAT_R8G8B8A8_UNORM, false, VK_FORMAT_R8G8B8A8_SRGB },
	{ DRM_FORMAT_XBGR8888, VK_FORMAT_R8G8B8A8_UNORM, false, VK_FORMAT_R8G8B8A8_SRGB },
	{ DRM_FORMAT_BGR888, VK_FORMAT_R8G8B8_UNORM, false, VK_FORMAT_UNDEFINED },
	{ DRM_FORMAT_RGB565, VK_FORMAT_R5G6B5_UNORM_PACK16, false, VK_FORMAT_UNDEFINED },
	{ DRM_FORMAT_ABGR2101010, VK_FORMAT_A2B10G10R10_UNORM_PACK32, false, VK_FORMAT_UNDEFINED },
	{ DRM_FORMAT_ABGR16161616F, VK_FORMAT_R16G16B16A16_SFLOAT, false, VK_FORMAT_UNDEFINED },
	{ DRM_FORMAT_R8, VK_FORMAT_R8_UNORM, false, VK_FORMAT_UNDEFINED },
	{ DRM_FORMAT_NV12, VK_FORMAT_G8_B8R8_2PLANE_420_UNORM, false, VK_FORMAT_UNDEFINED },
	{ DRM_FORMAT_P010, VK_FORMAT_G10X6_B10X6R10X6_2PLANE_420_UNORM_3PACK16, false, VK_FORMAT_UNDEFINED },
	{ DRM_FORMAT_YVU420, VK_FORMAT_G8_B8_R8_3PLANE_420_UNORM, true, VK_FORMAT_UNDEFINED },
	{ DRM_FORMAT_YVU420_ANDROID, VK_FORMAT_G8_B8_R8_3PLANE_420_UNORM, true, VK_FORMAT_UNDEFINED },
};

/* The device closes when it was not used for this long. */
#define VK_IDLE_MS 10000

enum vk_state {
	/* Not looked for yet. */
	VK_UNKNOWN,
	/* The process has no Vulkan device of use: not looked for again. */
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
	VkPhysicalDeviceMemoryProperties memory;
	/* What the device found first is. */
	enum ahl_vk_kind kind;
	/* The queries that use the device now. */
	uint32_t users;
	/* The end of the last query. */
	struct timespec last_use;
	/* The thread that closes the idle device runs. */
	bool closing;
	/* An app's next buffer waits for the process: its device is open while an app is. */
	bool serves_apps;
	/* The name of the device found first. */
	char name[VK_MAX_PHYSICAL_DEVICE_NAME_SIZE];
} vk = { .lock = PTHREAD_MUTEX_INITIALIZER };

static bool vk_has(const VkExtensionProperties *extensions, uint32_t count, const char *name)
{
	for (uint32_t i = 0; i < count; i++) {
		if (!strcmp(extensions[i].extensionName, name))
			return true;
	}
	return false;
}

/* What the device is, by its type and extensions. */
static enum ahl_vk_kind vk_kind_of(VkPhysicalDevice physical_device, VkPhysicalDeviceType type)
{
	VkExtensionProperties *extensions;
	enum ahl_vk_kind kind = AHL_VK_NONE;
	uint32_t count = 0;

	if (vkEnumerateDeviceExtensionProperties(physical_device, NULL, &count, NULL) != VK_SUCCESS)
		return AHL_VK_NONE;
	extensions = calloc(count ? count : 1, sizeof(*extensions));
	if (!extensions)
		return AHL_VK_NONE;
	if (vkEnumerateDeviceExtensionProperties(physical_device, NULL, &count, extensions) !=
	    VK_SUCCESS)
		count = 0;
	if (vk_has(extensions, count, VK_KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME)) {
		if (type == VK_PHYSICAL_DEVICE_TYPE_CPU)
			kind = AHL_VK_SOFTWARE;
		else if (vk_has(extensions, count, VK_EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME) &&
			 vk_has(extensions, count, VK_EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME))
			kind = AHL_VK_GPU;
	}
	free(extensions);
	return kind;
}

/* Opens the first device of use. Called with the lock held. */
static bool vk_open(void)
{
	/* The first one always, the others for a GPU. */
	static const char *const extensions[] = { VK_KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME,
						  VK_EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME,
						  VK_EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME };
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
	VkDeviceCreateInfo device_info = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
					   .queueCreateInfoCount = 1,
					   .pQueueCreateInfos = &queue,
					   .ppEnabledExtensionNames = extensions };
	VkPhysicalDevice physical_devices[8];
	uint32_t count = ARRAY_SIZE(physical_devices);
	VkPhysicalDeviceProperties properties;
	struct timespec start, end;
	enum ahl_vk_kind kind;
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
		if (properties.apiVersion < VK_API_VERSION_1_2)
			continue;
		kind = vk_kind_of(physical_devices[i], properties.deviceType);
		if (kind == AHL_VK_NONE)
			continue;
		device_info.enabledExtensionCount = kind == AHL_VK_GPU ? ARRAY_SIZE(extensions) : 1;
		result = vkCreateDevice(physical_devices[i], &device_info, NULL, &vk.device);
		if (result != VK_SUCCESS) {
			drv_loge("no Vulkan device on %s (%d)\n", properties.deviceName, result);
			continue;
		}
		vk.physical_device = physical_devices[i];
		vkGetPhysicalDeviceMemoryProperties(vk.physical_device, &vk.memory);
		if (vk.state != VK_FOUND) {
			memcpy(vk.name, properties.deviceName, sizeof(vk.name));
			vk.kind = kind;
		}
		clock_gettime(CLOCK_MONOTONIC, &end);
		drv_logd("%s opened in %lld ms\n", properties.deviceName,
			 (long long)(end.tv_sec - start.tv_sec) * 1000 +
			     (end.tv_nsec - start.tv_nsec) / 1000000);
		return true;
	}
	drv_logi("no Vulkan device that shares its memory (%u devices)\n", count);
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

struct vk_apps {
	uint32_t serial;
	bool open;
};

static void vk_read_apps(void *cookie, const char *name, const char *value, uint32_t serial)
{
	struct vk_apps *apps = cookie;

	(void)name;
	apps->serial = serial;
	apps->open = !strcmp(value, "1");
}

/* Waits until an app is open, also minimized, or none is (the broker says it). Returns whether it had to. */
static bool vk_await_apps(bool open)
{
	const prop_info *info = __system_property_find("ahl.apps.open");
	struct vk_apps apps = { 0 };
	bool waited = false;

	while (info) {
		__system_property_read_callback(info, vk_read_apps, &apps);
		if (apps.open == open)
			break;
		waited = true;
		__system_property_wait(info, apps.serial, &apps.serial, NULL);
	}
	return waited;
}

/*
 * Closes the device once no query used it for VK_IDLE_MS, that of a process that serves the apps not
 * before that long after the last app; started by the query that found none.
 */
static void *vk_close_idle(void *arg)
{
	(void)arg;
	pthread_mutex_lock(&vk.lock);
	for (;;) {
		int64_t left = VK_IDLE_MS - vk_idle_ms();
		struct timespec wait;

		if (!vk.users && left <= 0) {
			bool waited = false;

			if (vk.serves_apps) {
				pthread_mutex_unlock(&vk.lock);
				waited = vk_await_apps(false);
				pthread_mutex_lock(&vk.lock);
			}
			if (waited)
				clock_gettime(CLOCK_MONOTONIC, &vk.last_use);
			if (vk.users || vk_idle_ms() < VK_IDLE_MS)
				continue;
			break;
		}
		/* A query that runs at the end of the time: its end starts the time anew. */
		if (left <= 0)
			left = VK_IDLE_MS;
		wait.tv_sec = left / 1000;
		wait.tv_nsec = (left % 1000) * 1000000;
		pthread_mutex_unlock(&vk.lock);
		nanosleep(&wait, NULL);
		pthread_mutex_lock(&vk.lock);
	}
	vk.closing = false;
	vkDestroyDevice(vk.device, NULL);
	vkDestroyInstance(vk.instance, NULL);
	vk.device = VK_NULL_HANDLE;
	vk.instance = VK_NULL_HANDLE;
	drv_logd("%s closed: not used for %d ms\n", vk.name, VK_IDLE_MS);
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
			drv_logi("no Vulkan device: layouts by format\n");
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

/* Opens the device as an app opens, long before its first buffer; vk_close_idle() keeps it. */
static void *vk_open_for_apps(void *arg)
{
	(void)arg;
	while (__system_property_find("ahl.apps.open")) {
		vk_await_apps(true);
		if (vk_acquire())
			break;
		vk_release();
		drv_logd("%s is open for an app\n", vk.name);
		vk_await_apps(false);
	}
	return NULL;
}

void ahl_vk_serves_apps(void)
{
	pthread_t thread;
	bool first;

	pthread_mutex_lock(&vk.lock);
	first = !vk.serves_apps;
	vk.serves_apps = true;
	pthread_mutex_unlock(&vk.lock);
	/* Without the thread the first query opens it. */
	if (first && !pthread_create(&thread, NULL, vk_open_for_apps, NULL))
		pthread_detach(thread);
}

const char *ahl_vk_device_name(void)
{
	const char *name;

	pthread_mutex_lock(&vk.lock);
	name = vk.state == VK_FOUND ? vk.name : NULL;
	pthread_mutex_unlock(&vk.lock);
	return name;
}

/* The format's DRM format modifiers, to be freed; NULL if the device has none. */
static VkDrmFormatModifierPropertiesEXT *vk_modifiers(VkFormat format, uint32_t *count)
{
	VkDrmFormatModifierPropertiesListEXT list = {
		.sType = VK_STRUCTURE_TYPE_DRM_FORMAT_MODIFIER_PROPERTIES_LIST_EXT
	};
	VkFormatProperties2 properties = { .sType = VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_2,
					   .pNext = &list };

	*count = 0;
	vkGetPhysicalDeviceFormatProperties2(vk.physical_device, format, &properties);
	if (!list.drmFormatModifierCount)
		return NULL;
	list.pDrmFormatModifierProperties =
	    calloc(list.drmFormatModifierCount, sizeof(*list.pDrmFormatModifierProperties));
	if (!list.pDrmFormatModifierProperties)
		return NULL;
	vkGetPhysicalDeviceFormatProperties2(vk.physical_device, format, &properties);
	*count = list.drmFormatModifierCount;
	return list.pDrmFormatModifierProperties;
}

/* The number of memory planes of the format's images with the modifier, 0 without such images. */
static uint32_t vk_planes(const struct vk_format *format, uint64_t modifier)
{
	uint32_t count, planes = 0;
	VkDrmFormatModifierPropertiesEXT *modifiers;

	if (vk.kind == AHL_VK_SOFTWARE) {
		VkFormatProperties properties;

		vkGetPhysicalDeviceFormatProperties(vk.physical_device, format->format, &properties);
		return modifier == DRM_FORMAT_MOD_LINEAR &&
				       properties.linearTilingFeatures & VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT
			   ? drv_num_planes_from_format(format->drm_format)
			   : 0;
	}
	modifiers = vk_modifiers(format->format, &count);
	for (uint32_t i = 0; i < count; i++) {
		if (modifiers[i].drmFormatModifier == modifier)
			planes = modifiers[i].drmFormatModifierPlaneCount;
	}
	free(modifiers);
	return planes;
}

static const struct vk_format *vk_find_format(uint32_t format)
{
	for (uint32_t i = 0; i < ARRAY_SIZE(vk_formats); i++) {
		if (vk_formats[i].drm_format == format)
			return &vk_formats[i];
	}
	return NULL;
}

/* An image as other processes make one of the buffer, without its layout. */
struct vk_image {
	VkFormat views[2];
	VkImageFormatListCreateInfo formats;
	VkExternalMemoryImageCreateInfo external;
	VkImageCreateInfo info;
};

/* modifier is what chooses the layout, the end of the chain. A linear image may be of a format the GPU only samples. */
static void vk_image_init(struct vk_image *image, const struct vk_format *format, bool linear,
			  uint32_t width, uint32_t height, const void *modifier)
{
	const bool views = !linear && format->srgb != VK_FORMAT_UNDEFINED;

	*image = (struct vk_image){
		.views = { format->format, format->srgb },
		.formats = { .sType = VK_STRUCTURE_TYPE_IMAGE_FORMAT_LIST_CREATE_INFO,
			     .pNext = modifier,
			     .viewFormatCount = 2,
			     .pViewFormats = image->views },
		.external = { .sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
			      .pNext = views ? &image->formats : modifier,
			      .handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT },
		.info = { .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
			  .pNext = linear ? modifier : &image->external,
			  .flags = views ? VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT : 0,
			  .imageType = VK_IMAGE_TYPE_2D,
			  .format = format->format,
			  .extent = { width, height, 1 },
			  .mipLevels = 1,
			  .arrayLayers = 1,
			  .samples = VK_SAMPLE_COUNT_1_BIT,
			  .tiling = VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
			  .usage = VK_IMAGE_USAGE_SAMPLED_BIT,
			  .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
			  .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED },
	};
	if (!linear)
		image->info.usage |= VK_IMAGE_USAGE_TRANSFER_SRC_BIT |
				     VK_IMAGE_USAGE_TRANSFER_DST_BIT |
				     VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT |
				     VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT;
}

/* Whether the device has such an image with the modifier, exportable if it says it is external. */
static bool vk_image_possible(const struct vk_image *image, uint64_t modifier)
{
	VkPhysicalDeviceImageDrmFormatModifierInfoEXT modifier_info = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_DRM_FORMAT_MODIFIER_INFO_EXT,
		.drmFormatModifier = modifier,
		.sharingMode = VK_SHARING_MODE_EXCLUSIVE,
	};
	const VkImageFormatListCreateInfo formats = { .sType = image->formats.sType,
						      .pNext = &modifier_info,
						      .viewFormatCount = 2,
						      .pViewFormats = image->views };
	const bool external = image->info.pNext == &image->external;
	const bool views = image->info.flags & VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT;
	const VkPhysicalDeviceExternalImageFormatInfo external_info = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO,
		.pNext = views ? (const void *)&formats : &modifier_info,
		.handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
	};
	const VkPhysicalDeviceImageFormatInfo2 format_info = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_FORMAT_INFO_2,
		.pNext = external ? (const void *)&external_info : &modifier_info,
		.format = image->info.format,
		.type = image->info.imageType,
		.tiling = image->info.tiling,
		.usage = image->info.usage,
		.flags = image->info.flags,
	};
	VkExternalImageFormatProperties external_properties = {
		.sType = VK_STRUCTURE_TYPE_EXTERNAL_IMAGE_FORMAT_PROPERTIES
	};
	VkImageFormatProperties2 properties = {
		.sType = VK_STRUCTURE_TYPE_IMAGE_FORMAT_PROPERTIES_2,
		.pNext = external ? &external_properties : NULL,
	};

	if (vkGetPhysicalDeviceImageFormatProperties2(vk.physical_device, &format_info,
						      &properties) != VK_SUCCESS)
		return false;
	return image->info.extent.width <= properties.imageFormatProperties.maxExtent.width &&
	       image->info.extent.height <= properties.imageFormatProperties.maxExtent.height &&
	       (!external ||
		external_properties.externalMemoryProperties.externalMemoryFeatures &
		    VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT);
}

/* The planes of an image, vk_plane[i] being the format's plane i. Returns -ENOTSUP if they are too large. */
static int vk_image_layout(VkImage image, uint32_t num_planes, const uint32_t *vk_plane,
			   struct ahl_vk_layout *layout)
{
	VkMemoryRequirements requirements;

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
	/* minigbm describes planes in 32 bits. */
	return layout->total_size > UINT32_MAX ? -ENOTSUP : 0;
}

/*
 * The layout of an image in shared memory: the driver takes no rows but its own. Where a plane begins is
 * free, they are bound one by one (Venus): they follow each other as Android has the format.
 */
static int vk_software_layout(const struct vk_format *format, uint32_t width, uint32_t height,
			      uint32_t num_planes, const uint32_t *vk_plane,
			      const struct ahl_vk_layout *wanted, struct ahl_vk_layout *layout)
{
	const VkExternalMemoryImageCreateInfo external = {
		.sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
		.handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_FD_BIT,
	};
	const VkImageCreateInfo info = { .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
					 .pNext = &external,
					 .flags = num_planes > 1 ? VK_IMAGE_CREATE_DISJOINT_BIT : 0,
					 .imageType = VK_IMAGE_TYPE_2D,
					 .format = format->format,
					 .extent = { width, height, 1 },
					 .mipLevels = 1,
					 .arrayLayers = 1,
					 .samples = VK_SAMPLE_COUNT_1_BIT,
					 .tiling = VK_IMAGE_TILING_LINEAR,
					 .usage = VK_IMAGE_USAGE_SAMPLED_BIT,
					 .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
					 .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED };
	VkImageFormatProperties possible;
	uint64_t end = 0;
	VkImage image;
	int ret = 0;

	if (vkGetPhysicalDeviceImageFormatProperties(vk.physical_device, info.format, info.imageType,
						     info.tiling, info.usage, info.flags, &possible) != VK_SUCCESS ||
	    width > possible.maxExtent.width || height > possible.maxExtent.height)
		return -ENOTSUP;
	if (vkCreateImage(vk.device, &info, NULL, &image) != VK_SUCCESS)
		return -EINVAL;
	memset(layout, 0, sizeof(*layout));
	for (uint32_t plane = 0; plane < num_planes; plane++) {
		const VkImageAspectFlagBits aspect =
		    num_planes > 1 ? VK_IMAGE_ASPECT_PLANE_0_BIT << vk_plane[plane] : VK_IMAGE_ASPECT_COLOR_BIT;
		const VkImageSubresource subresource = { .aspectMask = aspect };
		const VkImagePlaneMemoryRequirementsInfo of_plane = {
			.sType = VK_STRUCTURE_TYPE_IMAGE_PLANE_MEMORY_REQUIREMENTS_INFO,
			.planeAspect = aspect,
		};
		const VkImageMemoryRequirementsInfo2 of_image = {
			.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_REQUIREMENTS_INFO_2,
			.pNext = num_planes > 1 ? &of_plane : NULL,
			.image = image,
		};
		VkMemoryRequirements2 needs = { .sType = VK_STRUCTURE_TYPE_MEMORY_REQUIREMENTS_2 };
		VkSubresourceLayout rows;
		uint64_t alignment, offset;

		vkGetImageSubresourceLayout(vk.device, image, &subresource, &rows);
		vkGetImageMemoryRequirements2(vk.device, &of_image, &needs);
		alignment = MAX(needs.memoryRequirements.alignment, 1);
		offset = wanted ? wanted->offsets[plane] : ALIGN(end, alignment);
		if (rows.offset || offset % alignment || (wanted && wanted->strides[plane] != rows.rowPitch))
			ret = -EINVAL;
		end = offset + rows.rowPitch * drv_height_from_format(format->drm_format, height, plane);
		layout->strides[plane] = (uint32_t)rows.rowPitch;
		layout->offsets[plane] = (uint32_t)offset;
		layout->sizes[plane] = (uint32_t)(end - offset);
		layout->total_size = MAX(layout->total_size, offset + needs.memoryRequirements.size);
	}
	vkDestroyImage(vk.device, image, NULL);
	/* minigbm describes planes in 32 bits. */
	return ret ? ret : layout->total_size > UINT32_MAX ? -ENOTSUP : 0;
}

/* ahl_vk_layout() on the open device. */
static int vk_layout(uint32_t format, uint32_t width, uint32_t height, uint64_t modifier,
		     const struct ahl_vk_layout *wanted, struct ahl_vk_layout *layout)
{
	const VkImageDrmFormatModifierListCreateInfoEXT chosen = {
		.sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT,
		.drmFormatModifierCount = 1,
		.pDrmFormatModifiers = &modifier,
	};
	VkSubresourceLayout planes[DRV_MAX_PLANES] = { 0 };
	VkImageDrmFormatModifierExplicitCreateInfoEXT explicit = {
		.sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_EXPLICIT_CREATE_INFO_EXT,
		.drmFormatModifier = modifier,
		.pPlaneLayouts = planes,
	};
	const struct vk_format *vk_format = vk_find_format(format);
	uint32_t num_planes, vk_plane[DRV_MAX_PLANES] = { 0, 1, 2, 3 };
	struct vk_image image_info;
	VkImage image;
	int ret;

	if (!vk_format)
		return -ENOTSUP;
	if (vk_format->swap_chroma) {
		vk_plane[1] = 2;
		vk_plane[2] = 1;
	}

	num_planes = vk_planes(vk_format, modifier);
	if (num_planes != drv_num_planes_from_format(format))
		return -ENOTSUP;
	if (vk.kind == AHL_VK_SOFTWARE)
		return vk_software_layout(vk_format, width, height, num_planes, vk_plane, wanted, layout);
	if (wanted) {
		for (uint32_t plane = 0; plane < num_planes; plane++) {
			planes[vk_plane[plane]].offset = wanted->offsets[plane];
			planes[vk_plane[plane]].rowPitch = wanted->strides[plane];
		}
		explicit.drmFormatModifierPlaneCount = num_planes;
	}
	vk_image_init(&image_info, vk_format, modifier == DRM_FORMAT_MOD_LINEAR, width, height,
		      wanted ? (const void *)&explicit : &chosen);
	if (!vk_image_possible(&image_info, modifier))
		return -ENOTSUP;
	if (vkCreateImage(vk.device, &image_info.info, NULL, &image) != VK_SUCCESS)
		return -EINVAL;
	ret = vk_image_layout(image, num_planes, vk_plane, layout);
	vkDestroyImage(vk.device, image, NULL);
	return ret;
}

int ahl_vk_layout(uint32_t format, uint32_t width, uint32_t height, uint64_t modifier,
		  const struct ahl_vk_layout *wanted, struct ahl_vk_layout *layout)
{
	int ret = vk_acquire();

	if (ret)
		return ret;
	ret = vk_layout(format, width, height, modifier, wanted, layout);
	vk_release();
	return ret;
}

enum ahl_vk_kind ahl_vk_kind(void)
{
	enum ahl_vk_kind kind;

	pthread_mutex_lock(&vk.lock);
	if (vk.state == VK_UNKNOWN) {
		pthread_mutex_unlock(&vk.lock);
		if (vk_acquire())
			return AHL_VK_NONE;
		vk_release();
		pthread_mutex_lock(&vk.lock);
	}
	kind = vk.kind;
	pthread_mutex_unlock(&vk.lock);
	return kind;
}

/*
 * Memory for the image or buffer alone, as a dma-buf: of a type with all of the flags, or, where
 * there is none or it is used up, of another one the requirements allow with the flags needed.
 * Returns -ENOTSUP without a type to ask for, -ENOMEM if none has memory.
 */
static int vk_export(const VkMemoryDedicatedAllocateInfo *owner,
		     const VkMemoryRequirements *requirements, VkMemoryPropertyFlags flags,
		     VkMemoryPropertyFlags needed, int32_t *out_fd)
{
	const VkExportMemoryAllocateInfo export_info = {
		.sType = VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO,
		.pNext = owner,
		.handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
	};
	const PFN_vkGetMemoryFdKHR get_memory_fd =
	    (PFN_vkGetMemoryFdKHR)vkGetDeviceProcAddr(vk.device, "vkGetMemoryFdKHR");

	int ret = -ENOTSUP;

	if (!get_memory_fd)
		return -ENOTSUP;
	for (uint32_t pass = 0; pass < 2; pass++) {
		for (uint32_t type = 0; type < vk.memory.memoryTypeCount; type++) {
			const VkMemoryAllocateInfo info = {
				.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
				.pNext = &export_info,
				.allocationSize = requirements->size,
				.memoryTypeIndex = type,
			};
			const VkMemoryPropertyFlags has = vk.memory.memoryTypes[type].propertyFlags;
			const bool wanted = (has & flags) == flags;
			VkMemoryGetFdInfoKHR fd_info = {
				.sType = VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR,
				.handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
			};
			VkResult result;
			int fd = -1;

			if (!(requirements->memoryTypeBits >> type & 1) || wanted != !pass ||
			    (has & needed) != needed)
				continue;
			ret = -ENOMEM;
			if (vkAllocateMemory(vk.device, &info, NULL, &fd_info.memory) != VK_SUCCESS)
				continue;
			/* The dma-buf keeps the memory. */
			result = get_memory_fd(vk.device, &fd_info, &fd);
			vkFreeMemory(vk.device, fd_info.memory, NULL);
			if (result == VK_SUCCESS && fd >= 0) {
				*out_fd = fd;
				return 0;
			}
		}
	}
	return ret;
}

/* ahl_vk_alloc_image() on the open device. */
static int vk_alloc_image(uint32_t format, uint32_t width, uint32_t height,
			  const uint64_t *allowed, uint32_t allowed_count,
			  struct ahl_vk_layout *layout, uint64_t *modifier, int32_t *fd)
{
	const uint32_t vk_plane[DRV_MAX_PLANES] = { 0 };
	const struct vk_format *vk_format = vk_find_format(format);
	VkImageDrmFormatModifierListCreateInfoEXT list = {
		.sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT,
	};
	VkImageDrmFormatModifierPropertiesEXT chosen = {
		.sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT,
	};
	VkMemoryDedicatedAllocateInfo owner = {
		.sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO,
	};
	const PFN_vkGetImageDrmFormatModifierPropertiesEXT get_modifier =
	    (PFN_vkGetImageDrmFormatModifierPropertiesEXT)vkGetDeviceProcAddr(
		vk.device, "vkGetImageDrmFormatModifierPropertiesEXT");
	VkDrmFormatModifierPropertiesEXT *modifiers;
	VkMemoryRequirements requirements;
	struct vk_image image_info;
	uint64_t *usable;
	uint32_t count;
	int ret = -ENOTSUP;

	if (!vk_format || !get_modifier)
		return -ENOTSUP;
	vk_image_init(&image_info, vk_format, false, width, height, &list);
	modifiers = vk_modifiers(vk_format->format, &count);
	usable = calloc(count ? count : 1, sizeof(*usable));
	if (!usable) {
		free(modifiers);
		return -ENOMEM;
	}
	/* A handle names one plane of a RGB format: no modifiers with metadata in a second one. */
	for (uint32_t i = 0; i < count; i++) {
		const uint64_t candidate = modifiers[i].drmFormatModifier;

		if (modifiers[i].drmFormatModifierPlaneCount == 1 &&
		    (!allowed || candidate == DRM_FORMAT_MOD_LINEAR ||
		     drv_has_modifier(allowed, allowed_count, candidate)) &&
		    vk_image_possible(&image_info, candidate))
			usable[list.drmFormatModifierCount++] = candidate;
	}
	list.pDrmFormatModifiers = usable;
	if (list.drmFormatModifierCount &&
	    vkCreateImage(vk.device, &image_info.info, NULL, &owner.image) == VK_SUCCESS) {
		ret = vk_image_layout(owner.image, 1, vk_plane, layout);
		if (!ret && get_modifier(vk.device, owner.image, &chosen) != VK_SUCCESS)
			ret = -ENOTSUP;
		if (!ret) {
			*modifier = chosen.drmFormatModifier;
			vkGetImageMemoryRequirements(vk.device, owner.image, &requirements);
			ret = vk_export(&owner, &requirements, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT,
					0, fd);
		}
		vkDestroyImage(vk.device, owner.image, NULL);
	}
	free(usable);
	free(modifiers);
	return ret;
}

int ahl_vk_alloc_image(uint32_t format, uint32_t width, uint32_t height, const uint64_t *allowed,
		       uint32_t allowed_count, struct ahl_vk_layout *layout, uint64_t *modifier,
		       int32_t *fd)
{
	int ret = vk_acquire();

	if (ret)
		return ret;
	ret = vk_alloc_image(format, width, height, allowed, allowed_count, layout, modifier, fd);
	vk_release();
	return ret;
}

int ahl_vk_alloc_cached(uint64_t size, int32_t *fd)
{
	const VkExternalMemoryBufferCreateInfo external = {
		.sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_BUFFER_CREATE_INFO,
		.handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
	};
	const VkBufferCreateInfo info = {
		.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
		.pNext = &external,
		.size = size,
		.usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT |
			 VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
		.sharingMode = VK_SHARING_MODE_EXCLUSIVE,
	};
	VkMemoryDedicatedAllocateInfo owner = {
		.sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO,
	};
	VkMemoryRequirements requirements;
	int ret = vk_acquire();

	if (ret)
		return ret;
	if (vkCreateBuffer(vk.device, &info, NULL, &owner.buffer) == VK_SUCCESS) {
		vkGetBufferMemoryRequirements(vk.device, owner.buffer, &requirements);
		ret = vk_export(&owner, &requirements,
				VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
				    VK_MEMORY_PROPERTY_HOST_COHERENT_BIT |
				    VK_MEMORY_PROPERTY_HOST_CACHED_BIT,
				VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
				    VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
				fd);
		vkDestroyBuffer(vk.device, owner.buffer, NULL);
	} else {
		ret = -ENOTSUP;
	}
	vk_release();
	return ret;
}

bool ahl_vk_lacks(uint32_t format)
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
		answer = vk_planes(&vk_formats[i], DRM_FORMAT_MOD_LINEAR) ? 1 : 2;
		vk_release();
		if (answer == 2)
			drv_logi("%.4s: no linear image in %s, not for the GPU\n",
				 (const char *)&format, ahl_vk_device_name());
		__atomic_store_n(&answers[i], answer, __ATOMIC_RELAXED);
	}
	return answer == 2;
}

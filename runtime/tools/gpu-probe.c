/*
 * gpu-probe: what the desktop's Vulkan driver says to the images and memory AHL shares between its processes, without AHL: the questions
 * of the buffer allocator (aosp/vendor/ahl/gralloc), of ANGLE and hwui as they take such a buffer, and of the render server (Venus over vtest).
 *
 *   cc -O1 -o gpu-probe tools/gpu-probe.c -ldl && ./gpu-probe > gpu-probe.txt      (needs the headers of Vulkan, EGL and nothing else)
 *   gpu-probe [NUMBER]: the Vulkan device of that number (default 0). It writes nothing but its output and draws nothing on a screen.
 *
 * Each part runs in a process of its own: a driver that crashes in one does not hide the others. The lines "=> " are the answers that matter.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <linux/dma-buf.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define VK_NO_PROTOTYPES
#include <vulkan/vulkan.h>
#define EGL_NO_X11
#include <EGL/egl.h>
#include <EGL/eglext.h>

#define N(a) (sizeof(a) / sizeof((a)[0]))
static uint32_t W = 1920, H = 1080;
#define LINEAR 0ull
#define DMABUF VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT
#define FOURCC(a, b, c, d) ((uint32_t)(a) | (uint32_t)(b) << 8 | (uint32_t)(c) << 16 | (uint32_t)(d) << 24)

#define GLOBAL(X) X(CreateInstance) X(EnumerateInstanceVersion)
#define INSTANCE(X) X(EnumeratePhysicalDevices) X(GetPhysicalDeviceProperties2) X(GetPhysicalDeviceMemoryProperties) \
	X(EnumerateDeviceExtensionProperties) X(GetPhysicalDeviceFormatProperties2) X(GetPhysicalDeviceImageFormatProperties2) \
	X(GetPhysicalDeviceExternalBufferProperties) X(GetPhysicalDeviceExternalFenceProperties) \
	X(GetPhysicalDeviceExternalSemaphoreProperties) X(CreateDevice) X(GetDeviceProcAddr)
#define DEVICE(X) X(CreateImage) X(DestroyImage) X(GetImageMemoryRequirements) X(GetImageSubresourceLayout) X(CreateBuffer) X(DestroyBuffer) \
	X(GetBufferMemoryRequirements) X(AllocateMemory) X(FreeMemory) X(MapMemory) X(UnmapMemory) X(BindImageMemory) X(BindBufferMemory) \
	X(GetMemoryFdKHR) X(GetMemoryFdPropertiesKHR) X(GetImageDrmFormatModifierPropertiesEXT) X(GetDeviceQueue) X(CreateCommandPool) \
	X(AllocateCommandBuffers) X(BeginCommandBuffer) X(EndCommandBuffer) X(CmdPipelineBarrier) X(CmdClearColorImage) \
	X(CmdCopyImageToBuffer) X(QueueSubmit) X(QueueWaitIdle) X(ResetCommandBuffer) X(CreateRenderPass) X(CreateFramebuffer) X(CreateImageView) \
	X(CmdBeginRenderPass) X(CmdEndRenderPass)
#define DECLARE(f) static PFN_vk##f vk##f;
GLOBAL(DECLARE) INSTANCE(DECLARE) DEVICE(DECLARE)

static VkPhysicalDevice gpu;
static VkPhysicalDeviceMemoryProperties memory;

/* One user of the GPU, as another process is. */
struct user {
	VkDevice device;
	VkQueue queue;
	VkCommandBuffer commands;
};

static const char *result(VkResult r)
{
	static char other[24];

	switch (r) {
	case VK_SUCCESS: return "ok";
	case VK_ERROR_OUT_OF_HOST_MEMORY: return "OUT_OF_HOST_MEMORY";
	case VK_ERROR_OUT_OF_DEVICE_MEMORY: return "OUT_OF_DEVICE_MEMORY";
	case VK_ERROR_DEVICE_LOST: return "DEVICE_LOST";
	case VK_ERROR_FORMAT_NOT_SUPPORTED: return "FORMAT_NOT_SUPPORTED";
	case VK_ERROR_INVALID_EXTERNAL_HANDLE: return "INVALID_EXTERNAL_HANDLE";
	case VK_ERROR_INITIALIZATION_FAILED: return "INITIALIZATION_FAILED";
	case VK_ERROR_INVALID_DRM_FORMAT_MODIFIER_PLANE_LAYOUT_EXT: return "INVALID_PLANE_LAYOUT";
	case VK_ERROR_UNKNOWN: return "UNKNOWN";
	default: snprintf(other, sizeof(other), "VkResult %d", r); return other;
	}
}

static const char *flags_of(VkMemoryPropertyFlags f)
{
	static char s[96];

	snprintf(s, sizeof(s), "%s%s%s%s%s", f & 1 ? "DEVICE_LOCAL " : "", f & 2 ? "HOST_VISIBLE " : "", f & 4 ? "COHERENT " : "",
		 f & 8 ? "CACHED " : "", f & ~15u ? "other" : "");
	return s;
}

static VkInstance open_instance(uint32_t number)
{
	void *lib = dlopen("libvulkan.so.1", RTLD_NOW | RTLD_LOCAL);
	PFN_vkGetInstanceProcAddr get = lib ? (PFN_vkGetInstanceProcAddr)dlsym(lib, "vkGetInstanceProcAddr") : NULL;
	const VkApplicationInfo app = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .pApplicationName = "gpu-probe", .apiVersion = VK_API_VERSION_1_2 };
	const VkInstanceCreateInfo info = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app };
	VkPhysicalDevice all[8];
	VkInstance instance;
	uint32_t count = N(all);
	VkResult r;

	if (!get) {
		printf("=> no libvulkan.so.1: %s\n", dlerror());
		exit(1);
	}
#define LOAD(f) vk##f = (PFN_vk##f)get(NULL, "vk" #f);
	GLOBAL(LOAD)
#undef LOAD
	r = vkCreateInstance(&info, NULL, &instance);
	if (r) {
		printf("=> no Vulkan instance: %s\n", result(r));
		exit(1);
	}
#define LOAD(f) vk##f = (PFN_vk##f)get(instance, "vk" #f);
	INSTANCE(LOAD)
#undef LOAD
	r = vkEnumeratePhysicalDevices(instance, &count, all);
	if ((r && r != VK_INCOMPLETE) || number >= count) {
		printf("=> no Vulkan device %u (%s, %u devices)\n", number, result(r), count);
		exit(1);
	}
	gpu = all[number];
	vkGetPhysicalDeviceMemoryProperties(gpu, &memory);
	return instance;
}

static struct user open_user(void)
{
	static const char *const extensions[] = { VK_KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME, VK_EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME,
						  VK_EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME };
	const float priority = 1;
	const VkDeviceQueueCreateInfo queue = { .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueCount = 1, .pQueuePriorities = &priority };
	const VkDeviceCreateInfo info = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1, .pQueueCreateInfos = &queue,
					  .enabledExtensionCount = N(extensions), .ppEnabledExtensionNames = extensions };
	const VkCommandPoolCreateInfo pool_info = { .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
						    .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT };
	VkCommandBufferAllocateInfo commands = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandBufferCount = 1 };
	struct user u = { 0 };
	VkResult r = vkCreateDevice(gpu, &info, NULL, &u.device);

	if (r) {
		printf("=> no Vulkan device with dma-bufs and modifiers: %s\n", result(r));
		exit(1);
	}
#define LOAD(f) vk##f = (PFN_vk##f)vkGetDeviceProcAddr(u.device, "vk" #f);
	DEVICE(LOAD)
#undef LOAD
	vkGetDeviceQueue(u.device, 0, 0, &u.queue);
	vkCreateCommandPool(u.device, &pool_info, NULL, &commands.commandPool);
	vkAllocateCommandBuffers(u.device, &commands, &u.commands);
	return u;
}

/* ---- the card ---- */

static void first_line(const char *path)
{
	char line[200] = "";
	FILE *f = fopen(path, "r");

	if (f) {
		if (!fgets(line, sizeof(line), f))
			line[0] = 0;
		fclose(f);
	}
	line[strcspn(line, "\n")] = 0;
	printf("%s: %s\n", path, f ? line : strerror(errno));
}

static void part_card(void)
{
	static const char *const wanted[] = {
		"VK_KHR_external_memory_fd", "VK_EXT_external_memory_dma_buf", "VK_EXT_image_drm_format_modifier", "VK_EXT_queue_family_foreign",
		"VK_KHR_external_fence_fd", "VK_KHR_external_semaphore_fd", "VK_EXT_multisampled_render_to_single_sampled", "VK_EXT_external_memory_host",
		"VK_EXT_physical_device_drm", "VK_EXT_host_image_copy"
	};
	VkPhysicalDeviceDriverProperties driver = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES };
	VkPhysicalDeviceProperties2 p = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &driver };
	const VkPhysicalDeviceExternalFenceInfo fence = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_FENCE_INFO,
							  .handleType = VK_EXTERNAL_FENCE_HANDLE_TYPE_SYNC_FD_BIT };
	const VkPhysicalDeviceExternalSemaphoreInfo semaphore = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_SEMAPHORE_INFO,
								  .handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT };
	VkExternalFenceProperties of_fence = { .sType = VK_STRUCTURE_TYPE_EXTERNAL_FENCE_PROPERTIES };
	VkExternalSemaphoreProperties of_semaphore = { .sType = VK_STRUCTURE_TYPE_EXTERNAL_SEMAPHORE_PROPERTIES };
	VkExtensionProperties *extensions;
	uint32_t count = 0;

	first_line("/proc/driver/nvidia/version");
	first_line("/sys/module/nvidia_drm/parameters/modeset");
	first_line("/sys/module/nvidia/initstate");
	vkGetPhysicalDeviceProperties2(gpu, &p);
	printf("=> %s, %s %s, Vulkan %u.%u.%u\n", p.properties.deviceName, driver.driverName, driver.driverInfo,
	       VK_API_VERSION_MAJOR(p.properties.apiVersion), VK_API_VERSION_MINOR(p.properties.apiVersion), VK_API_VERSION_PATCH(p.properties.apiVersion));
	vkEnumerateDeviceExtensionProperties(gpu, NULL, &count, NULL);
	extensions = calloc(count + 1, sizeof(*extensions));
	vkEnumerateDeviceExtensionProperties(gpu, NULL, &count, extensions);
	for (uint32_t w = 0; w < N(wanted); w++) {
		bool has = false;

		for (uint32_t i = 0; i < count; i++)
			has |= !strcmp(extensions[i].extensionName, wanted[w]);
		printf("%s %s\n", has ? "has  " : "LACKS", wanted[w]);
	}
	vkGetPhysicalDeviceExternalFenceProperties(gpu, &fence, &of_fence);
	vkGetPhysicalDeviceExternalSemaphoreProperties(gpu, &semaphore, &of_semaphore);
	printf("sync_file: fence %s%s, semaphore %s%s\n", of_fence.externalFenceFeatures & 1 ? "export " : "", of_fence.externalFenceFeatures & 2 ? "import" : "",
	       of_semaphore.externalSemaphoreFeatures & 1 ? "export " : "", of_semaphore.externalSemaphoreFeatures & 2 ? "import" : "");
	for (uint32_t i = 0; i < memory.memoryTypeCount; i++)
		printf("memory type %u: heap %u (%" PRIu64 " MB) %s\n", i, memory.memoryTypes[i].heapIndex,
		       (uint64_t)memory.memoryHeaps[memory.memoryTypes[i].heapIndex].size >> 20, flags_of(memory.memoryTypes[i].propertyFlags));
}

/* ---- which images with a modifier there are ---- */

static const struct format {
	const char *name; /* as DRM and Android call it */
	VkFormat format, srgb;
} formats[] = {
	{ "ABGR8888 (RGBA_8888)", VK_FORMAT_R8G8B8A8_UNORM, VK_FORMAT_R8G8B8A8_SRGB },
	{ "ARGB8888 (BGRA_8888)", VK_FORMAT_B8G8R8A8_UNORM, VK_FORMAT_B8G8R8A8_SRGB },
	{ "ABGR16161616F (RGBA_FP16)", VK_FORMAT_R16G16B16A16_SFLOAT, 0 },
	{ "ABGR2101010 (RGBA_1010102)", VK_FORMAT_A2B10G10R10_UNORM_PACK32, 0 },
	{ "RGB565", VK_FORMAT_R5G6B5_UNORM_PACK16, 0 },
	{ "R8", VK_FORMAT_R8_UNORM, 0 },
	{ "NV12", VK_FORMAT_G8_B8R8_2PLANE_420_UNORM, 0 },
	{ "YV12", VK_FORMAT_G8_B8_R8_3PLANE_420_UNORM, 0 },
	{ "P010", VK_FORMAT_G10X6_B10X6R10X6_2PLANE_420_UNORM_3PACK16, 0 },
};

#define S VK_IMAGE_USAGE_SAMPLED_BIT
#define I VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT
#define T (VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT)
#define C VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT
static const struct use {
	const char *name;
	VkImageUsageFlags usage;
} uses[] = {
	{ "S", S },	       /* the allocator's question for a linear buffer */
	{ "ST", S | T },       /* ANGLE's texture without the input attachment */
	{ "STI", S | T | I },  /* ANGLE's texture of a buffer */
	{ "STC", S | T | C },  /* a target without the input attachment */
	{ "STIC", S | T | I | C }, /* ANGLE's and hwui's target; the allocator's question for the GPU's own memory */
};

/* The chains of a query or a creation with a modifier and, for both kinds of view, a list of formats. */
static VkResult possible(const struct format *f, uint64_t modifier, VkImageUsageFlags usage, bool views, VkExternalMemoryFeatureFlags *external)
{
	const VkFormat list[2] = { f->format, f->srgb };
	const VkPhysicalDeviceImageDrmFormatModifierInfoEXT with = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_DRM_FORMAT_MODIFIER_INFO_EXT, .drmFormatModifier = modifier };
	const VkImageFormatListCreateInfo views_of = { .sType = VK_STRUCTURE_TYPE_IMAGE_FORMAT_LIST_CREATE_INFO, .pNext = &with, .viewFormatCount = 2,
						       .pViewFormats = list };
	const VkPhysicalDeviceExternalImageFormatInfo shared = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO,
								 .pNext = views ? (const void *)&views_of : &with, .handleType = DMABUF };
	const VkPhysicalDeviceImageFormatInfo2 info = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_FORMAT_INFO_2, .pNext = &shared, .format = f->format,
							.type = VK_IMAGE_TYPE_2D, .tiling = VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT, .usage = usage,
							.flags = views ? VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT : 0 };
	VkExternalImageFormatProperties of_shared = { .sType = VK_STRUCTURE_TYPE_EXTERNAL_IMAGE_FORMAT_PROPERTIES };
	VkImageFormatProperties2 p = { .sType = VK_STRUCTURE_TYPE_IMAGE_FORMAT_PROPERTIES_2, .pNext = &of_shared };
	const VkResult r = vkGetPhysicalDeviceImageFormatProperties2(gpu, &info, &p);

	*external = r ? 0 : of_shared.externalMemoryProperties.externalMemoryFeatures;
	return r;
}

static VkDrmFormatModifierPropertiesEXT *modifiers_of(VkFormat format, uint32_t *count)
{
	VkDrmFormatModifierPropertiesListEXT list = { .sType = VK_STRUCTURE_TYPE_DRM_FORMAT_MODIFIER_PROPERTIES_LIST_EXT };
	VkFormatProperties2 p = { .sType = VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_2, .pNext = &list };

	vkGetPhysicalDeviceFormatProperties2(gpu, format, &p);
	*count = list.drmFormatModifierCount;
	list.pDrmFormatModifierProperties = calloc(*count + 1, sizeof(*list.pDrmFormatModifierProperties));
	vkGetPhysicalDeviceFormatProperties2(gpu, format, &p);
	return list.pDrmFormatModifierProperties;
}

/* "x" an exportable and importable one, "i" only importable, "e" only exportable, "-" an image that is not shared, "." none. */
static void row(const struct format *f, uint64_t modifier, char *out)
{
	for (uint32_t views = 0; views < (f->srgb ? 2 : 1); views++) {
		out += sprintf(out, views ? " | with sRGB views" : "");
		for (uint32_t u = 0; u < N(uses); u++) {
			VkExternalMemoryFeatureFlags external;
			const bool has = possible(f, modifier, uses[u].usage, views, &external) == VK_SUCCESS;
			const bool e = external & VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT, i = external & VK_EXTERNAL_MEMORY_FEATURE_IMPORTABLE_BIT;

			out += sprintf(out, " %s:%c", uses[u].name, !has ? '.' : e && i ? 'x' : i ? 'i' : e ? 'e' : '-');
		}
	}
}

static void part_images(void)
{
	printf("S sampled, T transfer, I input attachment, C color attachment; x there and shared, i only imported, e only exported, . no such image\n");
	for (uint32_t i = 0; i < N(formats); i++) {
		VkDrmFormatModifierPropertiesEXT *m;
		char line[512], last[512] = "";
		uint32_t count, same = 0, targets = 0;
		bool linear = false;

		m = modifiers_of(formats[i].format, &count);
		printf("\n%s: %u modifiers\n", formats[i].name, count);
		for (uint32_t j = 0; j < count; j++) {
			VkExternalMemoryFeatureFlags external;

			row(&formats[i], m[j].drmFormatModifier, line);
			sprintf(line + strlen(line), " (planes %u, features %x)", m[j].drmFormatModifierPlaneCount, m[j].drmFormatModifierTilingFeatures);
			linear |= m[j].drmFormatModifier == LINEAR;
			if (m[j].drmFormatModifier != LINEAR && m[j].drmFormatModifierPlaneCount == 1 &&
			    !possible(&formats[i], m[j].drmFormatModifier, S | T | I | C, formats[i].srgb != 0, &external) &&
			    external & VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT)
				targets++;
			if (!strcmp(line, last) && m[j].drmFormatModifier != LINEAR) {
				same++;
				continue;
			}
			if (same)
				printf("  (and %u more alike)\n", same);
			same = 0;
			strcpy(last, line);
			printf("  %016" PRIx64 "%s%s\n", (uint64_t)m[j].drmFormatModifier, m[j].drmFormatModifier == LINEAR ? " LINEAR" : "", line);
		}
		if (same)
			printf("  (and %u more alike)\n", same);
		free(m);
		if (i < 4) {
			VkExternalMemoryFeatureFlags e;

			printf("=> %s: layouts of the GPU's own AHL's allocator can use: %u. Linear: %s, as ANGLE's texture %s (without input attachment %s), as a target %s (without %s)\n",
			       formats[i].name, targets, linear ? "yes" : "NO", possible(&formats[i], LINEAR, S | T | I, false, &e) ? "NO" : "yes",
			       possible(&formats[i], LINEAR, S | T, false, &e) ? "NO" : "yes", possible(&formats[i], LINEAR, S | T | I | C, false, &e) ? "NO" : "yes",
			       possible(&formats[i], LINEAR, S | T | C, false, &e) ? "NO" : "yes");
		}
	}
}

/* ---- buffers from one user to another ---- */

static VkResult make_image(const struct user *u, const struct format *f, uint64_t modifier, const VkSubresourceLayout *plane, VkImageUsageFlags usage, bool views,
			   VkImage *image)
{
	const VkFormat list[2] = { f->format, f->srgb };
	const VkSubresourceLayout as = { .offset = plane ? plane->offset : 0, .rowPitch = plane ? plane->rowPitch : 0 };
	const VkImageDrmFormatModifierExplicitCreateInfoEXT explicit = { .sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_EXPLICIT_CREATE_INFO_EXT,
									 .drmFormatModifier = modifier, .drmFormatModifierPlaneCount = 1, .pPlaneLayouts = &as };
	const VkImageDrmFormatModifierListCreateInfoEXT one = { .sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT,
								.drmFormatModifierCount = 1, .pDrmFormatModifiers = &modifier };
	const void *chain = plane ? (const void *)&explicit : &one;
	const VkImageFormatListCreateInfo views_of = { .sType = VK_STRUCTURE_TYPE_IMAGE_FORMAT_LIST_CREATE_INFO, .pNext = chain, .viewFormatCount = 2,
						       .pViewFormats = list };
	const VkExternalMemoryImageCreateInfo shared = { .sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
							 .pNext = views ? (const void *)&views_of : chain, .handleTypes = DMABUF };
	const VkImageCreateInfo info = { .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, .pNext = &shared, .flags = views ? VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT : 0,
					 .imageType = VK_IMAGE_TYPE_2D, .format = f->format, .extent = { W, H, 1 }, .mipLevels = 1, .arrayLayers = 1, .samples = 1,
					 .tiling = VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT, .usage = usage };

	return vkCreateImage(u->device, &info, NULL, image);
}

static VkResult allocate(const struct user *u, VkDeviceSize size, uint32_t type, VkImage image, VkBuffer buffer, int32_t import, bool export, VkDeviceMemory *out)
{
	const VkMemoryDedicatedAllocateInfo owner = { .sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO, .image = image, .buffer = buffer };
	const void *chain = image || buffer ? &owner : NULL;
	const VkImportMemoryFdInfoKHR from = { .sType = VK_STRUCTURE_TYPE_IMPORT_MEMORY_FD_INFO_KHR, .pNext = chain, .handleType = DMABUF, .fd = import };
	const VkExportMemoryAllocateInfo to = { .sType = VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO, .pNext = chain, .handleTypes = DMABUF };
	const VkMemoryAllocateInfo info = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .pNext = import >= 0 ? (const void *)&from : export ? &to : chain,
					    .allocationSize = size, .memoryTypeIndex = type };

	return vkAllocateMemory(u->device, &info, NULL, out);
}

static int32_t fd_of(const struct user *u, VkDeviceMemory m, VkResult *r)
{
	const VkMemoryGetFdInfoKHR info = { .sType = VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR, .memory = m, .handleType = DMABUF };
	int fd = -1;

	*r = vkGetMemoryFdKHR(u->device, &info, &fd);
	return *r ? -1 : fd;
}

static void barrier(const struct user *u, VkImage image, VkImageLayout from, VkImageLayout to)
{
	const VkImageMemoryBarrier b = { .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT | VK_ACCESS_MEMORY_READ_BIT,
					 .dstAccessMask = VK_ACCESS_MEMORY_WRITE_BIT | VK_ACCESS_MEMORY_READ_BIT, .oldLayout = from, .newLayout = to,
					 .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, .image = image,
					 .subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 } };

	vkCmdPipelineBarrier(u->commands, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 0, NULL, 0, NULL, 1, &b);
}

static void begin(const struct user *u)
{
	const VkCommandBufferBeginInfo info = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };

	vkResetCommandBuffer(u->commands, 0);
	vkBeginCommandBuffer(u->commands, &info);
}

static VkResult finish(const struct user *u)
{
	const VkSubmitInfo submit = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &u->commands };
	VkResult r;

	vkEndCommandBuffer(u->commands);
	r = vkQueueSubmit(u->queue, 1, &submit, VK_NULL_HANDLE);
	return r ? r : vkQueueWaitIdle(u->queue);
}

static const VkClearColorValue color = { .float32 = { 1, 0, 1, 1 } };

/* The image filled as a target (the 3D engine) or by a transfer. */
static VkResult fill(const struct user *u, const struct format *f, VkImage image, bool target)
{
	const VkImageSubresourceRange all = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 };

	begin(u);
	barrier(u, image, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_GENERAL);
	if (target) {
		const VkAttachmentDescription a = { .format = f->format, .samples = 1, .loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR, .storeOp = VK_ATTACHMENT_STORE_OP_STORE,
						    .initialLayout = VK_IMAGE_LAYOUT_GENERAL, .finalLayout = VK_IMAGE_LAYOUT_GENERAL };
		const VkAttachmentReference ref = { 0, VK_IMAGE_LAYOUT_GENERAL };
		const VkSubpassDescription sub = { .colorAttachmentCount = 1, .pColorAttachments = &ref };
		const VkRenderPassCreateInfo pass = { .sType = VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO, .attachmentCount = 1, .pAttachments = &a, .subpassCount = 1,
						      .pSubpasses = &sub };
		const VkImageViewCreateInfo view = { .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = image, .viewType = VK_IMAGE_VIEW_TYPE_2D,
						     .format = f->format, .subresourceRange = all };
		const VkClearValue clear = { .color = color };
		VkFramebufferCreateInfo frame = { .sType = VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO, .attachmentCount = 1, .width = W, .height = H, .layers = 1 };
		VkRenderPassBeginInfo go = { .sType = VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO, .renderArea = { { 0, 0 }, { W, H } }, .clearValueCount = 1,
					     .pClearValues = &clear };
		VkImageView v;
		VkResult r = vkCreateRenderPass(u->device, &pass, NULL, &frame.renderPass);

		r = r ? r : vkCreateImageView(u->device, &view, NULL, &v);
		frame.pAttachments = &v;
		r = r ? r : vkCreateFramebuffer(u->device, &frame, NULL, &go.framebuffer);
		if (r)
			return r;
		go.renderPass = frame.renderPass;
		vkCmdBeginRenderPass(u->commands, &go, VK_SUBPASS_CONTENTS_INLINE);
		vkCmdEndRenderPass(u->commands);
	} else {
		vkCmdClearColorImage(u->commands, image, VK_IMAGE_LAYOUT_GENERAL, &color, 1, &all);
	}
	barrier(u, image, VK_IMAGE_LAYOUT_GENERAL, VK_IMAGE_LAYOUT_GENERAL);
	return finish(u);
}

/* The pixel in the middle of the image as this user's GPU reads it. */
static VkResult middle(const struct user *u, VkImage image, uint32_t *pixel)
{
	const VkBufferCreateInfo info = { .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = 4096, .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT };
	const VkBufferImageCopy copy = { .imageSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 }, .imageOffset = { W / 2, H / 2, 0 }, .imageExtent = { 1, 1, 1 } };
	VkMemoryRequirements needs;
	VkDeviceMemory m = VK_NULL_HANDLE;
	VkBuffer buffer;
	VkResult r = vkCreateBuffer(u->device, &info, NULL, &buffer);
	void *p;

	if (r)
		return r;
	vkGetBufferMemoryRequirements(u->device, buffer, &needs);
	for (uint32_t t = 0; t < memory.memoryTypeCount && !m; t++) {
		if (needs.memoryTypeBits >> t & 1 && (memory.memoryTypes[t].propertyFlags & 6) == 6)
			r = allocate(u, needs.size, t, VK_NULL_HANDLE, VK_NULL_HANDLE, -1, false, &m);
	}
	if (!m)
		return r ? r : VK_ERROR_UNKNOWN;
	vkBindBufferMemory(u->device, buffer, m, 0);
	begin(u);
	/* (what the other one left: from GENERAL, the contents stay) */
	barrier(u, image, VK_IMAGE_LAYOUT_GENERAL, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
	vkCmdCopyImageToBuffer(u->commands, image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, buffer, 1, &copy);
	r = finish(u);
	if (!r && !(r = vkMapMemory(u->device, m, 0, VK_WHOLE_SIZE, 0, &p)))
		*pixel = *(uint32_t *)p;
	vkDestroyBuffer(u->device, buffer, NULL);
	vkFreeMemory(u->device, m, NULL);
	return r;
}

/* The buffer behind FD as an image of the other user's, as ANGLE in Venus makes it; every memory type the driver names tried. */
static void take(const struct user *u, const struct format *f, uint64_t modifier, const VkSubresourceLayout *plane, VkImageUsageFlags usage, bool views, int32_t fd,
		 const char *what, bool filled)
{
	VkMemoryFdPropertiesKHR of_fd = { .sType = VK_STRUCTURE_TYPE_MEMORY_FD_PROPERTIES_KHR };
	VkMemoryRequirements needs;
	uint32_t good = 0, bad = 0;
	VkImage image;
	VkResult r = make_image(u, f, modifier, plane, usage, views, &image), q;

	if (r) {
		printf("=> %s: image NOT made: %s\n", what, result(r));
		return;
	}
	vkGetImageMemoryRequirements(u->device, image, &needs);
	q = vkGetMemoryFdPropertiesKHR(u->device, DMABUF, fd, &of_fd);
	printf("   %s: image of %" PRIu64 " bytes, dma-buf of %lld; memory types: image %x, dma-buf %x (%s)\n", what, (uint64_t)needs.size,
	       (long long)lseek(fd, 0, SEEK_END), needs.memoryTypeBits, of_fd.memoryTypeBits, result(q));
	vkDestroyImage(u->device, image, NULL);
	for (uint32_t t = 0; t < memory.memoryTypeCount; t++) {
		const int32_t copy = fcntl(fd, F_DUPFD_CLOEXEC, 0);
		VkDeviceMemory m;
		uint32_t pixel = 0;

		if (!(needs.memoryTypeBits & of_fd.memoryTypeBits & 1u << t)) {
			close(copy);
			continue;
		}
		make_image(u, f, modifier, plane, usage, views, &image);
		r = allocate(u, needs.size, t, image, VK_NULL_HANDLE, copy, false, &m);
		if (r) {
			printf("   type %u (%s): import %s\n", t, flags_of(memory.memoryTypes[t].propertyFlags), result(r));
			close(copy);
			bad |= 1u << t;
			continue;
		}
		r = vkBindImageMemory(u->device, image, m, 0);
		if (!r && filled && usage & VK_IMAGE_USAGE_TRANSFER_SRC_BIT)
			r = middle(u, image, &pixel);
		/* and as a target of this user's, whoever drew before */
		if (!r && usage & VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT)
			r = fill(u, f, image, true);
		printf("   type %u (%s): import ok, %s %s, pixel %08x\n", t, flags_of(memory.memoryTypes[t].propertyFlags), r ? "use" : "read", result(r), pixel);
		if (!r && (!filled || pixel == 0xffff00ff))
			good |= 1u << t;
		else
			bad |= 1u << t;
		vkDestroyImage(u->device, image, NULL);
		vkFreeMemory(u->device, m, NULL);
	}
	printf("=> %s: %s (types that work %x, that fail %x; Venus takes the first it may: %d)\n", what, !good ? "FAILS" : bad ? "DEPENDS ON THE MEMORY TYPE" : "works", good,
	       bad, needs.memoryTypeBits & of_fd.memoryTypeBits ? __builtin_ctz(needs.memoryTypeBits & of_fd.memoryTypeBits) : -1);
}

static int32_t shared_fd = -1;
static uint64_t shared_modifier;
static VkSubresourceLayout shared_plane;

/* The allocator's buffer in the GPU's own memory (ahl_vk_alloc_image), then as ANGLE takes it. */
static void gpu_buffer(const struct user *a, const struct user *b, const struct format *f)
{
	const VkImageSubresource sub = { VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT, 0, 0 };
	VkImageDrmFormatModifierPropertiesEXT chosen = { .sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT };
	const VkFormat list[2] = { f->format, f->srgb };
	const bool views = f->srgb != 0;
	VkDrmFormatModifierPropertiesEXT *m;
	VkMemoryRequirements needs;
	uint64_t usable[64];
	uint32_t count, n = 0;
	VkImage image;
	VkResult r;

	printf("\n%s in the GPU's memory\n", f->name);
	m = modifiers_of(f->format, &count);
	for (uint32_t i = 0; i < count && n < N(usable); i++) {
		VkExternalMemoryFeatureFlags external;

		if (m[i].drmFormatModifierPlaneCount == 1 && !possible(f, m[i].drmFormatModifier, S | T | I | C, views, &external) &&
		    external & VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT)
			usable[n++] = m[i].drmFormatModifier;
	}
	free(m);
	if (!n) {
		printf("=> %s: NO layout for a target that is shared: the allocator falls back to a linear buffer\n", f->name);
		return;
	}
	const VkImageDrmFormatModifierListCreateInfoEXT among = { .sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT,
								  .drmFormatModifierCount = n, .pDrmFormatModifiers = usable };
	const VkImageFormatListCreateInfo views_of = { .sType = VK_STRUCTURE_TYPE_IMAGE_FORMAT_LIST_CREATE_INFO, .pNext = &among, .viewFormatCount = 2, .pViewFormats = list };
	const VkExternalMemoryImageCreateInfo ext = { .sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO, .pNext = views ? (const void *)&views_of : &among,
						      .handleTypes = DMABUF };
	const VkImageCreateInfo info = { .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, .pNext = &ext, .flags = views ? VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT : 0,
					 .imageType = VK_IMAGE_TYPE_2D, .format = f->format, .extent = { W, H, 1 }, .mipLevels = 1, .arrayLayers = 1, .samples = 1,
					 .tiling = VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT, .usage = S | T | I | C };
	r = vkCreateImage(a->device, &info, NULL, &image);
	if (r) {
		printf("=> %s: image among %u layouts NOT made: %s\n", f->name, n, result(r));
		return;
	}
	vkGetImageDrmFormatModifierPropertiesEXT(a->device, image, &chosen);
	vkGetImageSubresourceLayout(a->device, image, &sub, &shared_plane);
	vkGetImageMemoryRequirements(a->device, image, &needs);
	printf("   the driver chose %016" PRIx64 " of %u, rows of %" PRIu64 " bytes, %" PRIu64 " bytes\n", (uint64_t)chosen.drmFormatModifier, n,
	       (uint64_t)shared_plane.rowPitch, (uint64_t)needs.size);
	shared_modifier = chosen.drmFormatModifier;
	shared_fd = -1;
	for (uint32_t t = 0; t < memory.memoryTypeCount && shared_fd < 0; t++) {
		VkDeviceMemory mem;

		if (!(needs.memoryTypeBits >> t & 1) || !(memory.memoryTypes[t].propertyFlags & VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT))
			continue;
		r = allocate(a, needs.size, t, image, VK_NULL_HANDLE, -1, true, &mem);
		if (!r)
			shared_fd = fd_of(a, mem, &r);
		printf("   exported from type %u: %s\n", t, result(r));
		if (shared_fd >= 0) {
			r = vkBindImageMemory(a->device, image, mem, 0);
			r = r ? r : fill(a, f, image, true);
			printf("   drawn by the first: %s\n", result(r));
		}
	}
	if (shared_fd < 0) {
		printf("=> %s: memory NOT exported as a dma-buf\n", f->name);
		return;
	}
	take(b, f, shared_modifier, &shared_plane, S | T | I | C, views, shared_fd, "ANGLE's target of it", f->format == VK_FORMAT_R8G8B8A8_UNORM);
}

/* The allocator's buffer for the CPU (ahl_vk_alloc_cached), written by the CPU, then a linear image as ANGLE takes it. */
static void cpu_buffer(const struct user *a, const struct user *b, const struct format *f)
{
	const VkExternalMemoryBufferCreateInfo ext = { .sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_BUFFER_CREATE_INFO, .handleTypes = DMABUF };
	const VkBufferCreateInfo info = { .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .pNext = &ext, .size = (VkDeviceSize)W * 4 * (H + 8),
					  .usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT | VK_BUFFER_USAGE_STORAGE_BUFFER_BIT };
	const VkSubresourceLayout plane = { .rowPitch = W * 4 };
	static const VkMemoryPropertyFlags wish[] = { 14, 6 };
	VkMemoryRequirements needs;
	VkDeviceMemory m;
	int32_t fd = -1;
	VkBuffer buffer;
	VkResult r = vkCreateBuffer(a->device, &info, NULL, &buffer);
	uint32_t *p;

	printf("\n%s for the CPU, linear\n", f->name);
	if (r) {
		printf("=> buffer for export NOT made: %s\n", result(r));
		return;
	}
	vkGetBufferMemoryRequirements(a->device, buffer, &needs);
	for (uint32_t w = 0; w < N(wish) && fd < 0; w++) {
		for (uint32_t t = 0; t < memory.memoryTypeCount && fd < 0; t++) {
			if (!(needs.memoryTypeBits >> t & 1) || (memory.memoryTypes[t].propertyFlags & wish[w]) != wish[w])
				continue;
			r = allocate(a, needs.size, t, VK_NULL_HANDLE, buffer, -1, true, &m);
			if (!r)
				fd = fd_of(a, m, &r);
			printf("   exported from type %u (%s): %s\n", t, flags_of(memory.memoryTypes[t].propertyFlags), result(r));
		}
	}
	if (fd < 0) {
		printf("=> NO memory for the CPU as a dma-buf: the allocator has no buffer\n");
		return;
	}
	p = mmap(NULL, needs.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	if (p == MAP_FAILED) {
		printf("=> the CPU's dma-buf is NOT mapped: %s\n", strerror(errno));
	} else {
		struct dma_buf_sync sync = { .flags = DMA_BUF_SYNC_START | DMA_BUF_SYNC_RW };
		const int32_t s = ioctl(fd, DMA_BUF_IOCTL_SYNC, &sync) ? errno : 0;

		for (uint32_t i = 0; i < W * H; i++)
			p[i] = 0xffff00ff;
		sync.flags = DMA_BUF_SYNC_END | DMA_BUF_SYNC_RW;
		printf("   mapped and written, sync: %s, %s\n", s ? strerror(s) : "ok", ioctl(fd, DMA_BUF_IOCTL_SYNC, &sync) ? strerror(errno) : "ok");
		munmap(p, needs.size);
	}
	take(b, f, LINEAR, &plane, S, false, fd, "linear, sampled alone", false);
	take(b, f, LINEAR, &plane, S | T, false, fd, "linear, a texture without input attachment", true);
	take(b, f, LINEAR, &plane, S | T | I, f->srgb != 0, fd, "linear, ANGLE's texture", true);
	take(b, f, LINEAR, &plane, S | T | C, false, fd, "linear, a target without input attachment", true);
	take(b, f, LINEAR, &plane, S | T | I | C, f->srgb != 0, fd, "linear, ANGLE's target", true);
	close(fd);
}

/* How long the rows of a linear image are that is only sampled, and of one that is drawn to; and whether drawing with the first does. */
static void linear_rows(const struct user *a)
{
	static const uint32_t widths[] = { 100, 120, 256, 400, 412, 500, 640 };
	const VkImageSubresource sub = { VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT, 0, 0 };
	const struct format *f = &formats[0];

	printf("\nrows of linear images\n");
	H = 300;
	for (uint32_t i = 0; i < N(widths); i++) {
		VkSubresourceLayout sampled = { 0 }, drawn = { 0 };
		VkMemoryRequirements needs;
		VkImage image;

		W = widths[i];
		if (!make_image(a, f, LINEAR, NULL, S, false, &image)) {
			vkGetImageSubresourceLayout(a->device, image, &sub, &sampled);
			vkDestroyImage(a->device, image, NULL);
		}
		if (!make_image(a, f, LINEAR, NULL, S | T | C, false, &image)) {
			vkGetImageSubresourceLayout(a->device, image, &sub, &drawn);
			vkGetImageMemoryRequirements(a->device, image, &needs);
			vkDestroyImage(a->device, image, NULL);
		}
		printf("=> %u pixels: rows of %" PRIu64 " bytes sampled, %" PRIu64 " drawn to%s\n", W, (uint64_t)sampled.rowPitch, (uint64_t)drawn.rowPitch,
		       sampled.rowPitch == drawn.rowPitch ? "" : ": NOT THE SAME");
	}
	/* A linear image the driver lays out and allocates itself, drawn to; then rows of several lengths, each on a device of its own: it may be lost. */
	W = 400;
	for (uint32_t i = 0; i < 9; i++) {
		static const uint32_t rows[] = { 0, 0, 1600, 1632, 1664, 1696, 1728, 1760, 1792 };
		const struct user u = open_user();
		VkSubresourceLayout plane = { .rowPitch = rows[i] };
		VkMemoryRequirements needs;
		VkDeviceMemory m;
		VkImage image;
		uint32_t pixel = 0;
		VkResult r = make_image(&u, f, LINEAR, rows[i] ? &plane : NULL, S | T | C, false, &image), made = VK_ERROR_UNKNOWN;

		if (!r) {
			vkGetImageMemoryRequirements(u.device, image, &needs);
			vkGetImageSubresourceLayout(u.device, image, &sub, &plane);
			for (uint32_t t = 0; t < memory.memoryTypeCount && made; t++)
				if (needs.memoryTypeBits >> t & 1)
					made = allocate(&u, needs.size, t, image, VK_NULL_HANDLE, -1, true, &m);
			r = made ? made : vkBindImageMemory(u.device, image, m, 0);
		}
		r = r ? r : fill(&u, f, image, i != 1);
		r = r ? r : middle(&u, image, &pixel);
		printf("=> 400 pixels, rows of %" PRIu64 " bytes%s, %s: %s%s\n", (uint64_t)plane.rowPitch, rows[i] ? "" : " (the driver's own layout)",
		       i == 1 ? "cleared by a transfer" : "drawn to", result(r), r || pixel == 0xffff00ff ? "" : ", but OTHER CONTENTS");
	}
	W = 1920, H = 1080;
}

static void part_buffers(void)
{
	const struct user a = open_user(), b = open_user();

	gpu_buffer(&a, &b, &formats[0]);
	gpu_buffer(&a, &b, &formats[2]);
	cpu_buffer(&a, &b, &formats[0]);
	linear_rows(&a);
}

/* ---- memory the apps map: over vtest a Venus client maps the dma-buf itself ---- */

static void part_mapped(void)
{
	const struct user u = open_user();
	const VkDeviceSize size = 1 << 20;

	for (uint32_t t = 0; t < memory.memoryTypeCount; t++) {
		const VkMemoryPropertyFlags has = memory.memoryTypes[t].propertyFlags;
		uint32_t *mine, *theirs;
		VkDeviceMemory m;
		VkResult r;
		int32_t fd;

		if (!(has & VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT))
			continue;
		r = allocate(&u, size, t, VK_NULL_HANDLE, VK_NULL_HANDLE, -1, true, &m);
		fd = r ? -1 : fd_of(&u, m, &r);
		if (fd < 0) {
			printf("=> type %u (%s): NOT exported as a dma-buf: %s\n", t, flags_of(has), result(r));
			continue;
		}
		theirs = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
		if (theirs == MAP_FAILED) {
			printf("=> type %u (%s): dma-buf of %lld bytes NOT mapped: %s\n", t, flags_of(has), (long long)lseek(fd, 0, SEEK_END), strerror(errno));
			continue;
		}
		r = vkMapMemory(u.device, m, 0, VK_WHOLE_SIZE, 0, (void **)&mine);
		for (uint32_t i = 0; !r && i < size / 4; i++)
			theirs[i] = i * 2654435761u;
		__sync_synchronize();
		bool same = !r;
		for (uint32_t i = 0; same && i < size / 4; i++)
			same = mine[i] == i * 2654435761u;
		printf("=> type %u (%s): mapped by its dma-buf %s\n", t, flags_of(has), r ? result(r) : same ? "works" : "but OTHER CONTENTS");
	}
}

/* ---- the desktop's side: what its EGL takes ---- */

static void part_desktop(void)
{
	void *egl = dlopen("libEGL.so.1", RTLD_NOW), *gbm = dlopen("libgbm.so.1", RTLD_NOW);
	if (!egl || !gbm) {
		printf("no libEGL.so.1 or libgbm.so.1\n");
		return;
	}
	PFNEGLGETPROCADDRESSPROC get = (PFNEGLGETPROCADDRESSPROC)dlsym(egl, "eglGetProcAddress");
	void *(*create)(int) = (void *(*)(int))dlsym(gbm, "gbm_create_device");
	const char *(*backend)(void *) = (const char *(*)(void *))dlsym(gbm, "gbm_device_get_backend_name");
	PFNEGLGETPLATFORMDISPLAYEXTPROC display_of = (PFNEGLGETPLATFORMDISPLAYEXTPROC)get("eglGetPlatformDisplayEXT");
	PFNEGLINITIALIZEPROC init = (PFNEGLINITIALIZEPROC)dlsym(egl, "eglInitialize");
	PFNEGLQUERYSTRINGPROC string = (PFNEGLQUERYSTRINGPROC)dlsym(egl, "eglQueryString");
	PFNEGLGETERRORPROC error = (PFNEGLGETERRORPROC)dlsym(egl, "eglGetError");
	PFNEGLQUERYDMABUFMODIFIERSEXTPROC modifiers = (PFNEGLQUERYDMABUFMODIFIERSEXTPROC)get("eglQueryDmaBufModifiersEXT");
	PFNEGLCREATEIMAGEKHRPROC image = (PFNEGLCREATEIMAGEKHRPROC)get("eglCreateImageKHR");
	struct user a, b;
	bool asked = false;

	a = open_user();
	b = open_user();
	gpu_buffer(&a, &b, &formats[0]);
	for (uint32_t n = 128; n < 136; n++) {
		const EGLint format = (EGLint)FOURCC('A', 'B', '2', '4');
		EGLuint64KHR list[64];
		EGLBoolean outside[64];
		EGLint count = 0, major, minor;
		EGLDisplay d;
		char path[40];
		void *g;
		int fd;

		snprintf(path, sizeof(path), "/dev/dri/renderD%u", n);
		fd = open(path, O_RDWR | O_CLOEXEC);
		if (fd < 0) {
			if (errno != ENOENT)
				printf("%s: %s\n", path, strerror(errno));
			continue;
		}
		g = create(fd);
		if (!g) {
			printf("=> %s: NO GBM device: no desktop draws on it with GBM\n", path);
			continue;
		}
		d = display_of ? display_of(EGL_PLATFORM_GBM_KHR, g, NULL) : EGL_NO_DISPLAY;
		if (!d || !init(d, &major, &minor)) {
			printf("=> %s: GBM %s, but NO EGL (%x)\n", path, backend(g), error());
			continue;
		}
		asked = true;
		printf("\n%s: GBM %s, EGL %s\n", path, backend(g), string(d, EGL_VENDOR));
		if (modifiers)
			modifiers(d, format, N(list), list, outside, &count);
		for (EGLint i = 0; i < count; i++)
			printf("   ABGR8888 %016" PRIx64 "%s%s\n", (uint64_t)list[i], outside[i] ? " only external textures" : "", list[i] == shared_modifier ? "  <- the buffer's" : "");
		if (shared_fd >= 0 && image) {
			const EGLint want[] = { EGL_WIDTH, W, EGL_HEIGHT, H, EGL_LINUX_DRM_FOURCC_EXT, format, EGL_DMA_BUF_PLANE0_FD_EXT, shared_fd,
						EGL_DMA_BUF_PLANE0_OFFSET_EXT, 0, EGL_DMA_BUF_PLANE0_PITCH_EXT, (EGLint)shared_plane.rowPitch,
						EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, (EGLint)shared_modifier,
						EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, (EGLint)(shared_modifier >> 32), EGL_NONE };
			const EGLImageKHR made = image(d, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, NULL, want);

			printf("=> the buffer of AHL's allocator in this EGL: %s", made ? "works\n" : "NOT taken");
			if (!made)
				printf(" (%x)\n", error());
		}
	}
	if (!asked)
		printf("=> no EGL on any render node\n");
}

static const struct part {
	const char *name;
	void (*run)(void);
} parts[] = { { "the card", part_card }, { "images by layout and use", part_images }, { "buffers from process to process", part_buffers },
	      { "memory that is mapped", part_mapped }, { "the desktop's EGL", part_desktop } };

int main(int argc, char **argv)
{
	const uint32_t number = argc > 1 && argv[1][0] >= '0' && argv[1][0] <= '9' ? (uint32_t)(argv[1][0] - '0') : 0;

	for (uint32_t i = 0; i < N(parts); i++) {
		int status = 0;
		pid_t child;

		printf("\n## %s\n", parts[i].name);
		fflush(stdout);
		child = fork();
		if (!child) {
			alarm(60);
			setvbuf(stdout, NULL, _IOLBF, 0);
			open_instance(number);
			parts[i].run();
			fflush(stdout);
			_exit(0);
		}
		waitpid(child, &status, 0);
		if (WIFSIGNALED(status))
			printf("=> this part ENDED with signal %d (%s)\n", WTERMSIG(status), strsignal(WTERMSIG(status)));
	}
	return 0;
}

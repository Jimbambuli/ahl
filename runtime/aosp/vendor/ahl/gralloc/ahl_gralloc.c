/*
 * Copyright 2026 Jimbambuli
 * Use of this source code is governed by a BSD-style license that can be
 * found in the LICENSE file.
 */

/*
 * AHL's buffers, without a DRM device: the GPU's memory as a dma-buf, or, where a driver on the CPU
 * draws, a memfd (ahl_memory). A process without a Vulkan device still imports and maps buffers that
 * another one allocated.
 */

#include <errno.h>
#include <fcntl.h>
#include <linux/dma-buf.h>
#include <linux/magic.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/system_properties.h>
#include <sys/vfs.h>
#include <unistd.h>

#include "drv_helpers.h"
#include "drv_priv.h"
#include "ahl_vk.h"
#include "util.h"

/* The layouts asked last: asking opens the Vulkan device, and window sizes come back. */
struct ahl_layout {
	uint32_t format, width, height;
	uint64_t modifier;
	struct ahl_vk_layout planes;
};

static struct {
	pthread_mutex_t lock;
	struct ahl_layout layouts[64];
	uint32_t next;
} ahl_cache = { .lock = PTHREAD_MUTEX_INITIALIZER };

/* The layouts of other processes' buffers the driver took last, with the memory it needs. */
static struct {
	pthread_mutex_t lock;
	struct ahl_layout layouts[64];
	uint32_t next;
} ahl_taken = { .lock = PTHREAD_MUTEX_INITIALIZER };

static const uint32_t render_formats[] = { DRM_FORMAT_ARGB8888,	   DRM_FORMAT_XRGB8888,
					   DRM_FORMAT_ABGR8888,	   DRM_FORMAT_XBGR8888,
					   DRM_FORMAT_RGB565,	   DRM_FORMAT_ABGR2101010,
					   DRM_FORMAT_ABGR16161616F };

static const uint32_t texture_only_formats[] = { DRM_FORMAT_R8, DRM_FORMAT_NV12, DRM_FORMAT_NV21,
						 DRM_FORMAT_YVU420, DRM_FORMAT_YVU420_ANDROID, DRM_FORMAT_P010 };

/* Where a buffer's memory is and how its rows lie. */
enum ahl_memory {
	/* The GPU's own memory, in the layout its driver likes best of those the desktop takes. */
	AHL_MEMORY_GPU,
	/* The GPU driver's memory in the CPU's cache, linear: other devices reach it too. */
	AHL_MEMORY_CPU,
	/* Without a GPU: a memfd, linear. */
	AHL_MEMORY_SHM,
};

/* The uses with which something else than the GPU's 3D engine and the desktop reaches the memory. */
#define AHL_USE_CPU                                                                                \
	(BO_USE_SW_MASK | BO_USE_LINEAR | BO_USE_CAMERA_READ | BO_USE_CAMERA_WRITE |               \
	 BO_USE_HW_VIDEO_DECODER | BO_USE_HW_VIDEO_ENCODER | BO_USE_SENSOR_DIRECT_DATA |           \
	 BO_USE_GPU_DATA_BUFFER | BO_USE_RENDERSCRIPT)

/* Android's BLOB buffers are bytes, no image. */
static bool ahl_is_blob(uint32_t format, uint32_t height)
{
	return format == DRM_FORMAT_R8 && height == 1;
}

/* What the process was started with (rust/sandbox/src/hal.rs): 1, or not there. */
static bool ahl_told(const char *name)
{
	const char *value = getenv(name);

	return value && !strcmp(value, "1");
}

/* The one place that decides on a new buffer's memory. */
static enum ahl_memory ahl_choose_memory(uint32_t format, uint32_t height, uint64_t use_flags)
{
	if (ahl_vk_kind() != AHL_VK_GPU)
		return AHL_MEMORY_SHM;
	/* Who gets a YCbCr buffer may look at its planes, whatever its uses say. */
	if (ahl_is_blob(format, height) || format == DRM_FORMAT_BGR888 ||
	    drv_num_planes_from_format(format) > 1)
		return AHL_MEMORY_CPU;
	if (use_flags & AHL_USE_CPU || !(use_flags & (BO_USE_TEXTURE | BO_USE_RENDERING | BO_USE_SCANOUT)))
		return AHL_MEMORY_CPU;
	/* The desktop draws with another GPU, which reaches neither this one's memory nor its layouts. */
	if (use_flags & BO_USE_SCANOUT && ahl_told("MINIGBM_SHOWN_ELSEWHERE"))
		return AHL_MEMORY_CPU;
	return AHL_MEMORY_GPU;
}

static int32_t ahl_bo_fd(struct bo *bo)
{
	return (int32_t)(intptr_t)bo->priv;
}

/* The size of a dma-buf or of a memfd that keeps it, -EINVAL for anything else. */
static off_t ahl_fd_size(int32_t fd)
{
	struct statfs fs;
	struct stat st;
	off_t size;
	int seals;

	if (fstatfs(fd, &fs))
		return -errno;
	if ((uint32_t)fs.f_type == DMA_BUF_MAGIC) {
		size = lseek(fd, 0, SEEK_END);
		return size < 0 ? -errno : size;
	}
	/*
	 * One cut below its size later would end whoever has it mapped, one nobody may map for writing
	 * would end the desktop's connection (wl_shm). No seal may come later.
	 */
	seals = (uint32_t)fs.f_type == TMPFS_MAGIC ? fcntl(fd, F_GET_SEALS) : -1;
	if (seals < 0 || !(seals & F_SEAL_SHRINK) || !(seals & F_SEAL_SEAL) ||
	    seals & (F_SEAL_WRITE | F_SEAL_FUTURE_WRITE) ||
	    (fcntl(fd, F_GETFL) & O_ACCMODE) != O_RDWR)
		return -EINVAL;
	return fstat(fd, &st) ? -errno : st.st_size;
}

/* The fd's inode identifies the buffer across imports, as a GEM handle does on a DRM fd. */
static int ahl_bo_set_fd(struct bo *bo, int32_t fd)
{
	struct stat st;

	if (fstat(fd, &st))
		return -errno;
	bo->handle.u32 = (uint32_t)st.st_ino;
	bo->priv = (void *)(intptr_t)fd;
	return 0;
}

static int ahl_init(struct driver *drv)
{
	drv_add_combinations(drv, render_formats, ARRAY_SIZE(render_formats), &LINEAR_METADATA,
			     BO_USE_RENDER_MASK | BO_USE_SCANOUT);

	drv_add_combinations(drv, texture_only_formats, ARRAY_SIZE(texture_only_formats),
			     &LINEAR_METADATA, BO_USE_TEXTURE_MASK);

	/* GPUs have no images of 24 bits per pixel: memory for the CPU, as in amdgpu.c. */
	drv_add_combination(drv, DRM_FORMAT_BGR888, &LINEAR_METADATA, BO_USE_SW_MASK);

	drv_modify_combination(drv, DRM_FORMAT_R8, &LINEAR_METADATA,
			       BO_USE_HW_VIDEO_ENCODER | BO_USE_HW_VIDEO_DECODER |
				   BO_USE_CAMERA_READ | BO_USE_CAMERA_WRITE |
				   BO_USE_GPU_DATA_BUFFER | BO_USE_SENSOR_DIRECT_DATA);
	drv_modify_combination(drv, DRM_FORMAT_NV12, &LINEAR_METADATA,
			       BO_USE_SCANOUT | BO_USE_HW_VIDEO_ENCODER | BO_USE_HW_VIDEO_DECODER |
				   BO_USE_CAMERA_READ | BO_USE_CAMERA_WRITE);
	drv_modify_combination(drv, DRM_FORMAT_NV21, &LINEAR_METADATA, BO_USE_HW_VIDEO_ENCODER);
	/* A Surface's consumer asks for the composer, also for a video decoder's buffers. */
	drv_modify_combination(drv, DRM_FORMAT_P010, &LINEAR_METADATA,
			       BO_USE_SCANOUT | BO_USE_HW_VIDEO_ENCODER | BO_USE_HW_VIDEO_DECODER);

	return drv_modify_linear_combinations(drv);
}

static void ahl_layout_from_bo(const struct bo *bo, struct ahl_vk_layout *planes)
{
	memcpy(planes->strides, bo->meta.strides, sizeof(planes->strides));
	memcpy(planes->offsets, bo->meta.offsets, sizeof(planes->offsets));
	memcpy(planes->sizes, bo->meta.sizes, sizeof(planes->sizes));
	planes->total_size = bo->meta.total_size;
}

static void ahl_layout_to_bo(struct bo *bo, const struct ahl_vk_layout *planes)
{
	memcpy(bo->meta.strides, planes->strides, sizeof(planes->strides));
	memcpy(bo->meta.offsets, planes->offsets, sizeof(planes->offsets));
	memcpy(bo->meta.sizes, planes->sizes, sizeof(planes->sizes));
	bo->meta.total_size = planes->total_size;
}

/*
 * A row of a format the video engine reads and writes (the VA-API helper of hal/codec2) starts at
 * a multiple of 64 bytes: Intel's takes another length without an error and garbles the picture.
 */
static uint32_t ahl_video_row(uint32_t format, uint32_t stride)
{
	switch (format) {
	case DRM_FORMAT_NV12:
	case DRM_FORMAT_P010:
	case DRM_FORMAT_ABGR8888:
	case DRM_FORMAT_XBGR8888:
		return ALIGN(stride, 64);
	default:
		return stride;
	}
}

/* The format's own layout: no GPU imports the buffer. */
static void ahl_layout_by_format(struct bo *bo, uint32_t width, uint32_t height, uint32_t format)
{
	const uint32_t stride = drv_stride_from_format(format, width, 0);

	drv_bo_from_format(bo, ahl_video_row(format, stride), 1, height, format);
}

/*
 * What a row's length is a multiple of at least. 256 bytes suit every GPU, as Mesa's window systems have it
 * (WSI_PRIME_LINEAR_STRIDE_ALIGN). A linear image that may be drawn to has them always: a driver may name shorter rows than its
 * GPU draws to (NVIDIA's names a multiple of 32 bytes, and the device is lost). The others have them with several GPUs in the
 * machine, where another one may get the buffer, also for the rows of half the length in three planes.
 */
static uint32_t ahl_row_align(uint32_t format)
{
	const uint32_t sample = drv_stride_from_format(format, 1, 0);

	if (format == DRM_FORMAT_BGR888)
		return sample;
	for (uint32_t i = 0; i < ARRAY_SIZE(render_formats); i++) {
		if (render_formats[i] == format)
			return 256;
	}
	if (!ahl_told("MINIGBM_SEVERAL_GPUS"))
		return sample;
	return drv_num_planes_from_format(format) > 2 ? 512 : 256;
}

/*
 * The planes are arranged as the format's, with the Vulkan driver's stride, raised until the
 * driver takes the layout as an explicit one, as it will get it on import. A driver on the CPU
 * takes none but its own.
 */
static int ahl_layout_by_driver(struct bo *bo, uint32_t width, uint32_t height, uint32_t format,
				    struct ahl_vk_layout *planes)
{
	/* No driver aligns a row beyond a page. */
	const uint32_t max_align = 4096;
	struct ahl_vk_layout driver;
	uint32_t chosen;
	int ret;

	ret = ahl_vk_layout(format, width, height, DRM_FORMAT_MOD_LINEAR, NULL, &driver);
	if (ret)
		return ret;
	if (ahl_vk_kind() == AHL_VK_SOFTWARE) {
		*planes = driver;
		return 0;
	}
	chosen = ahl_video_row(format, driver.strides[0]);
	for (uint32_t align = ahl_row_align(format); align <= max_align; align *= 2) {
		drv_bo_from_format(bo, DIV_ROUND_UP(chosen, align) * align, 1, height, format);
		ahl_layout_from_bo(bo, planes);
		if (!ahl_vk_layout(format, width, height, DRM_FORMAT_MOD_LINEAR, planes, &driver)) {
			planes->total_size = MAX(planes->total_size, driver.total_size);
			return 0;
		}
	}
	return -EINVAL;
}

/*
 * The planes of a new buffer: the format's own layout without a Vulkan device or a linear image
 * of the format there.
 */
static int ahl_layout(struct bo *bo, uint32_t width, uint32_t height, uint32_t format)
{
	struct ahl_layout *cached = NULL;
	struct ahl_vk_layout planes;
	int ret;

	if (ahl_is_blob(format, height)) {
		ahl_layout_by_format(bo, width, height, format);
		return 0;
	}

	pthread_mutex_lock(&ahl_cache.lock);
	for (uint32_t i = 0; i < ARRAY_SIZE(ahl_cache.layouts) && !cached; i++) {
		struct ahl_layout *layout = &ahl_cache.layouts[i];

		if (layout->format == format && layout->width == width && layout->height == height)
			cached = layout;
	}
	if (cached)
		planes = cached->planes;
	pthread_mutex_unlock(&ahl_cache.lock);

	if (!cached) {
		ret = ahl_layout_by_driver(bo, width, height, format, &planes);
		/* The device is gone: logged there. A layout by the format is not its own. */
		if (ret == -EIO)
			return ret;
		if (ret == -EINVAL) {
			drv_loge("%.4s %ux%u: %s takes no layout of the format\n",
				 (const char *)&format, width, height, ahl_vk_device_name());
			return ret;
		}
		if (ret) {
			/* Without a Vulkan device: logged once (ahl_vk.c). */
			if (ret != -ENODEV)
				drv_logi("%.4s %ux%u: no linear image in %s, layout by format\n",
					 (const char *)&format, width, height,
					 ahl_vk_device_name());
			ahl_layout_by_format(bo, width, height, format);
			ahl_layout_from_bo(bo, &planes);
		} else {
			drv_logd("%.4s %ux%u in %s: strides %u %u %u, offsets %u %u %u, size %llu\n",
				 (const char *)&format, width, height, ahl_vk_device_name(),
				 planes.strides[0], planes.strides[1], planes.strides[2],
				 planes.offsets[0], planes.offsets[1], planes.offsets[2],
				 (unsigned long long)planes.total_size);
		}

		pthread_mutex_lock(&ahl_cache.lock);
		cached = &ahl_cache.layouts[ahl_cache.next++ %
						ARRAY_SIZE(ahl_cache.layouts)];
		cached->format = format;
		cached->width = width;
		cached->height = height;
		cached->modifier = DRM_FORMAT_MOD_LINEAR;
		cached->planes = planes;
		pthread_mutex_unlock(&ahl_cache.lock);
	}

	ahl_layout_to_bo(bo, &planes);
	return 0;
}

struct ahl_modifiers {
	uint64_t values[64];
	uint32_t count;
};

static void ahl_read_modifiers(void *cookie, const char *name, const char *value, uint32_t serial)
{
	struct ahl_modifiers *modifiers = cookie;
	char *end;

	(void)name;
	(void)serial;
	while (modifiers->count < ARRAY_SIZE(modifiers->values)) {
		const uint64_t modifier = strtoull(value, &end, 16);

		if (end == value)
			break;
		modifiers->values[modifiers->count++] = modifier;
		value = end;
	}
}

/* The modifiers the desktop takes for the format (set as the world starts), none if it is not known. */
static void ahl_desktop_modifiers(uint32_t format, struct ahl_modifiers *modifiers)
{
	char name[PROP_NAME_MAX];
	const prop_info *info;

	modifiers->count = 0;
	snprintf(name, sizeof(name), "ro.vendor.ahl.modifiers.%.4s", (const char *)&format);
	info = __system_property_find(name);
	if (info)
		__system_property_read_callback(info, ahl_read_modifiers, modifiers);
}

/* An image in the GPU's memory. One the desktop never gets may have a layout it does not take. */
static int ahl_alloc_gpu(struct bo *bo, uint32_t width, uint32_t height, uint32_t format,
			 uint64_t use_flags, int32_t *fd)
{
	struct ahl_modifiers desktop;
	struct ahl_vk_layout planes;
	const bool shown = use_flags & BO_USE_SCANOUT;
	int ret;

	if (shown)
		ahl_desktop_modifiers(format, &desktop);
	ret = ahl_vk_alloc_image(format, width, height, shown ? desktop.values : NULL,
				 shown ? desktop.count : 0, &planes, &bo->meta.format_modifier, fd);
	if (ret)
		return ret;
	ahl_layout_to_bo(bo, &planes);
	drv_logd("%.4s %ux%u in the memory of %s: modifier %llx, stride %u, size %llu\n",
		 (const char *)&format, width, height, ahl_vk_device_name(),
		 (unsigned long long)bo->meta.format_modifier, planes.strides[0],
		 (unsigned long long)planes.total_size);
	return 0;
}

static int ahl_alloc_shm(struct bo *bo, int32_t *fd)
{
	const int32_t memfd = memfd_create("minigbm", MFD_ALLOW_SEALING | MFD_CLOEXEC);
	int32_t ret;

	if (memfd < 0)
		return -errno;
	/* Every process with the buffer maps it: its size stays (ahl_fd_size). */
	if (ftruncate(memfd, (off_t)bo->meta.total_size) ||
	    fcntl(memfd, F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_SEAL)) {
		ret = -errno;
		close(memfd);
		return ret;
	}
	*fd = memfd;
	return 0;
}

static int ahl_bo_create(struct bo *bo, uint32_t width, uint32_t height, uint32_t format,
			 uint64_t use_flags)
{
	enum ahl_memory memory;
	int32_t fd = -1, ret;

	ahl_vk_serves_apps();
	memory = ahl_choose_memory(format, height, use_flags);

	if (memory == AHL_MEMORY_GPU) {
		ret = ahl_alloc_gpu(bo, width, height, format, use_flags, &fd);
		if (ret == -EIO)
			return ret;
		if (ret) {
			drv_logi("%.4s %ux%u: no image in the memory of %s (%d), linear instead\n",
				 (const char *)&format, width, height, ahl_vk_device_name(), ret);
			memory = AHL_MEMORY_CPU;
		}
	}
	if (memory != AHL_MEMORY_GPU) {
		ret = ahl_layout(bo, width, height, format);
		if (ret)
			return ret;
		bo->meta.format_modifier = DRM_FORMAT_MOD_LINEAR;
		bo->meta.total_size = ALIGN(bo->meta.total_size, (uint64_t)getpagesize());
		ret = memory == AHL_MEMORY_CPU ? ahl_vk_alloc_cached(bo->meta.total_size, &fd)
					       : ahl_alloc_shm(bo, &fd);
	}
	if (ret) {
		drv_loge("%.4s %ux%u: no memory (%d)\n", (const char *)&format, width, height, ret);
		return ret;
	}

	ret = ahl_bo_set_fd(bo, fd);
	if (ret)
		close(fd);
	return ret;
}

/*
 * The handle may come from another process that made it up: only memory that keeps its size, and each
 * plane has to lie in it. How far an image with a modifier reaches only its driver knows (ahl_check_gpu).
 */
static int ahl_check_planes(const struct bo *bo, const struct drv_import_fd_data *data)
{
	const off_t size = ahl_fd_size(data->fds[0]);

	if (size < 0)
		return (int)size;

	if (data->format_modifier != DRM_FORMAT_MOD_LINEAR)
		return bo->meta.num_planes == 1 && !data->offsets[0] && data->strides[0] && size
			   ? 0
			   : -EINVAL;

	/* In 64 bits: drv_stride_from_format() below cannot overflow then. */
	if ((uint64_t)data->width * drv_bytes_per_pixel_from_format(data->format, 0) >
	    data->strides[0])
		return -EINVAL;
	/* A mapping begins with the first plane. */
	if (data->offsets[0])
		return -EINVAL;
	for (size_t plane = 0; plane < bo->meta.num_planes; plane++) {
		const uint64_t rows = drv_height_from_format(data->format, data->height, plane);
		/* By an even width: the last chroma sample of an odd one may go past a tight row. */
		const uint32_t width = plane ? data->width & ~1u : data->width;

		if (data->strides[plane] < drv_stride_from_format(data->format, width, plane) ||
		    data->offsets[plane] + data->strides[plane] * rows > (uint64_t)size)
			return -EINVAL;
	}
	return 0;
}

/*
 * Whether the process's driver takes the layout a handle names, in the memory it has: a compositor
 * that draws every app's buffers may not survive one it cannot make a texture of. Such a process is
 * started with MINIGBM_IMPORT_CHECKS_GPU=1; the others do not open a Vulkan device for an import.
 */
static int ahl_check_gpu(const struct drv_import_fd_data *data)
{
	const char *check = getenv("MINIGBM_IMPORT_CHECKS_GPU");
	struct ahl_layout wanted = { .format = data->format,
					 .width = data->width,
					 .height = data->height,
					 .modifier = data->format_modifier };
	const bool linear = data->format_modifier == DRM_FORMAT_MOD_LINEAR;
	const off_t size = ahl_fd_size(data->fds[0]);
	struct ahl_vk_layout driver;
	uint64_t needed = 0;
	enum ahl_vk_kind kind;
	int ret;

	if (!check || strcmp(check, "1"))
		return 0;
	ahl_vk_serves_apps();
	if (linear && ahl_is_blob(data->format, data->height))
		return 0;
	/* Without a dma-buf's file system it is a memfd: a GPU takes the one, the CPU's driver the other. */
	kind = ahl_vk_kind();
	if (kind != AHL_VK_NONE && (fcntl(data->fds[0], F_GET_SEALS) < 0) != (kind == AHL_VK_GPU))
		return -EINVAL;
	for (size_t plane = 0; plane < drv_num_planes_from_format(data->format); plane++) {
		wanted.planes.strides[plane] = data->strides[plane];
		wanted.planes.offsets[plane] = data->offsets[plane];
	}

	pthread_mutex_lock(&ahl_taken.lock);
	for (uint32_t i = 0; i < ARRAY_SIZE(ahl_taken.layouts) && !needed; i++) {
		const struct ahl_layout *taken = &ahl_taken.layouts[i];

		if (taken->format == wanted.format && taken->width == wanted.width &&
		    taken->height == wanted.height && taken->modifier == wanted.modifier &&
		    !memcmp(taken->planes.strides, wanted.planes.strides,
			    sizeof(wanted.planes.strides)) &&
		    !memcmp(taken->planes.offsets, wanted.planes.offsets,
			    sizeof(wanted.planes.offsets)))
			needed = taken->planes.total_size;
	}
	pthread_mutex_unlock(&ahl_taken.lock);

	if (!needed) {
		ret = ahl_vk_layout(data->format, data->width, data->height, data->format_modifier,
				    &wanted.planes, &driver);
		/* No GPU, or none of its images: no texture is made of the buffer. */
		if (ret == -ENODEV || (ret == -ENOTSUP && linear))
			return 0;
		if (ret)
			return ret;
		needed = wanted.planes.total_size = driver.total_size;
		pthread_mutex_lock(&ahl_taken.lock);
		ahl_taken.layouts[ahl_taken.next++ % ARRAY_SIZE(ahl_taken.layouts)] =
		    wanted;
		pthread_mutex_unlock(&ahl_taken.lock);
	}
	return needed > (uint64_t)size ? -EINVAL : 0;
}

static int ahl_bo_import(struct bo *bo, struct drv_import_fd_data *data)
{
	struct stat st;
	int32_t fd, ret;

	ret = ahl_check_planes(bo, data);
	if (ret) {
		drv_loge("%.4s %ux%u: not a buffer of that size\n", (const char *)&data->format,
			 data->width, data->height);
		return ret;
	}
	ret = ahl_check_gpu(data);
	if (ret) {
		drv_loge("%.4s %ux%u with rows of %u bytes: no layout of %s (modifier %llx)\n",
			 (const char *)&data->format, data->width, data->height, data->strides[0],
			 ahl_vk_device_name(), (unsigned long long)data->format_modifier);
		return ret;
	}

	/* All planes are in the same memory. */
	if (fstat(data->fds[0], &st))
		return -errno;
	for (size_t plane = 1; plane < bo->meta.num_planes; plane++) {
		struct stat plane_st;

		if (fstat(data->fds[plane], &plane_st) || plane_st.st_ino != st.st_ino)
			return -EINVAL;
	}

	fd = fcntl(data->fds[0], F_DUPFD_CLOEXEC, 0);
	if (fd < 0)
		return -errno;
	ret = ahl_bo_set_fd(bo, fd);
	if (ret) {
		close(fd);
		return ret;
	}
	bo->meta.tiling = data->tiling;
	return 0;
}

/* Every bo owns its dup of the fd; mappings outlive it. */
static int ahl_bo_release(struct bo *bo)
{
	close(ahl_bo_fd(bo));
	return 0;
}

static int ahl_bo_destroy(struct bo *bo)
{
	return 0;
}

static int ahl_bo_export(struct bo *bo, size_t plane)
{
	int32_t fd = fcntl(ahl_bo_fd(bo), F_DUPFD_CLOEXEC, 0);

	return fd < 0 ? -errno : fd;
}

static void *ahl_bo_map(struct bo *bo, struct vma *vma, uint32_t map_flags)
{
	/* The CPU has no use of rows that are not there. */
	if (bo->meta.format_modifier != DRM_FORMAT_MOD_LINEAR)
		return MAP_FAILED;
	vma->length = bo->meta.total_size;
	return mmap(NULL, vma->length, drv_get_prot(map_flags), MAP_SHARED, ahl_bo_fd(bo), 0);
}

static int ahl_bo_sync(struct bo *bo, struct mapping *mapping, uint64_t flags)
{
	struct dma_buf_sync sync = { .flags = flags };

	if (mapping->vma->map_flags & BO_MAP_READ)
		sync.flags |= DMA_BUF_SYNC_READ;
	if (mapping->vma->map_flags & BO_MAP_WRITE)
		sync.flags |= DMA_BUF_SYNC_WRITE;
	/* A memfd is the CPU's alone and knows no such call. */
	return ioctl(ahl_bo_fd(bo), DMA_BUF_IOCTL_SYNC, &sync) && errno != ENOTTY ? -errno : 0;
}

static int ahl_bo_invalidate(struct bo *bo, struct mapping *mapping)
{
	return ahl_bo_sync(bo, mapping, DMA_BUF_SYNC_START);
}

static int ahl_bo_flush(struct bo *bo, struct mapping *mapping)
{
	return ahl_bo_sync(bo, mapping, DMA_BUF_SYNC_END);
}

/* A format the GPU has no image of is refused for it: who draws the buffer could not import it. */
static void ahl_resolve_format_and_use_flags(struct driver *drv, uint32_t format,
						 uint64_t use_flags, uint32_t *out_format,
						 uint64_t *out_use_flags)
{
	drv_resolve_format_and_use_flags_helper(drv, format, use_flags, out_format, out_use_flags);
	if ((*out_use_flags & (BO_USE_TEXTURE | BO_USE_RENDERING)) && ahl_vk_lacks(*out_format))
		*out_format = DRM_FORMAT_NONE;
}

const struct backend backend_ahl = {
	.name = "ahl",
	.init = ahl_init,
	.bo_create = ahl_bo_create,
	.bo_release = ahl_bo_release,
	.bo_destroy = ahl_bo_destroy,
	.bo_import = ahl_bo_import,
	.bo_export = ahl_bo_export,
	.bo_map = ahl_bo_map,
	.bo_unmap = drv_bo_munmap,
	.bo_invalidate = ahl_bo_invalidate,
	.bo_flush = ahl_bo_flush,
	.resolve_format_and_use_flags = ahl_resolve_format_and_use_flags,
};

struct driver *drv_create_ahl(void)
{
	return drv_create(-1, &backend_ahl);
}

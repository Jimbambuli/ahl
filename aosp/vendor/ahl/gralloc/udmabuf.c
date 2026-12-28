/*
 * Copyright 2026 Jimbambuli
 * Use of this source code is governed by a BSD-style license that can be
 * found in the LICENSE file.
 */

/*
 * Linear buffers in a memfd exported as a dma-buf through /dev/udmabuf. Without the udmabuf device
 * the driver still imports and maps buffers that another process allocated.
 */

#include <errno.h>
#include <fcntl.h>
#include <linux/dma-buf.h>
#include <linux/magic.h>
#include <linux/udmabuf.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/vfs.h>
#include <unistd.h>

#include "drv_helpers.h"
#include "drv_priv.h"
#include "udmabuf_vk.h"
#include "util.h"

#define UDMABUF_PATH "/dev/udmabuf"

/* The layouts asked last: asking opens the Vulkan device, and window sizes come back. */
struct udmabuf_layout {
	uint32_t format, width, height;
	struct udmabuf_vk_layout planes;
};

static struct {
	pthread_mutex_t lock;
	struct udmabuf_layout layouts[64];
	uint32_t next;
} udmabuf_cache = { .lock = PTHREAD_MUTEX_INITIALIZER };

/* The layouts of other processes' buffers the driver took last, with the memory it needs. */
static struct {
	pthread_mutex_t lock;
	struct udmabuf_layout layouts[64];
	uint32_t next;
} udmabuf_taken = { .lock = PTHREAD_MUTEX_INITIALIZER };

static const uint32_t render_formats[] = { DRM_FORMAT_ARGB8888,	   DRM_FORMAT_XRGB8888,
					   DRM_FORMAT_ABGR8888,	   DRM_FORMAT_XBGR8888,
					   DRM_FORMAT_RGB565,	   DRM_FORMAT_ABGR2101010,
					   DRM_FORMAT_ABGR16161616F };

static const uint32_t texture_only_formats[] = { DRM_FORMAT_R8, DRM_FORMAT_NV12, DRM_FORMAT_NV21,
						 DRM_FORMAT_YVU420, DRM_FORMAT_YVU420_ANDROID, DRM_FORMAT_P010 };

static int32_t udmabuf_bo_fd(struct bo *bo)
{
	return (int32_t)(intptr_t)bo->priv;
}

/* The dma-buf's inode identifies the buffer across imports, as a GEM handle does on a DRM fd. */
static int udmabuf_bo_set_fd(struct bo *bo, int32_t fd)
{
	struct stat st;

	if (fstat(fd, &st))
		return -errno;
	bo->handle.u32 = (uint32_t)st.st_ino;
	bo->priv = (void *)(intptr_t)fd;
	return 0;
}

static int udmabuf_init(struct driver *drv)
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

static void udmabuf_layout_from_bo(const struct bo *bo, struct udmabuf_vk_layout *planes)
{
	memcpy(planes->strides, bo->meta.strides, sizeof(planes->strides));
	memcpy(planes->offsets, bo->meta.offsets, sizeof(planes->offsets));
	memcpy(planes->sizes, bo->meta.sizes, sizeof(planes->sizes));
	planes->total_size = bo->meta.total_size;
}

/* The format's own layout: no GPU imports the buffer. */
static void udmabuf_layout_by_format(struct bo *bo, uint32_t width, uint32_t height, uint32_t format)
{
	drv_bo_from_format(bo, drv_stride_from_format(format, width, 0), 1, height, format);
}

/*
 * The planes are arranged as the format's, with the Vulkan driver's stride, raised until the
 * driver takes the layout as an explicit one, as it will get it on import.
 */
static int udmabuf_layout_by_driver(struct bo *bo, uint32_t width, uint32_t height, uint32_t format,
				    struct udmabuf_vk_layout *planes)
{
	/* No driver aligns a row beyond a page. */
	const uint32_t max_align = 4096;
	struct udmabuf_vk_layout driver;
	uint32_t chosen;
	int ret;

	ret = udmabuf_vk_layout(format, width, height, NULL, &driver);
	if (ret)
		return ret;
	chosen = driver.strides[0];
	for (uint32_t align = drv_stride_from_format(format, 1, 0); align <= max_align; align *= 2) {
		drv_bo_from_format(bo, DIV_ROUND_UP(chosen, align) * align, 1, height, format);
		udmabuf_layout_from_bo(bo, planes);
		if (!udmabuf_vk_layout(format, width, height, planes, &driver)) {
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
static int udmabuf_layout(struct bo *bo, uint32_t width, uint32_t height, uint32_t format)
{
	struct udmabuf_layout *cached = NULL;
	struct udmabuf_vk_layout planes;
	int ret;

	/* Android's BLOB buffers are bytes, no image. */
	if (format == DRM_FORMAT_R8 && height == 1) {
		udmabuf_layout_by_format(bo, width, height, format);
		return 0;
	}

	pthread_mutex_lock(&udmabuf_cache.lock);
	for (uint32_t i = 0; i < ARRAY_SIZE(udmabuf_cache.layouts) && !cached; i++) {
		struct udmabuf_layout *layout = &udmabuf_cache.layouts[i];

		if (layout->format == format && layout->width == width && layout->height == height)
			cached = layout;
	}
	if (cached)
		planes = cached->planes;
	pthread_mutex_unlock(&udmabuf_cache.lock);

	if (!cached) {
		ret = udmabuf_layout_by_driver(bo, width, height, format, &planes);
		/* The device is gone: logged there. A layout by the format is not its own. */
		if (ret == -EIO)
			return ret;
		if (ret == -EINVAL) {
			drv_loge("%.4s %ux%u: %s takes no layout of the format\n",
				 (const char *)&format, width, height, udmabuf_vk_device_name());
			return ret;
		}
		if (ret) {
			/* Without a Vulkan device: logged once (udmabuf_vk.c). */
			if (ret != -ENODEV)
				drv_logi("%.4s %ux%u: no linear image in %s, layout by format\n",
					 (const char *)&format, width, height,
					 udmabuf_vk_device_name());
			udmabuf_layout_by_format(bo, width, height, format);
			udmabuf_layout_from_bo(bo, &planes);
		} else {
			drv_logd("%.4s %ux%u in %s: strides %u %u %u, offsets %u %u %u, size %llu\n",
				 (const char *)&format, width, height, udmabuf_vk_device_name(),
				 planes.strides[0], planes.strides[1], planes.strides[2],
				 planes.offsets[0], planes.offsets[1], planes.offsets[2],
				 (unsigned long long)planes.total_size);
		}

		pthread_mutex_lock(&udmabuf_cache.lock);
		cached = &udmabuf_cache.layouts[udmabuf_cache.next++ %
						ARRAY_SIZE(udmabuf_cache.layouts)];
		cached->format = format;
		cached->width = width;
		cached->height = height;
		cached->planes = planes;
		pthread_mutex_unlock(&udmabuf_cache.lock);
	}

	memcpy(bo->meta.strides, planes.strides, sizeof(planes.strides));
	memcpy(bo->meta.offsets, planes.offsets, sizeof(planes.offsets));
	memcpy(bo->meta.sizes, planes.sizes, sizeof(planes.sizes));
	bo->meta.total_size = planes.total_size;
	return 0;
}

static int udmabuf_bo_create(struct bo *bo, uint32_t width, uint32_t height, uint32_t format,
			     uint64_t use_flags)
{
	struct udmabuf_create create = { 0 };
	int32_t memfd, fd, ret;

	if (bo->drv->fd < 0)
		return -ENODEV;

	ret = udmabuf_layout(bo, width, height, format);
	if (ret)
		return ret;
	bo->meta.format_modifier = DRM_FORMAT_MOD_LINEAR;
	bo->meta.total_size = ALIGN(bo->meta.total_size, (uint64_t)getpagesize());

	/* udmabuf needs the memfd sealed against shrinking; the dma-buf keeps the pages alive. */
	memfd = memfd_create("minigbm", MFD_ALLOW_SEALING | MFD_CLOEXEC);
	if (memfd < 0)
		return -errno;
	if (ftruncate(memfd, (off_t)bo->meta.total_size) ||
	    fcntl(memfd, F_ADD_SEALS, F_SEAL_SHRINK)) {
		ret = -errno;
		close(memfd);
		return ret;
	}

	create.memfd = (uint32_t)memfd;
	create.flags = UDMABUF_FLAGS_CLOEXEC;
	create.size = bo->meta.total_size;
	fd = ioctl(bo->drv->fd, UDMABUF_CREATE, &create);
	ret = fd < 0 ? -errno : 0;
	close(memfd);
	if (ret) {
		drv_loge("UDMABUF_CREATE failed: %d\n", ret);
		return ret;
	}

	ret = udmabuf_bo_set_fd(bo, fd);
	if (ret)
		close(fd);
	return ret;
}

static int udmabuf_bo_create_with_modifiers(struct bo *bo, uint32_t width, uint32_t height,
					    uint32_t format, const uint64_t *modifiers,
					    uint32_t count)
{
	if (!drv_has_modifier(modifiers, count, DRM_FORMAT_MOD_LINEAR))
		return -EINVAL;
	return udmabuf_bo_create(bo, width, height, format, 0);
}

/*
 * The handle may come from another process that made it up: only a dma-buf keeps its size, and each
 * plane has to lie in it.
 */
static int udmabuf_check_planes(const struct bo *bo, const struct drv_import_fd_data *data)
{
	struct statfs fs;
	off_t size;

	if (fstatfs(data->fds[0], &fs))
		return -errno;
	if ((uint32_t)fs.f_type != DMA_BUF_MAGIC)
		return -EINVAL;
	size = lseek(data->fds[0], 0, SEEK_END);
	if (size < 0)
		return -errno;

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
static int udmabuf_check_gpu(const struct drv_import_fd_data *data)
{
	const char *check = getenv("MINIGBM_IMPORT_CHECKS_GPU");
	struct udmabuf_layout wanted = { .format = data->format,
					 .width = data->width,
					 .height = data->height };
	struct udmabuf_vk_layout driver;
	uint64_t needed = 0;
	off_t size;
	int ret;

	if (!check || strcmp(check, "1"))
		return 0;
	/* Android's BLOB buffers are bytes, no image. */
	if (data->format == DRM_FORMAT_R8 && data->height == 1)
		return 0;
	size = lseek(data->fds[0], 0, SEEK_END);
	if (size < 0)
		return -errno;
	for (size_t plane = 0; plane < drv_num_planes_from_format(data->format); plane++) {
		wanted.planes.strides[plane] = data->strides[plane];
		wanted.planes.offsets[plane] = data->offsets[plane];
	}

	pthread_mutex_lock(&udmabuf_taken.lock);
	for (uint32_t i = 0; i < ARRAY_SIZE(udmabuf_taken.layouts) && !needed; i++) {
		const struct udmabuf_layout *taken = &udmabuf_taken.layouts[i];

		if (taken->format == wanted.format && taken->width == wanted.width &&
		    taken->height == wanted.height &&
		    !memcmp(taken->planes.strides, wanted.planes.strides,
			    sizeof(wanted.planes.strides)) &&
		    !memcmp(taken->planes.offsets, wanted.planes.offsets,
			    sizeof(wanted.planes.offsets)))
			needed = taken->planes.total_size;
	}
	pthread_mutex_unlock(&udmabuf_taken.lock);

	if (!needed) {
		ret = udmabuf_vk_layout(data->format, data->width, data->height, &wanted.planes,
					&driver);
		/* No GPU, or none of its images: no texture is made of the buffer. */
		if (ret == -ENODEV || ret == -ENOTSUP)
			return 0;
		if (ret)
			return ret;
		needed = wanted.planes.total_size = driver.total_size;
		pthread_mutex_lock(&udmabuf_taken.lock);
		udmabuf_taken.layouts[udmabuf_taken.next++ % ARRAY_SIZE(udmabuf_taken.layouts)] =
		    wanted;
		pthread_mutex_unlock(&udmabuf_taken.lock);
	}
	return needed > (uint64_t)size ? -EINVAL : 0;
}

static int udmabuf_bo_import(struct bo *bo, struct drv_import_fd_data *data)
{
	struct stat st;
	int32_t fd, ret;

	ret = udmabuf_check_planes(bo, data);
	if (ret) {
		drv_loge("%.4s %ux%u: not a buffer of that size\n", (const char *)&data->format,
			 data->width, data->height);
		return ret;
	}
	ret = udmabuf_check_gpu(data);
	if (ret) {
		drv_loge("%.4s %ux%u with rows of %u bytes: no layout of %s\n",
			 (const char *)&data->format, data->width, data->height, data->strides[0],
			 udmabuf_vk_device_name());
		return ret;
	}

	/* All planes are in one dma-buf. */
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
	ret = udmabuf_bo_set_fd(bo, fd);
	if (ret) {
		close(fd);
		return ret;
	}
	bo->meta.tiling = data->tiling;
	return 0;
}

/* Every bo owns its dup of the dma-buf fd; mappings outlive it. */
static int udmabuf_bo_release(struct bo *bo)
{
	close(udmabuf_bo_fd(bo));
	return 0;
}

static int udmabuf_bo_destroy(struct bo *bo)
{
	return 0;
}

static int udmabuf_bo_export(struct bo *bo, size_t plane)
{
	int32_t fd = fcntl(udmabuf_bo_fd(bo), F_DUPFD_CLOEXEC, 0);

	return fd < 0 ? -errno : fd;
}

static void *udmabuf_bo_map(struct bo *bo, struct vma *vma, uint32_t map_flags)
{
	vma->length = bo->meta.total_size;
	return mmap(NULL, vma->length, drv_get_prot(map_flags), MAP_SHARED, udmabuf_bo_fd(bo), 0);
}

static int udmabuf_bo_sync(struct bo *bo, struct mapping *mapping, uint64_t flags)
{
	struct dma_buf_sync sync = { .flags = flags };

	if (mapping->vma->map_flags & BO_MAP_READ)
		sync.flags |= DMA_BUF_SYNC_READ;
	if (mapping->vma->map_flags & BO_MAP_WRITE)
		sync.flags |= DMA_BUF_SYNC_WRITE;
	return ioctl(udmabuf_bo_fd(bo), DMA_BUF_IOCTL_SYNC, &sync) ? -errno : 0;
}

static int udmabuf_bo_invalidate(struct bo *bo, struct mapping *mapping)
{
	return udmabuf_bo_sync(bo, mapping, DMA_BUF_SYNC_START);
}

static int udmabuf_bo_flush(struct bo *bo, struct mapping *mapping)
{
	return udmabuf_bo_sync(bo, mapping, DMA_BUF_SYNC_END);
}

/* A format the GPU has no image of is refused for it: who draws the buffer could not import it. */
static void udmabuf_resolve_format_and_use_flags(struct driver *drv, uint32_t format,
						 uint64_t use_flags, uint32_t *out_format,
						 uint64_t *out_use_flags)
{
	drv_resolve_format_and_use_flags_helper(drv, format, use_flags, out_format, out_use_flags);
	if ((*out_use_flags & (BO_USE_TEXTURE | BO_USE_RENDERING)) && udmabuf_vk_lacks(*out_format))
		*out_format = DRM_FORMAT_NONE;
}

const struct backend backend_udmabuf = {
	.name = "udmabuf",
	.init = udmabuf_init,
	.bo_create = udmabuf_bo_create,
	.bo_create_with_modifiers = udmabuf_bo_create_with_modifiers,
	.bo_release = udmabuf_bo_release,
	.bo_destroy = udmabuf_bo_destroy,
	.bo_import = udmabuf_bo_import,
	.bo_export = udmabuf_bo_export,
	.bo_map = udmabuf_bo_map,
	.bo_unmap = drv_bo_munmap,
	.bo_invalidate = udmabuf_bo_invalidate,
	.bo_flush = udmabuf_bo_flush,
	.resolve_format_and_use_flags = udmabuf_resolve_format_and_use_flags,
};

struct driver *drv_create_udmabuf(void)
{
	int32_t fd = open(UDMABUF_PATH, O_RDWR | O_CLOEXEC);
	struct driver *drv = drv_create(fd, &backend_udmabuf);

	if (!drv && fd >= 0)
		close(fd);
	return drv;
}

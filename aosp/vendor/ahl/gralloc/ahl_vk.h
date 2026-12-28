/*
 * Copyright 2026 Jimbambuli
 * Use of this source code is governed by a BSD-style license that can be
 * found in the LICENSE file.
 */

#ifndef AHL_VK_H
#define AHL_VK_H

#include <stdbool.h>
#include <stdint.h>

#include "drv.h"

/* The planes of an image, in the DRM format's plane order. */
struct ahl_vk_layout {
	uint32_t strides[DRV_MAX_PLANES];
	uint32_t offsets[DRV_MAX_PLANES];
	uint32_t sizes[DRV_MAX_PLANES];
	/* The memory the driver needs for the image, at least the end of the last plane. */
	uint64_t total_size;
};

/*
 * The layout of an image of this format, size and modifier in the process's Vulkan driver: the one
 * it chooses, or wanted if it takes it. Returns 0, -ENODEV without a suitable device, -ENOTSUP
 * without such an image, -EINVAL if it refuses the image, -EIO if the device does not open again.
 */
int ahl_vk_layout(uint32_t format, uint32_t width, uint32_t height, uint64_t modifier,
		  const struct ahl_vk_layout *wanted, struct ahl_vk_layout *layout);

/* Whether the process's Vulkan device is a GPU that gives its memory as dma-bufs. */
bool ahl_vk_is_gpu(void);

/*
 * The dma-buf of an image of one plane in the GPU's own memory (in another memory the GPU reaches
 * when that is full). The driver chooses among its modifiers that are in allowed (NULL: any of
 * them) and the linear one. Returns as ahl_vk_layout(), -ENOMEM without memory.
 */
int ahl_vk_alloc_image(uint32_t format, uint32_t width, uint32_t height, const uint64_t *allowed,
		       uint32_t allowed_count, struct ahl_vk_layout *layout, uint64_t *modifier,
		       int32_t *fd);

/*
 * The dma-buf of memory the CPU reads and writes through its cache and the GPU reaches. Returns as
 * ahl_vk_alloc_image(), -ENOTSUP also where that needs cache maintenance the dma-buf does not do.
 */
int ahl_vk_alloc_cached(uint64_t size, int32_t *fd);

/* Whether the process's Vulkan device has no linear image of the format; false without a device. */
bool ahl_vk_lacks(uint32_t format);

/* The name of the Vulkan device a layout was asked from, NULL without one. */
const char *ahl_vk_device_name(void);

#endif

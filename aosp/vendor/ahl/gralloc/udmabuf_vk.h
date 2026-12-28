/*
 * Copyright 2026 Jimbambuli
 * Use of this source code is governed by a BSD-style license that can be
 * found in the LICENSE file.
 */

#ifndef UDMABUF_VK_H
#define UDMABUF_VK_H

#include <stdbool.h>
#include <stdint.h>

#include "drv.h"

/* The planes of a linear image, in the DRM format's plane order. */
struct udmabuf_vk_layout {
	uint32_t strides[DRV_MAX_PLANES];
	uint32_t offsets[DRV_MAX_PLANES];
	uint32_t sizes[DRV_MAX_PLANES];
	/* The memory the driver needs for the image, at least the end of the last plane. */
	uint64_t total_size;
};

/*
 * The layout of a linear image of this format and size in the process's Vulkan driver: the one it
 * chooses, or wanted if it takes it. Returns 0, -ENODEV without a suitable device, -ENOTSUP
 * without such an image, -EINVAL if it refuses the image, -EIO if the device does not open again.
 */
int udmabuf_vk_layout(uint32_t format, uint32_t width, uint32_t height,
		      const struct udmabuf_vk_layout *wanted, struct udmabuf_vk_layout *layout);

/* Whether the process's Vulkan device has no linear image of the format; false without a device. */
bool udmabuf_vk_lacks(uint32_t format);

/* The name of the Vulkan device a layout was asked from, NULL without one. */
const char *udmabuf_vk_device_name(void);

#endif

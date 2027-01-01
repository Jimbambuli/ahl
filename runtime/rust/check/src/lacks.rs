//! What a graphics card's driver lacks of what Android and AHL ask of one: Google's Vulkan profiles VP_ANDROID_baseline_2022, _15_minimums and _16_minimums without their
//! limits and without what comes from Android's loader or Mesa's Venus, and what AHL's buffers need. It allocates a little memory; nothing is drawn.

#![allow(unsafe_code)]

use crate::vulkan::Cards;
use ash::{ext, khr, vk};
use base::{About, Failed, Result};
use std::collections::BTreeMap;
use std::io::Write;
use std::os::fd::{FromRawFd, OwnedFd};
use vk::{Format as F, FormatFeatureFlags as Has, ImageUsageFlags as Use};

/// The extensions of a profile, with the minor number of the Vulkan 1 that has each in itself (NEVER: none).
type Extensions = [(&'static str, u32)];
const NEVER: u32 = u32::MAX;

const OF_2022: &Extensions =
    &[("VK_KHR_create_renderpass2", 2), ("VK_KHR_driver_properties", 2), ("VK_KHR_sampler_mirror_clamp_to_edge", 2), ("VK_EXT_queue_family_foreign", NEVER)];
const OF_16: &Extensions = &[
    ("VK_KHR_8bit_storage", 2),
    ("VK_KHR_shader_float16_int8", 2),
    ("VK_EXT_scalar_block_layout", 2),
    ("VK_EXT_4444_formats", 3),
    ("VK_KHR_load_store_op_none", 4),
    ("VK_KHR_maintenance5", 4),
    ("VK_KHR_maintenance6", 4),
    ("VK_KHR_shader_expect_assume", 4),
    ("VK_KHR_shader_float_controls2", 4),
    ("VK_KHR_shader_subgroup_rotate", 4),
    ("VK_KHR_vertex_attribute_divisor", 4),
    ("VK_EXT_index_type_uint8", 4),
    ("VK_EXT_pipeline_robustness", 4),
    ("VK_KHR_shader_maximal_reconvergence", NEVER),
    ("VK_KHR_shader_subgroup_uniform_control_flow", NEVER),
    ("VK_EXT_custom_border_color", NEVER),
    ("VK_EXT_external_memory_acquire_unmodified", NEVER),
    ("VK_EXT_host_image_copy", NEVER),
    ("VK_EXT_image_2d_view_of_3d", NEVER),
    ("VK_EXT_pipeline_protected_access", NEVER),
    ("VK_EXT_primitive_topology_list_restart", NEVER),
    ("VK_EXT_provoking_vertex", NEVER),
    ("VK_EXT_transform_feedback", NEVER),
];
const OF_AHL: &Extensions = &[("VK_KHR_external_memory_fd", NEVER), ("VK_EXT_external_memory_dma_buf", NEVER), ("VK_EXT_image_drm_format_modifier", NEVER)];

const DMA_BUF: vk::ExternalMemoryHandleTypeFlags = vk::ExternalMemoryHandleTypeFlags::DMA_BUF_EXT;
/// Linear, as DRM numbers the layouts
const LINEAR: u64 = 0;

/// The formats of the profile of 2022 with what a buffer, a linear and an optimal image of each can do. (Without ETC2, EAC and ASTC: textures)
fn formats() -> Vec<(Has, Has, Has, &'static [F])> {
    const NONE: Has = Has::empty();
    const S: Has = Has::SAMPLED_IMAGE;
    const L: Has = Has::SAMPLED_IMAGE_FILTER_LINEAR;
    const C: Has = Has::COLOR_ATTACHMENT;
    const B: Has = Has::COLOR_ATTACHMENT_BLEND;
    const D: Has = Has::DEPTH_STENCIL_ATTACHMENT;
    const FROM: Has = Has::BLIT_SRC;
    const TO: Has = Has::BLIT_DST;
    const I: Has = Has::STORAGE_IMAGE;
    const IA: Has = Has::STORAGE_IMAGE_ATOMIC;
    const U: Has = Has::UNIFORM_TEXEL_BUFFER;
    const X: Has = Has::STORAGE_TEXEL_BUFFER;
    const XA: Has = Has::STORAGE_TEXEL_BUFFER_ATOMIC;
    const V: Has = Has::VERTEX_BUFFER;
    let t = Has::TRANSFER_SRC | Has::TRANSFER_DST;
    vec![
        (NONE, t, S | FROM | L | t, &[F::B4G4R4A4_UNORM_PACK16, F::E5B9G9R9_UFLOAT_PACK32]),
        (
            NONE,
            C | B | TO | t,
            S | C | B | FROM | TO | L | t,
            &[F::R5G6B5_UNORM_PACK16, F::A1R5G5B5_UNORM_PACK16, F::R8G8B8A8_SRGB, F::B8G8R8A8_SRGB, F::A8B8G8R8_SRGB_PACK32],
        ),
        (
            U | V,
            C | B | TO | t,
            S | C | B | FROM | TO | L | t,
            &[F::R8_UNORM, F::R8G8_UNORM, F::B8G8R8A8_UNORM, F::A2B10G10R10_UNORM_PACK32, F::R16_SFLOAT, F::R16G16_SFLOAT],
        ),
        (U | V, t, S | FROM | L | t, &[F::R8_SNORM, F::R8G8_SNORM]),
        (U | V, C | TO | t, S | C | FROM | TO | t, &[F::R8_UINT, F::R8_SINT, F::R8G8_UINT, F::R8G8_SINT, F::R16_UINT, F::R16_SINT, F::R16G16_SINT]),
        (U | X | V, C | B | TO | t, S | I | C | B | FROM | TO | L | t, &[F::R8G8B8A8_UNORM, F::R16G16B16A16_SFLOAT]),
        (U | X | V, t, S | I | FROM | L | t, &[F::R8G8B8A8_SNORM]),
        (
            U | X | V,
            C | TO | t,
            S | I | C | FROM | TO | t,
            &[F::R8G8B8A8_UINT, F::R8G8B8A8_SINT, F::R16G16B16A16_UINT, F::R32_SFLOAT, F::R32G32_UINT, F::R32G32_SINT, F::R32G32_SFLOAT],
        ),
        (U | X | V, C | B | TO | t, S | C | B | FROM | TO | L | t, &[F::A8B8G8R8_UNORM_PACK32]),
        (U | X | V, t, S | FROM | L | t, &[F::A8B8G8R8_SNORM_PACK32]),
        (U | X | V, C | TO | t, S | C | FROM | TO | t, &[F::A8B8G8R8_UINT_PACK32, F::A8B8G8R8_SINT_PACK32, F::R16G16B16A16_SINT]),
        (U, C | TO | t, S | C | FROM | TO | t, &[F::A2B10G10R10_UINT_PACK32]),
        (V, NONE, NONE, &[F::R16_UNORM, F::R16_SNORM, F::R16G16_SNORM, F::R16G16B16A16_SNORM]),
        (NONE, C | TO | t, S | C | FROM | TO | t, &[F::R16G16_UINT]),
        (U | X | XA | V, C | TO | t, S | I | IA | C | FROM | TO | t, &[F::R32_UINT, F::R32_SINT]),
        (NONE, C | TO | t, S | I | C | FROM | TO | t, &[F::R32G32B32A32_UINT, F::R32G32B32A32_SINT, F::R32G32B32A32_SFLOAT]),
        (U, t, S | FROM | L | t, &[F::B10G11R11_UFLOAT_PACK32]),
        (NONE, NONE, S | D | FROM | t, &[F::D16_UNORM]),
        (NONE, NONE, S | FROM | t, &[F::D32_SFLOAT]),
    ]
}

/// What is missing, in words; what goes without saying once another is missing is left out.
fn words(mut missing: Has) -> Vec<&'static str> {
    for (first, then) in [(Has::COLOR_ATTACHMENT, Has::COLOR_ATTACHMENT_BLEND), (Has::SAMPLED_IMAGE, Has::SAMPLED_IMAGE_FILTER_LINEAR)] {
        if missing.contains(first) {
            missing &= !then;
        }
    }
    let all = [
        (Has::SAMPLED_IMAGE, "sampling"),
        (Has::SAMPLED_IMAGE_FILTER_LINEAR, "filtering"),
        (Has::COLOR_ATTACHMENT, "color attachment"),
        (Has::COLOR_ATTACHMENT_BLEND, "blending"),
        (Has::DEPTH_STENCIL_ATTACHMENT, "depth attachment"),
        (Has::BLIT_SRC, "blit from"),
        (Has::BLIT_DST, "blit to"),
        (Has::TRANSFER_SRC | Has::TRANSFER_DST, "transfer"),
        (Has::STORAGE_IMAGE, "storage image"),
        (Has::STORAGE_IMAGE_ATOMIC, "atomic storage image"),
        (Has::UNIFORM_TEXEL_BUFFER, "uniform texel buffer"),
        (Has::STORAGE_TEXEL_BUFFER, "storage texel buffer"),
        (Has::STORAGE_TEXEL_BUFFER_ATOMIC, "atomic storage texel buffer"),
        (Has::VERTEX_BUFFER, "vertex buffer"),
    ];
    all.iter().filter(|(f, _)| missing.intersects(*f)).map(|(_, word)| *word).collect()
}

/// "linear: no color attachment for 38 formats", up to three by name.
fn by_format(kind: &str, missing: &[(F, Has)]) -> Vec<String> {
    let mut of: BTreeMap<&str, Vec<F>> = BTreeMap::new();
    for (format, has) in missing {
        words(*has).into_iter().for_each(|w| of.entry(w).or_default().push(*format));
    }
    let mut alike: Vec<(Vec<&str>, Vec<F>)> = vec![];
    for (word, formats) in of {
        match alike.iter_mut().find(|a| a.1 == formats) {
            Some(a) => a.0.push(word),
            None => alike.push((vec![word], formats)),
        }
    }
    let named = |f: &[F]| if f.len() > 3 { format!("{} formats", f.len()) } else { f.iter().map(|f| format!("{f:?}")).collect::<Vec<_>>().join(" and ") };
    alike.iter().map(|(words, formats)| format!("{kind}: no {} for {}", words.join(" or "), named(formats))).collect()
}

struct Asked<'a> {
    instance: &'a ash::Instance,
    gpu: vk::PhysicalDevice,
    /// of Vulkan 1
    minor: u32,
    extensions: Vec<String>,
}

fn numbered(cards: &Cards, number: &str) -> Result<vk::PhysicalDevice> {
    number.parse().ok().and_then(|n: usize| cards.all.get(n)).copied().ok_or_else(|| Failed::new("no such card"))
}

/// The compressed textures that the driver takes, as its environment has it: asked with and without the options that make it convert them.
pub fn textures(number: &str) -> Result<String> {
    let cards = Cards::find()?;
    Ok(taken(&cards.instance, numbered(&cards, number)?) + "\n")
}

fn taken(instance: &ash::Instance, gpu: vk::PhysicalDevice) -> String {
    // SAFETY: a device of this instance
    let f = unsafe { instance.get_physical_device_features(gpu) };
    let all = [("textureCompressionETC2", f.texture_compression_etc2), ("textureCompressionASTC_LDR", f.texture_compression_astc_ldr)];
    all.iter().filter(|t| t.1 != 0).fold("textures".into(), |told, t| told + " " + t.0)
}

/// Card NUMBER of the loader's, told as it comes: "id VENDOR:DEVICE[@SLOT]", "card TEXT", "textures KIND...", "lacks WHOSE: TEXT" for each that asks for more, "end".
pub fn tell(number: &str) -> Result<()> {
    let cards = Cards::find()?;
    let gpu = numbered(&cards, number)?;
    let say = |line: String| {
        let mut out = std::io::stdout();
        writeln!(out, "{}", line.replace('\n', " ")).and_then(|()| out.flush()).about("standard output")
    };
    // SAFETY: a device of this instance
    let extensions = unsafe { cards.instance.enumerate_device_extension_properties(gpu) }.about("the extensions")?;
    let extensions = extensions.iter().filter_map(|e| Some(e.extension_name_as_c_str().ok()?.to_str().ok()?.to_string())).collect();
    let mut a = Asked { instance: &cards.instance, gpu, minor: 0, extensions };

    let (mut driver, mut pci) = (vk::PhysicalDeviceDriverProperties::default(), vk::PhysicalDevicePCIBusInfoPropertiesEXT::default());
    let mut all = vk::PhysicalDeviceProperties2::default().push_next(&mut driver);
    let slotted = a.has(ext::pci_bus_info::NAME);
    if slotted {
        all = all.push_next(&mut pci);
    }
    // SAFETY: structures the driver knows, of the types they say
    unsafe { a.instance.get_physical_device_properties2(gpu, &mut all) };
    let p = all.properties;
    let text = |t: std::result::Result<&std::ffi::CStr, _>| t.map(|t: &std::ffi::CStr| t.to_string_lossy().into_owned()).unwrap_or_default();
    let version = p.api_version;
    a.minor = if vk::api_version_major(version) > 1 { NEVER - 1 } else { vk::api_version_minor(version) };
    let id = format!("{:04x}:{:04x}", p.vendor_id, p.device_id);
    let slot = if slotted { format!("@{:04x}:{:02x}:{:02x}.{:x}", pci.pci_domain, pci.pci_bus, pci.pci_device, pci.pci_function) } else { String::new() };
    say(format!("id {id}{slot}"))?;
    let (major, minor, patch) = (vk::api_version_major(version), vk::api_version_minor(version), vk::api_version_patch(version));
    let (name, driver) = (text(p.device_name_as_c_str()), [text(driver.driver_name_as_c_str()), text(driver.driver_info_as_c_str())].join(" "));
    say(format!("card {name}, {}, Vulkan {major}.{minor}.{patch}, {id}", driver.trim()))?;

    say(taken(&cards.instance, gpu))?;

    let told = |whose: &str, lacks: Vec<String>| if lacks.is_empty() { Ok(()) } else { say(format!("lacks {whose}: {}", lacks.join(", "))) };
    if a.minor < 1 {
        told("Android 2022", vec!["Vulkan 1.1".into()])?;
        return say("end".into());
    }
    let (of_2022, of_16) = a.features();
    told("Android 2022", [of_2022, a.extensions(OF_2022), a.formats()].concat())?;
    told("Android 16", [of_16, a.extensions(OF_16), a.either()].concat())?;
    let extensions = a.extensions(OF_AHL);
    let buffers = if extensions.is_empty() { a.images() } else { vec![] };
    told("AHL", [extensions, a.sync_files(), buffers].concat())?;
    say("end".into())
}

impl Asked<'_> {
    fn has(&self, name: &std::ffi::CStr) -> bool {
        self.extensions.iter().any(|e| e.as_bytes() == name.to_bytes())
    }

    fn extensions(&self, wanted: &Extensions) -> Vec<String> {
        wanted.iter().filter(|(name, core)| self.minor < *core && !self.extensions.iter().any(|e| e == name)).map(|(name, _)| (*name).into()).collect()
    }

    /// Where Android 16 takes one of two
    fn either(&self) -> Vec<String> {
        // SAFETY: a device of this instance
        let statistics = unsafe { self.instance.get_physical_device_features(self.gpu) }.pipeline_statistics_query != 0;
        let mut lacks = vec![];
        if !self.has(ext::multisampled_render_to_single_sampled::NAME) && !self.has(ext::shader_stencil_export::NAME) {
            lacks.push("VK_EXT_multisampled_render_to_single_sampled or VK_EXT_shader_stencil_export".into());
        }
        if !statistics && !self.has(ext::primitives_generated_query::NAME) {
            lacks.push("pipelineStatisticsQuery or VK_EXT_primitives_generated_query".into());
        }
        lacks
    }

    /// ... that the profile of 2022 has, and those of Android 15 and 16
    fn features(&self) -> (Vec<String>, Vec<String>) {
        let (mut views, mut ycbcr) = (vk::PhysicalDeviceMultiviewFeatures::default(), vk::PhysicalDeviceSamplerYcbcrConversionFeatures::default());
        let (mut draw, mut pointers) = (vk::PhysicalDeviceShaderDrawParametersFeatures::default(), vk::PhysicalDeviceVariablePointersFeatures::default());
        let (mut protected, mut half) = (vk::PhysicalDeviceProtectedMemoryFeatures::default(), vk::PhysicalDevice16BitStorageFeatures::default());
        let (mut v12, mut v13) = (vk::PhysicalDeviceVulkan12Features::default(), vk::PhysicalDeviceVulkan13Features::default());
        let mut all = vk::PhysicalDeviceFeatures2::default().push_next(&mut views).push_next(&mut ycbcr).push_next(&mut draw);
        all = all.push_next(&mut pointers).push_next(&mut protected).push_next(&mut half);
        if self.minor >= 2 {
            all = all.push_next(&mut v12);
        }
        if self.minor >= 3 {
            all = all.push_next(&mut v13);
        }
        // SAFETY: structures of the device's version, of the types they say
        unsafe { self.instance.get_physical_device_features2(self.gpu, &mut all) };
        let f = all.features;
        let of_2022 = [
            ("depthBiasClamp", f.depth_bias_clamp),
            ("fragmentStoresAndAtomics", f.fragment_stores_and_atomics),
            ("fullDrawIndexUint32", f.full_draw_index_uint32),
            ("imageCubeArray", f.image_cube_array),
            ("independentBlend", f.independent_blend),
            ("robustBufferAccess", f.robust_buffer_access),
            ("sampleRateShading", f.sample_rate_shading),
            ("shaderSampledImageArrayDynamicIndexing", f.shader_sampled_image_array_dynamic_indexing),
            ("shaderStorageImageArrayDynamicIndexing", f.shader_storage_image_array_dynamic_indexing),
            ("shaderUniformBufferArrayDynamicIndexing", f.shader_uniform_buffer_array_dynamic_indexing),
            ("shaderStorageBufferArrayDynamicIndexing", f.shader_storage_buffer_array_dynamic_indexing),
            ("shaderInt16", f.shader_int16),
            ("largePoints", f.large_points),
            ("multiview", views.multiview),
            ("samplerYcbcrConversion", ycbcr.sampler_ycbcr_conversion),
            ("shaderDrawParameters", draw.shader_draw_parameters),
            ("variablePointers", pointers.variable_pointers),
            ("variablePointersStorageBuffer", pointers.variable_pointers_storage_buffer),
        ];
        let of_16 = [
            ("drawIndirectFirstInstance", f.draw_indirect_first_instance),
            ("shaderImageGatherExtended", f.shader_image_gather_extended),
            ("shaderStorageImageExtendedFormats", f.shader_storage_image_extended_formats),
            ("shaderStorageImageReadWithoutFormat", f.shader_storage_image_read_without_format),
            ("shaderStorageImageWriteWithoutFormat", f.shader_storage_image_write_without_format),
            ("samplerAnisotropy", f.sampler_anisotropy),
            ("protectedMemory", protected.protected_memory),
            ("storageBuffer16BitAccess", half.storage_buffer16_bit_access),
        ];
        let of_12 = [
            ("samplerMirrorClampToEdge", v12.sampler_mirror_clamp_to_edge),
            ("scalarBlockLayout", v12.scalar_block_layout),
            ("shaderFloat16", v12.shader_float16),
            ("shaderInt8", v12.shader_int8),
            ("shaderSubgroupExtendedTypes", v12.shader_subgroup_extended_types),
            ("storageBuffer8BitAccess", v12.storage_buffer8_bit_access),
        ];
        let lacks = |all: &[(&str, vk::Bool32)]| all.iter().filter(|f| f.1 == 0).map(|f| f.0.to_string()).collect::<Vec<_>>();
        let mut newer = if self.minor < 3 { vec!["Vulkan 1.3".into()] } else { lacks(&[("shaderIntegerDotProduct", v13.shader_integer_dot_product)]) };
        newer.extend(lacks(&of_16));
        if self.minor >= 2 {
            newer.extend(lacks(&of_12));
        }
        (lacks(&of_2022), newer)
    }

    fn formats(&self) -> Vec<String> {
        let mut missing = [vec![], vec![], vec![]];
        for (buffer, linear, optimal, formats) in formats() {
            for &f in formats {
                // SAFETY: a device of this instance
                let p = unsafe { self.instance.get_physical_device_format_properties(self.gpu, f) };
                let has = [(buffer, p.buffer_features), (linear, p.linear_tiling_features), (optimal, p.optimal_tiling_features)];
                has.iter().zip(&mut missing).for_each(|((want, has), m)| m.push((f, *want & !*has)));
            }
        }
        ["buffer", "linear", "optimal"].iter().zip(&missing).flat_map(|(kind, m)| by_format(kind, m)).collect()
    }

    /// The fences of Android's buffers
    fn sync_files(&self) -> Vec<String> {
        let fence = vk::PhysicalDeviceExternalFenceInfo::default().handle_type(vk::ExternalFenceHandleTypeFlags::SYNC_FD);
        let semaphore = vk::PhysicalDeviceExternalSemaphoreInfo::default().handle_type(vk::ExternalSemaphoreHandleTypeFlags::SYNC_FD);
        let (mut of_fence, mut of_semaphore) = (vk::ExternalFenceProperties::default(), vk::ExternalSemaphoreProperties::default());
        // SAFETY: questions of Vulkan 1.1
        unsafe {
            self.instance.get_physical_device_external_fence_properties(self.gpu, &fence, &mut of_fence);
            self.instance.get_physical_device_external_semaphore_properties(self.gpu, &semaphore, &mut of_semaphore);
        }
        let (f, s) = (of_fence.external_fence_features, of_semaphore.external_semaphore_features);
        let all = [
            (f.contains(vk::ExternalFenceFeatureFlags::EXPORTABLE), "sync_fd: no export of fences"),
            (f.contains(vk::ExternalFenceFeatureFlags::IMPORTABLE), "sync_fd: no import of fences"),
            (s.contains(vk::ExternalSemaphoreFeatureFlags::EXPORTABLE), "sync_fd: no export of semaphores"),
            (s.contains(vk::ExternalSemaphoreFeatureFlags::IMPORTABLE), "sync_fd: no import of semaphores"),
        ];
        all.iter().filter(|a| !a.0).map(|a| a.1.into()).collect()
    }

    /// Is there a linear image of FORMAT for USAGE that another process's dma-buf can be?
    fn linear(&self, format: F, usage: Use) -> bool {
        let mut modifier = vk::PhysicalDeviceImageDrmFormatModifierInfoEXT::default().drm_format_modifier(LINEAR);
        let mut shared = vk::PhysicalDeviceExternalImageFormatInfo::default().handle_type(DMA_BUF);
        let info = vk::PhysicalDeviceImageFormatInfo2::default().format(format).ty(vk::ImageType::TYPE_2D).tiling(vk::ImageTiling::DRM_FORMAT_MODIFIER_EXT);
        let info = info.usage(usage).push_next(&mut modifier).push_next(&mut shared);
        let mut of_shared = vk::ExternalImageFormatProperties::default();
        let mut p = vk::ImageFormatProperties2::default().push_next(&mut of_shared);
        // SAFETY: the device has the extensions (OF_AHL)
        let there = unsafe { self.instance.get_physical_device_image_format_properties2(self.gpu, &info, &mut p) }.is_ok();
        there && of_shared.external_memory_properties.external_memory_features.contains(vk::ExternalMemoryFeatureFlags::IMPORTABLE)
    }

    /// The linear buffers that AHL's processes and the desktop share
    fn images(&self) -> Vec<String> {
        const FORMATS: [F; 4] = [F::R8G8B8A8_UNORM, F::B8G8R8A8_UNORM, F::R16G16B16A16_SFLOAT, F::A2B10G10R10_UNORM_PACK32];
        let texture = Use::SAMPLED | Use::TRANSFER_SRC | Use::TRANSFER_DST;
        let mut missing = [vec![], vec![], vec![]];
        for f in FORMATS {
            if !self.linear(f, texture) {
                missing[0].push(f);
                continue;
            }
            [Use::INPUT_ATTACHMENT, Use::COLOR_ATTACHMENT]
                .iter()
                .zip(&mut missing[1..])
                .filter(|(u, _)| !self.linear(f, texture | **u))
                .for_each(|(_, m)| m.push(f));
        }
        let names = |f: &[F]| {
            if f.len() == FORMATS.len() {
                String::new()
            } else {
                format!(" for {}", f.iter().map(|f| format!("{f:?}")).collect::<Vec<_>>().join(" and "))
            }
        };
        let kinds = ["no linear image", "linear dma-buf: no input attachment", "linear dma-buf: no color attachment"];
        let mut lacks: Vec<String> = kinds.iter().zip(&missing).filter(|(_, m)| !m.is_empty()).map(|(k, m)| format!("{k}{}", names(m))).collect();
        let drawn = self.linear(FORMATS[0], texture | Use::COLOR_ATTACHMENT);
        lacks.extend(self.made(drawn).unwrap_or_else(|e| vec![format!("no answer about its memory ({e})")]));
        lacks
    }

    /// What only a device tells: the rows of linear images, and memory of the processor's as a dma-buf. DRAWN: a linear image may be drawn to.
    fn made(&self, drawn: bool) -> std::result::Result<Vec<String>, vk::Result> {
        let queue = [vk::DeviceQueueCreateInfo::default().queue_priorities(&[1.0])];
        let mut names = vec![khr::external_memory_fd::NAME, ext::external_memory_dma_buf::NAME, ext::image_drm_format_modifier::NAME];
        names.extend((self.minor < 2).then_some(khr::image_format_list::NAME));
        let names: Vec<_> = names.iter().map(|n| n.as_ptr()).collect();
        let info = vk::DeviceCreateInfo::default().queue_create_infos(&queue).enabled_extension_names(&names);
        // SAFETY: every card has a first queue, this one the extensions; the device stays to the program's end
        let device = unsafe { self.instance.create_device(self.gpu, &info, None) }?;
        let mut lacks = vec![];
        if drawn {
            // 100 pixels: a row of 400 bytes, which every driver rounds as it needs
            let sampled = rows(&device, Use::SAMPLED, None)?;
            let target = Use::SAMPLED | Use::TRANSFER_SRC | Use::TRANSFER_DST | Use::COLOR_ATTACHMENT;
            let drawn = rows(&device, target, None)?;
            if drawn % 256 != 0 {
                // (gralloc takes longer ones then: NVIDIA's names rows that its card cannot draw to)
                lacks.push(format!("linear: own rows in steps of 256 bytes (100 pixels: {sampled} sampled, {drawn} drawn to)"));
            }
            if rows(&device, target, Some(512)).is_err() {
                lacks.push("linear: given rows in steps of 256 bytes".into());
            }
        }
        if !self.exports(&device)? {
            lacks.push("memory for the processor as a dma-buf".into());
        }
        Ok(lacks)
    }

    fn exports(&self, device: &ash::Device) -> std::result::Result<bool, vk::Result> {
        let wanted = vk::MemoryPropertyFlags::HOST_VISIBLE | vk::MemoryPropertyFlags::HOST_COHERENT;
        let mut shared = vk::ExternalMemoryBufferCreateInfo::default().handle_types(DMA_BUF);
        let info =
            vk::BufferCreateInfo::default().size(1 << 16).usage(vk::BufferUsageFlags::TRANSFER_SRC | vk::BufferUsageFlags::TRANSFER_DST).push_next(&mut shared);
        let fds = khr::external_memory_fd::Device::new(self.instance, device);
        // SAFETY: objects of this device, used by no one else; the exported descriptor is this program's own
        unsafe {
            let types = self.instance.get_physical_device_memory_properties(self.gpu);
            let buffer = device.create_buffer(&info, None)?;
            let needs = device.get_buffer_memory_requirements(buffer);
            let fits = |i: &u32| needs.memory_type_bits >> i & 1 == 1 && types.memory_types[*i as usize].property_flags.contains(wanted);
            Ok((0..types.memory_type_count).filter(fits).any(|i| {
                let mut export = vk::ExportMemoryAllocateInfo::default().handle_types(DMA_BUF);
                let mut whose = vk::MemoryDedicatedAllocateInfo::default().buffer(buffer);
                let info = vk::MemoryAllocateInfo::default().allocation_size(needs.size).memory_type_index(i).push_next(&mut export).push_next(&mut whose);
                let Ok(memory) = device.allocate_memory(&info, None) else { return false };
                let fd = fds.get_memory_fd(&vk::MemoryGetFdInfoKHR::default().memory(memory).handle_type(DMA_BUF));
                device.free_memory(memory, None);
                fd.map(|fd| drop(OwnedFd::from_raw_fd(fd))).is_ok()
            }))
        }
    }
}

/// The bytes of a row of a linear image of 100 pixels for USAGE; with ROW of that many.
fn rows(device: &ash::Device, usage: Use, row: Option<u64>) -> std::result::Result<u64, vk::Result> {
    let planes = [vk::SubresourceLayout::default().row_pitch(row.unwrap_or_default())];
    let mut given = vk::ImageDrmFormatModifierExplicitCreateInfoEXT::default().drm_format_modifier(LINEAR).plane_layouts(&planes);
    let mut free = vk::ImageDrmFormatModifierListCreateInfoEXT::default().drm_format_modifiers(&[LINEAR]);
    let mut shared = vk::ExternalMemoryImageCreateInfo::default().handle_types(DMA_BUF);
    let info = vk::ImageCreateInfo::default().image_type(vk::ImageType::TYPE_2D).format(F::R8G8B8A8_UNORM).usage(usage).push_next(&mut shared);
    let info = info.extent(vk::Extent3D { width: 100, height: 64, depth: 1 }).mip_levels(1).array_layers(1).samples(vk::SampleCountFlags::TYPE_1);
    let info = info.tiling(vk::ImageTiling::DRM_FORMAT_MODIFIER_EXT);
    let info = if row.is_some() { info.push_next(&mut given) } else { info.push_next(&mut free) };
    let plane = vk::ImageSubresource::default().aspect_mask(vk::ImageAspectFlags::MEMORY_PLANE_0_EXT);
    // SAFETY: an image the driver said it has (linear), used by no one else
    unsafe {
        let image = device.create_image(&info, None)?;
        let layout = device.get_image_subresource_layout(image, plane);
        device.destroy_image(image, None);
        Ok(layout.row_pitch)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formats_in_few_words() {
        let target = Has::COLOR_ATTACHMENT | Has::COLOR_ATTACHMENT_BLEND;
        let all: Vec<_> = formats().iter().flat_map(|f| f.3.iter().map(|n| (*n, f.1 & target))).collect();
        assert_eq!(by_format("linear", &all), ["linear: no color attachment for 38 formats"]);
        let few = [(F::R8_UNORM, Has::BLIT_SRC | Has::VERTEX_BUFFER), (F::R8_SNORM, Has::BLIT_SRC | Has::VERTEX_BUFFER), (F::R8_UINT, Has::empty())];
        assert_eq!(by_format("optimal", &few), ["optimal: no blit from or vertex buffer for R8_UNORM and R8_SNORM"]);
        assert_eq!(all.len(), 51);
    }
}

//! What the headers of FFmpeg and libva declare, as far as it is used; build.rs compares it with them. FFmpeg's structures are known by the
//! places of their members only (headers.rs, made by build.rs).

use std::ffi::{c_char, c_void};
use std::marker::PhantomData;

/// The member of type T at a place of the structure S.
pub struct Member<S, T>(usize, PhantomData<(S, T)>);

impl<S, T: Copy> Member<S, T> {
    const fn at(place: usize) -> Self {
        Member(place, PhantomData)
    }

    /// SAFETY: OF is a live S.
    pub unsafe fn get(self, of: *const S) -> T {
        unsafe { of.byte_add(self.0).cast::<T>().read() }
    }

    /// SAFETY: OF is a live S that nothing else uses meanwhile.
    pub unsafe fn set(self, of: *mut S, value: T) {
        unsafe { of.byte_add(self.0).cast::<T>().write(value) }
    }
}

macro_rules! opaque {
    ($($name:ident)*) => {$(
        #[repr(C)]
        pub struct $name { _opaque: [u8; 0] }
    )*};
}
opaque! { AVBufferRef AVHWDeviceContext AVVAAPIDeviceContext AVHWFramesContext AVCodec AVCodecContext AVFrame AVFrameSideData AVPacket }
opaque! { AVMasteringDisplayMetadata AVContentLightMetadata }

#[repr(C)]
#[derive(Clone, Copy)]
pub struct AVRational {
    pub num: i32,
    pub den: i32,
}

pub type GetFormat = unsafe extern "C" fn(*mut AVCodecContext, *const i32) -> i32;
pub type VADisplay = *mut c_void;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VASurfaceAttrib {
    pub kind: i32,
    pub flags: u32,
    pub value: VAGenericValue,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VAGenericValue {
    pub kind: i32,
    pub value: Value,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub union Value {
    pub i: i32,
    pub p: *mut c_void,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct VAConfigAttrib {
    pub kind: i32,
    pub value: u32,
}

#[repr(C)]
pub struct VARectangle {
    pub x: i16,
    pub y: i16,
    pub width: u16,
    pub height: u16,
}

#[repr(C)]
#[derive(Default)]
pub struct VADRMPRIMESurfaceDescriptor {
    pub fourcc: u32,
    pub width: u32,
    pub height: u32,
    pub num_objects: u32,
    pub objects: [Object; 4],
    pub num_layers: u32,
    pub layers: [Layer; 4],
}

#[repr(C)]
#[derive(Default)]
pub struct Object {
    pub fd: i32,
    pub size: u32,
    pub drm_format_modifier: u64,
}

#[repr(C)]
#[derive(Default)]
pub struct Layer {
    pub drm_format: u32,
    pub num_planes: u32,
    pub object_index: [u32; 4],
    pub offset: [u32; 4],
    pub pitch: [u32; 4],
}

#[repr(C)]
pub struct VAProcPipelineParameterBuffer {
    pub surface: u32,
    pub surface_region: *const VARectangle,
    pub surface_color_standard: i32,
    pub output_region: *const VARectangle,
    /// all 0
    pub others: [u64; 24],
}

#[repr(C)]
#[derive(Default)]
#[allow(non_snake_case)]
pub struct VAEncMiscParameterRateControl {
    pub bits_per_second: u32,
    pub target_percentage: u32,
    pub window_size: u32,
    pub initial_qp: u32,
    pub min_qp: u32,
    pub basic_unit_size: u32,
    pub rc_flags: u32,
    pub ICQ_quality_factor: u32,
    pub others: [u32; 7],
}

#[repr(C)]
#[derive(Default)]
pub struct VAEncMiscParameterHRD {
    pub initial_buffer_fullness: u32,
    pub buffer_size: u32,
    pub others: [u32; 4],
}

#[repr(C)]
#[derive(Default)]
pub struct VAEncMiscParameterFrameRate {
    pub framerate: u32,
    pub others: [u32; 5],
}

include!(concat!(env!("OUT_DIR"), "/headers.rs"));

extern "C" {
    pub fn syscall(number: i64, ...) -> i64;
    pub fn alarm(seconds: u32) -> u32;
    pub fn ioctl(fd: i32, request: u64, ...) -> i32;
    pub fn dlsym(handle: *mut c_void, name: *const c_char) -> *mut c_void;

    pub fn av_hwdevice_ctx_create(device: *mut *mut AVBufferRef, kind: i32, name: *const c_char, options: *mut c_void, flags: i32) -> i32;
    pub fn av_dict_set(all: *mut *mut c_void, key: *const c_char, value: *const c_char, flags: i32) -> i32;
    pub fn av_dict_free(all: *mut *mut c_void);
    pub fn av_hwframe_ctx_alloc(device: *mut AVBufferRef) -> *mut AVBufferRef;
    pub fn av_hwframe_ctx_init(frames: *mut AVBufferRef) -> i32;
    pub fn av_hwframe_get_buffer(frames: *mut AVBufferRef, frame: *mut AVFrame, flags: i32) -> i32;
    pub fn av_hwframe_transfer_data(to: *mut AVFrame, from: *const AVFrame, flags: i32) -> i32;
    pub fn av_buffer_ref(buffer: *const AVBufferRef) -> *mut AVBufferRef;
    pub fn av_buffer_unref(buffer: *mut *mut AVBufferRef);
    pub fn av_frame_alloc() -> *mut AVFrame;
    pub fn av_frame_get_buffer(frame: *mut AVFrame, align: i32) -> i32;
    pub fn av_frame_free(frame: *mut *mut AVFrame);
    pub fn av_frame_get_side_data(frame: *const AVFrame, kind: i32) -> *mut AVFrameSideData;
    pub fn av_opt_set(object: *mut c_void, name: *const c_char, value: *const c_char, flags: i32) -> i32;
    pub fn av_opt_set_int(object: *mut c_void, name: *const c_char, value: i64, flags: i32) -> i32;
    pub fn av_reduce(num: *mut i32, den: *mut i32, of: i64, to: i64, most: i64) -> i32;
    pub fn av_packet_alloc() -> *mut AVPacket;
    pub fn av_packet_free(packet: *mut *mut AVPacket);
    pub fn av_new_packet(packet: *mut AVPacket, size: i32) -> i32;
    pub fn avcodec_find_decoder_by_name(name: *const c_char) -> *const AVCodec;
    pub fn avcodec_find_encoder_by_name(name: *const c_char) -> *const AVCodec;
    pub fn avcodec_alloc_context3(codec: *const AVCodec) -> *mut AVCodecContext;
    pub fn avcodec_free_context(context: *mut *mut AVCodecContext);
    pub fn avcodec_open2(context: *mut AVCodecContext, codec: *const AVCodec, options: *mut c_void) -> i32;
    pub fn avcodec_send_packet(context: *mut AVCodecContext, packet: *const AVPacket) -> i32;
    pub fn avcodec_receive_frame(context: *mut AVCodecContext, frame: *mut AVFrame) -> i32;
    pub fn avcodec_send_frame(context: *mut AVCodecContext, frame: *const AVFrame) -> i32;
    pub fn avcodec_receive_packet(context: *mut AVCodecContext, packet: *mut AVPacket) -> i32;
    pub fn avcodec_flush_buffers(context: *mut AVCodecContext);

    pub fn vaQueryVendorString(d: VADisplay) -> *const c_char;
    pub fn vaMaxNumEntrypoints(d: VADisplay) -> i32;
    pub fn vaQueryConfigEntrypoints(d: VADisplay, profile: i32, entrypoints: *mut i32, n: *mut i32) -> i32;
    pub fn vaMaxNumConfigAttributes(d: VADisplay) -> i32;
    pub fn vaQueryConfigAttributes(d: VADisplay, config: u32, profile: *mut i32, entrypoint: *mut i32, attributes: *mut VAConfigAttrib, n: *mut i32) -> i32;
    pub fn vaCreateConfig(d: VADisplay, profile: i32, entrypoint: i32, attributes: *mut VAConfigAttrib, n: i32, config: *mut u32) -> i32;
    pub fn vaDestroyConfig(d: VADisplay, config: u32) -> i32;
    pub fn vaQuerySurfaceAttributes(d: VADisplay, config: u32, attributes: *mut VASurfaceAttrib, n: *mut u32) -> i32;
    #[rustfmt::skip]
    pub fn vaCreateSurfaces(
        d: VADisplay,
        format: u32,
        width: u32,
        height: u32,
        surfaces: *mut u32,
        n: u32,
        attributes: *mut VASurfaceAttrib,
        count: u32,
    ) -> i32;
    pub fn vaDestroySurfaces(d: VADisplay, surfaces: *mut u32, n: i32) -> i32;
    pub fn vaCreateContext(d: VADisplay, config: u32, w: i32, h: i32, flag: i32, targets: *mut u32, n: i32, context: *mut u32) -> i32;
    pub fn vaDestroyContext(d: VADisplay, context: u32) -> i32;
    pub fn vaEndPicture(d: VADisplay, context: u32) -> i32;
    pub fn vaCreateBuffer(d: VADisplay, context: u32, kind: i32, size: u32, n: u32, data: *mut c_void, buffer: *mut u32) -> i32;
    pub fn vaDestroyBuffer(d: VADisplay, buffer: u32) -> i32;
    pub fn vaBeginPicture(d: VADisplay, context: u32, surface: u32) -> i32;
    pub fn vaRenderPicture(d: VADisplay, context: u32, buffers: *mut u32, n: i32) -> i32;
    pub fn vaSyncSurface(d: VADisplay, surface: u32) -> i32;
}
